//
//  KeyPasteConformanceTests.swift
//  teemoonTests
//
//   D1 "add several keys" (the maintainer's call, 2026-12-15: "i would env from mac terminal and paste the KV into this and it shd
//  work"). The parser runs from conformance/keypaste.json, byte for byte, so Android parses identically and the later
//  "open a teemoon config file" import reuses the same rows. A decoy secret (AWS_*, a github token) must never come
//  back: the screen says how many other lines it ignored, and names a github token without holding it.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Pasted keys parse as conformance/keypaste.json says")
struct KeyPasteConformanceTests {

    struct Fixture: Decodable {
        struct Prefix: Decodable { let prefix: String; let guess: String }
        struct Guess: Decodable { let value: String; let guess: String? }
        struct Row: Decodable, Equatable, CustomStringConvertible {
            let key: String
            let name: String?
            let verdict: String
            let looksLike: String?
            var provider: String?
            var base: String?
            var wire: String?
            var why: String?
            var host: String?
            var hint: String?
            var region: String?
            var description: String { "\(name ?? "-")=\(key) → \(verdict)\(looksLike.map { " (\($0))" } ?? "") \([provider, base, wire, why, host, hint, region].compactMap { $0 })" }
        }
        struct Case: Decodable { let note: String; let input: String; let found: [Row]; let ignoredLines: Int }
        let fixtureClass: String
        let kitVersion: String
        let minBareLength: Int
        let minNamedLength: Int
        let prefixes: [Prefix]
        let names: [String: String]
        let guesses: [Guess]
        let dottedKey: String
        let addressShape: String
        let addressSuffixes: [String]
        let keySuffixes: [String]
        struct Drawing: Decodable { let note: String; let input: String; let lines: [[String]] }
        let drawings: [Drawing]
        let cases: [Case]
    }

    static func fixture(file: String = #filePath) throws -> Fixture? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/keypaste.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    static func word(_ guess: KeyPrefix.Guess) -> String {
        switch guess {
        case .service(let s): s.rawValue
        case .askBrave: "ask:brave"
        case .askSK: "ask:sk"
        case .server(let s): s.label
        case .notAChatKey(let n): "never:\(n.label)"
        }
    }

    static func word(_ why: NeverChatKey.Why) -> String {
        switch why {
        case .admin: "admin"
        case .noChatAPI: "no_chat_api"
        case .notAI: "not_ai"
        case .account: "account"
        case .needsWorkspaceAddress: "needs_workspace_address"
        case .organization: "organization"
        }
    }

    static func word(_ hint: KeyHint) -> String {
        switch hint {
        case .service(let s): s.rawValue
        case .server(let s): s.label
        }
    }

    static func row(_ found: KeyPaste.Found) -> Fixture.Row {
        var row = verdictRow(found)
        row.hint = found.hint.map(word)
        row.region = found.region?.region
        return row
    }

    private static func verdictRow(_ found: KeyPaste.Found) -> Fixture.Row {
        switch found.verdict {
        case .service(let s): .init(key: found.key, name: found.name, verdict: s.rawValue, looksLike: nil)
        case .askBrave: .init(key: found.key, name: found.name, verdict: "ask:brave", looksLike: nil)
        case .askSK: .init(key: found.key, name: found.name, verdict: "ask:sk", looksLike: nil)
        case .mismatch(let g): .init(key: found.key, name: found.name, verdict: "mismatch", looksLike: word(g))
        case .unknown: .init(key: found.key, name: found.name, verdict: "unknown", looksLike: nil)
        case .server(let s): .init(key: found.key, name: found.name, verdict: "server", looksLike: nil, provider: s.label)
        case .askRegion(let s): .init(key: found.key, name: found.name, verdict: "ask:region", looksLike: nil, provider: s.label)
        case .pasted(let to):
            .init(key: found.key, name: found.name, verdict: "pasted", looksLike: nil, provider: to.label, base: to.base,
                  wire: to.messages ? "anthropic" : "openai")
        case .notAChatKey(let n):
            .init(key: found.key, name: found.name, verdict: "never", looksLike: nil, provider: n.label, why: word(n.why))
        case .badAddress(.notHTTPS(let host)):
            .init(key: found.key, name: found.name, verdict: "bad_address", looksLike: nil, why: "not_https", host: host)
        case .badAddress(.unreadable): .init(key: found.key, name: found.name, verdict: "bad_address", looksLike: nil, why: "unreadable")
        case .badAddress(.several): .init(key: found.key, name: found.name, verdict: "bad_address", looksLike: nil, why: "several")
        }
    }

    @Test func theTablesAreTheFixtures() throws {
        guard let f = try Self.fixture() else { return }
        #expect(f.fixtureClass == "keypaste" && f.kitVersion == "0.5.0")
        #expect(KeyPaste.minBareLength == f.minBareLength)
        #expect(KeyPaste.minNamedLength == f.minNamedLength)
        #expect(KeyPrefix.table.map { $0.prefix } == f.prefixes.map(\.prefix))
        #expect(KeyPrefix.table.map { Self.word($0.guess) } == f.prefixes.map(\.guess))
        let names = Dictionary(uniqueKeysWithValues: KeyPaste.names.map { name, meaning -> (String, String) in
            switch meaning {
            case .service(let s): (name, s.rawValue)
            case .askBrave: (name, "ask:brave")
            case .server(let s): (name, s.label)
            }
        })
        #expect(names == f.names)
        #expect(KeyPaste.dottedKey.pattern == f.dottedKey)
        #expect(PastedAddress.shape.pattern == f.addressShape)
        #expect(PastedAddress.suffixes == f.addressSuffixes)
        #expect(PastedAddress.keySuffixes == f.keySuffixes)
    }

    @Test func theSingleFieldGuessesFromThePrefixOnly() throws {
        guard let f = try Self.fixture() else { return }
        for g in f.guesses {
            #expect(KeyPrefix.guess(g.value).map(Self.word) == g.guess, "\(g.value.debugDescription)")
        }
    }

    @Test func everyCaseParsesToItsRows() throws {
        guard let f = try Self.fixture() else { return }
        #expect(f.cases.count >= 250)
        for c in f.cases {
            let result = KeyPaste.parse(c.input)
            #expect(result.found.map(Self.row) == c.found, "\(c.note)")
            #expect(result.ignoredLines == c.ignoredLines, "\(c.note)")
        }
    }

    /// The box draws bars for everything but the keys: each key where it was in the line, nothing for what has no width.
    @Test func theDrawingLinesUpWithTheText() throws {
        guard let f = try Self.fixture() else { return }
        #expect(!f.drawings.isEmpty)
        for d in f.drawings {
            let drawn = KeyPaste.redact(d.input).lines.map { line in
                line.segments.map { segment -> String in
                    switch segment {
                    case .bar(let n): "bar \(n)"
                    case .space: "space"
                    case .key(let key, _): key
                    }
                }
            }
            #expect(drawn == d.lines, "\(d.note)")
        }
        for c in f.cases {
            let drawing = KeyPaste.redact(c.input)
            let keys = drawing.lines.flatMap(\.segments).compactMap { if case .key(let key, _?) = $0 { key } else { nil } }
            #expect(keys == c.found.map(\.key).filter { !$0.isEmpty }, "\(c.note)")
        }
    }

    @Test func aDecoySecretNeverReachesARow() throws {
        guard let f = try Self.fixture() else { return }
        let decoys = ["AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI", "ghp_", "github_pat_", "sk-admin-", "sk-ant-admin01-", "TESTpass", "eyJ"]
        for c in f.cases {
            for row in KeyPaste.parse(c.input).found {
                #expect(!decoys.contains { row.key.contains($0) }, "\(c.note): \(row.key)")
            }
            let drawn = String(describing: KeyPaste.redact(c.input).lines)
            #expect(!decoys.contains { drawn.contains($0) }, "\(c.note): drawn")
        }
    }

    @Test func theResultHoldsNoCopyOfThePaste() {
        // The raw text is the parse's argument only: nothing in the result can redisplay an env dump.
        let result = KeyPaste.parse("HOME=/Users/someone\nGITHUB_TOKEN=ghp_EXAMPLEexampleEXAMPLEexample012345\n")
        #expect(result.found.map(\.key) == [""], "github is named; its token is not kept")
        #expect(result.ignoredLines == 1)
        #expect(!String(describing: result).contains("ghp_EXAMPLE"))
    }
}
