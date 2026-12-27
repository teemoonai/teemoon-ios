//
//  ComposeManagerNotCheckedHereTests.swift
//  teemoonTests
//
//  protects: a compose-manager quote this phone could not check (near.ai's dcap module hit its deadline, trapped, ran
//  out of memory, or did not load) holds the send with no "send anyway", as the record's own quotes do. Review round 8,
//  M1: only the trust scope checks that quote, so `dcapVerification` never saw it; `TrustScope.hardware` read it as
//  `.unchecked`, the binding soft-degraded, and the ask offered "send anyway" under Intel's "service unreachable" line.
//  Before round 5 the same failure was `.failed` (a hard break), so that was block → confirm. A hostile node can steer
//  into it with an oversized quote. Formal: TeemoonTrust.tla `CMLocalFailureNeverSends`. Wording is a draft.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("A compose-manager quote this phone could not check: no send, no send anyway")
struct ComposeManagerNotCheckedHereTests {
    private static let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")

    private func scope(_ f: ActionLogBindingTests.Fixture, cm: DCAPVerification) async throws -> TrustScope {
        let bytes = try JSONSerialization.data(withJSONObject: f.report)
        return try #require(await TrustScope.checkBound(
            reportJSON: bytes, nodeQuoteHex: f.report["intel_quote"] as? String,
            nonceHex: f.expected["request_nonce_sent"] as? String, dcap: { _ in cm }, nodeDCAP: Self.ok))
    }

    /// The live report with only the compose manager's quote failing locally: the scope keeps the verdict.
    @Test(arguments: [false, true])
    func theScopeCarriesTheLocalFailure(_ modulesNotLoaded: Bool) async throws {
        guard let f = try ActionLogBindingTests.fixture() else { return }
        let cm = DCAPVerification.notCheckedHere("couldn't check this quote on this phone (inputTooLarge)", modulesNotLoaded: modulesNotLoaded)
        let s = try await scope(f, cm: cm)
        #expect(s.binding == .unchecked && !s.hardBreak, "never evidence")
        #expect(s.composeManagerNotCheckedHere == cm)
        #expect(TrustScope.notCheckedHere(read: s, listed: nil))
        #expect(TrustScope.notCheckedHereLine(read: s, listed: nil)
                == (modulesNotLoaded ? NearAIVerifierDraftCopy.restart : DCAPDraftCopy.composeManagerNotCheckedHere))
    }

    /// Intel's collateral outage on the same quote still asks: only this phone's failure is no send.
    @Test func anOutageIsNotNotCheckedHere() async throws {
        guard let f = try ActionLogBindingTests.fixture() else { return }
        let s = try await scope(f, cm: .unchecked("collateral: timed out"))
        #expect(s.binding == .unchecked && s.composeManagerNotCheckedHere == nil)
        #expect(!TrustScope.notCheckedHere(read: s, listed: nil))
    }

    private static func session(read: TrustScope?, listed: [TrustScope]? = nil) -> ConfidentialSession {
        let s = NoVerifiedClaimTests.healthy()
        s.trustScope = read
        if let listed { s.listedTrustScopes = listed }
        return s
    }

    private static let cmFailed = TrustScope(binding: .unchecked, boot: .matches,
                                             composeManagerNotCheckedHere: .notCheckedHere("couldn't check this quote on this phone (trap)"))

    /// The gate with every other quote verified: block, no send anyway, and the compose manager's line, never Intel's
    /// "service unreachable".
    @Test func theReadScopeBlocksWithItsOwnLine() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(read: Self.cmFailed)
            #expect(s.dcapVerification?.hasNotCheckedHere != true, "the record's own quotes are fine")
            #expect(s.attestationState == .degraded && !s.degradeIsHardFailure)
            #expect(s.hardwareUncheckedAsks)
            #expect(s.sendPolicy == .block && s.sendPolicyAfterConfirmations == .block)
            #expect(s.e2eeDegradedReason == DCAPDraftCopy.composeManagerNotCheckedHere)
            let ask = ChatViewModel().e2eeAsk(session: s)
            #expect(ask.choices == E2EESendChoice.retryOrDontSend && !ask.offersSend)
            #expect(ask.message == "\(DCAPDraftCopy.composeManagerNotCheckedHere) nothing is sent until the check finishes. retry to check again.")
            #expect(!ask.message.contains("unreachable"))
            s.clearDerivedState(resetCounts: true)
        }
    }

    @Test func aListedScopeBlocksWithTheListedLine() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(read: TrustScope(binding: .bound, boot: .matches), listed: [TrustScope(binding: .bound, boot: .matches), Self.cmFailed])
            #expect(s.sendPolicy == .block)
            #expect(!ChatViewModel().e2eeAsk(session: s).offersSend)
            #expect(s.e2eeDegradedReason == DCAPDraftCopy.listedComposeManagerNotCheckedHere)
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// The control: the same binding from Intel's outage keeps its confirm, so the fix is scoped to this phone.
    @Test func anOutageStillConfirms() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(read: TrustScope(binding: .unchecked, boot: .matches))
            #expect(!s.hardwareUncheckedAsks)
            #expect(s.sendPolicy == .confirm)
            s.clearDerivedState(resetCounts: true)
        }
    }

    @Test func theLinesNameThePhoneAndBlameNobody() {
        for line in [DCAPDraftCopy.composeManagerNotCheckedHere, DCAPDraftCopy.listedComposeManagerNotCheckedHere] {
            #expect(line.contains("on this phone"))
            for blame in ["unreachable", "failed", "tamper", "intel's", "doesn't match"] { #expect(!line.contains(blame), "\(line): \(blame)") }
        }
    }
}
