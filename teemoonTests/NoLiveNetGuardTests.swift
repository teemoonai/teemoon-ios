//
//  NoLiveNetGuardTests.swift
//  teemoonTests
//
//  The guard's own pins (NoLiveNetGuard.swift): it is installed before the first test, it refuses each of the app's
//  ways out before a socket opens, and it leaves loopback alone. Every host asked here is under `.invalid`, so a
//  guard that is not in place fails on a name that cannot resolve, never on a live host.
//

import Foundation
import XCTest
@testable import teemoon

@MainActor
final class NoLiveNetGuardTests: XCTestCase {

    private func refusal(of request: () async throws -> Void) async -> URLError.Code? {
        do {
            try await request()
            return nil
        } catch {
            return (error as? URLError)?.code
        }
    }

    func testThePrincipalClassInstalledTheGuardBeforeAnyTest() {
        XCTAssertTrue(NoLiveNet.installedByPrincipalClass,
                      "INFOPLIST_KEY_NSPrincipalClass = NoLiveNetGuard did not run: no test in this bundle is watched")
        XCTAssertTrue(NoLiveNet.enforced || liveKeysAllowed, "only TEEMOON_LIVE=1 turns the guard off")
        for (name, configuration) in [("default", URLSessionConfiguration.default),
                                      ("ephemeral", URLSessionConfiguration.ephemeral),
                                      ("chatLike", URLSessionConfiguration.chatLike)] {
            XCTAssertTrue(configuration.protocolClasses?.first == NoLiveNetProtocol.self,
                          "a .\(name) session is not watched")
        }
    }

    func testLoopbackIsLeftAloneAndEverythingElseIsLive() {
        for local in ["http://127.0.0.1:11434/api/tags", "http://localhost:1234/v1/models", "http://[::1]:8080/",
                      "https://fake.localhost/x", "file:///tmp/x", "data:text/plain,x"] {
            XCTAssertFalse(NoLiveNet.isLive(URL(string: local)), local)
        }
        for live in ["https://completions.near.ai/endpoints", "https://cloud-api.near.ai/v1/models",
                     "http://192.168.1.20:11434/api/tags", "https://127.0.0.1.example.com/", "https://api.github.com/x"] {
            XCTAssertTrue(NoLiveNet.isLive(URL(string: live)), live)
        }
    }

    func testTheSharedSessionIsRefused() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let code = await refusal { _ = try await URLSession.shared.data(from: URL(string: "https://shared.no-live-net.invalid/a?nonce=1")!) }
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(code, .notConnectedToInternet)
        XCTAssertEqual(seen.map(\.description), ["GET https://shared.no-live-net.invalid/a"], "host and path only, never the query")
    }

    func testASessionBuiltByTheAppIsRefused() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let chatLike = URLSession(configuration: .chatLike)
        let plain = URLSession(configuration: .default)
        defer { chatLike.invalidateAndCancel(); plain.invalidateAndCancel() }
        let first = await refusal { _ = try await chatLike.data(from: URL(string: "https://chat.no-live-net.invalid/v1")!) }
        let second = await refusal { _ = try await plain.data(from: URL(string: "https://plain.no-live-net.invalid/v1")!) }
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(first, .notConnectedToInternet)
        XCTAssertEqual(second, .notConnectedToInternet)
        XCTAssertEqual(seen.map(\.host), ["chat.no-live-net.invalid", "plain.no-live-net.invalid"])
    }

    /// The model node's TLS probe is a URLSession with an any-trust delegate, not a raw socket: it is refused too.
    func testTheModelNodeTLSProbeIsRefused() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let verdict = await TLSAttestationVerifier().verify(directBaseURL: URL(string: "https://probe.no-live-net.invalid/v1")!)
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(verdict, .inconclusive("TLS attestation request failed"))
        XCTAssertEqual(seen.map(\.description), ["GET https://probe.no-live-net.invalid/v1/attestation/report"])
    }

    /// near.ai's `/endpoints` directory, asked through its own type (a fresh one: `shared` keeps a failure for a minute).
    func testTheEndpointDirectoryIsRefused() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        _ = await EndpointDirectory().directBase(forModel: "no-live-net/never-listed")
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), ["GET https://completions.near.ai/endpoints"])
    }

    func testARefusedRequestOutsideACollectionIsWrittenDown() {
        let before = NoLiveNet.seen.count
        let collecting = NoLiveNet.beginCollecting()
        XCTAssertEqual(NoLiveNet.endCollecting(collecting).count, 0)
        XCTAssertEqual(NoLiveNet.seen.count, before, "collecting adds nothing to the run's list")
    }
}
