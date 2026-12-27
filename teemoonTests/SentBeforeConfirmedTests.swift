//
//  SentBeforeConfirmedTests.swift
//  teemoonTests
//
//  reply-machine.json sentBeforeConfirmedResolution: a sealed send that left before its record was confirmed keeps
//  "pending|<recordKey>" until that record's verdict settles; pass clears it, a hard fail turns it into "failed|".
//  sentBeforeConfirmedAtSend: what the send writes is what was known then.
//

import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import teemoon

@Suite("sentBeforeConfirmed resolves per record")
@MainActor struct SentBeforeConfirmedTests {
    typealias Object = [String: Any]

    static func resolution() throws -> Object? {
        guard let kit = try ReplyMachineVectorsTests.kit() else { return nil }
        return try #require(kit["sentBeforeConfirmedResolution"] as? Object)
    }

    static func values(_ any: Any?) -> [String?] { (any as? [Any] ?? []).map { $0 as? String } }

    @Test func everyVectorResolves() throws {
        guard let r = try Self.resolution() else { return }
        let vectors = r["vectors"] as? [Object] ?? []
        #expect(vectors.count >= 3)
        for vector in vectors {
            let name = vector["name"] as? String ?? "?"
            let settle = try #require(vector["settle"] as? Object)
            let key = try #require(settle["recordKey"] as? String)
            let outcome = try #require(SentBeforeConfirmed.Outcome(rawValue: settle["outcome"] as? String ?? ""))
            let got = Self.values(vector["rows"]).map { SentBeforeConfirmed.resolved($0, recordKey: key, outcome: outcome) }
            #expect(got == Self.values(vector["expect"]), "\(name)")
            #expect(got.map { SentBeforeConfirmed.mark($0)?.rawValue } == Self.values(vector["marks"]), "\(name): marks")
            if let counts = vector["countsAsE2EE"] as? [Bool] {
                #expect(got.map(SentBeforeConfirmed.countsAsE2EE) == counts, "\(name): countsAsE2EE")
            }
        }
    }

    @Test func vocabularyMatchesTheKit() throws {
        guard let r = try Self.resolution() else { return }
        #expect(Set(r["outcomes"] as? [String] ?? []) == Set(SentBeforeConfirmed.Outcome.allCases.map(\.rawValue)))
        let marks = r["marks"] as? Object ?? [:]
        #expect(Set(marks.values.compactMap { $0 as? String }) == Set(SentBeforeConfirmed.Mark.allCases.map(\.rawValue)))
    }

    @Test func onlyANilRowCountsAsEndToEnd() {
        #expect(SentBeforeConfirmed.countsAsE2EE(nil))
        #expect(!SentBeforeConfirmed.countsAsE2EE("pending|1|n"))
        #expect(!SentBeforeConfirmed.countsAsE2EE("unconfirmed|1|n"))
        #expect(!SentBeforeConfirmed.countsAsE2EE("failed|1|n"))
    }

    /// protects: "send anyway" over a check that didn't finish is not stored, or shown, as a failure (2026-12-24; 1.2.1 did).
    @Test func theSendWritesWhatWasKnownThen() throws {
        guard let kit = try ReplyMachineVectorsTests.kit() else { return }
        let table = try #require(kit["sentBeforeConfirmedAtSend"] as? Object)
        let vectors = try #require(table["vectors"] as? [Object])
        try #require(vectors.count >= 5)
        let record = AttestationRecord.preview   // `.preview` is stamped when read
        let kitKey = try #require(table["recordKey"] as? String), key = SentBeforeConfirmed.recordKey(for: record)
        for vector in vectors {
            let name = vector["name"] as? String ?? "?"
            let policy: TrustSendPolicy = try #require(["allow": .allow, "confirm": .confirm][vector["policy"] as? String ?? ""])
            let got = SentBeforeConfirmed.atSend(sealed: try #require(vector["sealed"] as? Bool), pending: try #require(vector["pending"] as? Bool),
                                                 policy: policy, record: record)
            #expect(got == (vector["value"] as? String)?.replacingOccurrences(of: kitKey, with: key), "\(name)")
            #expect(SentBeforeConfirmed.mark(got) != .checkFailedAfterSend, "\(name): nothing had failed")
        }
    }

    /// protects: the line under a reply, its colour and whether it counts, by the stored value; a word this version doesn't know shows none and counts nothing.
    @Test func eachStoredValueHasItsLine() throws {
        guard let r = try Self.resolution() else { return }
        let vectors = try #require((r["lines"] as? Object)?["vectors"] as? [Object])
        try #require(vectors.count >= 5)
        for vector in vectors {
            let value = vector["value"] as? String, mark = SentBeforeConfirmed.mark(value), name = value ?? "nil"
            #expect(mark?.rawValue == vector["mark"] as? String, "\(name)")
            #expect(mark.map(ReplyMarkerWords.line) == vector["line"] as? String, "\(name)")
            #expect(mark.map(ReplyMarkerWords.color) == ["red": Color.red, "secondary": Color.secondary][vector["color"] as? String ?? ""], "\(name)")
            #expect(SentBeforeConfirmed.countsAsE2EE(value) == vector["countsAsE2EE"] as? Bool, "\(name)")
        }
    }

    /// protects: only evidence of a failure is one; a block without it, and a check with no answer, leave the mark (2026-12-24: every hard block was a failure).
    @Test func onlyARealFailureSettlesAsOne() throws {
        guard let r = try Self.resolution() else { return }
        let vectors = try #require((r["settles"] as? Object)?["vectors"] as? [Object])
        try #require(vectors.count >= 6)
        let framings: [String: BlockFraming] = ["failed": .failed, "unconfirmed": .unconfirmed, "checking": .checking, "couldntCheck": .couldntCheck]
        for vector in vectors {
            let name = vector["name"] as? String ?? "?"
            let policy: TrustSendPolicy = try #require(["allow": .allow, "confirm": .confirm, "block": .block][vector["policy"] as? String ?? ""])
            let framing = try (vector["framing"] as? String).map { try #require(framings[$0], "\(name)") }
            #expect(SentBeforeConfirmed.Outcome(policy: policy, framing: framing).rawValue == vector["outcome"] as? String, "\(name)")
        }
        #expect(SentBeforeConfirmed.Outcome(policy: .block, framing: .cannotRecheck) == .unsettled)
    }

    /// protects: a reply sent before its record was confirmed counts as encrypted once that record passes, and by no other (2026-12-25: it never counted).
    @Test func aReplyCountsByTheRecordItWentOutOn() throws {
        guard let r = try Self.resolution() else { return }
        let vectors = try #require((r["counting"] as? Object)?["vectors"] as? [Object])
        try #require(vectors.count >= 9)
        for vector in vectors {
            let name = vector["name"] as? String ?? "?"
            var mark: String?, count = SentBeforeConfirmed.Count()
            for step in try #require(vector["steps"] as? [Object]) {
                if step.keys.contains("sent") { mark = step["sent"] as? String }
                if step["ended"] != nil { count.ended(mark: mark) }
                if let key = step["settled"] as? String {
                    let outcome = try #require(SentBeforeConfirmed.Outcome(rawValue: step["outcome"] as? String ?? ""))
                    mark = SentBeforeConfirmed.resolved(mark, recordKey: key, outcome: outcome)
                    count.settled(recordKey: key, outcome: outcome)
                }
            }
            #expect(mark == vector["mark"] as? String && count.messages == vector["messages"] as? Int, "\(name): \(mark ?? "nil"), \(count.messages)")
        }
    }

    @Test func recordKeyIsMillisecondsAndNonce() {
        let key = SentBeforeConfirmed.recordKey(fetchedAt: Date(timeIntervalSince1970: 1_730_851_200.0004), nonce: "n0")
        #expect(key == "1730851200000|n0")
    }

    /// The store pass: every row of the settled record, and only those, is rewritten.
    @Test func settlingRewritesEveryRowOfThatRecordInTheStore() throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let thread = ChatThread()
        context.insert(thread)
        let key = "1730851200000|n0", other = "1730851300000|n1"
        let rows = [("q", "pending|\(key)"), ("a", "pending|\(key)"), ("b", "pending|\(other)"), ("c", nil)]
            .map { content, value -> Message in
                let m = Message(role: content == "q" ? .user : .assistant, content: content, thread: thread)
                m.sentBeforeConfirmed = value
                context.insert(m)
                return m
            }
        try context.save()

        #expect(try SentBeforeConfirmed.settle(recordKey: key, outcome: .hardFail, in: context) == 2)
        #expect(rows.map(\.sentBeforeConfirmed) == ["failed|\(key)", "failed|\(key)", "pending|\(other)", nil])
        #expect(try SentBeforeConfirmed.settle(recordKey: other, outcome: .pass, in: context) == 1)
        #expect(rows.map(\.sentBeforeConfirmed) == ["failed|\(key)", "failed|\(key)", nil, nil])
        #expect(try SentBeforeConfirmed.settle(recordKey: key, outcome: .pass, in: context) == 0, "a failed row stays failed")
    }
}
