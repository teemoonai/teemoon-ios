//
//  IncidentInformationalTests.swift
//  teemoonTests
//
//  the maintainer 2026-12-12 (teemoon-backlog #8): "the near.ai hack notification made the lock orange. i think the solution is
//  that the hack notice is inforrmational and shouldnt change to orange. the attestation lock and the title lock should
//  have same color". This reverses the 2026-11-26/27 "the lock is orange until the sheet is seen, and while an incident
//  is open" decisions (IncidentSheetTests, b253688a) and the 2026-12-09 "green after the notice is read" one: a near.ai
//  incident is the sheet, the card, the capsule, the divider and the chat filter, never the hero's or the lock's colour,
//  and never hides the verified starburst.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct IncidentInformationalTests {
    /// An open, everyday incident record, as ChatView reads it.
    static func openNotices() throws -> [IncidentNotice.Notice] {
        let n = IncidentNotice.all(previewIncidentAudit(open: true), now: Date())
        try #require(n.contains { $0.open && $0.everyday }, "precondition: the open preview incident warns everyday")
        return n
    }

    /// The colour functions take no incident (the parameters were deleted), so a clean verified attestation reads green
    /// on the hero and on the title lock while an open incident is published.
    @Test func anOpenIncidentLeavesAVerifiedHeroAndItsLockGreen() throws {
        _ = try Self.openNotices()
        let hero = TrustVerdict.heroSeverity(.ok, auditState: .reviewed)
        #expect(hero == .ok, "the trust page hero stays green: the incident is informational")
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: hero) == .green,
                "the title lock is the hero's colour, green")
    }

    @Test func anOpenIncidentWhileVerifyingStaysGrey() throws {
        _ = try Self.openNotices()
        #expect(TitleLockTint.of(chip: .verifying, state: .verifying, hero: .neutral) == .grey)
    }

    /// The same sealed session read with and without an open incident in the audit index: one hero, one lock.
    @Test func theIncidentChangesNeitherTheHeroNorTheLockOfASealedChat() throws {
        let store = previewStore()
        let s = previewSession(store: store)
        s.incidentFirstSeen = { _ in .distantPast }
        let withIncident = previewIncidentAudit(open: true)
        let none = AuditIndex(fixedIndex: AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                                           manifests: [:], measured: [], os: nil, verdicts: nil), loadedAt: Date())
        try #require(s.incidentNotices(audit: withIncident).contains { $0.open && $0.everyday },
                     "precondition: the sealed near.ai chat sees the open incident")
        let clean = TrustHero.severity(s, provider: store.activeProvider, audit: none, timedOut: false)
        let hero = TrustHero.severity(s, provider: store.activeProvider, audit: withIncident, timedOut: false)
        #expect(hero == clean, "an open incident leaves the hero as it is")
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: hero) == TitleLockTint.of(chip: .verified, state: .ok, hero: clean),
                "the title lock and the trust page hero keep one colour")
    }
}
