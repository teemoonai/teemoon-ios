//
//  KeyRejectedTests.swift
//  teemoonTests
//
//  1.1.2 (the maintainer via pm 2026-11-26): a 401/403 from near.ai's attestation report or enclave list, asked WITH a key, is
//  the key, not the enclaves. It read as "couldn't load near.ai's list of enclaves … retry verification", and the
//  retry, asked with the same key, could never pass. Now: the fix-key ask, no retry. A keyless 401, a 5xx, a 404 or a
//  transport error keep the list-failed path. sendgate.json's `nearFetch` vectors run the gate; these run the fetch.
//

import Foundation
import Testing
@testable import teemoon

/// Answers by what a request is: the gateway's own report (ecdsa), the enclave list (x-no-aliasing), or the model leg.
private struct NearWire: HTTPClient {
    var report: Int = 200
    var list: Int = 200
    var model: Int = 200
    var listThrows = false

    static let gatewayReport = Data("""
    {"gateway_attestation":{"intel_quote":"","signing_address":"0xgateway",\
    "info":{"compose_hash":"hash-compose","os_image_hash":"hash-os",\
    "tcb_info":{"mrtd":"hash-mrtd","app_compose":"services: {}"}}}}
    """.utf8)
    static let ed25519Report = Data(
        #"{"model_name":"zai-org/GLM-5.1-FP8","signing_public_key":"\#(String(repeating: "ab", count: 32))","nvidia_payload":"{\"arch\":\"HOPPER\"}","info":{"os_image_hash":"h"}}"#.utf8)
    static let denied = Data(#"{"error":{"message":"Invalid API key"}}"#.utf8)

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let status: Int, body: Data
        if request.value(forHTTPHeaderField: "x-no-aliasing") == "true" {
            if listThrows { throw URLError(.timedOut) }
            (status, body) = (list, CandidateListFetchTests.body(entries: 1))
        } else if items.contains(where: { $0.name == "signing_algo" && $0.value == "ecdsa" }) {
            (status, body) = (report, Self.gatewayReport)
        } else {
            (status, body) = (model, Self.ed25519Report)
        }
        let answer = (200..<300).contains(status) ? body : Self.denied
        return (answer, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite("near.ai rejecting the key is its own ask")
struct KeyRejectedFetchTests {
    static let base = URL(string: "https://cloud-api.near.ai/v1")!
    static let model = "zai-org/GLM-5.1-FP8"

    private func fetch(_ wire: NearWire, key: String = "sk-bad") async throws -> AttestationRecord {
        try await AttestationService.fetch(baseURL: Self.base, apiKey: key, model: Self.model, providerID: UUID(), http: wire)
    }

    @Test func theMapping() {
        #expect(AttestationFetchFailure(status: 401, keyed: true) == .keyRejected)
        #expect(AttestationFetchFailure(status: 403, keyed: true) == .keyRejected)
        #expect(AttestationFetchFailure(status: 401, keyed: false) == .unavailable)
        #expect(AttestationFetchFailure(status: 403, keyed: false) == .unavailable)
        for status in [400, 404, 429, 500, 502, 503] {
            #expect(AttestationFetchFailure(status: status, keyed: true) == .unavailable, "\(status)")
        }
    }

    @Test func aKeyed401OnTheReportIsKeyRejected() async throws {
        let record = try await fetch(NearWire(report: 401))
        #expect(record.keyRejected)
        #expect(!record.modelCandidatesListFailed)
    }

    @Test func aKeyed403OnTheListIsKeyRejected() async throws {
        let record = try await fetch(NearWire(list: 403))
        #expect(record.keyRejected)
        #expect(record.modelCandidatesListFailed)
    }

    /// The 2026-09-04 incident's path (AttestationLegIndependenceTests.gateway401DoesNotDiscardTheModelKey), unchanged.
    @Test func aKeyless401KeepsTodaysPath() async throws {
        let record = try await fetch(NearWire(report: 401, list: 401), key: "")
        #expect(!record.keyRejected)
        #expect(record.modelCandidatesListFailed)
    }

    @Test(arguments: [500, 404])
    func aListThatFailsOtherwiseStaysListFailed(status: Int) async throws {
        let record = try await fetch(NearWire(list: status))
        #expect(!record.keyRejected)
        #expect(record.modelCandidatesListFailed)
    }

    @Test func aTransportErrorOnTheListStaysListFailed() async throws {
        let record = try await fetch(NearWire(listThrows: true))
        #expect(!record.keyRejected)
        #expect(record.modelCandidatesListFailed)
    }

    /// No leg gave evidence and near.ai rejected the key: the throw says so, typed.
    @Test func aKeyedBlackoutThrowsKeyRejected() async {
        await #expect(throws: AttestationKeyRejected(status: 401)) { try await fetch(NearWire(report: 401, list: 401, model: 401)) }
    }

    @Test func aKeylessBlackoutThrowsTodaysError() async {
        do {
            _ = try await fetch(NearWire(report: 401, list: 401, model: 401), key: "")
            Issue.record("a record with no evidence")
        } catch {
            #expect(!(error is AttestationKeyRejected))
        }
    }
}

@MainActor
@Suite("The key-rejected ask")
struct KeyRejectedAskTests {

    @Test func theAskIsFixKeyOrDontSendNeverRetry() {
        let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: nil, keyRejected: true)
        #expect(ask.title == KeyRejectedCopy.askTitle)
        #expect(ask.message == KeyRejectedCopy.askMessage)
        #expect(ask.choices == [.fixKey, .dontSend])
        #expect(ask.choices.map(\.label) == [KeyRejectedCopy.fixKey, "don't send"])
    }

    @Test func itOutranksTheListTierAndStillCheckingAsks() {
        let ask = E2EEAsk.make(hardFailure: false, pendingAsk: .hardware, softButSealed: true, cause: nil,
                               deadlinePassed: true, enclaveListFailed: true, keyRejected: true)
        #expect(ask.choices == E2EESendChoice.keyRejected)
    }

    @Test func aHardBreakOutranksIt() {
        let ask = E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: "x", keyRejected: true)
        #expect(ask.choices == [.retryVerification, .dontSend])
    }

    /// The record names the key: block, the fix-key ask through ChatViewModel, its reason first.
    @Test func aRecordWhoseKeyWasRejectedBlocksWithTheFixKeyAsk() {
        let s = EnclaveListAskTests.session(nil, listFailed: true)
        s.attestation?.keyRejected = true
        #expect(s.keyRejectedAsks)
        #expect(s.sendPolicy == .block)
        #expect(!s.degradeIsHardFailure)
        #expect(s.e2eeDegradedReason == KeyRejectedCopy.reason)
        #expect(ChatViewModel().e2eeAsk(session: s).choices == [.fixKey, .dontSend])
    }

    /// No record at all, because near.ai rejected the key on every leg: the same ask. The flag resets when a refresh starts.
    @Test func aFetchThatThrowsKeyRejectedAsksAndTheNextRefreshResetsIt() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: EnclaveListAskTests.Offline()),
                                    nrasService: NRASService(http: EnclaveListAskTests.Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.fetchRecord = { _, _, _ in throw AttestationKeyRejected(status: 401) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationKeyRejected })
        #expect(s.attestation == nil)
        #expect(s.keyRejectedAsks)
        #expect(s.sendPolicy == .block)
        #expect(s.e2eeDegradedReason == KeyRejectedCopy.reason)
        #expect(ChatViewModel().e2eeAsk(session: s).choices == [.fixKey, .dontSend])

        s.fetchRecord = { _, _, _ in try await Task.sleep(for: .seconds(30)); return nil }
        s.refreshAttestation()
        #expect(!s.attestationKeyRejected, "the flag resets at the start of each refresh")
        #expect(!s.keyRejectedAsks)
        s.attestationTask?.cancel()
        s.clearDerivedState(resetCounts: true)
    }

    /// Any other throw is today's "couldn't reach the attestation server".
    @Test func anotherFetchFailureIsNotKeyRejected() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: EnclaveListAskTests.Offline()),
                                    nrasService: NRASService(http: EnclaveListAskTests.Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.fetchRecord = { _, _, _ in throw URLError(.timedOut) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        #expect(!s.attestationKeyRejected)
        #expect(!s.keyRejectedAsks)
        #expect(s.e2eeDegradedReason == "couldn't reach the attestation server.")
    }
}

/// 1.1.2 (android on line/112, via pm 2026-11-27): a key saved offline, then the first send once the network is back.
/// The offline fetch had failed as unreachable less than the retry interval before, so the send reused that answer and
/// asked "end-to-end encryption unavailable … send without encryption"; near.ai's rejection of the key only showed
/// after "retry verification". A send must ask near.ai again when its last answer was "unreachable", and wait for that
/// answer, so the fix-key ask wins whatever the earlier fetch said.
@MainActor
@Suite("A send after an unreachable fetch asks near.ai again")
struct SendRefetchAfterUnreachableTests {
    private func session() -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: EnclaveListAskTests.Offline()),
                                    nrasService: NRASService(http: EnclaveListAskTests.Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        return s
    }

    @Test func theFirstSendOnlineGetsTheFixKeyAsk() async throws {
        let s = session()
        s.fetchRecord = { _, _, _ in throw URLError(.notConnectedToInternet) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        #expect(!s.keyRejectedAsks)

        // Back online, seconds later: near.ai now answers, and rejects the key.
        s.fetchRecord = { _, _, _ in throw AttestationKeyRejected(status: 401) }
        let started = ContinuousClock.now
        _ = await s.prepareTurn()
        #expect(s.keyRejectedAsks, "the send asked near.ai again instead of reusing the offline answer")
        #expect(ChatViewModel().e2eeAsk(session: s).choices == [.fixKey, .dontSend])
        #expect(ContinuousClock.now - started < .seconds(5), "a failed fetch ends the wait for a key")
    }

    @Test func theRule() throws {
        guard let kit = try SendGateRuleTests.vectors() else { return }
        #expect(kit.sendRefetch.count == 8)
        for v in kit.sendRefetch {
            #expect(ConfidentialSession.sendRefetches(hasRecord: v.hasRecord, lastFetchFailed: v.lastFetch != "none",
                                                      keyRejected: v.lastFetch == "keyRejected",
                                                      secondsSinceAttempt: v.secondsSinceAttempt) == v.refetch, "\(v.name)")
        }
    }
}

/// The route the app takes (android, 2026-11-27): on a confirm/block gate the composer drew the ask at once and never
/// reached prepareTurn, so 84a27d5c's refetch never ran before it. These tests walk ChatView.generate's steps:
/// prepareSend over sendPolicyAfterConfirmations, refetchBeforeAsk, then the one re-read. formal/KeyRejectedFirstSend.tla.
@MainActor
@Suite("The composer asks near.ai again before its confirm/block ask")
struct ComposerRefetchBeforeAskTests {
    private func session() -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: EnclaveListAskTests.Offline()),
                                    nrasService: NRASService(http: EnclaveListAskTests.Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        return s
    }

    private func tap(_ vm: ChatViewModel, _ s: ConfidentialSession) -> ChatViewModel.SendPrep {
        vm.prepareSend(hasProvider: true, hasKey: true, isDownloading: false, trust: s.sendPolicyAfterConfirmations)
    }

    private func offlineThen(_ online: @escaping @Sendable () async throws -> AttestationRecord?) async throws -> ConfidentialSession {
        let s = session()
        s.fetchRecord = { _, _, _ in throw URLError(.notConnectedToInternet) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        // The AVD's timing: the sends came 59 s and 49 s after the offline save, inside the retry interval.
        s.attestationAttemptedAt = Date().addingTimeInterval(-59)
        s.fetchRecord = { _, _, _ in try await online() }
        return s
    }

    /// The AVD trace: offline answer, back online, tap, and the ask is "near.ai rejected this key".
    @Test func theFirstTapOnlineGetsTheFixKeyAsk() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = try await offlineThen { throw AttestationKeyRejected(status: 401) }
            let vm = ChatViewModel()
            vm.prompt = "hi"
            let first = tap(vm, s)
            #expect(first == .confirmE2EE, "the stale answer is a soft degrade")
            #expect(await vm.refetchBeforeAsk(session: s) == .readAgain, "the tap asks near.ai again before it asks the user")
            #expect(tap(vm, s) == .blockedE2EE)
            #expect(vm.e2eeAsk(session: s).choices == [.fixKey, .dontSend])
        }
    }

    /// A retry held for the ask is retired when the tap reads the gate again: the re-read holds it again if it still
    /// asks, and a later "send anyway" on another ask must never resend it.
    @Test func aHeldRetryIsRetiredOnTheReRead() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = try await offlineThen { throw AttestationKeyRejected(status: 401) }
            let vm = ChatViewModel()
            vm.holdRetryForAlert(Message(role: .user, content: "q"), effort: .chatDefault)
            #expect(vm.pendingRetry != nil)
            #expect(await vm.refetchBeforeAsk(session: s) == .readAgain)
            #expect(vm.pendingRetry == nil)
        }
    }

    /// Still offline: the generic ask, on an answer this tap's own fetch met, and no second fetch on the re-read.
    @Test func stillOfflineAsksOnItsOwnAnswerOnce() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = try await offlineThen { throw URLError(.notConnectedToInternet) }
            let vm = ChatViewModel()
            vm.prompt = "hi"
            #expect(tap(vm, s) == .confirmE2EE)
            let before = s.attestationAttempt
            #expect(await vm.refetchBeforeAsk(session: s) == .readAgain)
            #expect(s.attestationAttempt == before + 1)
            #expect(!vm.refetchingBeforeAsk, "the running flag resets")
            #expect(tap(vm, s) == .confirmE2EE)
            #expect(!s.keyRejectedAsks)
        }
    }

    /// near.ai already rejected this key, seconds ago: the fix-key ask at once, no refetch (the same key, the same answer).
    @Test func aRecentRejectionAsksAtOnce() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = session()
            s.fetchRecord = { _, _, _ in throw AttestationKeyRejected(status: 401) }
            s.refreshAttestation()
            #expect(try await EnclaveListAskTests.until { s.attestationKeyRejected })
            let vm = ChatViewModel()
            vm.prompt = "hi"
            #expect(tap(vm, s) == .blockedE2EE)
            let before = s.attestationAttempt
            #expect(await vm.refetchBeforeAsk(session: s) == .askNow)
            #expect(s.attestationAttempt == before)
            #expect(vm.e2eeAsk(session: s).choices == [.fixKey, .dontSend])
        }
    }

    /// audit's guard: the user switched model while the tap's refetch waited; the old tap neither asks nor re-reads.
    @Test func aSwitchDuringTheWaitDropsTheTap() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = try await offlineThen { try await Task.sleep(for: .seconds(2)); throw AttestationKeyRejected(status: 401) }
            let vm = ChatViewModel()
            vm.prompt = "hi"
            #expect(tap(vm, s) == .confirmE2EE)
            async let outcome = vm.refetchBeforeAsk(session: s)
            try await Task.sleep(for: .milliseconds(300))
            #expect(vm.refetchingBeforeAsk)
            #expect(await vm.refetchBeforeAsk(session: s) == .drop, "a second tap meanwhile is dropped")
            s.attestedContext = "another|model"
            #expect(await outcome == .drop)
            #expect(!vm.refetchingBeforeAsk)
        }
    }
}

/// 1.1.2 device review (android 09c90f51, Pixel 81c12253 shots 09-10): near.ai was unreachable, the network came back
/// and the app returned to the foreground, and the header stayed "not end-to-end encrypted" until a manual re-verify.
/// A record that failed as unavailable is asked again on those returns; one that landed, a fetch in flight, or a
/// recent rejection of the key is left alone (no polling, no second fetch on top).
@MainActor
@Suite("A record that failed as unavailable is asked again on return")
struct RefetchUnavailableOnReturnTests {
    private func session() -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: EnclaveListAskTests.Offline()),
                                    nrasService: NRASService(http: EnclaveListAskTests.Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        return s
    }

    @Test func anUnavailableRecordIsAskedAgainOnReturn() async throws {
        let s = session()
        s.fetchRecord = { _, _, _ in throw URLError(.cannotFindHost) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        #expect(s.attestationState == .degraded)
        let failed = s.attestationAttempt

        s.fetchRecord = { _, _, _ in try await Task.sleep(for: .milliseconds(300)); return .preview }
        s.refetchUnavailable()
        #expect(s.attestationAttempt == failed + 1, "the return asked near.ai again")
        #expect(s.attestationState == .verifying, "in flight, the header reads verifying")
        s.refetchUnavailable()
        #expect(s.attestationAttempt == failed + 1, "a fetch in flight is not asked again on top")
        #expect(try await EnclaveListAskTests.until { s.attestation != nil })
        s.refetchUnavailable()
        #expect(s.attestationAttempt == failed + 1, "a record that landed is not refetched")
        s.clearDerivedState(resetCounts: true)
    }

    /// near.ai's rejection of the key waits out its interval, as on a send (sendgate.json `sendRefetch`).
    @Test func aRecentKeyRejectionWaitsOutItsInterval() async throws {
        let s = session()
        s.fetchRecord = { _, _, _ in throw AttestationKeyRejected(status: 401) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationKeyRejected })
        let before = s.attestationAttempt
        s.refetchUnavailable()
        #expect(s.attestationAttempt == before)
        s.attestationAttemptedAt = Date().addingTimeInterval(-(ConfidentialSession.attestationRetryInterval + 1))
        s.refetchUnavailable()
        #expect(s.attestationAttempt == before + 1)
        s.attestationTask?.cancel()
    }

    /// iOS has no "validated" bit: a return is the path's unsatisfied → satisfied edge, counted once.
    @Test func aNetworkReturnIsCountedOnceOnTheSatisfiedEdge() {
        let path = NetworkPathObserver(simulatingSatisfied: true)
        var returns = 0
        path.addReturnHandler { returns += 1 }
        path.apply(satisfied: true, expensive: false, cellular: false, constrained: false)
        #expect(returns == 0, "already satisfied: no return")
        path.apply(satisfied: false, expensive: false, cellular: false, constrained: false)
        path.apply(satisfied: false, expensive: false, cellular: false, constrained: false)
        #expect(returns == 0)
        path.apply(satisfied: true, expensive: false, cellular: false, constrained: false)
        #expect(returns == 1)
        path.apply(satisfied: true, expensive: true, cellular: true, constrained: false)
        #expect(returns == 1, "no second return without a drop")
    }
}
