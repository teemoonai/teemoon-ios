//
//  ConformanceIncidentWarningVectors.swift
//  teemoonTests
//
//  The provider-incident warning (1.1.2; the maintainer 2026-11-25, audits README `incidents`): which incidents match
//  a chat by the narrowest scope given, and whether they warn on the everyday screen (open, or closed until 30 days
//  after the later of the widened window end and this device's first load of it) or in the expert view only. Expected outputs are written by hand from the rule,
//  never from the production type.
//

import Foundation
import Testing
@testable import teemoon

struct IncidentWarningVectors: Encodable {
    struct Incident: Encodable {
        let page: String
        let status: String
        let summary: String
        let scope: [ExposureVectors.Scope]
        let window: ExposureVectors.Window
        /// When this device first loaded the record (an instant); null: no record, read as now.
        var firstSeen: String? = nil
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(page, forKey: .page); try c.encode(status, forKey: .status); try c.encode(summary, forKey: .summary)
            try c.encode(scope, forKey: .scope); try c.encode(window, forKey: .window); try c.encode(firstSeen, forKey: .firstSeen)
        }
        enum CodingKeys: String, CodingKey { case page, status, summary, scope, window, firstSeen }
        func seen(_ at: String?) -> Incident { var c = self; c.firstSeen = at; return c }
    }
    struct PathImage: Encodable { let image: String; let digest: String }
    struct KnownImage: Encodable {
        let image: String
        /// null for a tag-pinned row: it can't rule out any digest of its repository.
        let digest: String?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(image, forKey: .image)
            try c.encode(digest, forKey: .digest)
        }
        enum CodingKeys: String, CodingKey { case image, digest }
    }
    struct Chat: Encodable {
        /// The incident provider id the chat's provider answers to ("nearai" for a near.ai chat).
        let provider: String
        let model: String
        /// The images of the resolved chat path's hops; null when the path is unresolved (or a hop's image unread).
        let pathImages: [PathImage]?
        /// For an unresolved path: every image the chat could reach; null when that can't be told.
        let knownImages: [KnownImage]?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(provider, forKey: .provider)
            try c.encode(model, forKey: .model)
            try c.encode(pathImages, forKey: .pathImages)
            try c.encode(knownImages, forKey: .knownImages)
        }
        enum CodingKeys: String, CodingKey { case provider, model, pathImages, knownImages }
    }
    struct Expected: Encodable {
        /// "everyday", "expertOnly" or "none".
        let level: String
        struct Matched: Encodable, Equatable { let page: String; let unplaced: Bool }
        /// Every matching incident by page, ascending, each with whether it could be placed on the chat's path.
        let matching: [Matched]
        /// Any matching record unplaced.
        let anyUnplaced: Bool
    }
    struct Case: Encodable {
        let number: Int
        let name: String
        let note: String
        let now: String
        let incidents: [Incident]
        let chat: Chat
        let expected: Expected
    }
    /// This device's first-seen record is keyed per incident: scope and window (audit 2026-12-08).
    struct KeyCase: Encodable {
        let name: String
        let note: String
        let incident: Incident
        let key: String
    }
    let rule: String
    let harness: String
    let cases: [Case]
    let firstSeenKeyRule: String
    let firstSeenKeys: [KeyCase]
}

enum ConformanceIncidentWarningVectors {
    static let rule = """
        1) Match, by the narrowest scope the record gives. A record whose scope names a provider matches only a chat \
        with one of those providers (near.ai's id is "nearai"). Then: if the scope has image entries \
        ("<repo>@sha256:<hex>"), the record matches when one of those digests is the digest of an image on the chat's \
        resolved path (any hop). When the path is unresolved (pathImages null), fail toward the warning: the record \
        matches, unplaced, unless knownImages is given and rules every one of its digests out. knownImages rules a \
        digest out when no entry carries that digest and no digest-less entry names the same repository (compared \
        without registry host, "library/" or tag); knownImages null is "can't tell" and rules nothing out. A placed \
        match needs the digest on a hop; a resolved path without it is no match, whatever knownImages says. Else, if \
        it has model entries, it matches when one equals the chat's model id. Else (provider only) it matches every chat with that provider. A narrower entry \
        that does not match means no match, even though the provider matches. \
        2) Level of a matching record: status "open" is everyday, whatever its window. Status "closed" is everyday \
        while now is before the LATER of its widened window end and its firstSeen, plus 30 days, and expertOnly from \
        that instant on (the maintainer 2026-12-08: a month from when this device first shows it, never ending before \
        the window's own 30 days). firstSeen is when this device first loaded the record into its index, recorded \
        once and never overwritten; a record with firstSeen null has not been recorded yet and reads as now (the app \
        records it on the index load that shows it). The widened end of a date-only window.to is the end of that date \
        at UTC-12 (the exposure filter's widening): 2026-11-08 ends at 2026-11-09T12:00:00Z. \
        3) Several records: the level is the strongest over the matching ones (everyday, then expertOnly, then none); \
        matching lists every matching record, whatever its level, each with its own unplaced: true only for an \
        image-scoped record matched on an unresolved path; a model or provider match never needs the path and is \
        never unplaced. anyUnplaced is true when any matching record is unplaced. No match: none, matching empty, \
        anyUnplaced false.
        """
    static let harness = """
        Read incidents as index.json `incidents` records (a map of page to {status, summary, scope, window}); each \
        incident's firstSeen is this device's record for it, not part of index.json. \
        evaluate(the records with their firstSeen, chat.provider, chat.model, chat.pathImages, chat.knownImages, now) must give \
        expected.level, expected.anyUnplaced and, as the matching records by page in ascending order with each one's \
        unplaced, expected.matching.
        """

    static let sglang = "docker.io/nearaidev/sglang"
    static let onPath = "2321e3c217f0757fe285187d28553183f051b8d1ceccb0deb6a7459c43ed3a45"
    static let offPath = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
    static let glm = "z-ai/glm-5.3-flash"
    static let qwen = "Qwen/Qwen3.6-35B-A3B"

    static let livePage = "incidents/2026-11-06-nearai-sglang.md"
    /// audits 39eed56 index.json, verbatim (sources left out: the rule never reads them).
    static let live = IncidentWarningVectors.Incident(
        page: livePage, status: "closed",
        summary: "Between 6 and 8 November 2026, an attacker ran code inside one near.ai server through a flaw in its SGLang engine and could see requests in progress there, encrypted ones included; near.ai says it is fixed.",
        scope: [.init(kind: "provider", id: "nearai")], window: .init(from: "2026-11-06", to: "2026-11-08"))

    static func record(_ page: String, _ status: String, _ scope: [ExposureVectors.Scope],
                       _ from: String, _ to: String?) -> IncidentWarningVectors.Incident {
        .init(page: "incidents/\(page).md", status: status, summary: "s", scope: scope, window: .init(from: from, to: to))
    }
    static let nearai = ExposureVectors.Scope(kind: "provider", id: "nearai")
    static func image(_ digest: String) -> ExposureVectors.Scope { .init(kind: "image", id: "\(sglang)@sha256:\(digest)") }
    static func model(_ id: String) -> ExposureVectors.Scope { .init(kind: "model", id: id) }

    /// `images` nil: the path is unresolved. `known` nil: can't tell; a digest "" is a tag-pinned sglang row.
    static func chat(_ provider: String = "nearai", model: String = glm, images: [String]? = nil,
                     known: [String]? = nil) -> IncidentWarningVectors.Chat {
        .init(provider: provider, model: model, pathImages: images?.map { .init(image: sglang, digest: $0) },
              knownImages: known?.map { .init(image: $0.isEmpty ? "\(sglang):v0.5.23" : sglang, digest: $0.isEmpty ? nil : $0) })
    }
    /// `unplaced`: the pages among `pages` matched unplaced.
    static func expect(_ level: String, _ pages: String..., unplaced: Set<String> = []) -> IncidentWarningVectors.Expected {
        let matched = pages.map { p in
            IncidentWarningVectors.Expected.Matched(page: p.hasPrefix("incidents/") ? p : "incidents/\(p).md", unplaced: unplaced.contains(p))
        }
        return .init(level: level, matching: matched, anyUnplaced: !unplaced.isEmpty)
    }
    static let imageOpen = record("e-image", "open", [nearai, image(onPath)], "2026-11-20", nil)
    static let imageClosed = record("e-image", "closed", [nearai, image(onPath)], "2026-09-01", "2026-09-02")

    static let now = "2026-11-25T12:00:00Z"
    static let closed = record("b-closed", "closed", [nearai], "2026-11-06", "2026-11-08").seen(seenDuring)
    /// Seen while the window ran: the month runs from the widened end.
    static let seenDuring = "2026-11-07T00:00:00Z"
    static let gOld = record("g-old", "closed", [nearai], "2026-09-01", "2026-09-02").seen("2026-09-03T00:00:00Z")

    static let cases: [IncidentWarningVectors.Case] = [
        .init(number: 1, name: "open", note: "open, its window ended long ago: open always warns on the everyday screen",
              now: now, incidents: [record("a-open", "open", [nearai], "2026-09-01", "2026-09-02")], chat: chat(),
              expected: expect("everyday", "a-open")),
        .init(number: 2, name: "closed-within-30-days", note: "closed, 17 days after its widened end",
              now: now, incidents: [closed], chat: chat(), expected: expect("everyday", "b-closed")),
        .init(number: 3, name: "closed-boundary-inside", note: "the last second of the 30 days",
              now: "2026-12-09T11:59:59Z", incidents: [closed], chat: chat(), expected: expect("everyday", "b-closed")),
        .init(number: 4, name: "closed-boundary-outside", note: "the first second after the 30 days",
              now: "2026-12-09T12:00:00Z", incidents: [closed], chat: chat(), expected: expect("expertOnly", "b-closed")),
        .init(number: 5, name: "closed-after-30-days", note: "closed, two months on: expert view only",
              now: "2027-01-15T00:00:00Z", incidents: [closed], chat: chat(), expected: expect("expertOnly", "b-closed")),
        .init(number: 6, name: "open-window", note: "open, window.to null",
              now: now, incidents: [record("c-open", "open", [nearai], "2026-11-20", nil)], chat: chat(),
              expected: expect("everyday", "c-open")),
        .init(number: 7, name: "other-provider", note: "a near.ai incident and a Fireworks chat of the same model id",
              now: now, incidents: [closed], chat: chat("fireworks"), expected: expect("none")),
        .init(number: 8, name: "model-matches", note: "a model scope naming the chat's model",
              now: now, incidents: [record("d-model", "closed", [nearai, model(glm)], "2026-11-06", "2026-11-08")],
              chat: chat(), expected: expect("everyday", "d-model")),
        .init(number: 9, name: "model-does-not-match",
              note: "a model scope naming another model: no warning, though the provider matches",
              now: now, incidents: [record("d-model", "closed", [nearai, model(glm)], "2026-11-06", "2026-11-08")],
              chat: chat(model: qwen), expected: expect("none")),
        .init(number: 10, name: "image-on-the-path", note: "an image scope whose digest a path hop runs",
              now: now, incidents: [record("e-image", "open", [nearai, image(onPath)], "2026-11-20", nil)],
              chat: chat(images: [offPath, onPath]), expected: expect("everyday", "e-image")),
        .init(number: 11, name: "image-off-the-path",
              note: "an image scope no path hop runs: narrowest wins over the provider in the same record",
              now: now, incidents: [record("e-image", "open", [nearai, image(onPath)], "2026-11-20", nil)],
              chat: chat(images: [offPath]), expected: expect("none")),
        .init(number: 12, name: "image-unresolved-path-unknown-set",
              note: "an image scope, a path that did not resolve and no known image set: can't tell, so it warns, unplaced",
              now: now, incidents: [imageOpen], chat: chat(), expected: expect("everyday", "e-image", unplaced: ["e-image"])),
        .init(number: 13, name: "image-beats-model", note: "image and model in one record: the model matches, the image does not",
              now: now, incidents: [record("f-both", "open", [nearai, model(glm), image(onPath)], "2026-11-20", nil)],
              chat: chat(images: [offPath]), expected: expect("none")),
        .init(number: 14, name: "two-incidents-strongest", note: "one past its 30 days, one open: everyday, both listed",
              now: now, incidents: [gOld,
                                    record("h-open", "open", [nearai], "2026-11-20", nil)],
              chat: chat(), expected: expect("everyday", "g-old", "h-open")),
        .init(number: 15, name: "two-incidents-one-matches",
              note: "an everyday record that does not match and an expert-only one that does",
              now: now, incidents: [gOld,
                                    record("i-model", "open", [nearai, model(qwen)], "2026-11-20", nil)],
              chat: chat(), expected: expect("expertOnly", "g-old")),
        .init(number: 16, name: "live-record-2026-11-25", note: "audits 39eed56, any near.ai chat, today",
              now: now, incidents: [live], chat: chat(), expected: expect("everyday", livePage)),
        .init(number: 17, name: "live-record-2026-12-10", note: "audits 39eed56, any near.ai chat, after 2026-12-08 UTC-12",
              now: "2026-12-10T00:00:00Z", incidents: [live.seen("2026-11-10T00:00:00Z")], chat: chat(), expected: expect("expertOnly", livePage)),
        .init(number: 18, name: "no-incidents", note: "an index with no records",
              now: now, incidents: [], chat: chat(), expected: expect("none")),
        .init(number: 19, name: "image-unresolved-path-known-absent",
              note: "an unresolved path, and the known image set lacks the digest: known absent",
              now: now, incidents: [imageOpen], chat: chat(known: [offPath]), expected: expect("none")),
        .init(number: 20, name: "image-unresolved-path-known-present",
              note: "an unresolved path, and the known image set holds the digest: it may run here, unplaced",
              now: now, incidents: [imageOpen], chat: chat(known: [offPath, onPath]),
              expected: expect("everyday", "e-image", unplaced: ["e-image"])),
        .init(number: 21, name: "image-unresolved-path-tag-pinned",
              note: "the known set lacks the digest but holds a tag-pinned row of the same repository: can't tell",
              now: now, incidents: [imageOpen], chat: chat(known: [offPath, ""]),
              expected: expect("everyday", "e-image", unplaced: ["e-image"])),
        .init(number: 22, name: "image-unresolved-path-closed-long-ago",
              note: "unplaced at the strength its status gives: closed past its 30 days",
              now: now, incidents: [imageClosed.seen("2026-09-03T00:00:00Z")], chat: chat(known: [onPath]),
              expected: expect("expertOnly", "e-image", unplaced: ["e-image"])),
        .init(number: 23, name: "image-resolved-path-ignores-known",
              note: "a resolved path without the digest is no match, though the known set holds it",
              now: now, incidents: [imageOpen], chat: chat(images: [offPath], known: [onPath]), expected: expect("none")),
        .init(number: 24, name: "placed-and-unplaced-on-one-chat",
              note: "an unresolved path: the live provider record needs no path (placed); the image record can't be placed",
              now: now, incidents: [live, imageOpen], chat: chat(known: [onPath]),
              expected: expect("everyday", livePage, "e-image", unplaced: ["e-image"])),
        // the month from when this device first shows it (the maintainer 2026-12-08)
        .init(number: 25, name: "first-seen-today-old-window",
              note: "the live record, its window's 30 days long over, first loaded on this device today",
              now: "2026-12-10T00:00:00Z", incidents: [live.seen("2026-12-10T00:00:00Z")], chat: chat(),
              expected: expect("everyday", livePage)),
        .init(number: 26, name: "first-seen-29-days-ago", note: "29 days after this device first loaded it",
              now: "2027-01-08T00:00:00Z", incidents: [live.seen("2026-12-10T00:00:00Z")], chat: chat(),
              expected: expect("everyday", livePage)),
        .init(number: 27, name: "first-seen-boundary-inside", note: "the last second of the 30 days from first seen",
              now: "2027-01-08T23:59:59Z", incidents: [live.seen("2026-12-10T00:00:00Z")], chat: chat(),
              expected: expect("everyday", livePage)),
        .init(number: 28, name: "first-seen-boundary-outside", note: "30 days after first seen, to the second",
              now: "2027-01-09T00:00:00Z", incidents: [live.seen("2026-12-10T00:00:00Z")], chat: chat(),
              expected: expect("expertOnly", livePage)),
        .init(number: 29, name: "first-seen-31-days-ago", note: "31 days after this device first loaded it",
              now: "2027-01-10T00:00:00Z", incidents: [live.seen("2026-12-10T00:00:00Z")], chat: chat(),
              expected: expect("expertOnly", livePage)),
        .init(number: 30, name: "first-seen-missing-reads-as-now",
              note: "no record yet: read as now, so a closed record is everyday on the load that shows it",
              now: "2027-06-01T00:00:00Z", incidents: [live], chat: chat(), expected: expect("everyday", livePage)),
        .init(number: 31, name: "open-whatever-first-seen", note: "open, first seen long ago: open always warns",
              now: now, incidents: [record("a-open", "open", [nearai], "2026-09-01", "2026-09-02").seen("2026-01-01T00:00:00Z")],
              chat: chat(), expected: expect("everyday", "a-open")),
    ]

    static let firstSeenKeyRule = """
        Each incident's firstSeen is stored under its own key: "incidentFirstSeen." + scope + "|" + window.from + "|" + \
        (window.to, or "open" when it is null). scope is every scope entry as kind + ":" + id, sorted ascending by byte \
        value and joined with ","; window bounds are verbatim as published. Two records that differ in scope or window \
        never share a key, so a later incident never inherits an earlier one's date (audit 2026-12-08). Through the index \
        decode, key(incident) must equal key.
        """
    static let firstSeenKeys: [IncidentWarningVectors.KeyCase] = [
        .init(name: "the-live-record", note: "audits 39eed56: provider-scoped, closed", incident: live,
              key: "incidentFirstSeen.provider:nearai|2026-11-06|2026-11-08"),
        .init(name: "same-window-other-scope",
              note: "the live record's window, scoped to one model: its own key, so its own month",
              incident: record("h-model", "closed", [model(glm)], "2026-11-06", "2026-11-08"),
              key: "incidentFirstSeen.model:z-ai/glm-5.3-flash|2026-11-06|2026-11-08"),
        .init(name: "scope-sorted", note: "several entries, listed out of order: sorted by byte value, joined with \",\"",
              incident: record("i-multi", "closed", [nearai, model(qwen), image(onPath)], "2026-09-01", "2026-09-02"),
              key: "incidentFirstSeen.image:\(sglang)@sha256:\(onPath),model:\(qwen),provider:nearai|2026-09-01|2026-09-02"),
        .init(name: "open-window", note: "no end yet", incident: record("j-open", "open", [nearai], "2026-12-01", nil),
              key: "incidentFirstSeen.provider:nearai|2026-12-01|open"),
    ]

    static func incidentWarning() -> IncidentWarningVectors {
        IncidentWarningVectors(rule: rule, harness: harness, cases: cases, firstSeenKeyRule: firstSeenKeyRule,
                               firstSeenKeys: firstSeenKeys)
    }

    /// One incident through the index decode, as the app reads it.
    static func decoded(_ i: IncidentWarningVectors.Incident) throws -> AuditIndex.Incident {
        let c = IncidentWarningVectors.Case(number: 0, name: i.page, note: "", now: now, incidents: [i], chat: chat(),
                                            expected: expect("none"))
        return try #require(try records(c).first).incident
    }

    // MARK: the harness, through the production type

    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    /// Through the index decode, as the app reads them.
    static func records(_ c: IncidentWarningVectors.Case) throws -> [(page: String, incident: AuditIndex.Incident)] {
        struct Record: Encodable { let status: String; let summary: String; let scope: [ExposureVectors.Scope]; let window: ExposureVectors.Window }
        let map = Dictionary(uniqueKeysWithValues: c.incidents.map {
            ($0.page, Record(status: $0.status, summary: $0.summary, scope: $0.scope, window: $0.window))
        })
        let decoded = try JSONDecoder().decode(AuditIndex.Incidents.self, from: JSONEncoder().encode(map))
        #expect(decoded.unreadable == 0, "\(c.name)")
        return decoded.records.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    static func run(_ c: IncidentWarningVectors.Case) throws
        -> (level: String, matching: [IncidentWarningVectors.Expected.Matched], anyUnplaced: Bool) {
        let records = try records(c)
        let known = c.chat.knownImages.map { k in
            IncidentWarning.KnownImages(digests: k.compactMap(\.digest), undigestedRepos: k.filter { $0.digest == nil }.map(\.image))
        }
        let seen = Dictionary(uniqueKeysWithValues: c.incidents.map { ($0.page, $0.firstSeen.map(date)) })
        let result = IncidentWarning.evaluate(
            incidents: records.map(\.incident), pages: records.map(\.page), provider: c.chat.provider, model: c.chat.model,
            pathImages: c.chat.pathImages?.map { .init(image: $0.image, digest: $0.digest) }, knownImages: known, now: date(c.now),
            firstSeen: { incident in records.first { $0.incident == incident }.flatMap { seen[$0.page] ?? nil } })
        let matched = result.matching.map { m in
            IncidentWarningVectors.Expected.Matched(page: records.first { $0.incident == m.incident }!.page, unplaced: m.unplaced)
        }
        return ("\(result.level)", matched, result.anyUnplaced)
    }
}

struct ConformanceIncidentWarningTests {

    @Test(arguments: ConformanceIncidentWarningVectors.cases.map(\.number))
    func eachVectorThroughTheRule(_ number: Int) throws {
        let c = try #require(ConformanceIncidentWarningVectors.cases.first { $0.number == number })
        let got = try ConformanceIncidentWarningVectors.run(c)
        #expect(got.level == c.expected.level, "\(c.number) \(c.name)")
        #expect(got.matching == c.expected.matching, "\(c.number) \(c.name)")
        #expect(got.anyUnplaced == c.expected.anyUnplaced, "\(c.number) \(c.name)")
    }

    @Test func theKitHasEveryVector() {
        #expect(ConformanceIncidentWarningVectors.cases.map(\.number) == Array(1...31))
    }

    @Test(arguments: ConformanceIncidentWarningVectors.firstSeenKeys.map(\.name))
    func eachFirstSeenKeyThroughTheStore(_ name: String) throws {
        let k = try #require(ConformanceIncidentWarningVectors.firstSeenKeys.first { $0.name == name })
        #expect(IncidentFirstSeen.key(try ConformanceIncidentWarningVectors.decoded(k.incident)) == k.key, "\(name)")
    }

    /// The audit's case: a later incident on the same window keeps its own month.
    @Test func aSameWindowIncidentIsRecordedSeparately() throws {
        let keys = ConformanceIncidentWarningVectors.firstSeenKeys
        let first = try ConformanceIncidentWarningVectors.decoded(try #require(keys.first { $0.name == "the-live-record" }).incident)
        let later = try ConformanceIncidentWarningVectors.decoded(try #require(keys.first { $0.name == "same-window-other-scope" }).incident)
        let store = try #require(UserDefaults(suiteName: "firstSeenKey.\(UUID().uuidString)"))
        IncidentFirstSeen.record([first], now: ConformanceIncidentWarningVectors.date("2026-11-07T00:00:00Z"), in: store)
        IncidentFirstSeen.record([later], now: ConformanceIncidentWarningVectors.date("2026-12-20T00:00:00Z"), in: store)
        #expect(IncidentFirstSeen.date(for: later, in: store) == ConformanceIncidentWarningVectors.date("2026-12-20T00:00:00Z"))
    }

    @Test func itsKitVersion() {
        #expect(ConformanceVectors.kitVersion(for: "incidentwarning") == "0.5.0")
    }

    @Test func theLiveRecordIsTheFixturesRecord() throws {
        let index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        let fixture = try #require(index.incidents?.records[ConformanceIncidentWarningVectors.livePage])
        let live = ConformanceIncidentWarningVectors.live
        #expect(fixture.status == live.status && fixture.summary == live.summary)
        #expect(fixture.scope.map { [$0.kind, $0.id] } == live.scope.map { [$0.kind, $0.id] })
        #expect(fixture.window == .init(from: live.window.from, to: live.window.to))
    }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("incidentwarning.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "incidentwarning"), fixtureClass: "incidentwarning",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceIncidentWarningVectors.incidentWarning()))
        #expect(committed == fresh, "conformance/incidentwarning.json is stale: run make conformance")
    }
}
