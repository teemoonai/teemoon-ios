//
//  SessionNetwork.swift
//  teemoon
//
//  Where a `ConfidentialSession` asks: near.ai's `/endpoints` directory, the record fetch, the model node's TLS
//  probe and the public tier list. The app passes none, so the session keeps its live defaults. The verifiers that hold
//  a URLSession instead of a closure take theirs from `publicHostSession`.
//

import Foundation

/// Never build one in shipping code: it replaces the calls every verdict is made from.
struct SessionNetwork {
    var directBase: (String) async -> URL?
    var fetchRecord: (Provider, URL, String) async throws -> AttestationRecord?
    var tlsProbe: @Sendable (URL) async -> TLSAttestation
    var loadTierList: @MainActor (Provider) async -> Bool

    /// Asks nobody and answers nothing: no direct host, a record fetch that waits until it is cancelled, a probe that
    /// was not performed, no tier list. A fetch that failed instead would write `attestationFetchFailed` mid-test.
    static var offline: SessionNetwork {
        SessionNetwork(
            directBase: { _ in nil },
            fetchRecord: { _, _, _ in
                try await Task.sleep(for: .seconds(86_400))
                throw CancellationError()
            },
            tlsProbe: { _ in .notPerformed },
            loadTierList: { _ in false })
    }

    /// What a session or deadline built without one uses in place of its live defaults: nil in the app (and always
    /// in Release), `.offline` in the host of a unit-test run.
    static var hostedTestDefault: SessionNetwork? { HostedTestRun.isActive ? .offline : nil }

    /// The session a service that asks a public host by itself is built with when nobody hands it one: image
    /// provenance, the launcher index and the running-pair check (GitHub, Docker Hub), near.ai's shared
    /// `/endpoints` directory, and every server's model list (`ModelCatalog.liveCatalog`). `.shared` in the app and always in Release; in the host of a unit-test run, one where
    /// every request fails as "not connected" before a socket opens. A test that wants an answer passes its own.
    static var publicHostSession: URLSession {
        #if DEBUG
        if HostedTestRun.isActive { return HostedTestOffline.session }
        #endif
        return .shared
    }
}

#if DEBUG
/// Fails every request the way a phone with no network does. Compiled out of Release; only `publicHostSession` uses it.
final class HostedTestOffline: URLProtocol {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HostedTestOffline.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
#endif
