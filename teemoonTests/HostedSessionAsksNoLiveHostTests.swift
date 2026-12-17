//
//  HostedSessionAsksNoLiveHostTests.swift
//  teemoonTests
//
//  Backlog #102. `ConfidentialSession.init` refreshes: for a near.ai provider that asked near.ai's `/endpoints`
//  directory, started the model node's TLS probe beside the record fetch, fetched the record, and loaded the public
//  model list for an unknown tier. 69 test sites cancelled only `attestationTask`, which stops none of the other
//  three, and the fixtures the hosted-view tests share (`previewSession`) cancelled nothing.
//
//  Each case builds a session the way those tests do and holds that nothing asked a live host. XCTest, not Swift
//  Testing: one case runs at a time here, so what the guard collects is this case's.
//

import Foundation
import XCTest
@testable import teemoon

@MainActor
final class HostedSessionAsksNoLiveHostTests: XCTestCase {

    /// Long enough for the directory lookup, the probe and the fetch to have each made their first request.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }

    func testASessionBuiltWithDefaultsAsksNoLiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let store = previewStore()
        XCTAssertTrue(store.activeProvider?.isNearAI == true)
        let session = ConfidentialSession(providers: store)
        try await settle()
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "a session built with defaults asked a live host")
        XCTAssertNil(session.attestation, "nothing answered, so there is no record")
        XCTAssertFalse(session.attestationFetchFailed, "and nothing failed: the fetch has simply not answered")
        session.attestationTask?.cancel()
        session.clearDerivedState(resetCounts: true)
    }

    /// The 69 sites: cancelling the record fetch must be enough, because that is all they do.
    func testCancellingTheRecordFetchIsEnough() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let session = ConfidentialSession(providers: previewStore())
        session.attestationTask?.cancel()
        try await settle()
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "the probe or the directory outlived the cancelled fetch")
        XCTAssertFalse(session.attestationFetchInFlight)
        XCTAssertFalse(session.attestationFetchFailed)
    }

    /// What ComposerKeyboardTests and ChatTypingCostTests host: the fixture keeps its planted record and asks nobody.
    func testThePreviewSessionAsksNoLiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let session = previewSession(store: previewStore())
        let planted = session.attestation?.gatewayNonce
        try await settle()
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "the preview session asked a live host")
        XCTAssertNotNil(session.attestation)
        XCTAssertEqual(session.attestation?.gatewayNonce, planted, "no live record replaced the planted one")
        XCTAssertFalse(session.attestationFetchFailed)
        session.attestationTask?.cancel()
    }

    /// The verifiers a record starts once it is adopted: image provenance and the model-layer YAML (GitHub's
    /// attestations API, raw.githubusercontent.com) and trust scope's running-pair check. VerdictDeadlineTests,
    /// NothingPendingAtSendTests, AttestHeadStartTests and AppStateTests adopt the preview record this way.
    func testAnAdoptedRecordsVerifiersAskNoLiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let store = ConfidentialSessionTests.storeMatchingPreviewRecord()
        // Intel's and NVIDIA's legs have their own injected clients; this is about the ones that hold a URLSession.
        let session = ConfidentialSession(providers: store,
                                          dcapService: DCAPService(collateral: EnclaveListAskTests.Offline()),
                                          nrasService: NRASService(http: EnclaveListAskTests.Offline()))
        session.attestationTask?.cancel()
        let provider = try XCTUnwrap(store.activeProvider)
        session.adopt(.preview, for: provider)
        try await settle()
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "an adopted record's verifiers asked a live host")
        XCTAssertNotNil(session.attestation)
        session.clearDerivedState(resetCounts: true)
    }

    /// `AttestationService.fetch` takes its HTTP client from the test, but looks the model's direct host up in
    /// `EndpointDirectory.shared` by itself (KeyRejectedTests, AttestLatencyTests). `shared` keeps a failure for a
    /// minute, so before the fix this is red only when nothing else asked in that minute.
    func testAFetchLooksItsDirectHostUpWithoutAskingNearAI() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        _ = await AttestationService.directSources(forModel: "no-live-net/never-listed")
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "the shared endpoint directory asked near.ai")
    }

    /// near.ai's public model list, which `VerdictDeadline` loads for an unknown tier.
    func testADefaultDeadlineLoadsNoLiveTierList() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let arrived = await VerdictDeadline().loadTierList(.nearAI)
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "a default deadline asked near.ai for its model list")
        XCTAssertFalse(arrived, "no list arrives in a hosted test unless the test supplies one")
    }
}
