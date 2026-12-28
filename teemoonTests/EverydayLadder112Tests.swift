//
//  EverydayLadder112Tests.swift
//  teemoonTests
//
//  Ports android EverydayLadder112Test (1B): the everyday chain without the running-code comparison, the one slot
//  under it, and the hero shield's tint per state (ExpertPresentationTest.theHeroTintPerState).
//

import Foundation
import Testing
@testable import teemoon

struct EverydayLadder112Tests {
    static func input(_ mutate: (inout TrustVerdict.Input) -> Void = { _ in }) -> TrustVerdict.Input {
        var i = TrustVerdict.Input(attestationState: .ok, modelName: "GLM-5.1", e2eeKeyBound: true, listedEnclaves: .checked,
                                   provenanceState: .done, responseSigState: .done, hasSigningAddress: true, auditState: .reviewed,
                                   deviceBoundary: "your phone", deviceSubject: "your phone")
        mutate(&i)
        return i
    }

    /// The running-code comparison leaves the everyday chain: message → sealed → signed, and the pointer in the slot.
    @Test func theLadderIsMessageSealedSigned() throws {
        let v = TrustVerdict.make(Self.input())
        #expect(v.everydayLadder.map(\.id) == ["msg", "sealed", "signed"])
        let foot = try #require(v.everydayFoot)
        #expect(foot.id == "pointer")
        #expect(foot.status == .info)
        #expect(foot.title == EverydayPointerCopy.title)
        #expect(foot.detail == EverydayPointerCopy.detail)
        #expect(foot.jumpTitle == "see the proof")
        #expect(foot.jumpAtEveryday)
        #expect(v.everydayClaims.map(\.id) == ["msg", "sealed", "identity", "audit", "signed"], "the full claim list is unchanged")
    }

    /// protects: "replies are signed by …" reads as passed only once a reply's signature was verified (2026-12-27). Before that the
    /// step is grey, in the words for a check that hasn't run; a mismatch is red; and only the step changes: not the chip, the
    /// policy or what the lock reads.
    @Test func theSignedStepPassesOnlyAfterASignatureWasVerified() throws {
        func signed(_ state: StepState?, _ attestation: AttestationState = .ok) throws -> (step: TrustClaim, verdict: TrustVerdict) {
            let v = TrustVerdict.make(Self.input { $0.responseSigState = state; $0.attestationState = attestation; $0.everyCheckPassed = true })
            return (try #require(v.everydayLadder.first { $0.id == "signed" }), v)
        }
        let verified = try signed(.done)
        #expect(verified.step.status == .ok && verified.step.title == "replies are signed by GLM-5.1")
        #expect(verified.verdict.isOk)
        let words: [(StepState?, String)] = [(nil, "no signed responses yet"), (.pending, "waiting for a signed response…"),
                                             (.unchecked, "waiting for a signed response…"), (.live, "waiting for a signed response…")]
        for (state, detail) in words {
            let none = try signed(state)
            #expect(none.step.status == .notChecked && none.step.title == "signed replies" && none.step.detail == detail)
            #expect(none.verdict.isOk && none.verdict.chipMode == verified.verdict.chipMode && none.verdict.sendPolicy == verified.verdict.sendPolicy)
            #expect(none.verdict.heroTitle == verified.verdict.heroTitle && none.verdict.chainHalted == verified.verdict.chainHalted)
        }
        #expect(try signed(.stuck).step.status == .fail)
        #expect(try signed(nil, .verifying).step.status == .pending)
    }

    /// protects: both views read the open chat's own replies (2026-12-27): green only when each of them was verified. A new chat is grey
    /// whatever another chat's replies were, one unfetched signature makes the chat grey, and the lock reads none of it.
    @Test @MainActor func theSignedStepIsTheOpenChatsOwn() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            defer { s.clearDerivedState(resetCounts: true) }
            let place = ConfidentialSession.TurnPlace(try #require(s.activeProvider)), verified = ResponseVerification.verified(.init(signingAddress: "0xA"))
            let chat = UUID(), other = UUID(), rows = (0..<4).map { _ in UUID() }, g = (1...4).map { ReplyGeneration($0) }
            var locks: Set<Bool> = []
            @MainActor func step(_ detail: String?, _ line: Comment) throws {
                let page = NoVerifiedClaimTests.surface("signed", s)
                let nodes = s.expertChain(page.summary, verdict: page.verdict, errors: s.expertErrors(page.summary, groupDrawn: true))
                let expert = try #require(nodes.first { $0.id == "signed" }), everyday = try #require(page.verdict.everydayLadder.first { $0.id == "signed" })
                #expect(expert.status == (detail == nil ? .ok : .notChecked) && expert.detail == detail ?? KeyCustodyCopy.replySignedExpert, line)
                #expect(everyday.status == (detail == nil ? .ok : .notChecked) && (detail == nil || everyday.detail == detail), line)
                locks.insert(page.verdict.isOk)
            }
            let none = "no signed responses yet", waiting = "waiting for a signed response…"
            s.openChat = chat
            try step(none, "a new chat")
            s.replyEnded(g[0], row: rows[0], at: place, in: chat, rows: [rows[0]])
            try step(waiting, "its signature isn't fetched yet")
            s.recordVerification(verified)
            s.signatureAnswered(verified, for: g[0], at: place, in: chat)
            try step(nil, "verified")
            s.openChat = other
            try step(none, "another chat, with the session's count at one")
            s.openChat = nil
            try step(none, "no chat open")
            s.openChat = chat
            s.replyEnded(g[1], row: rows[1], at: place, in: chat, rows: [rows[0], rows[1]])
            s.signatureAnswered(.unverified(.signatureUnavailable), for: g[1], at: place, in: chat)
            try step(waiting, "one of two has none")
            s.signatureAnswered(.unverified(.gatewayTrustOnly(signingAddress: "0xB")), for: g[1], at: place, in: chat)
            try step(waiting, "the gateway's is none")
            // The reply without a signature is retried: its row goes. The verdict may come before the turn's end.
            s.signatureAnswered(verified, for: g[2], at: place, in: chat)
            try step(waiting, "the new one is not in the chat yet")
            s.replyEnded(g[2], row: rows[2], at: place, in: chat, rows: [rows[0], rows[2]])
            try step(nil, "every reply of the chat is verified")
            let elsewhere = ConfidentialSession.TurnPlace(.openRouter)
            s.replyEnded(g[3], row: rows[3], at: elsewhere, in: other, rows: [rows[3]])
            s.signatureAnswered(verified, for: g[3], at: elsewhere, in: other)
            s.openChat = other
            try step(none, "a reply of another model says nothing about this one's")
            #expect(locks.count == 1, "the lock doesn't read the step")
        }
    }

    /// Every review state but a warning is expert information.
    @Test func onlyAWarningReviewReachesTheEverydayRung() throws {
        for state in [EverydayAuditState.reviewed, .incomplete, nil] {
            #expect(TrustVerdict.make(Self.input { $0.auditState = state }).everydayFoot?.id == "pointer")
        }
        let leaks = try #require(TrustVerdict.make(Self.input { $0.auditState = .leaks; $0.leaksExposure = "every prompt is logged." }).everydayFoot)
        #expect(leaks.id == "audit")
        #expect(leaks.status == .alert)
        #expect(leaks.title == "every prompt is logged.")
        let caveat = try #require(TrustVerdict.make(Self.input { $0.auditState = .reviewedWithCaveat }).everydayFoot)
        #expect(caveat.id == "audit")
        #expect(caveat.status == .alert, "COMPROMISABLE warns in the slot (the maintainer 'Keep it', 2026-11-24)")
        #expect(TrustVerdict.make(Self.input { $0.auditState = .reviewedWithCaveat }).everydayClaims.first { $0.id == "audit" }?.status == .info,
                "beside the chain it stays info")
    }

    /// A failed code check is never information: its red step stays (fail loud).
    @Test func aFailedCodeCheckStays() {
        let v = TrustVerdict.make(Self.input { $0.provenanceState = .stuck; $0.provenanceDetail = "digest mismatch" })
        #expect(v.everydayLadder.map(\.id) == ["msg", "sealed", "identity", "signed"])
        #expect(v.everydayLadder.first { $0.id == "identity" }?.status == .fail)
        for st in [StepState.unchecked, .pending, .done] {
            #expect(TrustVerdict.make(Self.input { $0.provenanceState = st }).everydayLadder.map(\.id) == ["msg", "sealed", "signed"], "\(st)")
        }
    }

    @Test func theSlotsOrder() {
        #expect(TrustVerdict.make(Self.input()).everydayFoot?.id == "pointer")
        #expect(TrustVerdict.make(Self.input { $0.auditState = .leaks }).everydayFoot?.id == "audit")
        #expect(TrustVerdict.make(Self.input { $0.auditState = .reviewedWithCaveat }).everydayFoot?.id == "audit")
    }

    @Test func nothingToAttestNoSlot() {
        #expect(TrustVerdict.make(Self.input { $0.attestationState = .none }).everydayFoot == nil)
        #expect(TrustVerdict.make(Self.input { $0.attestationState = .none; $0.isLocal = true }).everydayFoot == nil)
        #expect(TrustVerdict.make(Self.input { $0.isSelfHosted = true }).everydayFoot == nil)
    }

    /// Orange for a COMPROMISABLE or LEAKS review; a failure stays red. An incident is no input (the maintainer 2026-12-12,
    /// : "the hack notice is inforrmational"; IncidentInformationalTests).
    @Test func theHeroTintPerState() {
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewedWithCaveat) == .advisory, "COMPROMISABLE")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .leaks) == .advisory, "LEAKS")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewed) == .ok, "clean")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .incomplete) == .ok)
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewed, provenanceUnchecked: true) == .advisory,
                "iOS's unchecked-code rule stays")
        #expect(TrustVerdict.heroSeverity(.failed, auditState: .reviewedWithCaveat) == .failed, "a failure stays red")
        #expect(TrustVerdict.heroSeverity(.neutral, auditState: nil) == .neutral)
    }

    /// An open incident is everyday by construction (its card and filter stay), whatever its age; it no longer tints the
    /// hero (the maintainer 2026-12-12).
    @Test func anOpenIncidentIsEverydayWhateverItsAge() {
        let open = AuditIndex.Incident(status: "open", summary: nil, scope: [.init(kind: "provider", id: "nearai")],
                                       window: .init(from: "2026-11-20", to: nil), sources: nil)
        let now = ISO8601DateFormatter().date(from: "2027-06-01T00:00:00Z")!
        #expect(IncidentWarning.level(of: open, now: now) == .everyday)
    }

    /// Wording go (2026-12-06, "Add it", features/incident-exposure-filter.md): the sealed step names v3 only when the
    /// chat's last sealed send used v3 (the expert line's condition); a v2 or unknown send reads as before.
    /// Wording go (the maintainer in 2026-12-06, review 905f2da features/1.1.2-plan.md): the step names the version
    /// actually sent, "…using near.ai's encryption (v<N>).", with no "latest"; nothing when no version is known.
    @Test func theSealedStepNamesTheVersionSent() throws {
        let base = "your phone locks each message to GLM-5.1's key before sending it."
        for version in ["3", "4", "2"] {
            let step = try #require(TrustVerdict.make(Self.input { $0.sealedE2EEVersion = version }).everydayLadder.first { $0.id == "sealed" })
            #expect(step.detail.hasPrefix("your phone locks each message to GLM-5.1's key using near.ai's encryption (v\(version)) before sending it."), "\(version): \(step.detail)")
            #expect(!step.detail.contains("latest"))
        }
        for version in [nil, "", "x"] as [String?] {
            let other = try #require(TrustVerdict.make(Self.input { $0.sealedE2EEVersion = version }).everydayLadder.first { $0.id == "sealed" })
            #expect(other.detail.hasPrefix(base), "\(String(describing: version)): \(other.detail)")
            #expect(!other.detail.contains("encryption ("), "\(String(describing: version)): \(other.detail)")
        }
    }

    /// The screens' input carries the session's last sealed version.
    @Test @MainActor func theSessionsLastSealedVersionReachesTheVerdict() {
        let s = ConfidentialSession(providers: ProviderStore(inMemory: true))
        let summary = NoVerifiedClaimTests.surface("v3", s).summary
        func input() -> TrustVerdict.Input {
            s.trustVerdictInput(summary: summary, audit: (.reviewed, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
        }
        #expect(input().sealedE2EEVersion == nil)
        s.recordRequestOutcome(debugInfo: LastRequestDebugInfo(providerName: "p", url: nil, requestHeaders: ["X-Encryption-Version": "3"],
            requestBodyJSON: nil, responseBody: nil, toolCalls: [], threadID: UUID(), totalDuration: nil, timeToFirstToken: nil,
            outputTokens: nil, isE2EEActive: true), error: nil)
        #expect(input().sealedE2EEVersion == "3")
    }
}
