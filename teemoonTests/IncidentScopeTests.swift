//
//  IncidentScopeTests.swift
//  teemoonTests
//
//  Ports android IncidentScopeTest (ef607b20, the maintainer 2026-11-27: "it doesn't appear when model is near kimi k3").
//  The 6–8 november record is scoped provider:nearai, so a plain near.ai chat (an attested-3p model such as Kimi K3, with
//  no confidential endpoint, AttestationState .none) is in it as much as a sealed one. ChatView gated the band on
//  `attestationState != .none` and the trust sheet's none view had no card, so neither showed. Both read
//  `everydayIncident` now; this pins the decision, not the pixels.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Incident scope reaches every near.ai chat")
struct IncidentScopeTests {

    /// One id per test: the tier cache is process-wide and the suites run in parallel.
    let kimi = "moonshotai/kimi-k3-\(UUID().uuidString.prefix(8).lowercased())"
    static let now = IncidentNoticeTests.date("2026-11-26T12:00:00Z")

    static func audit() throws -> AuditIndex {
        AuditIndex(fixedIndex: try IncidentNoticeTests.index(), loadedAt: Date())
    }

    /// A chat on `provider` with nothing attested.
    func plain(_ provider: Provider) -> ConfidentialSession {
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let s = ConfidentialSession(providers: store, sealedModels: TierDowngradeTests.sealedModels())
        s.attestationTask?.cancel()
        s.now = { Self.now }
        return s
    }

    func kimiOnNear() -> ConfidentialSession {
        var p = Provider.nearAI
        p.model = kimi
        NearAIModelCatalog.recordTiers([kimi: .teeThirdParty])
        let s = plain(p)
        s.noConfidentialEndpoint = true
        return s
    }

    @Test func aPlainNearChatWarnsToo() throws {
        let s = kimiOnNear()
        #expect(s.attestationState == .none, "kimi k3 on near.ai has nothing to attest")
        let n = try #require(s.everydayIncident(audit: try Self.audit()), "provider:nearai covers kimi k3: the sheet and the card")
        #expect(n.page == IncidentNoticeTests.page)
        #expect(n.summary == IncidentNoticeTests.summary)
    }

    /// Android's rule: a plain chat's path and images are never read for it, so an earlier sealed model's path can't rule
    /// out an image-scoped record (it falls toward the warning, as on any unresolved path).
    @Test func aPlainNearChatIgnoresAnEarlierModelsPath() throws {
        let s = kimiOnNear()
        let other = ProvenanceService.ImageRef(image: "nearaidev/other", digest: String(repeating: "b", count: 64))
        s.trustScope = TrustScope(binding: .bound, boot: .absent,
                                  chatPath: .path([ChatPath.Hop(service: "glm", source: .init(commit: "c", file: "f", fileSHA256: "0"), image: other)]))
        let imageScoped = AuditIndex.Incident(
            status: "open", summary: "s",
            scope: [.init(kind: "provider", id: "nearai"), .init(kind: "image", id: "nearaidev/sglang@sha256:" + String(repeating: "a", count: 64))],
            window: .init(from: "2026-11-20", to: nil), sources: nil)
        let n = try #require(s.everydayIncident(audit: try IncidentNoticeTests.audit(["incidents/img.md": imageScoped])))
        #expect(n.page == "incidents/img.md")
    }

    @Test func anotherProviderDoesNot() throws {
        let s = plain(.fireworks)
        #expect(s.attestationState == .none)
        #expect(s.everydayIncident(audit: try Self.audit()) == nil)
        #expect(s.incidentNotices(audit: try Self.audit()).isEmpty)
    }
}
