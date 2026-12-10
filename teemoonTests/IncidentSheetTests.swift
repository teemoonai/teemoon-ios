//
//  IncidentSheetTests.swift
//  teemoonTests
//
//  Ports android IncidentSheetTest (b253688a + e13abe87, the maintainer's pick "B + lock tweak", 2026-11-27 in pm). The band under
//  the chat title is gone; the first near.ai chat (sealed or plain) shows a half sheet once per incident record per
//  device, and the title lock is orange until it is seen, and after that only while an incident is open. Audit on
//  b253688a: every everyday record is read, not the first (a seen closed record sorting first hid an open one), and
//  "seen" is keyed on page|status|from|to, so a reopened or widened record shows again.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("The incident's one-time sheet and the lock")
struct IncidentSheetTests {
    static let now = IncidentNoticeTests.date("2026-11-26T12:00:00Z")
    static let page = IncidentNoticeTests.page
    /// One id per test: the tier cache is process-wide and the suites run in parallel.
    let kimi = "moonshotai/kimi-k3-\(UUID().uuidString.prefix(8).lowercased())"

    struct Read {
        let notices: [IncidentNotice.Notice]
        let sheet: IncidentNotice.Notice?
        let lockOrange: Bool
    }

    static func defaults() -> UserDefaults {
        let name = "IncidentSheetTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }
    static func seen() -> IncidentSheetSeen { IncidentSheetSeen(defaults: defaults()) }

    static func liveIncident() throws -> AuditIndex.Incident {
        try #require(try IncidentNoticeTests.index().incidents?.records[page])
    }
    static func audit() throws -> AuditIndex { AuditIndex(fixedIndex: try IncidentNoticeTests.index(), loadedAt: Date()) }
    static func with(_ i: AuditIndex.Incident) throws -> AuditIndex { try IncidentNoticeTests.audit([page: i]) }
    static func changed(_ i: AuditIndex.Incident, status: String? = nil, from: String? = nil, to: String?? = nil) -> AuditIndex.Incident {
        .init(status: status ?? i.status, summary: i.summary, scope: i.scope,
              window: .init(from: from ?? i.window.from, to: to ?? i.window.to), sources: i.sources)
    }
    /// The same incident still open: no end (the live shape of an ongoing record).
    static func openNoEnd() throws -> AuditIndex { try with(changed(try liveIncident(), status: "open", to: .some(nil))) }
    /// An open record that already names an end: still open (IncidentNotice.isOpen).
    static func openWithEnd() throws -> AuditIndex { try with(changed(try liveIncident(), status: "open")) }

    static func read(_ s: ConfidentialSession, _ audit: AuditIndex, _ seen: IncidentSheetSeen) -> Read {
        let n = s.incidentNotices(audit: audit)
        return Read(notices: n, sheet: IncidentSheetRule.sheet(n, seen: seen.isSeen),
                    lockOrange: TrustHero.incidentDemotes(n, seen: seen.isSeen))
    }

    /// A sealed near.ai chat, settled.
    func sealedSession(at: Date = Self.now) -> ConfidentialSession {
        let s = previewSession(store: previewStore())
        s.now = { at }
        s.incidentFirstSeen = { _ in .distantPast }   // first seen long ago: the window's own 30 days (kit 0.4.0)
        return s
    }
    func sealed(_ audit: AuditIndex, _ seen: IncidentSheetSeen, at: Date = Self.now) -> Read {
        let s = sealedSession(at: at)
        #expect(s.attestationState != .none)
        return Self.read(s, audit, seen)
    }

    func plainSession(_ provider: Provider) -> ConfidentialSession {
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let s = ConfidentialSession(providers: store, sealedModels: TierDowngradeTests.sealedModels())
        s.incidentFirstSeen = { _ in .distantPast }   // first seen long ago: the window's own 30 days (kit 0.4.0)
        s.attestationTask?.cancel()
        s.now = { Self.now }
        return s
    }
    /// A plain near.ai model (Kimi K3): nothing to attest, still on near.ai.
    func plain(_ audit: AuditIndex, _ seen: IncidentSheetSeen) -> Read {
        var p = Provider.nearAI
        p.model = kimi
        NearAIModelCatalog.recordTiers([kimi: .teeThirdParty])
        let s = plainSession(p)
        s.noConfidentialEndpoint = true
        #expect(s.attestationState == .none)
        return Self.read(s, audit, seen)
    }

    static func renamed(_ n: IncidentNotice.Notice, page: String) -> IncidentNotice.Notice {
        .init(page: page, incident: n.incident, dates: n.dates, summary: n.summary, url: n.url, level: n.level)
    }

    @Test func theSheetShowsOnceAndNeverAgainAcrossARestart() throws {
        let d = Self.defaults()
        let seen = IncidentSheetSeen(defaults: d)
        let first = try #require(sealed(try Self.audit(), seen).sheet, "the first near.ai chat after the update shows the sheet")
        #expect(first.page == Self.page)
        seen.markSeen(first)  // "got it", a swipe or an outside tap: every way out is the sheet's dismissal
        #expect(sealed(try Self.audit(), seen).sheet == nil, "closed, it doesn't come back")
        let relaunched = IncidentSheetSeen(defaults: d)
        #expect(sealed(try Self.audit(), relaunched).sheet == nil, "nor after a restart")
        #expect(plain(try Self.audit(), relaunched).sheet == nil, "nor on another near.ai chat")
        #expect(d.bool(forKey: IncidentSheetSeen.key(first)))
    }

    @Test func seenIsPerIncident() throws {
        let seen = Self.seen()
        let n = try #require(sealed(try Self.audit(), seen).sheet)
        seen.markSeen(Self.renamed(n, page: "incidents/some-other.md"))
        #expect(sealed(try Self.audit(), seen).sheet != nil, "another incident's close doesn't hide this one")
    }

    @Test func markSeenBumpsTheRevisionOnce() throws {
        let seen = Self.seen()
        let n = try #require(sealed(try Self.audit(), seen).sheet)
        seen.markSeen(n); seen.markSeen(n)
        #expect(seen.revision == 1)
    }

    @Test func itShowsOnAPlainNearAIChatAndASealedOneButNeverAnotherProvider() throws {
        let seen = Self.seen()
        #expect(plain(try Self.audit(), seen).sheet != nil, "a plain near.ai model (Kimi K3) gets the sheet")
        #expect(sealed(try Self.audit(), seen).sheet != nil, "a sealed near.ai model gets the sheet")
        for other in [Provider.fireworks, .openRouter, .nvidia] {
            let o = Self.read(plainSession(other), try Self.audit(), seen)
            #expect(o.sheet == nil, "\(other.name) never shows it")
            #expect(!o.lockOrange, "\(other.name)'s lock is never orange for it")
        }
    }

    @Test func aClosedIncidentsLockIsNormalOnceSeen() throws {
        let seen = Self.seen()
        let before = sealed(try Self.audit(), seen)
        #expect(before.lockOrange, "orange until the sheet is seen")
        #expect(plain(try Self.audit(), seen).lockOrange, "a plain chat's too")
        seen.markSeen(try #require(before.sheet))
        let after = sealed(try Self.audit(), seen)
        #expect(!after.lockOrange, "a closed incident, seen: the lock is normal again")
        #expect(after.notices.first(where: \.everyday) != nil, "the trust card stays")
        #expect(!plain(try Self.audit(), seen).lockOrange, "a plain chat's open lock is back to none")
    }

    @Test func anOpenIncidentsLockStaysOrangeBeforeAndAfterTheSheet() throws {
        for audit in [try Self.openNoEnd(), try Self.openWithEnd()] {
            let seen = Self.seen()
            #expect(sealed(audit, seen).lockOrange)
            #expect(plain(audit, seen).lockOrange)
            seen.markSeen(try #require(sealed(audit, seen).sheet))
            #expect(sealed(audit, seen).sheet == nil)
            #expect(sealed(audit, seen).lockOrange, "open: orange after the sheet too")
            #expect(plain(audit, seen).lockOrange, "open: a plain chat's too")
        }
    }

    @Test func theOpenTitleIsUsedWhileTheIncidentIsOpen() throws {
        let seen = Self.seen()
        #expect(IncidentSheetCopy.title(try #require(sealed(try Self.audit(), seen).sheet)) == "near.ai had a security incident, 6\u{2013}8 nov")
        #expect(IncidentSheetCopy.title(try #require(sealed(try Self.openNoEnd(), seen).sheet)) == "near.ai has a security incident that began 6 nov")
        #expect(IncidentSheetCopy.title(try #require(sealed(try Self.openWithEnd(), seen).sheet)) == "near.ai has a security incident that began 6 nov",
                "an open record with an end date is still open")
    }

    /// The existing everyday rule ends it (window.to + 30 days = 2026-12-08): no sheet and no orange after.
    @Test func itEndsWithTheEverydayPeriod() throws {
        let seen = Self.seen()
        let after = sealed(try Self.audit(), seen, at: IncidentNoticeTests.date("2026-12-10T00:00:00Z"))
        #expect(after.sheet == nil)
        #expect(!after.lockOrange)
        #expect(!after.notices.isEmpty, "the expert row still lists it")
    }

    // MARK: audit on b253688a (android e13abe87)

    static let closedPage = "incidents/2026-11-06-a-closed.md"
    static let openPage = "incidents/2026-11-20-b-open.md"
    static func two() throws -> AuditIndex {
        let i = try liveIncident()
        return try IncidentNoticeTests.audit([closedPage: i, openPage: changed(i, status: "open", from: "2026-11-20", to: .some(nil))])
    }

    /// A seen closed record that sorts first must not hide an unseen open one's sheet, nor the open one's orange lock.
    @Test func aSeenClosedRecordDoesNotHideAnOpenOne() throws {
        let seen = Self.seen()
        let first = sealed(try Self.two(), seen)
        #expect(first.notices.filter(\.everyday).count == 2, "both warn everyday")
        seen.markSeen(try #require(first.notices.first { $0.page == Self.closedPage }))
        let after = sealed(try Self.two(), seen)
        #expect(after.sheet?.page == Self.openPage, "the open record's sheet still shows")
        #expect(after.lockOrange, "the open record keeps the lock orange")
        seen.markSeen(try #require(after.sheet))
        let both = sealed(try Self.two(), seen)
        #expect(both.sheet == nil)
        #expect(both.lockOrange, "open, seen: still orange")
    }

    @Test func anOpenRecordsSheetComesFirst() throws {
        #expect(sealed(try Self.two(), Self.seen()).sheet?.page == Self.openPage)
    }

    /// The same page reopened, or with a wider window, shows the sheet again.
    @Test func aMateriallyChangedRecordShowsAgain() throws {
        let seen = Self.seen()
        seen.markSeen(try #require(sealed(try Self.audit(), seen).sheet))
        #expect(sealed(try Self.audit(), seen).sheet == nil)
        #expect(sealed(try Self.openWithEnd(), seen).sheet?.page == Self.page, "closed → open on the same page: shown again")
        let wider = try Self.with(Self.changed(try Self.liveIncident(), from: "2026-11-05"))
        #expect(sealed(wider, seen).sheet?.page == Self.page, "a wider window: shown again")
    }

    /// The key shape android writes, so the two apps reason about "seen" the same way.
    @Test func theKeyIsTheRecordAsItWas() throws {
        let n = try #require(sealed(try Self.audit(), Self.seen()).sheet)
        #expect(IncidentSheetSeen.key(n) == "incidentSheetSeen.\(Self.page)|closed|2026-11-06|2026-11-08")
        let open = try #require(sealed(try Self.openNoEnd(), Self.seen()).sheet)
        #expect(IncidentSheetSeen.key(open) == "incidentSheetSeen.\(Self.page)|open|2026-11-06|")
    }
}
