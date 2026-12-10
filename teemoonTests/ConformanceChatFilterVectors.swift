//
//  ConformanceChatFilterVectors.swift
//  teemoonTests
//
//  The chats list's filters as data (1.2.0 chat filter; pm evidence/design-system/chat-filter/chatfilter-kit-proposal.md,
//  android ChatFilter.kt at 72931a3c): which filters show, which is active, which chats the list keeps. A predicate is
//  not serialisable, so a vector states it by the thread ids it keeps. Expected values are written by hand from the rule.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

struct ChatFilterVectors: Encodable {
    struct ShownWhen: Encodable, Equatable { let inactive: Bool; let active: Bool }
    struct Link: Encodable, Equatable { let label: String; let url: String }
    struct Filter: Encodable {
        let id: String
        let label: String
        let keeps: [String]
        let count: Int
        let shownWhen: ShownWhen
        let qualifier: String?
        let link: Link?
        let warn: Bool
        let offersDeleteAll: Bool

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id); try c.encode(label, forKey: .label); try c.encode(keeps, forKey: .keeps)
            try c.encode(count, forKey: .count); try c.encode(shownWhen, forKey: .shownWhen)
            try c.encode(qualifier, forKey: .qualifier); try c.encode(link, forKey: .link); try c.encode(warn, forKey: .warn)
            try c.encode(offersDeleteAll, forKey: .offersDeleteAll)
        }
        enum CodingKeys: String, CodingKey { case id, label, keeps, count, shownWhen, qualifier, link, warn, offersDeleteAll }
    }
    struct Expected: Encodable {
        let resolvedActiveId: String?
        let shownIds: [String]
        let rowShown: Bool
        let listed: [String]
        let qualifier: String?
        let link: Link?
        let emptyResult: Bool
        let deleteOffered: Bool

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(resolvedActiveId, forKey: .resolvedActiveId); try c.encode(shownIds, forKey: .shownIds)
            try c.encode(rowShown, forKey: .rowShown); try c.encode(listed, forKey: .listed)
            try c.encode(qualifier, forKey: .qualifier); try c.encode(link, forKey: .link)
            try c.encode(emptyResult, forKey: .emptyResult); try c.encode(deleteOffered, forKey: .deleteOffered)
        }
        enum CodingKeys: String, CodingKey { case resolvedActiveId, shownIds, rowShown, listed, qualifier, link, emptyResult, deleteOffered }
    }
    struct Case: Encodable {
        let number: Int
        let name: String
        let note: String
        let threads: [String]
        let filters: [Filter]
        let activeId: String?
        let expected: Expected

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(number, forKey: .number); try c.encode(name, forKey: .name); try c.encode(note, forKey: .note)
            try c.encode(threads, forKey: .threads); try c.encode(filters, forKey: .filters)
            try c.encode(activeId, forKey: .activeId); try c.encode(expected, forKey: .expected)
        }
        enum CodingKeys: String, CodingKey { case number, name, note, threads, filters, activeId, expected }
    }
    /// The exposure filter's offer (its shownWhen[filtering]) from what the app knows; the list cases take it as input.
    struct ShowCase: Encodable {
        let number: Int
        let name: String
        let note: String
        let incidentPublished: Bool
        let nearaiConfigured: Bool
        let sealedHistory: Bool
        let importedHistory: Bool
        let everyday: Bool
        let marked: Int
        let filtering: Bool
        let shown: Bool
    }
    let rules: [String: String]
    let cases: [Case]
    let exposureShown: [ShowCase]
}

enum ConformanceChatFilterVectors {
    static let rules: [String: String] = [
        "resolve": "resolvedActiveId is activeId when a filter with that id is in filters, else null: an active filter that disappears resets the list to no filter.",
        "shown": "shownIds: the filters whose shownWhen[active] is true, where active means id == resolvedActiveId, in the order given. rowShown: shownIds is not empty (\"all\" is drawn first whenever any filter shows).",
        "apply": "listed: the threads the resolved active filter keeps, in thread order; every thread with none. Search runs inside it.",
        "qualifier": "qualifier: the resolved active filter's qualifier, else null. The list draws it word for word and composes nothing about the chats that do not match.",
        "deleteOffered": "deleteOffered: the resolved active filter has offersDeleteAll and count > 0.",
        "link": "link: the resolved active filter's link when it has a qualifier, else null. The list draws it after the qualifier, at any count, word for word.",
        "emptyResult": "emptyResult: the resolved active filter has a qualifier and listed is empty. The list draws the qualifier and its link as the result, never a plain \"no results\".",
        "exposureShown": "exposureShown: the exposure filter's shownWhen[filtering] is (incidentPublished and (nearaiConfigured or sealedHistory or importedHistory)) or filtering. everyday and marked do not change it (the maintainer, pm 2026-12-06).",
    ]

    // The approved strings, word for word (IncidentExposureCopy; the maintainer 2026-11-26 / 2026-11-28) for the closed
    // 2026-11-06..2026-11-08 provider:nearai record.
    static let label = "may have been exposed"
    static let qualifier = "encrypted near.ai messages sent during the 6–8 november incident. teemoon can't tell which unencrypted near.ai messages were sent then, so other chats may also have been seen."
    static let emptyState = "teemoon found no encrypted near.ai messages from 6–8 nov. that doesn't mean nothing else was seen."
    static let threads = ["t1", "t2", "t3"]
    /// The divider's approved link (IncidentExposureCopy.dividerLink) to the record's page (IncidentNotice.url).
    static let whatHappened = ChatFilterVectors.Link(
        label: "what happened", url: "https://github.com/teemoonai/audits/blob/main/incidents/2026-11-06-nearai-sglang.md")

    static let exposedMarked = ChatFilterVectors.Filter(
        id: "exposed", label: label, keeps: ["t1"], count: 1, shownWhen: .init(inactive: true, active: true),
        qualifier: qualifier, link: whatHappened, warn: true, offersDeleteAll: true)
    /// Not a near.ai user: offered only when asked for.
    static let exposedNone = ChatFilterVectors.Filter(
        id: "exposed", label: label, keeps: [], count: 0, shownWhen: .init(inactive: false, active: true),
        qualifier: emptyState, link: whatHappened, warn: true, offersDeleteAll: true)
    /// A near.ai user with nothing marked: offered, and the empty state answers.
    static let exposedNoneNearAI = ChatFilterVectors.Filter(
        id: "exposed", label: label, keeps: [], count: 0, shownWhen: .init(inactive: true, active: true),
        qualifier: emptyState, link: whatHappened, warn: true, offersDeleteAll: true)
    /// A fixture filter: its label is never shipped wording (no second filter has approved copy).
    static let fixtureB = ChatFilterVectors.Filter(
        id: "fixture-b", label: "fixture-b", keeps: ["t2", "t3"], count: 2, shownWhen: .init(inactive: true, active: true),
        qualifier: nil, link: nil, warn: false, offersDeleteAll: false)

    static let cases: [ChatFilterVectors.Case] = [
        .init(number: 1, name: "exposed-marked-active",
              note: "one chat marked; opened filtered: the list keeps it, the dated qualifier shows, delete is offered",
              threads: threads, filters: [exposedMarked], activeId: "exposed",
              expected: .init(resolvedActiveId: "exposed", shownIds: ["exposed"], rowShown: true, listed: ["t1"],
                              qualifier: qualifier, link: whatHappened, emptyResult: false, deleteOffered: true)),
        .init(number: 2, name: "exposed-not-nearai-user",
              note: "not a near.ai user (the maintainer, pm 2026-12-06): the filter is not offered and the row is hidden",
              threads: threads, filters: [exposedNone], activeId: nil,
              expected: .init(resolvedActiveId: nil, shownIds: [], rowShown: false, listed: threads,
                              qualifier: nil, link: nil, emptyResult: false, deleteOffered: false)),
        .init(number: 3, name: "exposed-none-marked-active",
              note: "opened from the expert row with nothing marked: the qualified empty state, never a plain 'none' (audit condition 3)",
              threads: threads, filters: [exposedNone], activeId: "exposed",
              expected: .init(resolvedActiveId: "exposed", shownIds: ["exposed"], rowShown: true, listed: [],
                              qualifier: emptyState, link: whatHappened, emptyResult: true, deleteOffered: false)),
        .init(number: 4, name: "active-id-disappeared",
              note: "the active id is not in the list: none, the whole list",
              threads: threads, filters: [exposedMarked], activeId: "gone",
              expected: .init(resolvedActiveId: nil, shownIds: ["exposed"], rowShown: true, listed: threads,
                              qualifier: nil, link: nil, emptyResult: false, deleteOffered: false)),
        .init(number: 5, name: "two-filters-fixture-active",
              note: "two filters coexist, in the order given; the active one without a qualifier or delete draws neither (fixture label, not wording)",
              threads: threads, filters: [exposedMarked, fixtureB], activeId: "fixture-b",
              expected: .init(resolvedActiveId: "fixture-b", shownIds: ["exposed", "fixture-b"], rowShown: true,
                              listed: ["t2", "t3"], qualifier: nil, link: nil, emptyResult: false, deleteOffered: false)),
        .init(number: 6, name: "exposed-nearai-user-none-marked-inactive",
              note: "a near.ai user with nothing marked: the filter is offered, so they can ask whether a chat was exposed (pm 2026-12-06)",
              threads: threads, filters: [exposedNoneNearAI], activeId: nil,
              expected: .init(resolvedActiveId: nil, shownIds: ["exposed"], rowShown: true, listed: threads,
                              qualifier: nil, link: nil, emptyResult: false, deleteOffered: false)),
        .init(number: 7, name: "exposed-nearai-user-none-marked-active",
              note: "the near.ai user picks it: no chat is kept, and the empty state with its link is the result",
              threads: threads, filters: [exposedNoneNearAI], activeId: "exposed",
              expected: .init(resolvedActiveId: "exposed", shownIds: ["exposed"], rowShown: true, listed: [],
                              qualifier: emptyState, link: whatHappened, emptyResult: true, deleteOffered: false)),
        .init(number: 8, name: "exposed-marked-outside-everyday",
              note: "the incident is past its everyday period: a near.ai user is still offered the filter (exposureShown 5)",
              threads: threads, filters: [exposedMarked], activeId: nil,
              expected: .init(resolvedActiveId: nil, shownIds: ["exposed"], rowShown: true, listed: threads,
                              qualifier: nil, link: nil, emptyResult: false, deleteOffered: false)),
    ]

    static let exposureShown: [ChatFilterVectors.ShowCase] = [
        .init(number: 1, name: "configured-nothing-marked", note: "a near.ai place or key, nothing marked",
              incidentPublished: true, nearaiConfigured: true, sealedHistory: false, importedHistory: false,
              everyday: true, marked: 0, filtering: false, shown: true),
        .init(number: 2, name: "sealed-history-only", note: "near.ai removed; an encrypted message is stored",
              incidentPublished: true, nearaiConfigured: false, sealedHistory: true, importedHistory: false,
              everyday: true, marked: 1, filtering: false, shown: true),
        .init(number: 3, name: "imported-only", note: "only imported near.ai chats",
              incidentPublished: true, nearaiConfigured: false, sealedHistory: false, importedHistory: true,
              everyday: true, marked: 0, filtering: false, shown: true),
        .init(number: 4, name: "not-a-nearai-user", note: "no near.ai place, key, encrypted message or import",
              incidentPublished: true, nearaiConfigured: false, sealedHistory: false, importedHistory: false,
              everyday: true, marked: 0, filtering: false, shown: false),
        .init(number: 5, name: "outside-everyday-marked", note: "past the everyday period, chats marked",
              incidentPublished: true, nearaiConfigured: false, sealedHistory: true, importedHistory: false,
              everyday: false, marked: 1, filtering: false, shown: true),
        .init(number: 6, name: "outside-everyday-nothing-marked", note: "past the everyday period, nothing marked",
              incidentPublished: true, nearaiConfigured: true, sealedHistory: false, importedHistory: false,
              everyday: false, marked: 0, filtering: false, shown: true),
        .init(number: 7, name: "no-published-incident", note: "no published near.ai incident",
              incidentPublished: false, nearaiConfigured: true, sealedHistory: true, importedHistory: false,
              everyday: false, marked: 0, filtering: false, shown: false),
        .init(number: 8, name: "asked-for", note: "opened filtered from the expert row or the incident sheet",
              incidentPublished: true, nearaiConfigured: false, sealedHistory: false, importedHistory: false,
              everyday: false, marked: 0, filtering: true, shown: true),
    ]

    static func chatFilter() -> ChatFilterVectors { .init(rules: rules, cases: cases, exposureShown: exposureShown) }

    /// The vector's thread ids as the list's ids.
    static func uuid(_ id: String) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", threads.firstIndex(of: id).map { $0 + 1 } ?? 99))!
    }

    static func swift(_ f: ChatFilterVectors.Filter) -> ChatFilter {
        let keeps = Set(f.keeps.map(uuid))
        return ChatFilter(id: f.id, label: f.label, keeps: { keeps.contains($0) }, count: f.count,
                          shownWhen: { $0 ? f.shownWhen.active : f.shownWhen.inactive },
                          qualifier: f.qualifier, link: f.link.map { ChatFilter.Link(label: $0.label, url: URL(string: $0.url)!) },
                          warn: f.warn, offersDeleteAll: f.offersDeleteAll)
    }

    /// The committed file's sha256. A change to chatfilter.json moves this and `kitVersionByClass["chatfilter"]` together.
    static let sha256 = "ab666a0da187379f64fdc5295479073522aad3c95da80a87da731591e8cfa02f"
}

@MainActor
struct ConformanceChatFilterTests {
    @Test(arguments: ConformanceChatFilterVectors.cases.indices)
    func everyCaseResolvesAsTheRuleSays(_ i: Int) {
        let c = ConformanceChatFilterVectors.cases[i]
        let filters = c.filters.map(ConformanceChatFilterVectors.swift)
        let resolved = ChatFilters.resolve(filters, activeID: c.activeId)
        #expect(resolved == c.expected.resolvedActiveId, "\(c.name)")
        #expect(ChatFilters.shown(filters, activeID: c.activeId).map(\.id) == c.expected.shownIds, "\(c.name)")
        #expect(ChatFilters.rowShown(filters, activeID: c.activeId) == c.expected.rowShown, "\(c.name)")
        let active = ChatFilters.active(filters, activeID: c.activeId)
        let ids = c.threads.map(ConformanceChatFilterVectors.uuid)
        #expect(ChatFilters.apply(ids, active: active, id: { $0 }) == c.expected.listed.map(ConformanceChatFilterVectors.uuid),
                "\(c.name)")
        let bar = ChatFilterBar(filters: filters, activeID: c.activeId)
        #expect(bar.qualifier == c.expected.qualifier, "\(c.name)")
        #expect(bar.link.map { ChatFilterVectors.Link(label: $0.label, url: $0.url.absoluteString) } == c.expected.link, "\(c.name)")
        #expect(bar.emptyResult(ids, id: { $0 }) == c.expected.emptyResult, "\(c.name)")
        #expect(bar.deleteOffered == c.expected.deleteOffered, "\(c.name)")
        #expect(bar.buttonShown == c.expected.rowShown, "\(c.name)")
    }

    /// The vectors' exposure strings are what production hands the list for the fixture incident, word for word.
    @Test func theExposureFilterIsTheVectorsFirstInstance() throws {
        let index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        let incidents = ExposureFilter.incidents(AuditIndex(fixedIndex: index, loadedAt: Date()))
        let now = ISO8601DateFormatter().date(from: "2026-11-26T12:00:00Z")!
        let none = ExposureFilter.state(incidents, candidates: [:], nearaiUser: false, now: now)
        let nearaiNone = ExposureFilter.state(incidents, candidates: [:], nearaiUser: true, now: now)
        let named = try #require(none.qualifier)
        let t1 = ConformanceChatFilterVectors.uuid("t1")
        let marked = ExposureFilter.State(byChat: [t1: named], qualifier: named, onList: true, reachableFromExpert: true, nearaiUser: true)
        for (state, vector) in [(marked, ConformanceChatFilterVectors.exposedMarked), (none, ConformanceChatFilterVectors.exposedNone),
                                (nearaiNone, ConformanceChatFilterVectors.exposedNoneNearAI)] {
            let f = state.chatFilter()
            #expect(f.id == vector.id && f.id == ExposureFilter.chatFilterID)
            #expect(f.label == vector.label)
            #expect(f.count == vector.count)
            #expect(f.qualifier == vector.qualifier)
            #expect(f.link.map { ChatFilterVectors.Link(label: $0.label, url: $0.url.absoluteString) } == vector.link, "\(vector.shownWhen)")
            #expect(f.warn == vector.warn && f.offersDeleteAll == vector.offersDeleteAll)
            #expect(f.shownWhen(false) == vector.shownWhen.inactive && f.shownWhen(true) == vector.shownWhen.active)
            #expect(ConformanceChatFilterVectors.threads.map(ConformanceChatFilterVectors.uuid).filter(f.keeps)
                    == vector.keeps.map(ConformanceChatFilterVectors.uuid))
        }
    }

    /// The exposure filter's offer, per the kit's exposureShown table (the maintainer, pm 2026-12-06 12:30).
    @Test(arguments: ConformanceChatFilterVectors.exposureShown.indices)
    func theExposureFilterIsOfferedAsTheKitSays(_ i: Int) throws {
        let c = ConformanceChatFilterVectors.exposureShown[i]
        let index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        let incidents = ExposureFilter.incidents(AuditIndex(fixedIndex: index, loadedAt: Date()))
        let named = try #require(ExposureFilter.state(incidents, candidates: [:], nearaiUser: true, now: Date()).qualifier)
        var byChat: [UUID: ExposureFilter.Named] = [:]
        for _ in 0..<c.marked { byChat[UUID()] = named }
        let user = ExposureFilter.isNearAIUser(configured: c.nearaiConfigured, sealedHistory: c.sealedHistory,
                                               importedHistory: c.importedHistory)
        let state = ExposureFilter.State(byChat: byChat, qualifier: c.incidentPublished ? named : nil, onList: c.everyday,
                                         reachableFromExpert: c.incidentPublished, nearaiUser: user)
        #expect(state.chipsShown(filtering: c.filtering) == c.shown, "\(c.name)")
        #expect(state.chatFilter().shownWhen(c.filtering) == c.shown, "\(c.name)")
    }

    @Test func itsKitVersion() { #expect(ConformanceVectors.kitVersion(for: "chatfilter") == "0.2.0") }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("chatfilter.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "chatfilter"), fixtureClass: "chatfilter",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceChatFilterVectors.chatFilter()))
        #expect(committed == fresh, "conformance/chatfilter.json is stale: run make conformance")
        let digest = SHA256.hash(data: committed).map { String(format: "%02x", $0) }.joined()
        #expect(digest == ConformanceChatFilterVectors.sha256, "chatfilter.json moved: bump its kit version with the pin")
    }
}
