//
//  UnsealedTurnReverifyTests.swift
//  teemoonTests
//
//  docs/VERIFY_FAILURES.md row 76 (`send.wentPlain`), gap 11: a turn that recorded `lastRequestUsedE2EE == false` held
//  the hard block through any number of same-context re-verifies; only a provider or model switch cleared it, though
//  the block's own ask says "sending is blocked until this re-verifies." and offers "retry verification".
//
//  The rule (formal/TeemoonTrust.tla `plainRec`, PlainBlocksItsRecordOnly): the block holds on the record the unsealed
//  turn went out under. A newly adopted record clears it for NEW sends, which its own verdicts then gate; the old
//  turn keeps its mark, which is the persisted `Message.isE2EE` written when the turn ended, not session state.
//

import Foundation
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
        #expect(ChatViewModel().e2eeAsk(session: s).message.contains("sending is blocked until this re-verifies."))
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
        s.beginRequest(expectingE2EE: false)
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
    }
}
