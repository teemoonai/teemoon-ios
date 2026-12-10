//
//  IncidentNoticeTests.swift
//  teemoonTests
//
//  Ports android IncidentNoticeTest (1.1.2 trust UI, 3A / Q1): the summary verbatim, its page, the level, an open
//  incident on every view, and the new wording under the exposure guard.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct IncidentNoticeTests {
    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    static let page = "incidents/2026-11-06-nearai-sglang.md"
    static let summary = "Between 6 and 8 November 2026, an attacker ran code inside one near.ai server through a flaw in its SGLang engine and could see requests in progress there, encrypted ones included; near.ai says it is fixed."

    static func index() throws -> AuditIndex.Index {
        try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
    }
    static func incident(_ status: String, _ from: String, _ to: String?, summary: String? = "s") -> AuditIndex.Incident {
        .init(status: status, summary: summary, scope: [.init(kind: "provider", id: "nearai")], window: .init(from: from, to: to), sources: nil)
    }
    static func audit(_ records: [String: AuditIndex.Incident]) throws -> AuditIndex {
        var index = try index()
        index.incidents = .init(records: records)
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }
    static func shown(_ a: AuditIndex, _ now: String) -> [IncidentNotice.Notice] {
        // first seen long ago: the window's own 30 days (kit incidentwarning 0.4.0)
        IncidentNotice.shown(IncidentWarning.evaluate(audit: a, provider: .nearAI, chatPath: nil, knownImages: nil, now: date(now),
                                                      firstSeen: { _ in .distantPast }),
                             now: date(now), firstSeen: { _ in .distantPast })
    }

    @Test func theLiveIncidentIsShownVerbatimWithItsPage() throws {
        let n = try #require(Self.shown(AuditIndex(fixedIndex: try Self.index(), loadedAt: Date()), "2026-11-26T12:00:00Z").first)
        #expect(n.page == Self.page)
        #expect(n.summary == Self.summary)
        #expect(n.url.absoluteString == "https://github.com/teemoonai/audits/blob/main/\(Self.page)")
        #expect(n.url.absoluteString.hasPrefix(AuditIndex.webBase + "/"), "the link stays on the audits host")
        #expect(n.dates == "6\u{2013}8 november")
        #expect(n.everyday)
        #expect(IncidentNoticeCopy.title(n) == "near.ai incident, 6\u{2013}8 november")
        #expect(!n.open)
    }

    /// Q1: after window.to + 30 days the record is the expert view's row only.
    @Test func afterTheWarningItIsExpertOnly() throws {
        let n = try #require(Self.shown(AuditIndex(fixedIndex: try Self.index(), loadedAt: Date()), "2026-12-10T00:00:00Z").first)
        #expect(!n.everyday)
        #expect(n.level == .expertOnly)
    }

    /// The maintainer's rule (2026-11-25): an open incident warns everyday, through its window and while it stays open.
    @Test func anOpenIncidentShowsOnEveryView() throws {
        let a = try Self.audit(["incidents/open.md": Self.incident("open", "2026-11-20", nil)])
        let now = "2026-11-26T12:00:00Z"
        let n = try #require(Self.shown(a, now).first)
        #expect(n.everyday)
        #expect(IncidentNotice.all(a, now: Self.date(now)).map(\.page) == ["incidents/open.md"])
        #expect(n.open)
        #expect(IncidentNoticeCopy.title(n) == "near.ai incident, since 20 november")
        #expect(try Self.shown(try Self.audit(["incidents/x.md": Self.incident("closed", "2026-11-20", nil)]), now).first?.open == true,
                "closed with no end is still open in shape")
        #expect(Self.shown(a, "2027-06-01T00:00:00Z").first?.everyday == true, "an open incident never ages into the expert view")
    }

    /// An open record may carry an end: its phrase still names the first day only.
    @Test func anOpenRecordWithAnEndSaysSinceItsFirstDay() throws {
        let n = try #require(Self.shown(try Self.audit(["incidents/o.md": Self.incident("open", "2026-11-06", "2026-11-08")]), "2026-11-26T12:00:00Z").first)
        #expect(n.open)
        #expect(n.dates == "6 november")
        #expect(IncidentNoticeCopy.title(n) == "near.ai incident, since 6 november")
        #expect(n.everyday)
    }

    @Test func openAndClosedBothShowOpenFirst() throws {
        let a = try Self.audit(["incidents/a-open.md": Self.incident("open", "2026-11-20", nil),
                                "incidents/b-closed.md": Self.incident("closed", "2026-10-01", "2026-10-02")])
        #expect(Self.shown(a, "2026-11-26T12:00:00Z").map(\.page) == ["incidents/a-open.md", "incidents/b-closed.md"])
        let c = try Self.audit(["incidents/a-closed.md": Self.incident("closed", "2026-10-01", "2026-10-02"),
                                "incidents/b-open.md": Self.incident("open", "2026-11-20", nil)])
        #expect(Self.shown(c, "2026-11-26T12:00:00Z").map(\.page) == ["incidents/b-open.md", "incidents/a-closed.md"], "strongest first")
    }

    @Test func aRecordWithNoSummaryKeepsItsTitleAndLink() throws {
        let n = try #require(Self.shown(try Self.audit(["incidents/a.md": Self.incident("closed", "2026-11-10", "2026-11-11", summary: nil)]), "2026-11-26T12:00:00Z").first)
        #expect(n.summary == nil)
        #expect(n.url.absoluteString == "https://github.com/teemoonai/audits/blob/main/incidents/a.md")
    }

    /// Each match names its own page, even when two pages carry equal records.
    @Test func eachMatchKeepsItsOwnPage() throws {
        let r = Self.incident("closed", "2026-11-10", "2026-11-11")
        let a = try Self.audit(["incidents/one.md": r, "incidents/two.md": r])
        #expect(IncidentWarning.evaluate(audit: a, provider: .nearAI, chatPath: nil, knownImages: nil, now: Self.date("2026-11-26T00:00:00Z"))
            .matching.map(\.page) == ["incidents/one.md", "incidents/two.md"])
    }

    /// A bare list (the kit's vectors) has no page: nothing to link, so no notice.
    @Test func aMatchWithNoPageIsNotShown() {
        let r = IncidentWarning.evaluate(incidents: [Self.incident("open", "2026-11-20", nil)], provider: "nearai", model: nil,
                                         pathImages: nil, knownImages: nil, now: Self.date("2026-11-26T00:00:00Z"))
        #expect(r.level == .everyday)
        #expect(IncidentNotice.shown(r, now: Self.date("2026-11-26T00:00:00Z")).isEmpty)
    }

    @Test func datesReadOneFormatter() {
        #expect(IncidentDates.format(.init(from: "2026-11-06", to: "2026-11-08")) == "6\u{2013}8 november")
        #expect(IncidentDates.format(.init(from: "2026-11-30", to: "2026-12-02")) == "30 november\u{2013}2 december")
        #expect(IncidentDates.format(.init(from: "2026-11-06", to: "2026-11-06")) == "6 november")
        #expect(IncidentExposureCopy.dates(.init(from: "2026-11-06", to: "2026-11-08")) == IncidentDates.format(.init(from: "2026-11-06", to: "2026-11-08")))
    }

    /// The one-time sheet's title (the maintainer 2026-11-27, incident-sheet-strings.md): the same formatter, three-letter months.
    @Test func theSheetDatesAreTheSameWindowShort() throws {
        #expect(IncidentDates.format(.init(from: "2026-11-06", to: "2026-11-08"), short: true) == "6\u{2013}8 nov")
        #expect(IncidentDates.format(.init(from: "2026-11-30", to: "2026-12-02"), short: true) == "30 nov\u{2013}2 dec")
        #expect(IncidentDates.format(.init(from: "2026-11-06", to: nil), short: true) == "6 nov")
        let closed = try #require(Self.shown(AuditIndex(fixedIndex: try Self.index(), loadedAt: Date()), "2026-11-26T12:00:00Z").first)
        #expect(closed.shortDates == "6\u{2013}8 nov")
        let open = try #require(Self.shown(try Self.audit([Self.page: Self.incident("open", "2026-11-06", "2026-11-08")]), "2026-11-26T12:00:00Z").first)
        #expect(open.shortDates == "6 nov", "an open record names its first day only")
        #expect(IncidentSheetCopy.title(open) == "near.ai has a security incident that began 6 nov")
        #expect(IncidentSheetCopy.title(closed) == "near.ai had a security incident, 6\u{2013}8 nov")
    }

    /// The session's notices: every view reads these, on the session's clock.
    @Test func theSessionShowsItsNotices() throws {
        let store = ProviderStore(inMemory: true)
        store.addProvider(.nearAI)
        store.currentProviderID = Provider.nearAI.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.incidentFirstSeen = { _ in .distantPast }   // first seen long ago: the window's own 30 days (kit 0.4.0)
        session.now = { Self.date("2026-11-26T12:00:00Z") }
        let audit = AuditIndex(fixedIndex: try Self.index(), loadedAt: Date())
        #expect(session.incidentNotices(audit: audit).map(\.page) == [Self.page])
        #expect(session.incidentNotices(audit: audit).first?.everyday == true)
        session.now = { Self.date("2026-12-10T00:00:00Z") }
        #expect(session.incidentNotices(audit: audit).first?.everyday == false)
    }

    /// Audit condition 3 on the new wording: nothing says an unmarked chat wasn't exposed.
    @Test func theNewWordingPassesTheExposureGuard() {
        let banned = ["not affected", "not exposed", "safe", "unaffected", "weren't affected", "were not affected", "no chats"]
        for s in IncidentNoticeCopy.all + IncidentSheetCopy.all + [EverydayPointerCopy.title, EverydayPointerCopy.detail]
            + ExposureFilterCopy.all {
            let t = s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            for b in banned { #expect(!t.contains(b), "\(s) says '\(b)'") }
        }
    }
}
