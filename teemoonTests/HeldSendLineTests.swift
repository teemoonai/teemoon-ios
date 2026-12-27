//
//  HeldSendLineTests.swift
//  teemoonTests
//
//  1.2.2 (the maintainer's call, 2026-12-17; the wording is a DRAFT pending final words): the paused sheet's last sentence
//  promises a confirmation only where the send ask offers a way to send. Earlier rounds fixed the line for AMD's
//  key server alone (NoIntelQuoteEnclaveTests.amdUnreachableSheetPromisesNoConfirmation); the list-failed hold, the
//  read-node-unreached hold, a rejected key and the plain unavailable ask still read "nothing is sent without your
//  confirmation" over an ask whose only buttons were retry (or fix key) and don't send.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("The paused sheet's last sentence follows the ask")
struct HeldSendLineTests {
    static let held = "nothing is sent yet."
    static let confirm = "nothing is sent without your confirmation."

    private static func hero(_ s: ConfidentialSession) -> TrustVerdict {
        s.trustVerdict(summary: TrustHero.summary(s, provider: nil, timedOut: false), audit: (.reviewed, nil),
                       providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
    }

    /// The ask as the composer draws it, the hero as the trust page draws it.
    private static func expectHeld(_ s: ConfidentialSession, cause: String, _ name: String) {
        let ask = ChatViewModel().e2eeAsk(session: s)
        #expect(!ask.choices.contains(.sendAnyway) && !ask.choices.contains(.sendSealedUnconfirmed),
                "\(name): precondition, the ask offers no send: \(ask.choices.map(\.label))")
        #expect(s.sendPolicy != .allow && !s.degradeIsHardFailure, "\(name): precondition, a soft hold")
        let v = hero(s)
        #expect(v.heroTitle == "sending blocked", "\(name): \(v.heroTitle)")
        #expect(v.heroSubtitle == "\(held) \(cause)", "\(name): \(v.heroSubtitle)")
    }

    private static func expectConfirm(_ s: ConfidentialSession, _ name: String) {
        let ask = ChatViewModel().e2eeAsk(session: s)
        #expect(ask.choices.contains(.sendSealedUnconfirmed), "\(name): precondition, the ask offers a send: \(ask.choices.map(\.label))")
        #expect(s.sendPolicy == .confirm, "\(name): precondition, the gate asks")
        let v = hero(s)
        #expect(v.heroTitle == "sending paused", "\(name): \(v.heroTitle)")
        #expect(v.heroSubtitle.hasPrefix("\(confirm) "), "\(name): \(v.heroSubtitle)")
    }

    // MARK: states whose ask offers no send

    @Test func aFailedEnclaveListIsHeldUntilTheCheckFinishes() {
        let s = EnclaveListAskTests.session(nil, listFailed: true)
        #expect(s.enclaveListFailedAsks)
        Self.expectHeld(s, cause: ListedEnclaveReason.listFailed, "list failed")
    }

    @Test func aReadNodeThatNeverAnsweredIsHeldUntilTheCheckFinishes() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            var record = try #require(s.attestation)
            record.gpuNodeReportJSON = nil
            record.gpuIntelQuote = nil
            record.gpuLegFailure = .unreachable
            s.attestation = record
            s.trustScope = nil
            #expect(s.readNodeUnreachedAsks)
            Self.expectHeld(s, cause: try #require(VerifyFailure.draft(.nearUnreachable)), "read node unreached")
            s.clearDerivedState(resetCounts: true)
        }
    }

    @Test func aRejectedKeyOnTheRecordIsHeldUntilTheCheckFinishes() {
        let s = EnclaveListAskTests.session(nil, listFailed: true)
        s.attestation?.keyRejected = true
        #expect(s.keyRejectedAsks)
        Self.expectHeld(s, cause: KeyRejectedCopy.reason, "key rejected, record")
    }

    @Test func aRejectedKeyWithNoRecordIsHeldUntilTheCheckFinishes() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.attestation = nil
            s.attestationFetchFailed = true
            s.attestationKeyRejected = true
            #expect(s.keyRejectedAsks)
            Self.expectHeld(s, cause: KeyRejectedCopy.reason, "key rejected, no record")
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// The plain unavailable ask: no record came, so there is no key to seal to and nothing to confirm.
    @Test func noRecordIsHeldUntilTheCheckFinishes() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.attestation = nil
            s.attestationFetchFailed = true
            #expect(ChatViewModel().e2eeAsk(session: s).title == E2EESendChoice.unavailableTitle)
            Self.expectHeld(s, cause: try #require(VerifyFailure.draft(.nearUnreachable)), "no record")
            s.clearDerivedState(resetCounts: true)
        }
    }

    // MARK: states whose ask offers a send keep their line

    @Test func aCheckIntelCouldntRunStillAsksForAConfirmation() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.dcapVerification?.model = .unchecked("collateral: pcs unreachable")
            Self.expectConfirm(s, "intel couldn't check")
            s.clearDerivedState(resetCounts: true)
        }
    }

    @Test func noGatewayEvidenceStillAsksForAConfirmation() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            s.attestation?.gatewayTLS = nil
            #expect(s.e2eeAskGatewayUnchecked != nil)
            Self.expectConfirm(s, "no gateway evidence")
            s.clearDerivedState(resetCounts: true)
        }
    }

    // MARK: the rule

    /// Every list of buttons the gate can show, and whether one of them sends.
    @Test func onlySendAnywayAndSendWithoutEncryptionSend() {
        typealias C = E2EESendChoice
        func offers(_ choices: [C]) -> Bool { E2EEAsk(title: "", message: "", choices: choices).offersSend }
        #expect(!offers(C.retryOrDontSend) && !offers(C.listFailed) && !offers(C.keyRejected) && !offers(C.cannotRecheck))
        #expect(offers(C.stillChecking) && offers(C.tierUnchecked) && offers([.sendAnyway, .dontSend]))
    }

    /// The pure rule, for every soft ask `E2EEAsk.make` can build: the hero's last sentence is the held one exactly
    /// when the ask offers no send. A hard block never reads either line.
    @Test func theLastSentenceFollowsTheAskForEverySoftAsk() {
        struct Case { let name: String; let ask: E2EEAsk }
        func make(_ name: String, pending: Bool = false, sealed: Bool = false, deadline: Bool = false, list: Bool = false,
                  key: Bool = false, node: Bool = false, amd: Bool = false) -> Case {
            Case(name: name, ask: E2EEAsk.make(hardFailure: false, pendingAsk: pending ? .hardware : nil, softButSealed: sealed,
                                              cause: "the cause.", deadlinePassed: deadline, enclaveListFailed: list,
                                              keyRejected: key, readNodeUnreached: node, hardwareUnchecked: amd))
        }
        let cases = [make("keyRejected", key: true), make("listFailed", list: true), make("readNodeUnreached", node: true),
                     make("amdUnreached", amd: true), make("unavailable"),
                     make("tierUnchecked", sealed: true, deadline: true), make("stillChecking", sealed: true),
                     make("stillCheckingPending", pending: true)]
        let noSend = Set(["keyRejected", "listFailed", "readNodeUnreached", "amdUnreached", "unavailable"])
        for c in cases {
            #expect(c.ask.offersSend == !noSend.contains(c.name), "\(c.name): \(c.ask.choices.map(\.label))")
            let v = TrustVerdict.make(.init(attestationState: .degraded, requiresConfirmation: true, modelName: "m",
                                            e2eeDegradedReason: "the cause.", heldUntilChecked: !c.ask.offersSend))
            #expect(v.heroSubtitle == "\(c.ask.offersSend ? Self.confirm : Self.held) the cause.", "\(c.name): \(v.heroSubtitle)")
        }
        let blocked = TrustVerdict.make(.init(attestationState: .degraded, requiresConfirmation: true, degradeIsHardFailure: true,
                                              modelName: "m", e2eeDegradedReason: "the cause.", heldUntilChecked: true))
        #expect(!blocked.heroSubtitle.contains(Self.held) && !blocked.heroSubtitle.contains(Self.confirm))
    }
}
