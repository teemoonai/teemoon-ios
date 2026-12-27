//
//  ReverifyFreshTests.swift
//  teemoonTests
//
//  the maintainer's : on a near.ai model the trust sheet now and then read "couldn't reach the attestation server."
//  (the GPU-node leg gave no report), re-verify never cleared it, and a relaunch did. Every attestation fetch rode the
//  one app-wide URLSession.chat, so each retry and each re-verify reused one pooled connection to the same, possibly
//  bad, replica; the /endpoints host map was cached for an hour; re-verify returned at once because the old record
//  was still there; and a failed refetch was never asked again on return. formal/MAPPING.md "Re-verify".
//

import Foundation
import NearAITrust
import os
import Testing
@testable import teemoon

/// A client that answers every request with one planted status and body, and counts what it was asked.
final class PlantedAttestationClient: HTTPClient, @unchecked Sendable {
    let id = UUID()
    let status: Int
    let body: Data
    let asked = LockedBox(0)
    init(status: Int, body: Data = Data("{}".utf8)) { self.status = status; self.body = body }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        asked.value += 1
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

// MARK: - 1. each fetch opens its own client

@MainActor
@Suite("each attestation fetch has its own connection")
struct AttestationFreshSessionTests {
    /// Two refreshes, two clients: a retry never rides the pooled connection to the replica that just failed.
    @Test func twoRefreshesUseTwoClientsAndFinishEach() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        let hostA = URL(string: "https://host-a.example/v1")!
        let made = LockedBox<[UUID]>([])
        let used = LockedBox<[UUID?]>([])
        let finished = LockedBox(0)
        s.fetchRecord = { provider, base, key in
            try await ConfidentialSession.liveFetch(
                provider: provider, base: base, apiKey: key,
                lookup: { _ in hostA },
                lease: {
                    let client = PlantedAttestationClient(status: 404)
                    made.value.append(client.id)
                    return AttestationLease(http: client, finish: { finished.value += 1 })
                },
                fetch: { _, _, _, _, _, http in
                    used.value.append(((http as? ClosableHTTP)?.base as? PlantedAttestationClient)?.id)
                    return .preview
                })
        }
        for round in 1...2 {
            s.refreshAttestation()
            #expect(try await EnclaveListAskTests.until { used.value.count == round && !s.attestationFetchInFlight })
        }
        #expect(made.value.count == 2, "one client per fetch, not one for the app's life")
        #expect(used.value.compactMap { $0 } == made.value, "each fetch ran on the client opened for it: \(used.value)")
        #expect(Set(made.value).count == 2)
        #expect(finished.value == 2, "each fetch's client is let go once its fetch returns")
        s.clearDerivedState(resetCounts: true)
    }

    /// The production lease: a session of its own each time, never the chat's.
    @Test func theLiveLeaseIsNeverTheChatSession() throws {
        let a = AttestationLease.fresh(), b = AttestationLease.fresh()
        defer { a.finish(); b.finish() }
        let sa = try #require(((a.http as? ClosableHTTP)?.base as? URLSessionHTTP)?.session)
        let sb = try #require(((b.http as? ClosableHTTP)?.base as? URLSessionHTTP)?.session)
        #expect(sa !== sb)
        #expect(sa !== URLSession.chat && sb !== URLSession.chat)
    }
}

// MARK: - 2. a re-verify, or a record with no GPU-node report, asks the directory again

/// Serves a directory that maps every asked model to host A, or answers 503; counts the requests.
private final class DirectoryStub: URLProtocol {
    static let requests = OSAllocatedUnfairLock(initialState: 0)
    static let failing = OSAllocatedUnfairLock(initialState: false)
    static let model = OSAllocatedUnfairLock(initialState: "")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        let failing = Self.failing.withLock { $0 }
        let model = Self.model.withLock { $0 }
        let body = #"{"endpoints":[{"domain":"host-a.completions.near.ai","models":["\#(model)"]}]}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: failing ? 503 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !failing { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Suite("a re-verify asks near.ai's directory again", .serialized)
struct ReverifyDirectoryTests {
    private func session(failing: Bool, record: AttestationRecord) -> (ConfidentialSession, EndpointDirectory) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DirectoryStub.self]
        DirectoryStub.requests.withLock { $0 = 0 }
        DirectoryStub.failing.withLock { $0 = failing }
        DirectoryStub.model.withLock { $0 = AttestationRecord.preview.model ?? "" }
        let directory = EndpointDirectory(session: URLSession(configuration: config), persists: false)
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.directBase = { _ in nil }
        s.refreshDirectory = { await directory.refresh() }
        // As liveFetch: the host comes from the directory, then the legs run (host A's GPU node answered 404).
        s.fetchRecord = { provider, _, _ in
            guard await directory.directBase(forModel: provider.model) != nil else { return nil }
            return record
        }
        return (s, directory)
    }

    private func settled(_ s: ConfidentialSession, loads: Int) async throws -> Bool {
        try await EnclaveListAskTests.until { !s.attestationFetchInFlight && DirectoryStub.requests.withLock { $0 } >= loads }
    }

    private static var withGPUReport: AttestationRecord {
        var record = AttestationRecord.preview
        record.gpuNodeReportJSON = Data("{}".utf8)
        return record
    }

    /// Host A answered 404 on the last fetch; the hour-long cache would send the re-verify straight back to it.
    @Test func aReverifyLoadsTheDirectoryASecondTime() async throws {
        let (s, _) = session(failing: false, record: Self.withGPUReport)
        s.refreshAttestation()
        #expect(try await settled(s, loads: 1))
        s.retryVerification()
        #expect(try await settled(s, loads: 2))
        #expect(DirectoryStub.requests.withLock { $0 } == 2, "re-verify reused the cached host map")
        s.clearDerivedState(resetCounts: true)
    }

    /// No GPU-node report on the record: any refetch (a return, a send) asks the directory again.
    @Test func aRecordWithNoGPUReportReloadsTheDirectory() async throws {
        let (s, _) = session(failing: false, record: .preview)
        #expect(AttestationRecord.preview.gpuNodeReportJSON == nil, "precondition: host A gave no report")
        s.refreshAttestation()
        #expect(try await settled(s, loads: 1))
        s.refreshAttestation()
        #expect(try await settled(s, loads: 2))
        #expect(DirectoryStub.requests.withLock { $0 } == 2)
        s.clearDerivedState(resetCounts: true)
    }

    /// A record whose GPU node answered keeps the hour-long map: an ordinary refetch does not reload it.
    @Test func aRecordWithItsGPUReportKeepsTheMap() async throws {
        let (s, _) = session(failing: false, record: Self.withGPUReport)
        s.refreshAttestation()
        #expect(try await settled(s, loads: 1))
        s.refreshAttestation()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await settled(s, loads: 1))
        #expect(DirectoryStub.requests.withLock { $0 } == 1)
        s.clearDerivedState(resetCounts: true)
    }

    /// A directory that failed in the last minute is not asked again, re-verify or not (60 s floor).
    @Test func aFailedDirectoryKeepsItsFloorOnReverify() async throws {
        let (s, directory) = session(failing: true, record: Self.withGPUReport)
        s.refreshAttestation()
        #expect(try await settled(s, loads: 1))
        s.retryVerification()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await EnclaveListAskTests.until { !s.attestationFetchInFlight })
        await directory.refresh()
        _ = await directory.directBase(forModel: "any/model")
        #expect(DirectoryStub.requests.withLock { $0 } == 1, "the 60 s floor after a failed directory fetch stands")
        s.clearDerivedState(resetCounts: true)
    }
}

// MARK: - 3. re-verify answers from the fetch it started, never from the record it was about

@MainActor
@Suite("re-verify waits for its own fetch")
struct ReverifyWaitsTests {
    static var unreached: AttestationRecord {
        var record = AttestationRecord.preview
        record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean, .clean])
        record.gpuNodeReportJSON = nil
        return record
    }

    static var reached: AttestationRecord {
        var record = unreached
        record.gpuNodeReportJSON = Data("{}".utf8)
        return record
    }

    /// The sheet read "couldn't reach the attestation server."; the tap's fetch is slow. ChatView re-shows the alert
    /// the moment `reverify` returns, so returning on the old record re-opened the old alert.
    @Test func aSlowFetchDoesNotEndTheReverifyBeforeItEnds() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.directBase = { _ in nil }
        s.refreshDirectory = {}
        let open = LockedBox(true)
        let fetches = LockedBox(0)
        s.fetchRecord = { _, _, _ in
            fetches.value += 1
            let first = fetches.value == 1
            while !open.value { try await Task.sleep(for: .milliseconds(10)) }
            return first ? Self.unreached : Self.reached
        }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestation != nil && !s.attestationFetchInFlight })
        #expect(s.attestation?.readReportUnreached == true, "precondition: the old verdict")

        open.value = false
        let done = LockedBox(false)
        let reverify = Task { await s.reverify(); done.value = true }
        #expect(try await EnclaveListAskTests.until { fetches.value == 2 }, "the tap started a fetch")
        try await Task.sleep(for: .milliseconds(400))
        #expect(!done.value, "re-verify returned on the record it was about, before its own fetch ended")
        #expect(s.reverifyInFlight, "the trust page shows the re-verify button's progress meanwhile")
        open.value = true
        await reverify.value
        #expect(!s.reverifyInFlight)
        #expect(fetches.value == 2)
        #expect(s.attestation?.readReportUnreached == false, "the verdict shown is the new fetch's")
        s.clearDerivedState(resetCounts: true)
    }
}

extension ReverifyWaitsTests {
    /// A provider with nothing to fetch answers the tap at once: there is no fetch to wait for.
    @Test func nothingToFetchEndsTheWaitAtOnce() async throws {
        let store = ProviderStore(inMemory: true)
        store.currentProviderID = nil
        let s = ConfidentialSession(providers: store)
        s.attestationTask?.cancel()
        s.refreshDirectory = {}
        let done = LockedBox(false)
        let reverify = Task { await s.reverify(); done.value = true }
        #expect(try await EnclaveListAskTests.until(2) { done.value })
        await reverify.value
        #expect(!s.attestationFetchInFlight && !s.reverifyInFlight)
    }
}

// MARK: - 5. the record keeps why the GPU-node leg gave nothing

@Suite("the GPU-node leg's failure kind is kept")
struct GPULegFailureKindTests {
    static let node = URL(string: "https://host-a.example/v1")!

    private func leg(_ client: PlantedAttestationClient, lookup: @escaping @Sendable (String) async -> URL? = { _ in nil })
        async -> Result<AttestationService.GPUNodeData, GPULegFailure> {
        await AttestationService.fetchGPULeg(nodeURL: Self.node, expectedModel: "vendor/expected",
                                             http: client, lookup: lookup, backoff: .zero)
    }

    private func failure(_ r: Result<AttestationService.GPUNodeData, GPULegFailure>) -> GPULegFailure? {
        if case .failure(let f) = r { return f }
        return nil
    }

    /// A 4xx is final on the first answer, and says so.
    @Test func a4xxIsRejectedWithItsStatus() async {
        let client = PlantedAttestationClient(status: 404)
        #expect(failure(await leg(client)) == .rejected(status: 404))
        #expect(client.asked.value == 1)
    }

    /// A 5xx is retried, and every try failing reads as unreachable.
    @Test func a5xxEveryTryIsUnreachable() async {
        let client = PlantedAttestationClient(status: 503)
        #expect(failure(await leg(client)) == .unreachable)
        #expect(client.asked.value == 3)
    }

    /// Every answer names another model, on no host of the expected one: misrouted, not unreachable.
    @Test func anotherModelEveryTryIsMisrouted() async {
        let client = PlantedAttestationClient(status: 200, body: Data(#"{"model_name":"vendor/other"}"#.utf8))
        #expect(failure(await leg(client)) == .misrouted)
        #expect(client.asked.value == 3)
    }

    /// An alias on the expected model's own host is that model: a report, no failure.
    @Test func anAliasOnTheExpectedHostIsAReport() async {
        let client = PlantedAttestationClient(status: 200, body: Data(#"{"model_name":"vendor/alias"}"#.utf8))
        #expect(failure(await leg(client, lookup: { _ in Self.node })) == nil)
    }

    /// The record carries the kind; the gate's line does not change (SendGateRuleTests readInstance:unreached*).
    @Test func theRecordKeepsTheKind() async throws {
        let record = try await AttestationService.fetch(baseURL: URL(string: "https://gateway.example/v1")!, apiKey: "", providerID: UUID(),
                                                        node: NodeHost(saved: Self.node, current: { nil }), near: PlantedReports(gateway: Data("{}".utf8)),
                                                        http: PlantedAttestationClient(status: 404))
        #expect(record.gpuLegFailure == .rejected(status: 404))
        #expect(record.gpuNodeReportJSON == nil)
    }
}
