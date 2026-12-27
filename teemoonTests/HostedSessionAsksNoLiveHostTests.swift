//
//  HostedSessionAsksNoLiveHostTests.swift
//  teemoonTests
//
//  . `ConfidentialSession.init` refreshes: for a near.ai provider that asked near.ai's `/endpoints`
//  directory, started the model node's TLS probe beside the record fetch, fetched the record, and loaded the public
//  model list for an unknown tier. 69 test sites cancelled only `attestationTask`, which stops none of the other
//  three, and the fixtures the hosted-view tests share (`previewSession`) cancelled nothing.
//
//  Each case builds a session the way those tests do and holds that nothing asked a live host. XCTest, not Swift
//  Testing: one case runs at a time here, so what the guard collects is this case's.
//

import Foundation
import NearAITrust
import SwiftUI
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
                                          dcapService: DCAPService(services: .offline),
                                          nrasService: NRASService(services: .offline))
        session.attestationTask?.cancel()
        let provider = try XCTUnwrap(store.activeProvider)
        session.adopt(.preview, for: provider)
        try await settle()
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "an adopted record's verifiers asked a live host")
        XCTAssertNotNil(session.attestation)
        session.clearDerivedState(resetCounts: true)
    }

    #if os(iOS)
    /// The autodetect page drawn with a paste checks its keys as soon as it appears.
    func testAnAutodetectPageDrawnWithAPasteAsksNoLiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let collecting = NoLiveNet.beginCollecting()
        let page = NavigationStack { AddKeysView(previewPaste: "XAI_API_KEY=xai-TESTxTESTxTESTxTEST0123456789abcdef") }
            .environment(ProviderStore(inMemory: true)).environment(AppSettings())
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        window.layoutIfNeeded()
        try await settle()
        window.isHidden = true
        window.rootViewController = nil
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "a page drawn for a test sent its key to a live host")
    }
    #endif

    /// `liveFetch` looks the model's direct host up in `EndpointDirectory.shared` by itself. `shared` keeps a failure for a
    /// minute, so before the fix this is red only when nothing else asked in that minute.
    func testAFetchLooksItsDirectHostUpWithoutAskingNearAI() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        _ = await EndpointDirectory.shared.directBase(forModel: "no-live-net/never-listed")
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

    /// The where sheet's `.task` refreshes every configured server's list through `LiveCatalogStore.shared`, whose
    /// default lister used `URLSession.shared` (SheetControlContrastTests.testWhereClose, Mac run 2026-12-19:
    /// "GET https://cloud-api.near.ai/v1/models"). A store built with defaults lists nobody in a hosted test.
    func testADefaultCatalogueStoreListsNoLiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let store = LiveCatalogStore(directory: nil)
        let listed = await store.refresh(.nearAI, apiKey: "", maxAge: 0)
        await store.refreshAll([.nearAI, .grok], maxAge: 0, credential: { _ in "" })
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "a default catalogue store asked a live host")
        XCTAssertNil(listed, "no list arrives in a hosted test unless the test supplies one")
    }

    /// full run on the Mac (2026-12-19): 22 hosted window tests (ComposerKeyboard, LiftLayout, ThemeMascotChat,
    /// TurnGapTitle, PhotoTurnGap, ChatTypingCost) were each failed by a refused `GET https://cloud-api.near.ai/v1/models`.
    /// The only code that asks that URL is `NearAIModelCatalog.fetchLive`, reached through `ModelCatalog.liveCatalog`,
    /// whose session defaulted to `URLSession.shared`: every door that lists models (the store's refresh, the tier
    /// list, the editor's probe) reached the live host from a hosted run. The refusal lands on whichever slow XCTest
    /// case is running, which is why the six window suites took it. The list now takes `publicHostSession`.
    func testNoModelListAsksALiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let collecting = NoLiveNet.beginCollecting()
        let store = LiveCatalogStore(directory: nil)
        let refreshed = await store.refresh(.nearAI, apiKey: "", maxAge: 0)
        let tiers = await VerdictDeadline.publicTierList(from: store)(.nearAI)
        let probed = await EndpointProbe.Catalog.live.liveCatalog("cloud-api.near.ai", URL(string: "https://cloud-api.near.ai/v1")!, "", nil)
        let anthropic = await ModelCatalog.liveCatalog(for: .anthropic, baseURL: URL(string: "https://api.anthropic.com/v1")!,
                                                       apiKey: "sk-ant-test")
        let seen = NoLiveNet.endCollecting(collecting)
        XCTAssertEqual(seen.map(\.description), [], "a model list asked a live host from a hosted run")
        XCTAssertNil(refreshed, "nothing answered, so nothing was listed")
        XCTAssertFalse(tiers)
        if case .connected = probed { XCTFail("the editor's probe listed near.ai from a hosted run") }
        if case .connected = anthropic { XCTFail("Anthropic's list answered from a hosted run") }
    }

    /// From a clean install: no saved model list, near.ai's tier list never seen, a fresh catalogue store. A Mac run
    /// right after `simctl uninstall` (2026-12-19) had 21 hosted window tests refused `GET https://cloud-api.near.ai/v1/models`
    /// on two branches; the same branch without the uninstall was clean. Every door that lists models is asked here,
    /// because the refusal lands on whichever XCTest case is running, not on the caller.
    /// protects: : a hosted run from a fresh install reaches no live host
    func testAFreshInstallListsNoModelFromALiveHost() async throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: empty) }
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(false) {
            let collecting = NoLiveNet.beginCollecting()
            let catalogue = LiveCatalogStore(directory: empty)
            XCTAssertTrue(catalogue.models(for: .nearAI, apiKey: "").isEmpty, "precondition: nothing saved")
            let session = ConfidentialSession(providers: previewStore())
            let listed = await catalogue.refresh(.nearAI, apiKey: "", maxAge: 3600)
            let tiers = await VerdictDeadline.publicTierList(from: catalogue)(.nearAI)
            let probed = await EndpointProbe.Catalog.live.liveCatalog("cloud-api.near.ai", URL(string: "https://cloud-api.near.ai/v1")!, "", nil)
            _ = await WhereProviderPresentation.liveModelsLoader(for: .nearAI, apiKey: "", homeKind: nil)?()
            try await Task.sleep(for: .milliseconds(600))
            let seen = NoLiveNet.endCollecting(collecting)
            session.attestationTask?.cancel()
            session.clearDerivedState(resetCounts: true)
            XCTAssertEqual(seen.map(\.description), [], "a fresh install asked a live host for a model list")
            XCTAssertNil(listed, "nothing answered, so nothing was listed")
            XCTAssertFalse(tiers)
            if case .connected = probed { XCTFail("the editor's probe listed near.ai from a hosted run") }
        }
    }
}
