//
//  UnsealedTurnReverifyTests.swift
//  teemoonTests
//
//  docs/VERIFY_FAILURES.md row 76 (`send.wentPlain`), gap 11: a turn that recorded `lastRequestUsedE2EE == false` held
//  the hard block through any number of same-context re-verifies; only a provider or model switch cleared it, though
//  the block's own ask says "sending is blocked until this check passes." and offers "retry check".
//
//  The rule (formal/TeemoonTrust.tla `plainRec`, PlainBlocksItsRecordOnly): the block holds on the record the unsealed
//  turn went out under. A newly adopted record clears it for NEW sends, which its own verdicts then gate; the old
//  turn keeps its mark, which is the persisted `Message.isE2EE` written when the turn ended, not session state.
//

import Foundation
@testable import NearAIInferenceSDK
@testable import NearAITrust
import Testing
@testable import teemoon

@MainActor
@Suite("An unsealed turn's block and re-verify")
struct UnsealedTurnReverifyTests {
    init() { NearAIModelCatalog.seeTierListForTests() }

    /// A verified session whose last turn went out unsealed (the turn's report said not E2EE).
    private func wentPlain() -> ConfidentialSession {
        let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .clean, .clean]))
        s.freezeAttestationFixtures = true   // adopt() must not launch live verifiers: the planted verdicts stay
        s.lastRequestUsedE2EE = false
        s.lastE2EEFailReason = "the server rejected the request (http 500)."
        return s
    }

    /// The record a same-context re-verify's fetch brings back. Its content doesn't matter here: what the session does
    /// on adopting one does (ConfidentialSession+Refresh.swift's fetch task calls `adopt` only on a successful fetch).
    private func refetched(_ s: ConfidentialSession) -> AttestationRecord { s.attestation! }

    @Test func theUnsealedTurnBlocksHard() {
        let s = wentPlain()
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
        #expect(s.e2eeDegradedReason == "the server rejected the request (http 500).")
        #expect(ChatViewModel().e2eeAsk(session: s).message.contains("sending is blocked until this check passes."))
    }

    /// Red before the fix: adopt() kept `lastRequestUsedE2EE == false`, so the re-verified record still blocked hard.
    @Test func aReverifiedRecordClearsTheBlockForNewSends() {
        let s = wentPlain()
        s.adopt(refetched(s), for: s.activeProvider!)
        #expect(s.lastRequestUsedE2EE != false, "the unsealed turn belongs to the record it went out under")
        #expect(s.lastE2EEFailReason == nil)
        #expect(!s.degradeIsHardFailure)
        #expect(s.sendPolicy == .allow, "the new record's verdicts gate the next send")
        #expect(s.attestationState != .degraded)
    }

    /// protects: a turn that really left unsealed stays evidence through turns that send nothing: preparing one or giving one up takes nothing back.
    @Test(arguments: [true, false])
    func aTurnThatSendsNothingTakesNoEvidenceBack(sealed: Bool) {
        let s = wentPlain(), line = s.e2eeDegradedReason
        s.beginRequest(expectingE2EE: sealed)
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
        s.abandonTurn(reason: "nothing was sent")
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure && s.e2eeDegradedReason == line)
    }

    /// protects: a turn with nothing to seal to has sent nothing, so it is no evidence (2026-12-24): Intel was silent, and the held message said
    /// "verification failed". It says the check couldn't finish, as the title does, and says it as soon as the title does.
    @Test func aTurnWithNothingToSealToIsNoFailedCheck() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(5)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .clean, .clean]))
        s.freezeAttestationFixtures = true
        s.dcapVerification?.gateway = DCAPVerification(NearReports.failed(NearAIError(.quoteCollateralUnavailable, details: ["service": "intel_pcs", "collateral": "tcb_info", "reason": "unreachable"]), on: .gateway), quoteHex: "")
        s.makePeer = { _ in nil }
        s.lastRequestUsedE2EE = nil
        // Another check is still out: it can't lift this block.
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { never.cancel() }
        s.tlsAttestation = nil; s.tlsTask = never
        try #require(s.blockFraming == .couldntCheck && s.sendPending, "precondition: the title says couldn't finish")
        let started = ContinuousClock.now
        let context = await s.prepareTurn()
        #expect(context?.e2eePeer == nil, "precondition: nothing to seal to")
        #expect(ContinuousClock.now - started < .seconds(3), "the message waited on after the title had said it")
        #expect(s.blockFraming == .couldntCheck && !s.degradeIsHardFailure && s.sendPolicy == .block)
        #expect(ChatViewModel.postPrepare(policy: s.sendPolicy, acceptedDegrade: true, verdictsPending: s.sendPending, sealed: false, framing: s.blockFraming)
                == .refuse(SendRefusalDraftCopy.couldntFinish))
    }

    /// The new record still gates: a re-verify that lands evidence blocks on that evidence, never on the old turn.
    @Test func aReverifiedRecordWithEvidenceStillBlocks() {
        let s = wentPlain()
        s.adopt(refetched(s), for: s.activeProvider!)
        s.tlsAttestation = .failed("fingerprint mismatch")
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
        #expect(s.e2eeDegradedReason == "the model node's tls certificate doesn't match its attestation.")
    }

    /// A re-verify whose fetch failed adopts nothing (row 7): the old record and its block stay.
    @Test func aReverifyWhoseFetchFailedKeepsTheBlock() {
        let s = wentPlain()
        s.attestationFetchFailed = true
        #expect(s.lastRequestUsedE2EE == false)
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
    }

    /// A turn in flight when a record lands keeps its own outcome: only a recorded unsealed turn is cleared.
    @Test func aTurnInFlightIsNotTouched() {
        let s = wentPlain()
        s.lastRequestUsedE2EE = true
        s.lastE2EEFailReason = nil
        s.adopt(refetched(s), for: s.activeProvider!)
        #expect(s.lastRequestUsedE2EE == true)
    }

    /// An unsealed turn under the new record blocks again: the rule is per record, not once per chat.
    @Test func anUnsealedTurnUnderTheNewRecordBlocksAgain() {
        let s = wentPlain()
        s.adopt(refetched(s), for: s.activeProvider!)
        s.lastRequestUsedE2EE = false   // as `recordRequestOutcome` writes it
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
    }
}
