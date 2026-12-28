//
//  HTTPClient.swift
//  teemoon
//
//  One-method GET/POST seam so attestation, key check, and search validation
//  can run against planted bytes. Production uses URLSession; tests do not
//  touch the network.
//

import Foundation
import os

protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// One attestation fetch's client. Call `finish` once the fetch returns: a leg the fetch stopped waiting for may still be
/// running, so requests go through `ClosableHTTP` and the client closes only after the last of them has returned.
struct AttestationLease: Sendable {
    private let gate: ClosableHTTP
    var http: any HTTPClient { gate }

    init(http: any HTTPClient, finish: @escaping @Sendable () -> Void) { gate = ClosableHTTP(base: http, close: finish) }

    func finish() { gate.finish() }

    /// Its own URLSession per fetch: never hand attestation `URLSession.chat`, whose pooled connection keeps every
    /// retry and re-verify on the replica that just failed.
    static func fresh() -> AttestationLease {
        let session = URLSession(configuration: .chatLike)
        return AttestationLease(http: URLSessionHTTP(session: session), finish: { session.finishTasksAndInvalidate() })
    }
}

/// A client that can be finished while callers still hold it. After `finish` a request throws `CancellationError` and
/// never reaches `base`: URLSession answers a task created on an invalidated session with an Objective-C exception, which
/// kills the app. `close` runs once, when `finish` was called and no request is running.
final class ClosableHTTP: HTTPClient {
    let base: any HTTPClient
    private let close: @Sendable () -> Void
    private let state = OSAllocatedUnfairLock(initialState: (running: 0, finished: false))

    init(base: any HTTPClient, close: @escaping @Sendable () -> Void) {
        self.base = base
        self.close = close
    }

    func finish() {
        let closesNow = state.withLock { s -> Bool in
            guard !s.finished else { return false }
            s.finished = true
            return s.running == 0
        }
        if closesNow { close() }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try start()
        defer { end() }
        return try await base.data(for: request)
    }

    private func start() throws {
        try state.withLock { s in
            guard !s.finished else { throw CancellationError() }
            s.running += 1
        }
    }

    private func end() {
        let closesNow = state.withLock { s -> Bool in
            s.running -= 1
            return s.finished && s.running == 0
        }
        if closesNow { close() }
    }
}

struct URLSessionHTTP: HTTPClient {
    let session: URLSession

    init(session: URLSession = .chat) { self.session = session }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request, delegate: KeyedRedirectGuard.delegate(for: request))
    }

}
