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

    /// Orange for a COMPROMISABLE review and while an incident warns everyday (an open one always does); a failure stays red.
    @Test func theHeroTintPerState() {
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewedWithCaveat, incidentEveryday: false) == .advisory, "COMPROMISABLE")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .leaks, incidentEveryday: false) == .advisory, "LEAKS")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewed, incidentEveryday: true) == .advisory, "an incident in its everyday period")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewed, incidentEveryday: false) == .ok, "clean")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .incomplete, incidentEveryday: false) == .ok)
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewed, provenanceUnchecked: true, incidentEveryday: false) == .advisory,
                "iOS's unchecked-code rule stays")
        #expect(TrustVerdict.heroSeverity(.failed, auditState: .reviewedWithCaveat, incidentEveryday: true) == .failed, "a failure stays red")
        #expect(TrustVerdict.heroSeverity(.neutral, auditState: nil, incidentEveryday: true) == .neutral)
    }

    /// An open incident is everyday by construction, so its shield is orange whatever its age.
    @Test func anOpenIncidentTintsTheHero() {
        let open = AuditIndex.Incident(status: "open", summary: nil, scope: [.init(kind: "provider", id: "nearai")],
                                       window: .init(from: "2026-11-20", to: nil), sources: nil)
        let now = ISO8601DateFormatter().date(from: "2027-06-01T00:00:00Z")!
        let everyday = IncidentWarning.level(of: open, now: now) == .everyday
        #expect(TrustVerdict.heroSeverity(.ok, auditState: .reviewed, incidentEveryday: everyday) == .advisory)
    }

    /// Wording go (pm 2026-12-06, "Add it", features/incident-exposure-filter.md): the sealed step names v3 only when the
    /// chat's last sealed send used v3 (the expert line's condition); a v2 or unknown send reads as before.
    /// Wording go (the maintainer in pm, 2026-12-06, pm 905f2da features/1.1.2-plan.md): the step names the version
    /// actually sent, "…using near.ai's encryption (v<N>).", with no "latest"; nothing when no version is known.
    @Test func theSealedStepNamesTheVersionSent() throws {
        let base = "before anything leaves your phone it's locked to GLM-5.1's enclave key."
        for version in ["3", "4", "2"] {
            let step = try #require(TrustVerdict.make(Self.input { $0.sealedE2EEVersion = version }).everydayLadder.first { $0.id == "sealed" })
            #expect(step.detail.hasPrefix("before anything leaves your phone it's locked to GLM-5.1's enclave key using near.ai's encryption (v\(version)). near.ai's key service decides"), "\(version): \(step.detail)")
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
