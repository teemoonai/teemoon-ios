//
//  TrustVerdictTests.swift
//  teemoonTests
//
//  The sentences a reviewer will quote. Authored by TrustVerdict, not a View.
//

import Foundation
import Testing
@testable import teemoon

@Suite("TrustVerdict")
struct TrustVerdictTests {

    private func input(_ mutate: (inout TrustVerdict.Input) -> Void) -> TrustVerdict.Input {
        var i = TrustVerdict.Input(
            attestationState: .ok,
            modelName: "glm-5.2",
            providerDisplayName: "near.ai",
            e2eeKeyBound: true,
            provenanceState: .done,
            hasSigningAddress: true,
            auditState: .reviewed,
            deviceBoundary: "your phone",
            deviceSubject: "your phone"
        )
        mutate(&i)
        return i
    }

    @Test func verifiedHeroIsTheSealClaim() {
        let v = TrustVerdict.make(input { _ in })
        #expect(v.heroTitle == "encrypted to glm-5.2's enclave key")
        #expect(v.sendPolicy == .allow)
        #expect(v.chipCaption == "end-to-end encrypted")
    }

    /// The maintainer 2026-11-20: the quant follows the model's enclave key ("GLM-5.1 · AWQ's enclave key" read as the quant's key).
    @Test func theQuantFollowsTheModelsEnclaveKey() {
        let quanted = TrustVerdict.make(input { $0.modelName = "GLM-5.1"; $0.quant = "AWQ" })
        #expect(quanted.heroTitle == "encrypted to GLM-5.1's enclave key · AWQ")
        #expect(TrustVerdict.make(input { $0.modelName = "GLM-5.1" }).heroTitle == "encrypted to GLM-5.1's enclave key")
        // Subtitle and sealed row name the model only, with or without a quant.
        for quant in [nil, "AWQ"] as [String?] {
            let v = TrustVerdict.make(input { $0.modelName = "GLM-5.1"; $0.quant = quant })
            #expect(v.heroSubtitle == "locked to GLM-5.1's key. near.ai's key service picks which secure enclaves get it.")
            #expect(v.everydayClaims.first { $0.id == "sealed" }?.title == "locked to GLM-5.1's key")
        }
        // 1.1.2: the headline speaks for hardware and key only, so an unreviewed build keeps the enclave-key title.
        let unreviewed = TrustVerdict.make(input { $0.modelName = "GLM-5.1"; $0.quant = "AWQ"; $0.auditState = nil })
        #expect(unreviewed.heroTitle == "encrypted to GLM-5.1's enclave key · AWQ")
        // A COMPROMISABLE review keeps today's warning: no enclave-key tail.
        let caveat = TrustVerdict.make(input { $0.modelName = "GLM-5.1"; $0.quant = "AWQ"; $0.auditState = .reviewedWithCaveat })
        #expect(caveat.heroTitle == "encrypted to GLM-5.1 · AWQ")
    }

    /// trust-leaks-wording (the maintainer 2026-11-06), row 3: the reviewer's own sentence, never a fixed one.
    @Test func leaksReviewQualifiesTheHero() {
        let found = "every prompt is written to the container log and shipped to telemetry."
        let v = TrustVerdict.make(input { $0.auditState = .leaks; $0.leaksExposure = found })
        #expect(v.heroTitle == "encrypted to glm-5.2")
        #expect(v.heroSubtitle == "sealed to the model's hardware on the way in. teemoon's AI-assisted fable miniaudit of this exact build found: \(found)")
        #expect(v.everydayClaims.contains { $0.id == "audit" && $0.status == .alert && $0.title == found })
        #expect(!v.everydayClaims.contains { $0.title.contains("copies what you type") || $0.detail.contains("monitoring systems") },
                "the fixed claim is gone from title and detail")
        #expect(v.everydayClaims.first { $0.id == "audit" }?.detail
                == "The seal still protects your message on the way in; this is about what happens after it's unlocked.")
        let bare = TrustVerdict.make(input { $0.auditState = .leaks })
        #expect(bare.heroSubtitle == AuditedSealText.notReviewed, "no exposure recorded: line A")
        #expect(bare.sendPolicy == .allow, "audits never gate")
    }

    /// 2026-12-11 (b): the honest ambiguous copy is no reviewer's finding, so the hero never introduces it as one.
    @Test func theAmbiguousCopyIsNotIntroducedAsAFinding() {
        let v = TrustVerdict.make(input { $0.auditState = .leaks; $0.leaksExposure = AmbiguousPathCopy.finding })
        #expect(!v.heroSubtitle.contains(AuditedSealText.leaksLead))
        #expect(v.heroSubtitle.contains(AmbiguousPathCopy.finding))
        #expect(v.everydayClaims.contains { $0.id == "audit" && $0.status == .alert && $0.title == AmbiguousPathCopy.finding },
                "the sheet's audit row: orange, the honest copy")
    }

    /// 1.1.2: the headline speaks for hardware and key only. A COMPROMISABLE review keeps today's warning (owner,
    /// 2026-11-24); a missing or incomplete review and an unchecked code check no longer change the headline.
    @Test func theHeadlineReadsOnlyAWarningReview() {
        let caveat = TrustVerdict.make(input { $0.auditState = .reviewedWithCaveat })
        #expect(caveat.heroTitle == "encrypted to glm-5.2")
        #expect(caveat.heroSubtitle == "sealed to the model's hardware on the way in. teemoon's AI-assisted fable miniaudit found code inside that could expose it \u{2014} see below.")
        #expect(caveat.chipCaption == "end-to-end encrypted", "row 5: the chip is unchanged")
        let reviewed = TrustVerdict.make(input { _ in })
        for v in [reviewed, TrustVerdict.make(input { $0.auditState = nil }), TrustVerdict.make(input { $0.auditState = .incomplete }),
                  TrustVerdict.make(input { $0.provenanceState = .unchecked })] {
            #expect(v.heroTitle == reviewed.heroTitle)
            #expect(v.heroSubtitle == "locked to glm-5.2's key. near.ai's key service picks which secure enclaves get it.")
        }
    }

    @Test func hardFailureBlocksSending() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .degraded
            $0.requiresConfirmation = true
            $0.degradeIsHardFailure = true
        })
        #expect(v.heroTitle == "sending blocked")
        #expect(v.sendPolicy == .block)
        #expect(v.chipCaption == "check failed, sending blocked")
    }

    @Test func softDegradeAsksBeforeSending() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .degraded
            $0.requiresConfirmation = true
            $0.degradeIsHardFailure = false
        })
        #expect(v.heroTitle == "sending paused")
        #expect(v.sendPolicy == .confirm)
        #expect(v.chipCaption == "not end-to-end encrypted")
    }

    /// The held sheet's first sentence promises only what the send gate does, one test per state. 1.2.2, simulator,
    /// 2026-12-17: with AMD's key server unreached the sheet read "nothing is sent without your confirmation" while
    /// the gate blocked the send and offered nothing to confirm.
    @Test func aHardFailureSaysSendingIsBlockedFirst() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .degraded
            $0.requiresConfirmation = true
            $0.degradeIsHardFailure = true
            $0.heldUntilChecked = true
            $0.e2eeDegradedReason = "the cause."
        })
        #expect(v.heroTitle == "sending blocked")
        #expect(v.heroSubtitle == "sending is blocked. the cause.")
    }

    @Test func aSoftDegradeSaysNothingIsSentWithoutConfirmation() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .degraded
            $0.requiresConfirmation = true
            $0.e2eeDegradedReason = "the cause."
        })
        #expect(v.heroTitle == "sending paused")
        #expect(v.heroSubtitle == "nothing is sent without your confirmation. the cause.")
    }

    @Test func aSendHeldOnAnUnrunCheckSaysNothingIsSentUntilTheCheckFinishes() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .degraded
            $0.requiresConfirmation = true
            $0.heldUntilChecked = true
            $0.e2eeDegradedReason = SNPReason.amdUnreachable
        })
        #expect(v.heroTitle == "sending blocked")
        #expect(v.heroSubtitle == "nothing is sent yet. \(SNPReason.amdUnreachable)")
        #expect(!v.heroSubtitle.contains("confirmation"), "this state offers nothing to confirm")
    }

    @Test func mismatchCaptionNamesTheFailedReply() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .ok
            $0.mismatchedResponseCount = 1
        })
        #expect(v.chipMode == .mismatch)
        #expect(v.chipCaption == "a reply didn\u{2019}t check out")
        #expect(v.sendPolicy == .allow)
        #expect(v.heroTitle == "one reply didn't check out")
    }

    @Test func onDeviceChipIsNotSilent() {
        let v = TrustVerdict.make(input {
            $0.attestationState = .none
            $0.isLocal = true
        })
        #expect(v.chipMode == .onDevice)
        #expect(v.chipCaption == "on this device")
    }

    /// 1.1.2 device review (android 095bfccd, Pixel 81c12253 shot 02): near.ai unreachable, no record. The sheet said "could
    /// not verify" while the sealed step still spun "sealing this chat to …". A fetch that ended has nothing in flight: the step
    /// is the soft couldn't-check (alert), in android's expert-chain words for a missing key.
    @Test func aFailedFetchNeverLeavesTheSealedStepSpinning() throws {
        let v = TrustVerdict.make(input {
            $0.attestationState = .degraded; $0.requiresConfirmation = true; $0.e2eeKeyBound = nil; $0.provenanceState = nil
            $0.hasSigningAddress = false; $0.auditState = nil; $0.e2eeDegradedReason = "couldn't reach the attestation server."
        })
        let sealed = try #require(v.everydayLadder.first { $0.id == "sealed" })
        #expect(sealed.status == .alert)
        #expect(sealed.title == "couldn't lock this chat")
        #expect(sealed.detail == "couldn't reach the attestation server.", "the header's own cause")
        #expect(!v.everydayLadder.contains { $0.status == .pending }, "nothing in the ladder is still checking")
        // still verifying: the step is in progress, as before
        let verifying = TrustVerdict.make(input { $0.attestationState = .verifying; $0.e2eeKeyBound = nil })
        #expect(verifying.everydayClaims.first { $0.id == "sealed" }?.status == .pending)
    }
}

/// trust-blocked-chain-and-gateway-row (a) with the review ruling (2026-11-06, Android d971bdb5): steps after a
/// failure, a block or a stale record are empty grey rings (not checked); a step that genuinely passed before a
/// later failure keeps its ✓; the rail into a failing step is grey.
@Suite("TrustVerdict — halted chain")
struct TrustVerdictHaltedChainTests {
    private func input(_ mutate: (inout TrustVerdict.Input) -> Void) -> TrustVerdict.Input {
        var i = TrustVerdict.Input(attestationState: .ok, modelName: "glm-5.3", providerDisplayName: "near.ai",
                                   e2eeKeyBound: true, provenanceState: .done, responseSigState: .done,
                                   hasSigningAddress: true, auditState: .reviewed,
                                   deviceBoundary: "your phone", deviceSubject: "your phone")
        mutate(&i)
        return i
    }

    @Test func stepsAfterAFailureAreNotCheckedAndEarlierPassesStay() {
        for halted in [true, false] {
            #expect(TrustVerdict.settleChain([.origin, .ok, .fail, .ok, .pending, .info], halted: halted)
                    == [.origin, .ok, .fail, .notChecked, .notChecked, .notChecked])
        }
    }

    @Test func aHaltWithNoFailureOnTheChainLeavesNothingGreen() {
        #expect(TrustVerdict.settleChain([.origin, .ok, .ok, .info, .pending], halted: true)
                == [.origin, .notChecked, .notChecked, .info, .notChecked])
        #expect(TrustVerdict.settleChain([.origin, .ok, .ok, .info], halted: false) == [.origin, .ok, .ok, .info])
    }

    @Test func theRailIntoAFailingOrUncheckedStepIsGrey() {
        #expect(TrustVerdict.greyRails([.origin, .ok, .fail, .notChecked], halted: false) == [false, true, false, false],
                "into the red step: grey; below the red step the break draws itself")
        #expect(TrustVerdict.greyRails([.origin, .ok, .notChecked], halted: false) == [false, true, false])
        #expect(TrustVerdict.greyRails([.origin, .ok, .ok], halted: false) == [false, false, false])
    }

    /// The first after-render (block, everyday): the rail between two grey info steps still drew green.
    @Test func underAHaltNoRailIsGreen() {
        #expect(TrustVerdict.greyRails([.origin, .notChecked, .info, .info, .notChecked], halted: true)
                == [true, true, true, true, false])
        #expect(TrustVerdict.greyRails([.origin, .ok, .info, .info], halted: false) == [false, false, false, false])
    }

    @Test func aBlockOffTheChainShowsNoGreenStep() {
        // A hardware failure off the chain blocks the send while the key binding itself still reads bound.
        let v = TrustVerdict.make(input { $0.attestationState = .degraded; $0.requiresConfirmation = true
                                          $0.degradeIsHardFailure = true })
        #expect(v.sendPolicy == .block, "precondition")
        #expect(!v.everydayClaims.contains { $0.status == .ok })
        #expect(v.everydayClaims.first { $0.id == "sealed" }?.status == .notChecked)
        #expect(v.everydayClaims.first { $0.id == "signed" }?.status == .notChecked)
    }

    @Test func aPassBeforeTheFailingStepKeepsItsCheck() throws {
        let v = TrustVerdict.make(input { $0.attestationState = .degraded; $0.requiresConfirmation = true
                                          $0.degradeIsHardFailure = true; $0.provenanceState = .stuck
                                          $0.listedEnclaves = .checked })
        let failAt = try #require(v.everydayClaims.firstIndex { $0.status == .fail })
        #expect(v.everydayClaims[failAt].id == "identity")
        #expect(v.everydayClaims.first { $0.id == "sealed" }?.status == .ok)
        #expect(v.everydayClaims[(failAt + 1)...].allSatisfy { $0.status == .notChecked })
    }

    @Test func aStaleUnrefreshableRecordHaltsTheChainToo() {
        let v = TrustVerdict.make(input { $0.attestationState = .degraded; $0.requiresConfirmation = true
                                          $0.recordStale = true })
        #expect(v.chainHalted)
        #expect(!v.everydayClaims.contains { $0.status == .ok })
    }

    @Test func aHealthyChainKeepsItsGreen() {
        let v = TrustVerdict.make(input { _ in })
        #expect(!v.chainHalted)
        #expect(v.everydayClaims.contains { $0.status == .ok })
        #expect(!v.everydayClaims.contains { $0.status == .notChecked })
    }
}

/// Audit 1.2.0 LOW (2026-12-09): the known-code caption
/// showed while provenance was unchecked, stuck or pending, and beside a LEAKS or COMPROMISABLE review.
struct KnownCodeCaptionTests {
    @Test(arguments: [EverydayAuditState.reviewed, .incomplete, nil] as [EverydayAuditState?])
    func showsWhenTheCodeTracesToSourceAndNoReviewWarns(_ audit: EverydayAuditState?) {
        #expect(TrustVerdict.knownCodeCaptionShows(provenance: .done, auditState: audit))
    }

    @Test(arguments: [StepState.live, .pending, .stuck, .unchecked, nil] as [StepState?])
    func hiddenUntilProvenanceIsDone(_ provenance: StepState?) {
        #expect(!TrustVerdict.knownCodeCaptionShows(provenance: provenance, auditState: .reviewed), "\(String(describing: provenance))")
    }

    @Test(arguments: [EverydayAuditState.leaks, .reviewedWithCaveat])
    func hiddenBesideAWarningReview(_ audit: EverydayAuditState) {
        #expect(!TrustVerdict.knownCodeCaptionShows(provenance: .done, auditState: audit), "\(audit)")
    }
}
