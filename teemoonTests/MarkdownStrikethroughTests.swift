//
//  MarkdownStrikethroughTests.swift
//  teemoonTests
//
//  Only `~~text~~` strikes through; a lone `~` is the text "~" (android MarkdownStrikethroughTest, f4b50a14). the maintainer's
//  iPhone, 2026-11-30: "driving ~15–17% EPS growth (~$430)" struck "15–17% EPS growth (" and ate both tildes. Models
//  write "~15%" for "about 15%". Both render paths: the transcript's block parser and the inline fast path.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct MarkdownStrikethroughTests {
    /// The struck spans and the visible text, through the transcript's block parser.
    private static func block(_ md: String) throws -> (struck: [String], text: String) {
        let a = try CachedMarkdownParser.shared.attributedString(for: md)
        return (spans(a), String(a.characters))
    }

    /// The same through the inline fast path (MessageView.cachedAttr).
    private static func inline(_ md: String) -> (struck: [String], text: String) {
        let a = MessageView.cachedAttr(md, key: "strike-test:" + md)
        return (spans(a), String(a.characters))
    }

    private static func spans(_ a: AttributedString) -> [String] {
        a.runs.filter { $0.inlinePresentationIntent?.contains(.strikethrough) == true }
            .map { String(a[$0.range].characters) }
    }

    static let ownersReport = "- **S&P 500 — 8,200 (+~14%)**: Confirmed. Strategists set the target, below Wall Street consensus of ~8,471 and Goldman/Morgan Stanley's 8,700 calls. The thesis is the \"AI supercycle\" driving ~15–17% EPS growth (~$430), with the Fed's hawkish stance the biggest risk."

    static let nothingStruck = [ownersReport, "consensus of ~8,471 and (~$4,600) and ~9", "about ~5 and ~6 and ~7 apples (~8)",
                                "x ~a~ y", "x (~a~) y ~b~"]

    @Test(arguments: nothingStruck)
    func aLoneTildeIsText(_ md: String) throws {
        for (path, r) in [("block", try Self.block(md)), ("inline", Self.inline(md))] {
            #expect(r.struck.isEmpty, "\(path) struck \(r.struck) in \(md)")
            #expect(r.text.filter { $0 == "~" }.count == md.filter { $0 == "~" }.count, "\(path) lost a tilde: \(r.text)")
        }
    }

    @Test(arguments: [("the ~~old~~ new price", ["old"]), ("about ~5, the ~~gone~~ one, (~$6)", ["gone"]),
                      ("~~a~~ and ~~b~~ with ~3 left", ["a", "b"])])
    func twoTildesStrike(_ md: String, _ want: [String]) throws {
        for (path, r) in [("block", try Self.block(md)), ("inline", Self.inline(md))] {
            #expect(r.struck == want, "\(path): \(md)")
            #expect(!r.text.contains("\\"), "\(path) shows an escape: \(r.text)")
        }
    }

    /// Code keeps its tildes as written, with no backslash, and nothing after it strikes.
    @Test func codeSpansKeepTheirTildes() throws {
        let md = "run `ls ~/x` and ~5 (~6)"
        let r = try Self.block(md)
        #expect(r.struck.isEmpty)
        #expect(r.text == "run ls ~/x and ~5 (~6)")
    }

    /// A run of three is a fence opener on its own line (code, not struck) and literal text inside a line.
    @Test func threeTildesNeverStrike() throws {
        #expect(try Self.block("~~~ three ~~~").struck.isEmpty)
        let r = try Self.block("a ~~~ three ~~~ b")
        #expect(r.struck.isEmpty)
        #expect(r.text == "a ~~~ three ~~~ b")
    }

    /// A tilde-fenced block keeps its contents byte for byte.
    @Test func aTildeFenceKeepsItsBody() throws {
        let r = try Self.block("~~~\nx ~a~ y\n~~~")
        #expect(r.struck.isEmpty)
        #expect(r.text.contains("x ~a~ y"))
    }
}
