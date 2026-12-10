//
//  IncidentExposureTests.swift
//  teemoonTests
//
//  The incidents part of audits index.json, the exposure rule's edges beyond the kit, the iOS conversation order,
//  and audit's condition (3): no string of the filter says or implies that an unmarked chat was not exposed.
//

import Foundation
import Testing
@testable import teemoon

struct IncidentIndexDecodeTests {

    /// Built from teemoonai/audits 39eed56 index.json: its `incidents` record verbatim, the other keys emptied.
    @Test func decodesTheLiveIncidentRecord() throws {
        let index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        let records = try #require(index.incidents?.records)
        #expect(records.count == 1)
        let incident = try #require(records["incidents/2026-11-06-nearai-sglang.md"])
        #expect(incident.status == "closed")
        #expect(incident.scope == [.init(kind: "provider", id: "nearai")])
        #expect(incident.window == .init(from: "2026-11-06", to: "2026-11-08"))
        #expect(incident.summary?.hasPrefix("Between 6 and 8 November 2026") == true)
        #expect(incident.sources?.first == "https://near.ai/blog/security-incident-report-sglang-vulnerability")
        #expect(incident.sources?.count == 7)
    }

    @Test func anIndexWithoutIncidentsStillDecodes() throws {
        let json = #"{"schema":1,"images":{},"manifests":{},"measured":[]}"#
        let index = try #require(AuditIndex.decodeIndex(Data(json.utf8)))
        #expect(index.incidents == nil)
    }

    @Test func anOpenIncidentDecodesWithANullEnd() throws {
        let json = #"""
            {"schema":1,"images":{},"manifests":{},"measured":[],"incidents":{"incidents/x.md":
              {"status":"open","summary":"s","scope":[{"kind":"provider","id":"nearai"}],"window":{"from":"2026-11-20","to":null},"sources":[]}}}
            """#
        let index = try #require(AuditIndex.decodeIndex(Data(json.utf8)))
        #expect(index.incidents?.records["incidents/x.md"]?.window == .init(from: "2026-11-20", to: nil))
    }

    @Test func aMalformedRecordIsDroppedNotTheIndex() throws {
        let json = #"""
            {"schema":1,"images":{"r":["aa"]},"manifests":{},"measured":[],"incidents":{
              "incidents/bad.md":{"status":"open","scope":"nearai"},
              "incidents/good.md":{"status":"closed","scope":[{"kind":"provider","id":"nearai"}],"window":{"from":"2026-11-06","to":"2026-11-08"}}}}
            """#
        let index = try #require(AuditIndex.decodeIndex(Data(json.utf8)))
        #expect(index.images["r"] == ["aa"])
        #expect(index.incidents?.records.keys.sorted() == ["incidents/good.md"])
        #expect(index.incidents?.unreadable == 1)
    }

    /// Audit 2026-11-25: a bound that is neither a date nor an ISO instant makes the record unreadable, never "matches nothing".
    @Test func anUnreadableWindowBoundDropsTheRecordAndIsCounted() throws {
        func decode(_ window: String) throws -> AuditIndex.Incidents? {
            let json = #"""
                {"schema":1,"images":{},"manifests":{},"measured":[],"incidents":{
                  "incidents/x.md":{"status":"closed","scope":[{"kind":"provider","id":"nearai"}],"window":\#(window)},
                  "incidents/good.md":{"status":"closed","scope":[{"kind":"provider","id":"nearai"}],"window":{"from":"2026-11-06","to":"2026-11-08"}}}}
                """#
            return try #require(AuditIndex.decodeIndex(Data(json.utf8))).incidents
        }
        for bad in [#"{"from":"not-a-date","to":"2026-11-08"}"#, #"{"from":"2026-11-06","to":"soon"}"#,
                    #"{"from":"6 Nov","to":null}"#, #"{"from":"","to":"2026-11-08"}"#] {
            let incidents = try decode(bad)
            #expect(incidents?.records.keys.sorted() == ["incidents/good.md"], "\(bad)")
            #expect(incidents?.unreadable == 1, "\(bad)")
        }
        for good in [#"{"from":"2026-11-06","to":null}"#, #"{"from":"2026-11-06T03:00:00Z","to":"2026-11-06T04:00:00Z"}"#,
                     #"{"from":"2026-11-06"}"#] {
            let incidents = try decode(good)
            #expect(incidents?.records.count == 2, "\(good)")
            #expect(incidents?.unreadable == 0, "\(good)")
        }
    }

    @Test func incidentsOfTheWrongShapeLeaveTheIndex() throws {
        let json = #"{"schema":1,"images":{"r":["aa"]},"manifests":{},"measured":[],"incidents":["oops"]}"#
        let index = try #require(AuditIndex.decodeIndex(Data(json.utf8)))
        #expect(index.images["r"] == ["aa"])
        #expect(index.incidents?.records.isEmpty == true)
        #expect(index.incidents?.unreadable == 0)
    }
}

struct IncidentExposureRuleTests {
    typealias W = AuditIndex.Incident.Window
    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    static let now = date("2026-11-25T12:00:00Z")
    static func incident(_ scope: [(String, String)], _ from: String = "2026-11-06", _ to: String? = "2026-11-08") -> AuditIndex.Incident {
        .init(status: "closed", summary: nil, scope: scope.map { .init(kind: $0.0, id: $0.1) },
              window: .init(from: from, to: to), sources: nil)
    }
    static let sealedTurn = [IncidentExposure.Turn(role: .user, timestamp: date("2026-11-07T10:00:00Z"), isE2EE: true),
                             IncidentExposure.Turn(role: .assistant, timestamp: date("2026-11-07T10:00:20Z"), isE2EE: true)]

    @Test func theWidenedWindowOfNovember6To8() throws {
        let w = try #require(IncidentExposure.window(W(from: "2026-11-06", to: "2026-11-08"), now: Self.now))
        #expect(w.lowerBound == Self.date("2026-11-05T10:00:00Z"))
        #expect(w.contains(Self.date("2026-11-09T11:59:59Z")))
        #expect(!w.contains(Self.date("2026-11-09T12:00:00Z")))
        #expect(!w.contains(Self.date("2026-11-05T09:59:59Z")))
    }

    @Test func anOpenWindowRunsToNowInclusive() throws {
        let w = try #require(IncidentExposure.window(W(from: "2026-11-20", to: nil), now: Self.now))
        #expect(w.contains(Self.now))
        #expect(!w.contains(Self.now.addingTimeInterval(1)))
    }

    @Test func instantBoundsAreTakenExactly() throws {
        let w = try #require(IncidentExposure.window(W(from: "2026-11-06T03:00:00Z", to: "2026-11-06T04:00:00Z"), now: Self.now))
        #expect(w.contains(Self.date("2026-11-06T03:00:00Z")))
        #expect(w.contains(Self.date("2026-11-06T04:00:00Z")))
        #expect(!w.contains(Self.date("2026-11-06T04:00:01Z")))
        #expect(!w.contains(Self.date("2026-11-06T02:59:59Z")))
    }

    @Test func anUnreadableWindowMatchesNothing() {
        #expect(IncidentExposure.window(W(from: "6 Nov", to: "2026-11-08"), now: Self.now) == nil)
        #expect(IncidentExposure.window(W(from: "2026-11-06", to: "soon"), now: Self.now) == nil)
    }

    @Test func onlyAProviderNearAIScopeMatchesStoredHistory() {
        #expect(IncidentExposure.matchesStoredHistory(Self.incident([("provider", "nearai")])))
        #expect(IncidentExposure.matchesStoredHistory(Self.incident([("model", "x"), ("provider", "nearai")])))
        #expect(!IncidentExposure.matchesStoredHistory(Self.incident([("model", "zai-org/GLM-5.3-Flash")])))
        #expect(!IncidentExposure.matchesStoredHistory(Self.incident([("image", "lmsysorg/sglang")])))
        #expect(!IncidentExposure.matchesStoredHistory(Self.incident([("provider", "fireworks")])))
        #expect(!IncidentExposure.matchesStoredHistory(Self.incident([])))
    }

    @Test func anotherProvidersIncidentMarksNothing() {
        let r = IncidentExposure.exposure(of: Self.sealedTurn, incidents: [Self.incident([("provider", "fireworks")])], now: Self.now)
        #expect(r == .unmarked)
    }

    @Test func aMixedScopeStillMarksByProvider() {
        let r = IncidentExposure.exposure(of: Self.sealedTurn, incidents: [Self.incident([("model", "x"), ("provider", "nearai")])], now: Self.now)
        #expect(r == .init(affected: true, marked: [0, 1]))
    }

    @Test func statusDoesNotMatter() {
        var open = Self.incident([("provider", "nearai")])
        open = .init(status: "open", summary: nil, scope: open.scope, window: open.window, sources: nil)
        #expect(IncidentExposure.exposure(of: Self.sealedTurn, incidents: [open], now: Self.now).affected)
    }

    /// Audit 2026-11-25: the reply is the first assistant row after the sealed user row, over non-turn rows, before any user row.
    @Test func theReplyPassesOverSystemRowsAndStopsAtAUserRow() {
        func t(_ role: Role, _ s: Int, sealed: Bool = false) -> IncidentExposure.Turn {
            .init(role: role, timestamp: Self.date("2026-11-07T10:00:00Z").addingTimeInterval(TimeInterval(s)), isE2EE: sealed)
        }
        func marked(_ turns: [IncidentExposure.Turn]) -> [Int] {
            IncidentExposure.exposure(of: turns, incidents: [Self.incident([("provider", "nearai")])], now: Self.now).marked
        }
        #expect(marked([t(.user, 0, sealed: true), t(.system, 1), t(.system, 2), t(.assistant, 20), t(.assistant, 30)]) == [0, 1, 2, 3])
        #expect(marked([t(.user, 0, sealed: true), t(.system, 1)]) == [0])
        #expect(marked([t(.user, 0, sealed: true), t(.system, 1), t(.user, 5), t(.assistant, 20)]) == [0])
        #expect(marked([t(.user, 0, sealed: true), t(.user, 5), t(.assistant, 20)]) == [0])
        #expect(marked([t(.user, 0), t(.assistant, 20, sealed: true), t(.system, 21), t(.assistant, 30)]) == [0, 1])
    }

    @Test func theFilterCountsAffectedChats() {
        let hit = IncidentExposure.Result(affected: true, marked: [0])
        #expect(IncidentExposure.filter([hit, .unmarked, hit]) == .affected(count: 2))
        #expect(IncidentExposure.filter([.unmarked]) == .qualifiedEmpty)
        #expect(IncidentExposure.filter([]) == .qualifiedEmpty)
        #expect(IncidentExposure.filter([]).qualifiedEmpty)
    }
}

struct IncidentExposureOrderTests {
    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    @Test func importKeyIDsReadAsImportedAndRandomOnesDoNot() {
        #expect(IncidentExposure.wasImported(ImportKey.uuid("near:chat:1")))
        #expect(IncidentExposure.wasImported(ImportKey.uuid("near:chat")))
        for _ in 0..<64 { #expect(!IncidentExposure.wasImported(UUID())) }
    }

    /// The store sorts by timestamp; an imported row timed after a teemoon row still went first in the request.
    @Test func importedRowsGoFirstWhateverTheirTimes() {
        let rows: [(UUID, Date, String)] = [
            (UUID(), Self.date("2026-11-07T10:00:00Z"), "t1"),
            (ImportKey.uuid("near:c:2"), Self.date("2026-11-20T10:00:01Z"), "i2"),
            (UUID(), Self.date("2026-11-07T10:00:20Z"), "t2"),
            (ImportKey.uuid("near:c:1"), Self.date("2026-11-20T10:00:00Z"), "i1"),
        ]
        let ordered = IncidentExposure.conversationOrder(rows, id: \.0, timestamp: \.1).map(\.2)
        #expect(ordered == ["i1", "i2", "t1", "t2"])
    }

    @Test func equalTimesKeepTheStoredOrder() {
        let t = Self.date("2026-11-07T10:00:00Z")
        let rows: [(UUID, Date, String)] = [(UUID(), t, "a"), (UUID(), t, "b"), (UUID(), t, "c")]
        #expect(IncidentExposure.conversationOrder(rows, id: \.0, timestamp: \.1).map(\.2) == ["a", "b", "c"])
    }

    @Test func messagesBecomeTurnsInConversationOrder() {
        let imported = Message(role: .user, content: "imported")
        imported.id = ImportKey.uuid("near:c:1")
        imported.timestamp = Self.date("2026-11-20T10:00:00Z")
        let sealed = Message(role: .user, content: "sealed", isE2EE: true)
        sealed.timestamp = Self.date("2026-11-07T10:00:00Z")
        let reply = Message(role: .assistant, content: "reply", isE2EE: true)
        reply.timestamp = Self.date("2026-11-07T10:00:20Z")
        let turns = IncidentExposure.turns([sealed, reply, imported])
        #expect(turns == [.init(role: .user, timestamp: Self.date("2026-11-20T10:00:00Z"), isE2EE: false),
                          .init(role: .user, timestamp: Self.date("2026-11-07T10:00:00Z"), isE2EE: true),
                          .init(role: .assistant, timestamp: Self.date("2026-11-07T10:00:20Z"), isE2EE: true)])
    }
}

/// Audit's condition (3), pinned on every string the filter, badge, divider, incident rows and empty state can show.
struct IncidentExposureCopyTests {
    static let banned = ["not affected", "not exposed", "safe", "unaffected", "weren't affected", "were not affected"]
    static let qualifiers = ["encrypted to near.ai", "sealed to near.ai", "encrypted near.ai messages"]

    static func violations(_ s: String) -> [String] {
        let text = s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        var found = banned.filter { text.contains($0) }
        if text.contains("no chats"), !qualifiers.contains(where: text.contains) { found.append("no chats") }
        return found
    }

    @Test func theGuardCatchesEachPhrase() {
        for phrase in ["Not affected", "These chats were not exposed", "Your other chats are safe", "Unaffected",
                       "Other chats weren\u{2019}t affected", "No chats"] {
            #expect(!Self.violations(phrase).isEmpty, "\(phrase)")
        }
        #expect(Self.violations("No chats have messages encrypted to near.ai in the window").isEmpty)
    }

    @Test func noFilterStringSaysAChatWasNotExposed() {
        for s in IncidentExposureCopy.all { #expect(Self.violations(s).isEmpty, "\(s)") }
    }

    @Test func theUnreadableRecordNoteIsWritten() {
        #expect(!IncidentExposureCopy.unreadableRecord.isEmpty)
        #expect(IncidentExposureCopy.all.contains(IncidentExposureCopy.unreadableRecord))
    }

    @Test func theEmptyStateCarriesTheSealedOnlyQualifier() {
        let d = IncidentExposureCopy.sampleDates
        let text = IncidentExposureCopy.emptyState(dates: d).lowercased()
        #expect(Self.qualifiers.contains(where: text.contains))
        #expect(text.contains("doesn't mean nothing else was seen"), "an empty filter never reads as all clear")
        #expect(Self.qualifiers.contains(where: IncidentExposureCopy.qualifier(dates: d).lowercased().contains))
        let open = IncidentExposureCopy.openEmptyState(from: IncidentExposureCopy.sampleFrom).lowercased()
        #expect(Self.qualifiers.contains(where: open.contains))
        #expect(open.contains("doesn't mean nothing else was seen"))
        #expect(Self.qualifiers.contains(where: IncidentExposureCopy.openQualifier(from: IncidentExposureCopy.sampleFrom).lowercased().contains))
    }

    /// Every literal in the copy file is in `all`, so a string added there can't skip the guard.
    @Test func everyLiteralInTheCopyFileIsGuarded() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Chat/IncidentExposureCopy.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        let literals = try Regex(#""((?:[^"\\]|\\.)*)""#).captures(in: code)
        #expect(!literals.isEmpty)
        for literal in literals {
            #expect(Self.violations(literal).isEmpty, "\(literal)")
            // A sentence (not a format piece or a month): rendered with the sample dates, it must be guarded.
            let rendered = literal.replacingOccurrences(of: #"\(dates)"#, with: IncidentExposureCopy.sampleDates)
                .replacingOccurrences(of: #"\(from)"#, with: IncidentExposureCopy.sampleFrom)
                .replacingOccurrences(of: #"\u{2013}"#, with: "\u{2013}")
            guard !rendered.contains(#"\("#), rendered.filter({ $0 == " " }).count >= 2 else { continue }
            #expect(IncidentExposureCopy.all.contains(rendered), "\(rendered) is not in IncidentExposureCopy.all")
        }
    }
}

private extension Regex<AnyRegexOutput> {
    func captures(in s: String) -> [String] {
        s.matches(of: self).compactMap { $0.output[1].substring.map(String.init) }
    }
}

/// Audit 1.2.0 LOW (2026-12-09): Think Harder restamped the question to the re-ask, so a question sent sealed inside
/// an incident window left the window, and the chat went unmarked if the re-ask came after it or went plain.
@MainActor struct IncidentExposureReaskTests {
    typealias R = IncidentExposureRuleTests
    static let incident = R.incident([("provider", "nearai")])
    static let afterWindow = R.date("2026-11-20T10:00:00Z")

    @Test(arguments: [true, false])
    func aSealedQuestionReaskedAfterTheWindowIsStillMarked(reaskSealed: Bool) {
        let question = Message(role: .user, content: "q", isE2EE: true)
        question.timestamp = R.date("2026-11-07T10:00:00Z")
        ChatViewModel.restampIfReasked(question, effort: .thinkHarder, now: Self.afterWindow)
        let reply = Message(role: .assistant, content: "a", isE2EE: reaskSealed)
        reply.timestamp = Self.afterWindow.addingTimeInterval(20)
        #expect(question.isE2EE, "the re-ask keeps the original send's sealed flag")
        #expect(question.timestamp == R.date("2026-11-07T10:00:00Z"), "the re-ask keeps the original send's time")
        let result = IncidentExposure.exposure(of: IncidentExposure.turns([question, reply]), incidents: [Self.incident], now: R.now)
        #expect(result.affected)
        #expect(result.marked == [0, 1])
    }
}
