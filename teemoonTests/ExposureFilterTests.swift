//
//  ExposureFilterTests.swift
//  teemoonTests
//
//  Ports android ExposureFilterTest (4A / D1 / Q1) and ExposureKitTest.everyCaseGivesItsMarksThroughTheStoreQuery:
//  filter counts, Q1 reachability, open incidents mark up to now, each chat names its own incident, the divider's place,
//  and every kit chat case through the SwiftData store's first pass.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@MainActor
struct ExposureFilterTests {
    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    static func incident(status: String = "closed", from: String = "2026-11-06", to: String? = "2026-11-08",
                         scope: [(String, String)] = [("provider", "nearai")]) -> AuditIndex.Incident {
        .init(status: status, summary: "summary", scope: scope.map { .init(kind: $0.0, id: $0.1) }, window: .init(from: from, to: to), sources: nil)
    }
    static func audit(_ records: [String: AuditIndex.Incident]) throws -> AuditIndex {
        var index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        index.incidents = .init(records: records)
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }
    static func msg(_ role: Role, _ at: String, _ sealed: Bool) -> Message {
        let m = Message(role: role, content: "x", isE2EE: sealed)
        m.timestamp = date(at)
        return m
    }

    /// t1: a sealed turn inside the window, then a later one. t2: plain inside the window. t3: sealed, after the window.
    let t1 = UUID(), t2 = UUID(), t3 = UUID()
    let c1 = [ExposureFilterTests.msg(.user, "2026-11-07T09:00:00Z", true), ExposureFilterTests.msg(.assistant, "2026-11-07T09:00:20Z", true),
              ExposureFilterTests.msg(.user, "2026-11-24T09:00:00Z", true), ExposureFilterTests.msg(.assistant, "2026-11-24T09:00:10Z", true)]
    let c2 = [ExposureFilterTests.msg(.user, "2026-11-07T10:00:00Z", false), ExposureFilterTests.msg(.assistant, "2026-11-07T10:00:10Z", false)]
    let c3 = [ExposureFilterTests.msg(.user, "2026-11-20T10:00:00Z", true), ExposureFilterTests.msg(.assistant, "2026-11-20T10:00:10Z", true)]
    var chats: [UUID: [Message]] { [t1: c1, t2: c2, t3: c3] }
    static let livePage = "incidents/2026-11-06-nearai-sglang.md"
    static let now = date("2026-11-26T12:00:00Z")

    func live() throws -> [String: AuditIndex.Incident] { ExposureFilter.incidents(try Self.audit([Self.livePage: Self.incident()])) }

    @Test func theFilterCountsTheMarkedChats() throws {
        let s = ExposureFilter.state(try live(), candidates: chats, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.marked == [t1])
        #expect(s.count == 1)
        #expect(s.filter == .affected(count: 1))
        #expect(s.qualifier?.dates == "6\u{2013}8 november")
        #expect(s.byChat[t1]?.dates == "6\u{2013}8 november")
        #expect(s.qualifier?.url.absoluteString == "https://github.com/teemoonai/audits/blob/main/\(Self.livePage)")
        #expect(s.badge(t1, filtering: false))
        #expect(!s.badge(t2, filtering: false), "an unmarked chat carries no capsule")
        #expect(s.qualifier?.qualifier(count: 1) == IncidentExposureCopy.qualifier(dates: "6\u{2013}8 november"))
    }

    /// Nothing marked is the qualified empty state, never a plain "none".
    @Test func nothingMarkedIsTheQualifiedEmpty() throws {
        let s = ExposureFilter.state(try live(), candidates: [t2: c2], nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.count == 0)
        #expect(s.filter.qualifiedEmpty)
        #expect(s.chipsShown(filtering: true), "opened filtered from the expert row or the sheet, the qualified empty state still shows")
        // The closed empty state reads the short months (the maintainer's approved text, android 22ce016f).
        #expect(s.qualifier?.qualifier(count: 0) == IncidentExposureCopy.emptyState(dates: "6\u{2013}8 nov"))
    }

    // ── the show rule (the maintainer, pm 2026-12-06 12:30): a published near.ai incident AND a near.ai user ─────────

    /// A near.ai user with nothing marked still gets the filter: it answers "was I exposed?" with the qualified empty state.
    @Test func aNearAIUserWithNothingMarkedIsOfferedTheFilter() throws {
        let s = ExposureFilter.state(try live(), candidates: [t2: c2], nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.count == 0)
        #expect(s.onList)
        #expect(s.chipsShown(filtering: false), "a near.ai user is offered the filter at 0 marked")
        #expect(!s.badge(t2, filtering: false), "badges keep their rule: none on an unmarked chat")
    }

    /// Someone who never used near.ai is not offered it; asked for, it still answers.
    @Test func noNearAIUseNoFilter() throws {
        let s = ExposureFilter.state(try live(), candidates: [:], nearaiUser: false, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.onList, "the incident is in its everyday period")
        #expect(!s.chipsShown(filtering: false), "not a near.ai user: the filter is not offered")
        #expect(s.chipsShown(filtering: true))
    }

    /// Outside the everyday period, a near.ai user with marked chats is still offered it (the old rule hid it).
    @Test func outsideTheEverydayPeriodTheFilterIsStillOffered() throws {
        let s = ExposureFilter.state(try live(), candidates: chats, nearaiUser: true, now: Self.date("2027-03-01T00:00:00Z"), firstSeen: { _ in .distantPast })
        #expect(!s.onList)
        #expect(s.count == 1)
        #expect(s.chipsShown(filtering: false))
        #expect(!s.badge(t1, filtering: false), "badges keep their rule: gone with the warning")
    }

    /// No published near.ai incident: nothing to offer, near.ai user or not.
    @Test func noIncidentNoFilter() {
        let s = ExposureFilter.state([:], candidates: [:], nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(!s.chipsShown(filtering: false))
    }

    @Test func aNearAIUserIsAnyOfThree() {
        for configured in [false, true] { for sealed in [false, true] { for imported in [false, true] {
            #expect(ExposureFilter.isNearAIUser(configured: configured, sealedHistory: sealed, importedHistory: imported)
                    == (configured || sealed || imported), "\(configured) \(sealed) \(imported)")
        } } }
    }

    /// The qualifier ends with the divider's approved "what happened" to the incident page, at any count.
    @Test func theFilterLinksWhatHappenedAtAnyCount() throws {
        for candidates in [chats, [:]] {
            let s = ExposureFilter.state(try live(), candidates: candidates, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
            let url = try #require(s.qualifier?.url)
            #expect(s.chatFilter().link == ChatFilter.Link(label: IncidentExposureCopy.dividerLink, url: url), "count \(s.count)")
            #expect(url.absoluteString == "https://github.com/teemoonai/audits/blob/main/incidents/2026-11-06-nearai-sglang.md")
        }
        #expect(ExposureFilter.State.none.chatFilter().link == nil, "no incident, no link")
    }

    /// The store's answer: a sealed message, or an imported near.ai chat (titled by the importer, or a stored title
    /// with no source, which predates titles and came from the importer). Untitled imports carry no marker.
    @Test func theStoreSaysWhetherNearAIWasUsed() throws {
        func read(_ build: (ModelContext) -> Void) throws -> (sealed: Bool, imported: Bool) {
            let container = try Self.container()
            build(container.mainContext)
            try container.mainContext.save()
            return try NearAIHistory.read(in: container.mainContext)
        }
        func chat(_ c: ModelContext, sealed: Bool = false, title: String? = nil, source: ChatTitleSource? = nil) {
            let t = ChatThread(); t.title = title; t.titleSource = source; c.insert(t)
            let m = Message(role: .user, content: "x", isE2EE: sealed); c.insert(m); m.thread = t
        }
        let empty = try read { _ in }
        #expect(!empty.sealed && !empty.imported)
        let plain = try read { chat($0); chat($0, title: "a title", source: .generated); chat($0, title: "mine", source: .manual) }
        #expect(!plain.sealed && !plain.imported, "plain chats and app titles are not near.ai use")
        let sealed = try read { chat($0, sealed: true) }
        #expect(sealed.sealed && !sealed.imported)
        let imported = try read { chat($0, title: "from private chat", source: .imported) }
        #expect(!imported.sealed && imported.imported)
        let legacy = try read { chat($0, title: "imported before titles") }
        #expect(legacy.imported, "a stored title with no source came from the importer")
    }

    @Test func theChipShowsFromOneMarkedChat() throws {
        let s = ExposureFilter.state(try live(), candidates: chats, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.count == 1)
        #expect(s.chipsShown(filtering: false))
    }

    /// Q1: after window.to + 30 days the capsules leave the list; the filter stays for a near.ai user (2026-12-06 rule).
    @Test func afterTheWarningTheCapsulesLeaveTheFilterStays() throws {
        #expect(ExposureFilter.state(try live(), candidates: chats, nearaiUser: true, now: Self.date("2026-12-08T00:00:00Z"), firstSeen: { _ in .distantPast }).onList)
        let after = ExposureFilter.state(try live(), candidates: chats, nearaiUser: true, now: Self.date("2026-12-10T00:00:00Z"), firstSeen: { _ in .distantPast })
        #expect(!after.onList)
        #expect(after.chipsShown(filtering: false), "a near.ai user can still ask whether a chat was exposed")
        #expect(!after.badge(t1, filtering: false))
        #expect(after.reachableFromExpert)
        #expect(after.chipsShown(filtering: true))
        #expect(after.marked == [t1])
    }

    @Test func anOpenIncidentMarksUpToNow() throws {
        let inc = ExposureFilter.incidents(try Self.audit(["incidents/open.md": Self.incident(status: "open", from: "2026-11-20", to: nil)]))
        #expect(inc.count == 1)
        let s = ExposureFilter.state(inc, candidates: chats, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.marked == [t1, t3], "t1's later turn and t3 fall inside the open window")
        #expect(s.onList)
        let d = try #require(ExposureFilter.divider(c3, incidents: inc, now: Self.now))
        #expect(d.afterID == c3[1].id)
        #expect(d.open)
        #expect(d.named.divider == IncidentExposureCopy.openDivider(from: "20 november"))
    }

    /// An open record with an end: the phrases name the first day, and marking (the store's pass too) runs to now.
    @Test func anOpenRecordWithAnEndMarksUpToNow() throws {
        let inc = ExposureFilter.incidents(try Self.audit(["incidents/o.md": Self.incident(status: "open", from: "2026-11-06", to: "2026-11-08")]))
        let d = try #require(ExposureFilter.divider(c1, incidents: inc, now: Self.now))
        #expect(d.open)
        #expect(d.dates == "6 november")
        #expect(d.afterID == c1[3].id, "the later turn (24 Nov) is after the end but the record is open")
        let s = ExposureFilter.state(inc, candidates: chats, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.marked == [t1, t3])
        #expect(s.qualifier?.dates == "6 november")
        let w = try #require(ExposureFilter.windows(inc, now: Self.now).first)
        #expect(w.upperBound > Self.date("2026-11-26T11:59:59Z"), "the store's window runs to now")
    }

    @Test func aClosedRecordStopsAtItsEnd() throws {
        let w = try #require(ExposureFilter.windows(try live(), now: Self.now).first)
        #expect(w.upperBound < Self.date("2026-11-10T00:00:00Z"))
        #expect(ExposureFilter.state(try live(), candidates: chats, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast }).marked == [t1])
    }

    /// Two incidents: each chat's divider names the incident that marked it, never just the latest.
    @Test func eachChatNamesItsOwnIncident() throws {
        let inc = ExposureFilter.incidents(try Self.audit([Self.livePage: Self.incident(),
                                                           "incidents/2026-10-01-a.md": Self.incident(from: "2026-10-01", to: "2026-10-02")]))
        let t9 = UUID()
        let old = [Self.msg(.user, "2026-10-01T12:00:00Z", true), Self.msg(.assistant, "2026-10-01T12:00:10Z", true)]
        let d9 = try #require(ExposureFilter.divider(old, incidents: inc, now: Self.now))
        #expect(d9.dates == "1\u{2013}2 october")
        #expect(d9.url.absoluteString == "https://github.com/teemoonai/audits/blob/main/incidents/2026-10-01-a.md")
        #expect(ExposureFilter.divider(c1, incidents: inc, now: Self.now)?.dates == "6\u{2013}8 november")
        var all = chats
        all[t9] = old
        let s = ExposureFilter.state(inc, candidates: all, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast })
        #expect(s.marked == [t1, t9])
        #expect(s.byChat[t9]?.dates == "1\u{2013}2 october")
        #expect(s.byChat[t1]?.dates == "6\u{2013}8 november")
        #expect(s.qualifier?.dates == "6\u{2013}8 november", "the latest of the incidents that marked a chat")
    }

    @Test func aModelScopedRecordIsNotRead() throws {
        #expect(ExposureFilter.incidents(try Self.audit(["incidents/m.md": Self.incident(scope: [("model", "zai-org/GLM-5.1-FP8")])])).isEmpty)
        #expect(ExposureFilter.state([:], candidates: chats, nearaiUser: true, now: Self.now, firstSeen: { _ in .distantPast }) == .none)
    }

    /// D1: the rule sits after the reply of the last sealed in-window turn; the later turn is below it.
    @Test func theDividerFollowsTheLastMarkedMessage() throws {
        #expect(ExposureFilter.divider(c1, incidents: try live(), now: Self.now)?.afterID == c1[1].id)
        #expect(ExposureFilter.divider(c2, incidents: try live(), now: Self.now) == nil)
        #expect(ExposureFilter.divider(c3, incidents: try live(), now: Self.now) == nil)
    }

    @Test func theWindowsAreWidened() throws {
        let w = try #require(ExposureFilter.windows(try live(), now: Self.now).first)
        #expect(w.lowerBound == Self.date("2026-11-05T10:00:00Z"))   // 6 Nov at UTC+14
        #expect(w.upperBound == Self.date("2026-11-09T12:00:00Z"))   // the end of 8 Nov at UTC-12
    }

    @Test func theDeleteConfirmCountsItsChats() {
        #expect(ExposureFilterCopy.deleteTitle(3) == "delete 3 chats?")
        #expect(ExposureFilterCopy.deleteTitle(1) == "delete 1 chat?")
        #expect(ExposureFilterCopy.deleteMessage(3).hasPrefix("these 3 chats are removed"))
        #expect(ExposureFilterCopy.deleteMessage(3).hasSuffix("this doesn't delete any copy near.ai kept."))
        for s in ExposureFilterCopy.all { #expect(IncidentExposureCopyTests.violations(s).isEmpty, "\(s)") }
    }

    // MARK: the store's first pass

    static func container() throws -> ModelContainer {
        try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    /// Only chats with a sealed message inside a window are read, each with all its stored messages.
    @Test func theStoreReadsOnlyChatsWithASealedMessageInAWindow() throws {
        let container = try Self.container()
        let context = container.mainContext
        var ids: [UUID] = []
        for rows in [c1, c2, c3] {
            let t = ChatThread()
            context.insert(t)
            for m in rows { context.insert(m); m.thread = t }
            ids.append(t.id)
        }
        try context.save()
        let found = try ExposureCandidates.fetch(windows: ExposureFilter.windows(try live(), now: Self.now), in: context)
        #expect(Set(found.keys) == [ids[0]])
        #expect(found[ids[0]]?.count == 4)
        let open = ExposureFilter.incidents(try Self.audit(["incidents/o.md": Self.incident(status: "open", from: "2026-11-06", to: "2026-11-08")]))
        #expect(Set(try ExposureCandidates.fetch(windows: ExposureFilter.windows(open, now: Self.now), in: context).keys) == [ids[0], ids[2]],
                "an open record's store pass runs to now: t3 (sealed only after the end) is read")
    }

    /// Kit exposure 0.4.0 through the store: a chat the store doesn't return is never marked (case 25 is found only
    /// because the store's window for an open record runs to now).
    @Test(arguments: ConformanceExposureVectors.cases.filter { $0.chat != nil }.map(\.number))
    func everyCaseGivesItsMarksThroughTheStoreQuery(_ number: Int) throws {
        let c = try #require(ConformanceExposureVectors.cases.first { $0.number == number })
        let chat = try #require(c.chat)
        let container = try Self.container()
        let context = container.mainContext
        let thread = ChatThread()
        context.insert(thread)
        for (i, m) in chat.messages.enumerated() {
            let row = Message(role: Role(rawValue: m.role)!, content: "", isE2EE: m.isE2EE)
            row.timestamp = ConformanceExposureVectors.date(m.timestamp)
            if m.imported { row.id = ImportKey.uuid("near:c:\(i)") }
            context.insert(row)
            row.thread = thread
        }
        try context.save()
        let now = ConformanceExposureVectors.date(c.now)
        let records = try ConformanceExposureVectors.decoded(c).records.filter { IncidentExposure.matchesStoredHistory($0.value) }
        let found = try ExposureCandidates.fetch(windows: ExposureFilter.windows(records, now: now), in: context)
        let got = found[thread.id].map {
            IncidentExposure.exposure(of: IncidentExposure.turns($0), incidents: records.sorted { $0.key < $1.key }.map(\.value), now: now)
        } ?? .unmarked
        let want = try #require(c.expected)
        #expect(got == IncidentExposure.Result(affected: want.affected, marked: want.marked), "\(c.number) \(c.name)")
    }
}
