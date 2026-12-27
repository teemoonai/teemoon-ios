//
//  ReverifyVisibleTests.swift
//  teemoonTests
//
//   (a test phone, 1.2.1): tapping re-verify on a failed near.ai model showed nothing, even when the
//  check ran and failed again; and the trust page named two causes at once, "an enclave near.ai lists for this model
//  failed verification" in the header over "couldn't lock this chat: <model>'s key wasn't available" in the step.
//  Display only: no send rule is read or changed here (formal/MAPPING.md "Re-verify").
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

// MARK: - the header and the step name one check

@MainActor
@Suite("a held send names one check")
struct HeldSendNamesOneCheckTests {
    private static func sealed(_ v: TrustVerdict) throws -> TrustClaim {
        try #require(v.everydayLadder.first { $0.id == "sealed" })
    }

    /// protects: the header and the step under "your message" never name two different causes.
    /// Red on 1.2.1: the header read "couldn't reach the attestation server." over a step that blamed the key.
    @Test func noRecordReadsTheSameInTheHeaderAndTheStep() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = NoVerifiedClaimTests.healthy()
            s.attestation = nil
            s.attestationFetchFailed = true
            let surface = NoVerifiedClaimTests.surface("no record", s)
            #expect(surface.verdict.sendPolicy != .allow, "precondition: the send is held")
            let step = try Self.sealed(surface.verdict)
            #expect(step.title == KeyCustodyCopy.lockFailed)
            #expect(surface.verdict.heroSubtitle.hasSuffix(". \(step.detail)"), "\(surface.verdict.heroSubtitle) / \(step.detail)")
            #expect(step.detail == VerifyFailure.draft(.nearUnreachable))
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// protects: a listed enclave's failed quote is named as that, in both places.
    /// Red on 1.2.1: the step still read "sealed to <model>'s enclave key" under a red mark.
    @Test func aListedQuoteFailureReadsTheSameInTheHeaderAndTheStep() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = NoVerifiedClaimTests.healthy()
            s.dcapVerification?.listed[1] = .failed("signature invalid")
            #expect(s.verifyFailure?.kind == .listedQuote)
            #expect(s.e2eeDegradedReason == ListedEnclaveReason.enclaveFailed, "the send ask's line is unchanged")
            let surface = NoVerifiedClaimTests.surface("listed quote", s)
            #expect(surface.verdict.sendPolicy == .block)
            let step = try Self.sealed(surface.verdict)
            #expect(step.status == .fail && step.title == KeyCustodyCopy.lockFailed)
            let cause = try #require(VerifyFailure.draft(.listedQuote))
            #expect(surface.verdict.heroSubtitle == "sending is blocked. \(cause)")
            #expect(step.detail == KeyCustodyCopy.lockRefused(device: DeviceNoun.subject, model: s.trustModelName), "the step names no cause of its own")
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// protects: a failed listed quote keeps its own kind beside a listed enclave's running file against a log no
    /// hardware confirms. The failed framing leaves that mismatch out of the gate's evidence, so the line must leave
    /// it out too. Android counted it there and read the generic listed-enclave kind (its merge, 2026-12-17).
    @Test(arguments: ["dcap", "candidates"])
    func aFailedListedQuoteKeepsItsKindBesideAnUnconfirmedListedMismatch(_ source: String) async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = NoVerifiedClaimTests.healthy()
            var unconfirmed = TrustScope(binding: .notBound, boot: .matches)
            unconfirmed.running = [.init(
                service: .init(service: "proxy", source: .init(commit: String(repeating: "a1", count: 20), file: "prod/a.yaml", fileSHA256: "s"),
                               tag: nil, since: nil),
                outcome: .mismatch)]
            #expect(unconfirmed.unconfirmedBreak && !unconfirmed.confirmedBreak, "precondition: only the unconfirmed mismatch")
            s.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches), unconfirmed]
            // Alone, the mismatch is the unconfirmed block and names itself.
            #expect(s.blockFraming == .unconfirmed && s.verifyFailure?.kind == .runningUnconfirmed)
            switch source {
            case "dcap": s.dcapVerification?.listed[1] = .failed("signature invalid")
            default: s.attestation?.modelCandidates = ModelCandidatesGateTests.listed([.clean, .mismatch(.quoteInvalid)])
            }
            #expect(s.blockFraming == .failed, "the failed quote is evidence on its own")
            #expect(s.verifyFailure?.kind == .listedQuote, "\(source): \(String(describing: s.verifyFailure))")
            #expect(s.e2eeDegradedReason == ListedEnclaveReason.enclaveFailed)
            let surface = NoVerifiedClaimTests.surface("listed quote beside an unconfirmed mismatch", s)
            #expect(surface.verdict.sendPolicy == .block)
            #expect(try Self.sealed(surface.verdict).detail == KeyCustodyCopy.lockRefused(device: DeviceNoun.subject, model: s.trustModelName))
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// Every kind, whatever the key state: one sentence, said twice, and no "verified" claim in it.
    @Test(arguments: VerifyFailure.Kind.allCases) func everyKindAgrees(kind: VerifyFailure.Kind) throws {
        let failure = VerifyFailure(kind, "the ask's line.")
        for bound in [Bool?.none, false] {
            let v = TrustVerdict.make(.init(attestationState: .degraded, requiresConfirmation: true, degradeIsHardFailure: true,
                                            modelName: "m", e2eeKeyBound: bound, e2eeDegradedReason: failure.line,
                                            failure: failure))
            let step = try Self.sealed(v)
            // A key that isn't in its quote has the step's own words, which name no other check (2026-12-26).
            #expect(step.detail == (bound == false ? KeyCustodyCopy.lockRefused(device: "", model: "m") : failure.plain))
            #expect(v.heroSubtitle == "sending is blocked. \(failure.plain)")
        }
        #expect(!NoVerifiedClaimTests.claimsVerified(failure.plain))
        let said = ["Intel", "NVIDIA", "AMD", "GPU"].reduce(failure.plain) { $0.replacingOccurrences(of: $1, with: "") }
        #expect(said == said.lowercased(), "the app's voice is lower case, but for the makers' names")
    }

    /// A send that is not held keeps the step's own words: the failure never rewrites a passing page.
    @Test func aSendThatIsNotHeldKeepsItsStep() throws {
        let v = TrustVerdict.make(.init(attestationState: .ok, modelName: "m", e2eeKeyBound: true, listedEnclaves: .checked,
                                        failure: VerifyFailure(.nearUnreachable, VerifyFailure.unreachedLine)))
        #expect(try Self.sealed(v).title == "locked to m's key")
    }

    /// The GPU-node leg's kind picks the sentence; the ask's line stays one for all three.
    @Test func theGPULegKindPicksTheSentence() {
        #expect(VerifyFailure.kind(gpuLeg: .unreachable) == .nearUnreachable)
        #expect(VerifyFailure.kind(gpuLeg: nil) == .nearUnreachable)
        #expect(VerifyFailure.kind(gpuLeg: .rejected(status: 404)) == .nodeRefused)
        #expect(VerifyFailure.kind(gpuLeg: .misrouted) == .nodeMisrouted)
        let drafts = [VerifyFailure.Kind.nearUnreachable, .nodeRefused, .nodeMisrouted].compactMap(VerifyFailure.draft)
        #expect(Set(drafts).count == 3)
    }

    /// The everyday code step says the plain sentence; the counts and hosts stay in the expert view.
    @Test func theCodeStepSaysThePlainSentence() throws {
        let v = TrustVerdict.make(.init(attestationState: .ok, modelName: "m", e2eeKeyBound: true, listedEnclaves: .checked,
                                        provenanceState: .stuck, provenanceDetail: "1 of 2 near.ai images unverified"))
        let step = try #require(v.everydayLadder.first { $0.id == "identity" })
        #expect(step.detail == VerifyFailure.codeNotTraced)
        #expect(!v.heroSubtitle.contains(VerifyFailure.codeNotTraced), "the headline never speaks for the code check")
    }
}

// MARK: - the status line around a re-verify

@Suite("the re-verify status line")
struct ReverifyStatusLineTests {
    static let unreachable = VerifyFailure(.nearUnreachable, VerifyFailure.unreachedLine)
    static let quote = VerifyFailure(.listedQuote, ListedEnclaveReason.enclaveFailed)
    static let at = Date(timeIntervalSince1970: 1_797_498_720)

    private func line(checking: Bool = false, before: VerifyFailure?, current: VerifyFailure?) -> String? {
        ReverifyStatus.line(checking: checking, attempt: ReverifyAttempt(at: Self.at, before: before), current: current,
                            time: { _ in "09:12" })
    }

    /// protects: a repeat failure reads differently from the first.
    @Test func aRepeatFailureSaysSo() {
        #expect(line(before: Self.unreachable, current: Self.unreachable) == "tried again 09:12 · same result")
    }

    @Test func aNewReasonIsNamed() {
        #expect(line(before: Self.unreachable, current: Self.quote)
                == "tried again 09:12 · an enclave on near.ai's list for this model failed its hardware check")
        #expect(line(before: nil, current: Self.unreachable) == "tried again 09:12 · couldn't reach near.ai to check this model")
    }

    @Test func aCheckInFlightSaysChecking() {
        #expect(line(checking: true, before: Self.unreachable, current: Self.unreachable) == ReverifyStatus.checking)
        #expect(ReverifyStatus.line(checking: true, attempt: nil, current: nil) == ReverifyStatus.checking)
    }

    /// Nothing failing now, or no tap yet: the page's usual line stands.
    @Test func aPassOrNoTapLeavesTheUsualLine() {
        #expect(line(before: Self.unreachable, current: nil) == nil)
        #expect(ReverifyStatus.line(checking: false, attempt: nil, current: Self.unreachable) == nil)
    }

    /// The default clock is the device's own short time, not a fixed pattern.
    @Test func theTimeIsTheDevicesShortTime() {
        let line = ReverifyStatus.line(checking: false, attempt: ReverifyAttempt(at: Self.at, before: Self.unreachable),
                                       current: Self.unreachable)
        #expect(line == "tried again \(Self.at.formatted(date: .omitted, time: .shortened)) · same result")
    }

    /// The hero's meta line: checking is the whole line; a repeat failure takes the place of "could not verify" only.
    @Test @MainActor func theMetaLineCarriesIt() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = NoVerifiedClaimTests.healthy()
            s.attestation = nil
            s.attestationFetchFailed = true
            let paused = NoVerifiedClaimTests.surface("paused", s)
            #expect(paused.summary.metaLine(verdict: paused.verdict, reverify: ReverifyStatus.checking) == ReverifyStatus.checking)
            #expect(paused.summary.metaLine(verdict: paused.verdict, reverify: "tried again 09:12 · same result")
                    .hasPrefix("tried again 09:12 · same result"))
            #expect(paused.summary.metaLine(verdict: paused.verdict).hasPrefix("could not verify"))
            let ok = NoVerifiedClaimTests.surface("healthy", NoVerifiedClaimTests.healthy())
            #expect(ok.summary.metaLine(verdict: ok.verdict, reverify: "tried again 09:12 · same result").hasPrefix("checked "))
            s.clearDerivedState(resetCounts: true)
        }
    }
}

// MARK: - a tap leaves its attempt on the session

@MainActor
@Suite("a re-verify tap is visible")
struct ReverifyTapVisibleTests {
    private func failingSession(open: LockedBox<Bool>) -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.directBase = { _ in nil }
        s.refreshDirectory = {}
        s.fetchRecord = { _, _, _ in
            while !open.value { try await Task.sleep(for: .milliseconds(10)) }
            throw URLError(.cannotFindHost)
        }
        return s
    }

    /// protects: tapping re-verify shows a change even when the check fails the same way again.
    /// Red on 1.2.1: the page read the same before, during and after the tap.
    @Test func aRepeatFailureChangesTheStatusLine() async throws {
        let open = LockedBox(true)
        let s = failingSession(open: open)
        let fixed = Date(timeIntervalSince1970: 1_797_498_720)
        s.now = { fixed }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed && !s.attestationFetchInFlight })
        #expect(s.verifyFailure?.kind == .nearUnreachable, "precondition: the first failure")
        #expect(s.reverifyStatusLine == nil, "no tap yet: the usual line")

        open.value = false
        let tap = Task { await s.reverify() }
        #expect(try await EnclaveListAskTests.until { s.reverifyInFlight })
        #expect(s.reverifyStatusLine == ReverifyStatus.checking)
        open.value = true
        await tap.value

        #expect(s.lastReverify == ReverifyAttempt(at: fixed, before: VerifyFailure(.nearUnreachable, VerifyFailure.unreachedLine)))
        #expect(s.reverifyStatusLine == "tried again \(fixed.formatted(date: .omitted, time: .shortened)) · same result")
        s.clearDerivedState(resetCounts: true)
    }

    /// A model switch drops the line: the tap was about another model.
    @Test func aSwitchClearsTheAttempt() async throws {
        let s = failingSession(open: LockedBox(true))
        await s.reverify()
        #expect(s.lastReverify != nil)
        s.attestedContext = "another|model"
        s.refreshAttestation()
        #expect(s.lastReverify == nil)
        s.attestationTask?.cancel()
        s.clearDerivedState(resetCounts: true)
    }
}
