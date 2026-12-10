//
//  ConformanceExposureVectors.swift
//  teemoonTests
//
//  The incident exposure filter (1.1.2 spec INCIDENT_EXPOSURE_FILTER, vectors 1–22, with audit's binding read of
//  2026-11-25: conversation order, several incidents, the qualified empty state, unreadable window bounds, the reply
//  over non-turn rows). Expected outputs are written by hand from the rule, never from the production type.
//

import Foundation
import Testing
@testable import teemoon

struct ExposureVectors: Encodable {
    struct Scope: Encodable { let kind: String; let id: String }
    struct Window: Encodable {
        let from: String
        let to: String?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(from, forKey: .from)
            try c.encode(to, forKey: .to)   // an open incident is an explicit null, as index.json writes it
        }
        enum CodingKeys: String, CodingKey { case from, to }
    }
    struct Incident: Encodable { let status: String; let scope: [Scope]; let window: Window }
    struct Message: Encodable { let role: String; let timestamp: String; let isE2EE: Bool; let imported: Bool }
    struct Chat: Encodable { let imported: Bool; let messages: [Message] }
    struct Expected: Encodable { let affected: Bool; let marked: [Int] }
    struct ExpectedFilter: Encodable { let count: Int; let qualifiedEmpty: Bool }
    struct Case: Encodable {
        let number: Int
        let name: String
        let note: String
        let now: String
        let incidents: [Incident]
        var chat: Chat? = nil
        var expected: Expected? = nil
        /// Case 17 only: every chat in the store, and the filter they make.
        var store: [Chat]? = nil
        var expectedFilter: ExpectedFilter? = nil
        /// How many of `incidents` the index decode drops as unreadable. Absent = 0.
        var expectedUnreadableIncidents: Int? = nil
        /// The wording the first incident takes: "open" (it isn't over) or "closed" (dated). Absent = not checked.
        var expectedWording: String? = nil
    }
    let rule: String
    let harness: String
    let cases: [Case]
}

enum ConformanceExposureVectors {
    static let rule = """
        1) Incidents in scope: every record, open or closed, whose scope has {kind "provider", id "nearai"}. A record \
        scoped only to a model or image marks nothing (no message stores either). A record whose window.from, or a \
        non-null window.to, is neither a date (YYYY-MM-DD) nor an ISO 8601 instant is unreadable: it is dropped like \
        any malformed record, marks nothing, and is counted (unreadableIncidents). \
        2) The widened window: a date-only window.from starts at that date 00:00:00 at UTC+14; a date-only window.to \
        ends at that date 23:59:59 at UTC-12, both inclusive (2026-11-06..2026-11-08 is 2026-11-05T10:00:00Z to \
        2026-11-09T11:59:59Z; anything before 2026-11-09T12:00:00Z). An open record (status not "closed", or window.to \
        null) runs up to now, inclusive, whatever its window.to says: it isn't over, and its copy says new messages may \
        be seen. \
        3) A sealed turn in the window: isE2EE true and timestamp inside the widened window; plain (isE2EE false) \
        turns never count, whatever their time. 4) Affected: at least one sealed turn in the window of an in-scope \
        incident. 5) Messages are in conversation order (the order the request carried them; imported rows first), \
        and the timestamp is used only for the window test, never to reorder. In an affected chat, every message from \
        index 0 through the last in-window sealed message is marked, and when that message is a user row, its reply \
        too: the first assistant row after it, passing over system (non-turn) rows between, wherever its time falls. \
        If a user row comes before any assistant row, there is no reply: a failed sealed send is marked through \
        itself. 6) Several in-scope incidents: affected if any affects it, marked through the \
        furthest point any reaches. 7) The filter: the count of affected chats; at count 0 it is the qualified empty \
        state (qualifiedEmpty true), never a plain "none".
        """
    static let harness = """
        incidents are read as index.json `incidents` records (a map of page path to record), so an unreadable record \
        is dropped by the decode; when expectedUnreadableIncidents is present, the decode's unreadable count must \
        equal it (absent means 0). For a case with chat: exposure(chat.messages in the given order, the readable \
        incidents, now) must equal expected \
        {affected, marked} exactly; marked is ascending indices. The imported flags describe the case: a port that \
        stores a per-row import marker may use it, but conversation order already puts imported rows first, so the \
        prefix marks them. For case 17: filter(exposure of every chat in store) must give expectedFilter.
        """

    static let now = "2026-11-25T12:00:00Z"
    static let nov6to8 = ExposureVectors.Incident(
        status: "closed", scope: [.init(kind: "provider", id: "nearai")], window: .init(from: "2026-11-06", to: "2026-11-08"))

    /// sealed / plain, user / assistant, teemoon / imported.
    static func sy(_ t: String) -> ExposureVectors.Message { .init(role: "system", timestamp: t, isE2EE: false, imported: false) }
    static func us(_ t: String) -> ExposureVectors.Message { .init(role: "user", timestamp: t, isE2EE: true, imported: false) }
    static func rs(_ t: String) -> ExposureVectors.Message { .init(role: "assistant", timestamp: t, isE2EE: true, imported: false) }
    static func up(_ t: String) -> ExposureVectors.Message { .init(role: "user", timestamp: t, isE2EE: false, imported: false) }
    static func ap(_ t: String) -> ExposureVectors.Message { .init(role: "assistant", timestamp: t, isE2EE: false, imported: false) }
    static func ui(_ t: String) -> ExposureVectors.Message { .init(role: "user", timestamp: t, isE2EE: false, imported: true) }
    static func ai(_ t: String) -> ExposureVectors.Message { .init(role: "assistant", timestamp: t, isE2EE: false, imported: true) }

    static func chat(_ m: [ExposureVectors.Message]) -> ExposureVectors.Chat { .init(imported: m.contains(where: \.imported), messages: m) }
    static func hit(_ marked: [Int]) -> ExposureVectors.Expected { .init(affected: true, marked: marked) }
    static let miss = ExposureVectors.Expected(affected: false, marked: [])

    static let cases: [ExposureVectors.Case] = [
        .init(number: 1, name: "from-edge-inside", note: "a sealed user turn at the widened window's first second",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-05T10:00:00Z"), rs("2026-11-05T10:00:20Z"),
                          us("2026-11-20T09:00:00Z"), rs("2026-11-20T09:00:10Z")]),
              expected: hit([0, 1]), expectedWording: "closed"),
        .init(number: 2, name: "from-edge-outside", note: "a sealed turn and its reply one second before the window",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-05T09:59:30Z"), rs("2026-11-05T09:59:59Z")]),
              expected: miss),
        .init(number: 3, name: "to-edge-inside", note: "a sealed turn at the last second; its reply, after the window, is marked",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-09T11:59:59Z"), rs("2026-11-09T12:00:30Z")]),
              expected: hit([0, 1])),
        .init(number: 4, name: "to-edge-outside", note: "a sealed turn at the first second after the window",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-09T12:00:00Z"), rs("2026-11-09T12:00:20Z")]),
              expected: miss),
        .init(number: 5, name: "earlier-turns-marked",
              note: "3 plain turns (another provider) before the window, 1 sealed turn in it, a plain turn after",
              now: now, incidents: [nov6to8],
              chat: chat([up("2026-11-01T08:00:00Z"), ap("2026-11-01T08:00:10Z"), up("2026-11-02T08:00:00Z"),
                          ap("2026-11-02T08:00:10Z"), up("2026-11-03T08:00:00Z"), ap("2026-11-03T08:00:10Z"),
                          us("2026-11-07T08:00:00Z"), rs("2026-11-07T08:00:15Z"),
                          up("2026-11-12T08:00:00Z"), ap("2026-11-12T08:00:10Z")]),
              expected: hit([0, 1, 2, 3, 4, 5, 6, 7])),
        .init(number: 6, name: "later-turns-not-marked", note: "a sealed turn in the window, then sealed turns after it",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-07T08:00:00Z"), rs("2026-11-07T08:00:15Z"),
                          us("2026-11-10T09:00:00Z"), rs("2026-11-10T09:00:15Z"),
                          us("2026-11-21T09:00:00Z"), rs("2026-11-21T09:00:15Z")]),
              expected: hit([0, 1])),
        .init(number: 7, name: "last-in-window-wins", note: "two sealed turns in the window, plain turns between, a sealed turn after",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-06T09:00:00Z"), rs("2026-11-06T09:00:15Z"),
                          up("2026-11-07T09:00:00Z"), ap("2026-11-07T09:00:15Z"),
                          us("2026-11-08T20:00:00Z"), rs("2026-11-08T20:00:30Z"),
                          us("2026-11-15T09:00:00Z"), rs("2026-11-15T09:00:15Z")]),
              expected: hit([0, 1, 2, 3, 4, 5])),
        .init(number: 8, name: "plain-only-in-window", note: "only plain turns in the window (encrypted only); a sealed turn after it",
              now: now, incidents: [nov6to8],
              chat: chat([up("2026-11-07T09:00:00Z"), ap("2026-11-07T09:00:15Z"),
                          up("2026-11-08T09:00:00Z"), ap("2026-11-08T09:00:15Z"),
                          us("2026-11-12T09:00:00Z"), rs("2026-11-12T09:00:15Z")]),
              expected: miss),
        .init(number: 9, name: "on-device-chat", note: "every turn plain, some in the window",
              now: now, incidents: [nov6to8],
              chat: chat([up("2026-11-04T09:00:00Z"), ap("2026-11-04T09:00:15Z"),
                          up("2026-11-07T09:00:00Z"), ap("2026-11-07T09:00:15Z")]),
              expected: miss),
        .init(number: 10, name: "imported-chat", note: "imported near.ai rows timed in the window carry isE2EE false",
              now: now, incidents: [nov6to8],
              chat: chat([ui("2026-11-06T09:00:00Z"), ai("2026-11-06T09:00:01Z"),
                          ui("2026-11-07T09:00:00Z"), ai("2026-11-07T09:00:01Z")]),
              expected: miss),
        .init(number: 11, name: "imported-then-sealed-in-window",
              note: "imported rows, then a teemoon sealed turn in the window: the request carried them",
              now: now, incidents: [nov6to8],
              chat: chat([ui("2026-11-03T09:00:00Z"), ai("2026-11-03T09:00:01Z"),
                          us("2026-11-07T09:00:00Z"), rs("2026-11-07T09:00:15Z"),
                          up("2026-11-12T09:00:00Z"), ap("2026-11-12T09:00:15Z")]),
              expected: hit([0, 1, 2, 3])),
        .init(number: 12, name: "failed-sealed-send", note: "a sealed user turn in the window with no reply, then a user retry later",
              now: now, incidents: [nov6to8],
              chat: chat([up("2026-11-02T09:00:00Z"), ap("2026-11-02T09:00:15Z"), us("2026-11-07T09:00:00Z"),
                          up("2026-11-10T09:00:00Z"), ap("2026-11-10T09:00:15Z")]),
              expected: hit([0, 1, 2])),
        .init(number: 13, name: "reply-only-sealed", note: "a plain user row, then a sealed reply row in the window",
              now: now, incidents: [nov6to8],
              chat: chat([up("2026-11-07T10:00:00Z"), rs("2026-11-07T10:00:20Z"),
                          up("2026-11-12T10:00:00Z"), ap("2026-11-12T10:00:20Z")]),
              expected: hit([0, 1])),
        .init(number: 14, name: "open-incident", note: "window.to null: up to now",
              now: now, incidents: [.init(status: "open", scope: [.init(kind: "provider", id: "nearai")],
                                          window: .init(from: "2026-11-20", to: nil))],
              chat: chat([up("2026-11-18T10:00:00Z"), ap("2026-11-18T10:00:20Z"),
                          us("2026-11-25T11:00:00Z"), rs("2026-11-25T11:00:10Z")]),
              expected: hit([0, 1, 2, 3])),
        .init(number: 15, name: "model-scope-only", note: "scoped only to a model id: unknowable, marks nothing (the expert row says so)",
              now: now, incidents: [.init(status: "closed", scope: [.init(kind: "model", id: "zai-org/GLM-5.3-Flash")],
                                          window: .init(from: "2026-11-06", to: "2026-11-08"))],
              chat: chat([us("2026-11-07T10:00:00Z"), rs("2026-11-07T10:00:20Z")]),
              expected: miss),
        .init(number: 16, name: "empty-chat", note: "no messages",
              now: now, incidents: [nov6to8], chat: chat([]), expected: miss),
        .init(number: 17, name: "empty-filter", note: "no affected chat in the store: count 0, the qualified empty state",
              now: now, incidents: [nov6to8],
              store: [chat([us("2026-11-05T09:59:30Z"), rs("2026-11-05T09:59:59Z")]),
                      chat([up("2026-11-07T09:00:00Z"), ap("2026-11-07T09:00:15Z")]),
                      chat([ui("2026-11-07T09:00:00Z"), ai("2026-11-07T09:00:01Z")]),
                      chat([])],
              expectedFilter: .init(count: 0, qualifiedEmpty: true)),
        .init(number: 18, name: "imported-rows-later-times",
              note: "imported rows lead the conversation but carry near.ai times later than the sealed teemoon turn after them",
              now: now, incidents: [nov6to8],
              chat: chat([ui("2026-11-20T10:00:00Z"), ai("2026-11-20T10:00:01Z"),
                          us("2026-11-07T10:00:00Z"), rs("2026-11-07T10:00:20Z"),
                          up("2026-11-22T10:00:00Z"), ap("2026-11-22T10:00:20Z")]),
              expected: hit([0, 1, 2, 3])),
        .init(number: 19, name: "two-overlapping-incidents",
              note: "two provider:nearai records with overlapping windows, a sealed turn in each: the furthest reach",
              now: now, incidents: [nov6to8, .init(status: "closed", scope: [.init(kind: "provider", id: "nearai")],
                                                  window: .init(from: "2026-11-08", to: "2026-11-10"))],
              chat: chat([us("2026-11-07T10:00:00Z"), rs("2026-11-07T10:00:20Z"),
                          up("2026-11-09T05:00:00Z"), ap("2026-11-09T05:00:20Z"),
                          us("2026-11-10T20:00:00Z"), rs("2026-11-10T20:00:15Z"),
                          us("2026-11-15T10:00:00Z"), rs("2026-11-15T10:00:20Z")]),
              expected: hit([0, 1, 2, 3, 4, 5])),
        .init(number: 20, name: "unreadable-window-bound",
              note: "window.from is neither a date nor an instant: the record is dropped and counted, nothing is marked",
              now: now, incidents: [.init(status: "closed", scope: [.init(kind: "provider", id: "nearai")],
                                          window: .init(from: "not-a-date", to: "2026-11-08"))],
              chat: chat([us("2026-11-07T10:00:00Z"), rs("2026-11-07T10:00:20Z")]),
              expected: miss, expectedUnreadableIncidents: 1),
        .init(number: 21, name: "system-row-before-reply",
              note: "a sealed user row at the window's end, a system row, then the reply after the window: found past the system row",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-09T11:59:50Z"), sy("2026-11-09T11:59:51Z"), rs("2026-11-09T12:00:30Z"),
                          up("2026-11-12T10:00:00Z"), ap("2026-11-12T10:00:20Z")]),
              expected: hit([0, 1, 2])),
        .init(number: 22, name: "user-row-before-reply",
              note: "a sealed user row with no reply, then a plain user row and its reply: marked through the sealed row only",
              now: now, incidents: [nov6to8],
              chat: chat([us("2026-11-07T10:00:00Z"), up("2026-11-07T10:05:00Z"), ap("2026-11-07T10:05:20Z")]),
              expected: hit([0])),
        .init(number: 23, name: "open-with-end-date",
              note: "status open with an end date (index_page.py allows it): the open wording, naming the first day; marked up to now, past the end date",
              now: now, incidents: [.init(status: "open", scope: [.init(kind: "provider", id: "nearai")],
                                          window: .init(from: "2026-11-06", to: "2026-11-08"))],
              chat: chat([us("2026-11-07T10:00:00Z"), rs("2026-11-07T10:00:20Z"),
                          us("2026-11-20T09:00:00Z"), rs("2026-11-20T09:00:10Z")]),
              expected: hit([0, 1, 2, 3]), expectedWording: "open"),
        .init(number: 24, name: "open-without-end-date",
              note: "status open, window.to null: the open wording",
              now: now, incidents: [.init(status: "open", scope: [.init(kind: "provider", id: "nearai")],
                                          window: .init(from: "2026-11-06", to: nil))],
              chat: chat([us("2026-11-20T09:00:00Z"), rs("2026-11-20T09:00:10Z")]),
              expected: hit([0, 1]), expectedWording: "open"),
        .init(number: 25, name: "open-sealed-only-after-end-date",
              note: "status open with an end date; the only sealed send is after window.to: still marked (open runs up to now)",
              now: now, incidents: [.init(status: "open", scope: [.init(kind: "provider", id: "nearai")],
                                          window: .init(from: "2026-11-06", to: "2026-11-08"))],
              chat: chat([up("2026-11-07T10:00:00Z"), ap("2026-11-07T10:00:20Z"),
                          us("2026-11-20T09:00:00Z"), rs("2026-11-20T09:00:10Z")]),
              expected: hit([0, 1, 2, 3]), expectedWording: "open"),
    ]

    static func exposure() -> ExposureVectors {
        ExposureVectors(rule: rule, harness: harness, cases: cases)
    }

    // MARK: the harness, through the production type

    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    /// Through the index decode, as the app reads them: an unreadable record never reaches the rule.
    static func decoded(_ c: ExposureVectors.Case) throws -> AuditIndex.Incidents {
        let map = Dictionary(uniqueKeysWithValues: c.incidents.enumerated().map { ("incidents/\($0.offset).md", $0.element) })
        return try JSONDecoder().decode(AuditIndex.Incidents.self, from: JSONEncoder().encode(map))
    }

    static func incidents(_ c: ExposureVectors.Case) throws -> [AuditIndex.Incident] {
        try decoded(c).records.sorted { $0.key < $1.key }.map(\.value)
    }

    static func turns(_ chat: ExposureVectors.Chat) -> [IncidentExposure.Turn] {
        chat.messages.map { .init(role: Role(rawValue: $0.role)!, timestamp: date($0.timestamp), isE2EE: $0.isE2EE) }
    }

    static func run(_ c: ExposureVectors.Case, _ chat: ExposureVectors.Chat) throws -> IncidentExposure.Result {
        IncidentExposure.exposure(of: turns(chat), incidents: try incidents(c), now: date(c.now))
    }
}

struct ConformanceExposureTests {

    @Test(arguments: ConformanceExposureVectors.cases.filter { $0.chat != nil }.map(\.number))
    func everyChatCaseMarksAsTheRuleSays(_ number: Int) throws {
        let c = try #require(ConformanceExposureVectors.cases.first { $0.number == number })
        let result = try ConformanceExposureVectors.run(c, try #require(c.chat))
        let expected = try #require(c.expected)
        #expect(result == IncidentExposure.Result(affected: expected.affected, marked: expected.marked), "\(c.number) \(c.name)")
        #expect(try ConformanceExposureVectors.decoded(c).unreadable == (c.expectedUnreadableIncidents ?? 0), "\(c.number) \(c.name)")
    }

    /// Audit 2026-11-26: open = status != "closed" OR no end date; the copy follows the record, not just its window.
    @Test(arguments: ConformanceExposureVectors.cases.filter { $0.expectedWording != nil }.map(\.number))
    func everyWordingCaseTakesTheRightWording(_ number: Int) throws {
        let c = try #require(ConformanceExposureVectors.cases.first { $0.number == number })
        let incident = try #require(try ConformanceExposureVectors.incidents(c).first)
        let open = c.expectedWording == "open"
        let first = IncidentExposureCopy.dates(.init(from: incident.window.from, to: nil))
        #expect(IncidentExposureCopy.isOpen(incident) == open, "\(c.number) \(c.name)")
        #expect(IncidentExposureCopy.divider(incident) == (open ? IncidentExposureCopy.openDivider(from: first)
                                                              : IncidentExposureCopy.divider(dates: IncidentExposureCopy.dates(incident.window))),
                "\(c.number) \(c.name)")
    }

    @Test func theEmptyFilterIsQualified() throws {
        let c = try #require(ConformanceExposureVectors.cases.first { $0.number == 17 })
        let filter = IncidentExposure.filter(try #require(c.store).map { try ConformanceExposureVectors.run(c, $0) })
        let expected = try #require(c.expectedFilter)
        #expect(filter.count == expected.count)
        #expect(filter.qualifiedEmpty == expected.qualifiedEmpty)
        #expect(filter == .qualifiedEmpty)
    }

    @Test func theKitHasEverySpecVector() {
        #expect(Set(ConformanceExposureVectors.cases.map(\.number)) == Set(1...25))
        #expect(ConformanceExposureVectors.cases.count == 25)
    }

    @Test func importedRowsLeadEveryConversation() {
        for c in ConformanceExposureVectors.cases {
            for chat in (c.chat.map { [$0] } ?? []) + (c.store ?? []) {
                let firstTeemoon = chat.messages.firstIndex { !$0.imported } ?? chat.messages.count
                #expect(chat.messages[firstTeemoon...].allSatisfy { !$0.imported }, "\(c.name)")
                #expect(chat.messages.filter(\.imported).allSatisfy { !$0.isE2EE }, "\(c.name)")
            }
        }
    }

    @Test func itsKitVersion() {
        #expect(ConformanceVectors.kitVersion(for: "exposure") == "0.4.0")
    }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("exposure.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "exposure"), fixtureClass: "exposure",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceExposureVectors.exposure()))
        #expect(committed == fresh, "conformance/exposure.json is stale: run make conformance")
    }
}
