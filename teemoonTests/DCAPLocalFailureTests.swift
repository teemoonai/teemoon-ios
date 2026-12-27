//
//  DCAPLocalFailureTests.swift
//  teemoonTests
//
//  protects: an Intel quote this phone could not check (near.ai's dcap module hit its deadline, trapped, ran out of
//  memory, or did not load) holds the send exactly as AMD's couldn't-check-here does: never verified, no "send anyway",
//  and the words name the phone. Review round 7, M1: it used to be `.failed`, which printed "Intel DCAP: FAILED" and,
//  through the TLS probe, "the model node's tls certificate doesn't match its attestation". The wording is a draft
//  awaiting the maintainer's sign-off. Also L4: a DCAP answer every asker gave up on is cancelled.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

/// A verified quote; global so the memo's Sendable closures can use it.
private let upToDateQuote = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")

@MainActor
@Suite("An Intel quote this phone could not check: no send, and the node is not blamed")
struct DCAPLocalFailureTests {
    @Test func aLocalFailureIsNotCheckedHereNeverFailed() {
        let outcome = DCAPVerification(.notCheckedHere("deadlineExceeded", modulesNotLoaded: false), quoteHex: "00")
        guard case .notCheckedHere(let detail, modulesNotLoaded: false) = outcome else { Issue.record("\(outcome)"); return }
        #expect(detail == "deadlineExceeded")
        #expect(!outcome.isVerified && !outcome.isHardFailure && outcome.isUnchecked && outcome.neverSends)
        #expect(outcome.heldLine == DCAPDraftCopy.notCheckedHere)
    }

    @Test func aModuleThatDidNotLoadSaysRestart() {
        let outcome = DCAPVerification(.notCheckedHere("near.ai's verifier modules did not load: x", modulesNotLoaded: true), quoteHex: "00")
        #expect(outcome.neverSends && outcome.heldLine == NearAIVerifierDraftCopy.restart)
        #expect(NearAIVerifierDraftCopy.restart.contains("restart teemoon"))
        #expect(RecordDCAPVerification(model: outcome, listed: [.notCheckedHere("x")]).heldLine == NearAIVerifierDraftCopy.restart,
                "a load failure outranks a one-off failure: re-verify can't clear it")
    }

    /// The maintainer's call, 2026-12-22: Intel out of reach with nothing kept holds the send, in its own words; a lone
    /// quote's outage still asks.
    @Test func anIntelOutageHoldsWhereTheReportSealsAndAsksWhereItDoesNot() {
        let held = DCAPVerification(.unreachable("intel did not answer", blocks: true), quoteHex: "00")
        #expect(held.neverSends && held.isUnchecked && !held.isHardFailure && held.heldLine?.contains("Intel") == true)
        let asks = DCAPVerification(.unreachable("intel did not answer", blocks: false), quoteHex: "00")
        #expect(!asks.neverSends && asks.isUnchecked && !asks.isHardFailure)
        #expect(DCAPVerification(.revocationUnchecked("CrlExpired"), quoteHex: "00").heldLine == DCAPDraftCopy.revocationListStale)
    }

    @Test func aRefusalIsStillEvidence() {
        #expect(DCAPVerification(.failed("bad quote"), quoteHex: "00") == .failed("bad quote"))
    }

    /// The wording names the phone and blames nobody else.
    @Test func theLineNamesThePhone() {
        for line in [DCAPDraftCopy.notCheckedHere, NearAIVerifierDraftCopy.restart] {
            #expect(line.contains("this phone"))
            for blame in ["node", "certificate", "failed", "intel's", "enclave"] { #expect(!line.contains(blame), "\(line): \(blame)") }
        }
        #expect(DCAPDraftCopy.notCheckedHere == "couldn't check this quote on this phone.")
    }

    @Test func theRecordAndItsRowsReadNotCheckedHere() throws {
        let dcap = RecordDCAPVerification(gateway: upToDateQuote, model: .notCheckedHere("x"))
        #expect(!dcap.hasHardFailure && !dcap.allPresentVerified && dcap.hasUnchecked && dcap.hasNotCheckedHere)
        #expect(dcap.failureReason == nil)
        #expect(TrustScope.hardware(.notCheckedHere("x")) == .unchecked)
        let summary = NoIntelQuoteEnclaveTests.summary(AttestationRecord.preview, dcap: dcap)
        #expect(summary.dcapState == .unchecked)
        #expect(summary.dcapDetail == DCAPDraftCopy.notCheckedHere)
        #expect(summary.dcapEvidence == DCAPDraftCopy.notCheckedHere, "never \"verified\" beside a quote nobody checked")
        let text = summary.shareText(verdictOk: false, e2eeMessageCount: 0, verifiedResponseCount: 0, mismatchedResponseCount: 0)
        #expect(text.contains("Intel DCAP (dcap-qvl): \(SummaryDraftCopy.intelNotCheckedHere)"), "\(text)")
        #expect(!text.contains("Intel DCAP (dcap-qvl): FAILED"))
    }

    /// Through the TLS probe: inconclusive with the phone's line, never the certificate mismatch, and no send.
    @Test func theTLSProbeNeverBlamesTheNode() {
        let probe = TLSAttestationVerifier.withQuoteCheck(.verified, dcap: .notCheckedHere("x"))
        #expect(probe == .noSend(DCAPDraftCopy.notCheckedHere))
        #expect(!probe.isHardFailure && probe.uncheckedNoSend)
        let stuck = TLSAttestationVerifier.withQuoteCheck(.verified, dcap: .notCheckedHere("x", modulesNotLoaded: true))
        #expect(stuck == .noSend(NearAIVerifierDraftCopy.restart) && stuck.uncheckedNoSend)
        #expect(!TLSAttestationVerifier.withQuoteCheck(.verified, dcap: .unchecked("pcs")).uncheckedNoSend,
                "Intel's collateral outage still asks")
        let row = NoIntelQuoteEnclaveTests.summary(AttestationRecord.preview, dcap: nil)
        var withProbe = row
        withProbe.tlsAttestation = probe
        #expect(withProbe.tlsRow?.detail == DCAPDraftCopy.notCheckedHere)
    }

    /// Review round 8, I5: the TLS probe's no-send is its verdict's case, never its words. The same line as `.inconclusive`
    /// asks; reworded copy as `.noSend` still blocks.
    @Test func noSendIsDecidedByTypeNotText() {
        #expect(!TLSAttestation.inconclusive(DCAPDraftCopy.notCheckedHere).uncheckedNoSend)
        #expect(TLSAttestation.noSend("any words at all").uncheckedNoSend)
        #expect(!TLSAttestation.noSend("x").isHardFailure && TLSAttestation.noSend("x").isUnverified)
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.tlsAttestation = .noSend("reworded copy.")
            #expect(s.hardwareUncheckedAsks && s.sendPolicy == .block)
            #expect(!ChatViewModel().e2eeAsk(session: s).offersSend)
            s.tlsAttestation = .inconclusive(SNPReason.amdUnreachable)
            #expect(!s.hardwareUncheckedAsks && s.sendPolicy == .confirm, "an old line in the soft case no longer blocks")
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// The gate: held with no send and no "send anyway", soft (never the red tier), and the header names the phone.
    @Test func theSendIsHeldWithNoSendAnyway() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.dcapVerification?.model = .notCheckedHere("couldn't check this quote on this phone (deadlineExceeded)")
            #expect(s.attestationState == .degraded)
            #expect(!s.degradeIsHardFailure, "this phone failing is never evidence")
            #expect(s.hardwareUncheckedAsks)
            #expect(s.sendPolicy == .block)
            #expect(s.sendPolicyAfterConfirmations == .block)
            #expect(s.e2eeDegradedReason == DCAPDraftCopy.notCheckedHere)
            let ask = ChatViewModel().e2eeAsk(session: s)
            #expect(ask.choices == E2EESendChoice.retryOrDontSend && !ask.offersSend)
            #expect(ask.message == "\(DCAPDraftCopy.notCheckedHere) nothing is sent until the check finishes. retry to check again.")
            s.clearDerivedState(resetCounts: true)
        }
    }

    @Test func theTLSProbesLocalFailureHoldsTheSend() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.tlsAttestation = TLSAttestationVerifier.withQuoteCheck(.verified, dcap: .notCheckedHere("x"))
            #expect(!s.degradeIsHardFailure && s.hardwareUncheckedAsks && s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == DCAPDraftCopy.notCheckedHere)
            #expect(s.e2eeDegradedReason != "the model node's tls certificate doesn't match its attestation.")
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// L4: a DCAP answer every asker gave up on is cancelled, so a slow module call stops holding a place in the verifier queue.
    @Test func anAbandonedAnswerIsCancelled() async {
        let memo = DCAPMemo()
        let started = AsyncStream<Void>.makeStream()
        let asker = Task {
            await memo.outcome("aa") {
                started.continuation.yield()
                // A fake slow verifier: answers only when its call is cancelled.
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 10_000_000) }
                return .notCheckedHere("cancelled")
            }
        }
        var it = started.stream.makeAsyncIterator()
        _ = await it.next()
        let start = Date()
        asker.cancel()
        #expect(await asker.value == .notCheckedHere("cancelled"))
        #expect(Date().timeIntervalSince(start) < 2)
        // Forgotten: the next asker gets a fresh answer, not the cancelled one.
        #expect(await memo.outcome("aa") { upToDateQuote } == upToDateQuote)
    }

    @Test func anAnswerAnotherAskerStillWantsIsKept() async {
        let memo = DCAPMemo()
        let gate = AsyncStream<Void>.makeStream()
        let ask: @Sendable () async -> DCAPVerification = {
            var it = gate.stream.makeAsyncIterator()
            _ = await it.next()
            return Task.isCancelled ? .notCheckedHere("cancelled") : upToDateQuote
        }
        let leaver = Task { await memo.outcome("bb", ask) }
        let stayer = Task { await memo.outcome("bb", ask) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        leaver.cancel()
        try? await Task.sleep(nanoseconds: 100_000_000)
        gate.continuation.yield()
        #expect(await stayer.value == upToDateQuote)
    }
}
