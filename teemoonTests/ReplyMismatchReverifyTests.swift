//
//  ReplyMismatchReverifyTests.swift
//  teemoonTests
//
//  protects: a failed reply's red lock ends when a re-verify adopts a fresh record (the maintainer's report,
//  2026-12-17: a verified near.ai chat with deepseek-ai/DeepSeek-V4.1-Flash-1017-abliterated read not verified
//  with no tap, and only a relaunch brought it back).
//
//  docs/VERIFY_FAILURES.md row 77 (`sig.mismatch`). Before the fix `mismatchedResponseCount` was zeroed only by a
//  provider or model switch (`clearDerivedState(resetCounts: true)`), so one reply that failed its signature check
//  kept "a reply didn't check out" on every chat with that model for the life of the process: re-verify fetched and
//  checked a new record and the lock stayed red.
//
//  The rule (formal/TeemoonTrust.tla `mismRec`, ReplyMismatchOnItsRecordOnly; sendgate.json 0.9.8 lockScope pair
//  reply-mismatch): the red belongs to the record the reply was checked under, as an unsealed turn's block does
//  (UnsealedTurnReverifyTests). Nothing but an adopted record or a switch ends it, and the shared report keeps counting.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("A failed reply's red lock and re-verify")
struct ReplyMismatchReverifyTests {
    init() { NearAIModelCatalog.seeTierListForTests() }

    private static let failed = ResponseVerification.unverified(.signatureMismatch(expected: "0xa", got: "0xb"))

    /// A verified session, then one reply whose signature check failed (as `finishTurn` books it).
    private func oneReplyFailed() -> ConfidentialSession {
        let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .clean, .clean]))
        s.freezeAttestationFixtures = true   // adopt() must not launch live verifiers: the planted verdicts stay
        s.recordVerification(.verified(.init(signingAddress: "0xa")))
        s.recordVerification(Self.failed)
        return s
    }

    /// A same-model re-verify whose fetch succeeded: the fetch task's only write is `adopt` (ConfidentialSession+Refresh.swift).
    private func reverify(_ s: ConfidentialSession) { s.adopt(s.attestation!, for: s.activeProvider!) }

    /// What ChatView's title block and the trust page hero are given.
    private func caption(_ s: ConfidentialSession) -> TrustChipMode {
        TitleTrust.chipMode(state: s.chipState, provider: s.activeProvider, isHardFailure: s.degradeIsHardFailure,
                            hardwareUnconfirmedButSealed: s.sealedButHardwareUnconfirmed,
                            mismatchCount: s.effectiveMismatchCount)
    }

    @Test func aFailedReplyReddensTheLockAndNeverGatesTheSend() {
        let s = oneReplyFailed()
        #expect(s.effectiveMismatchCount == 1)
        #expect(caption(s) == .mismatch)
        #expect(s.attestationState == .ok && s.sendPolicy == .allow)
    }

    /// Red before the fix: adopt() left `mismatchedResponseCount` at 1, so the re-verified record still read
    /// "a reply didn't check out".
    @Test func aReverifiedRecordEndsTheRedLock() {
        let s = oneReplyFailed()
        reverify(s)
        #expect(s.effectiveMismatchCount == 0, "the failed reply belongs to the record it was checked under")
        #expect(caption(s) == .verified, "the new record's verdicts colour the lock")
        #expect(s.verifiedResponseCount == 1, "replies that checked out stay counted")
    }

    /// Fail-closed: the failure is still in the report the user can share, for the whole session.
    @Test func theSharedReportStillCountsTheFailedReply() {
        let s = oneReplyFailed()
        reverify(s)
        #expect(s.sessionMismatchTotal == 1)
        s.recordVerification(Self.failed)
        #expect(s.sessionMismatchTotal == 2 && s.effectiveMismatchCount == 1)
    }

    /// A later reply that checks out, or one with no signature to fetch, proves nothing about the one that failed.
    @Test func nothingShortOfAnAdoptedRecordEndsIt() {
        let s = oneReplyFailed()
        s.recordVerification(.verified(.init(signingAddress: "0xa")))
        s.recordVerification(.unverified(.signatureUnavailable))
        #expect(s.effectiveMismatchCount == 1)
        #expect(caption(s) == .mismatch)
    }

    /// The rule is per record, not once per session: a reply that fails under the new record reddens it again.
    @Test func aReplyThatFailsUnderTheNewRecordReddensAgain() {
        let s = oneReplyFailed()
        reverify(s)
        s.recordVerification(.unverified(.contentMismatch(detail: "signed response hash does not match observed content")))
        #expect(caption(s) == .mismatch)
    }

    /// A switch starts the next model clean, the report's count included.
    @Test func aSwitchClearsBothCounts() {
        let s = oneReplyFailed()
        reverify(s)
        s.clearDerivedState(resetCounts: true)
        #expect(s.sessionMismatchTotal == 0 && s.effectiveMismatchCount == 0)
    }
}
