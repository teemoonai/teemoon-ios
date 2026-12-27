//
//  AttestationLeaseTests.swift
//  teemoonTests
//
//  protects: no request starts on a closed attestation session. URLSession answers a task created after
//  finishTasksAndInvalidate with an Objective-C exception, so the app died while it verified near.ai. A cancelled
//  `fetch` returns while the node's leg still has retries left, and `liveFetch` closes the session on return.
//

import Foundation
import NearAITrust
import os
import Testing
@testable import teemoon

/// A direct node that keeps failing (503); counts what is asked once the lease's own close has run. A request counted there
/// is the one URLSession kills the process for.
private final class FailingNode: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false, asked = 0, late = 0
    var asks: Int { lock.withLock { asked } }
    var asksAfterClose: Int { lock.withLock { late } }
    var isClosed: Bool { lock.withLock { closed } }
    func close() { lock.withLock { closed = true } }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { asked += 1; if closed { late += 1 } }
        return (Data(), try #require(HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)))
    }
}

/// Holds each request until `release`, then answers 200.
private final class HeldClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var held: Int { lock.withLock { waiting.count } }
    func release() {
        let all = lock.withLock { defer { waiting = [] }; return waiting }
        all.forEach { $0.resume() }
    }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        await withCheckedContinuation { c in lock.withLock { waiting.append(c) } }
        return (Data("ok".utf8), try #require(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
}

/// Loopback with nothing listening: a request that does start fails at once, and never leaves this machine.
private let nowhere = URLRequest(url: URL(string: "http://127.0.0.1:9/attestation/report")!, timeoutInterval: 5)

@Suite("no request starts on a closed attestation session")
struct AttestationLeaseTests {
    /// The crash's path: a refresh cancels the fetch in flight while a leg waits to retry.
    @Test func aLegStillRetryingWhenTheFetchReturnsNeverAsksTheClosedClient() async throws {
        let node = FailingNode()
        let provider = try #require(await ConfidentialSessionTests.storeMatchingPreviewRecord().activeProvider)
        let fetch = Task {
            try await ConfidentialSession.liveFetch(
                provider: provider, base: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "k",
                lookup: { _ in URL(string: "https://host-a.example/v1") }, saved: { _ in nil },
                lease: { AttestationLease(http: node, finish: { node.close() }) },
                fetch: { try await AttestationService.fetch(baseURL: $0, apiKey: $1, model: $2, providerID: $3, node: $4, near: PlantedReports(gateway: Data()), http: $5) })
        }
        #expect(try await EnclaveListAskTests.until { node.asks > 0 })
        fetch.cancel()
        _ = await fetch.result
        #expect(node.isClosed, "precondition: the client is closed once the fetch returns")
        try await Task.sleep(for: .milliseconds(1300)) // past the leg's 1 s wait
        #expect(node.asksAfterClose == 0, "the leg asked again on the closed client")
    }

    /// A request running at `finish` ends as it would have, the client closes only after it, and none starts between.
    @Test func aRunningRequestEndsBeforeTheClientCloses() async throws {
        let client = HeldClient(), closes = LockedBox(0)
        let lease = AttestationLease(http: client, finish: { closes.value += 1 })
        let running = Task { try await lease.http.data(for: nowhere).0 }
        #expect(try await EnclaveListAskTests.until { client.held == 1 })
        lease.finish()
        lease.finish()
        #expect(closes.value == 0, "closed under a running request")
        let late = Task { try await lease.http.data(for: nowhere).0 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(client.held == 1, "a request started after finish")
        client.release()
        #expect(try await running.value == Data("ok".utf8))
        await #expect(throws: CancellationError.self) { _ = try await late.value }
        #expect(closes.value == 1)
    }
}

/// Its own suite: without the gate each of these kills the test process.
@Suite("the live lease refuses a request after finish")
struct AttestationLeaseLiveSessionTests {
    /// The production lease on a real URLSession: refused as a cancel, and the process lives.
    @Test func aRequestAfterFinishOnTheLiveLeaseIsACancelNotACrash() async throws {
        let lease = AttestationLease.fresh()
        lease.finish()
        await #expect(throws: CancellationError.self) { _ = try await lease.http.data(for: nowhere) }
    }

    /// Starting and closing at the same moment on real sessions: each request runs or is refused, never the exception.
    @Test func startingAndClosingTogetherNeverReachesAClosedSession() async {
        for _ in 0..<100 {
            let lease = AttestationLease.fresh()
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<6 {
                    group.addTask {
                        if index == 3 { lease.finish() } else { _ = try? await lease.http.data(for: nowhere) }
                    }
                }
            }
        }
    }
}
