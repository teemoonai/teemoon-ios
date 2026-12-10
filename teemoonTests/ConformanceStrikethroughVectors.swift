//
//  ConformanceStrikethroughVectors.swift
//  teemoonTests
//
//  Only a `~~` pair strikes through; a lone `~` (or a run of three or more) is text, and code spans and fences stay
//  byte for byte (android MarkdownStrikethroughTest at f4b50a14). the maintainer's iPhone, 2026-11-30: "driving ~15–17% EPS
//  growth (~$430)" struck "15–17% EPS growth (". Expected spans are written by hand from the rule.
//

import Foundation
import Testing
@testable import teemoon

struct StrikethroughVectors: Encodable {
    struct Case: Encodable {
        let name: String
        let note: String
        let markdown: String
        /// Each struck span as its source text, tildes included, in order.
        let struck: [String]
    }
    let rule: String
    let harness: String
    let cases: [Case]
}

enum ConformanceStrikethroughVectors {
    static let rule = """
        A run of exactly two tildes opens or closes strikethrough (GFM's "~~" pair). Any other run of tildes (one, three \
        or more) inside a paragraph is literal text and never strikes. Code spans and fenced code blocks (``` or ~~~) are \
        left byte for byte: their tildes are text. A line that is only a run of three or more tildes (plus an info \
        string) opens a fence, as in GFM.
        """
    static let harness = "Parse markdown with the app's transcript parser; the struck spans' source text, in order, must equal struck."

    static let reportedListItem = "- **S&P 500 — 8,200 (+~14%)**: Confirmed. Strategists set the target, below Wall Street consensus of ~8,471 and Goldman/Morgan Stanley's 8,700 calls. The thesis is the \"AI supercycle\" driving ~15–17% EPS growth (~$430), with the Fed's hawkish stance the biggest risk."

    static let cases: [StrikethroughVectors.Case] = [
        .init(name: "a-list-item", note: "the reported reply, as the list item it was: \"(~$\" closed a single-tilde pair",
              markdown: reportedListItem, struck: []),
        .init(name: "approximate-numbers", note: "\"~\" for \"about\", three times, one in brackets",
              markdown: "consensus of ~8,471 and (~$4,600) and ~9", struck: []),
        .init(name: "many-lone-tildes", note: "an even count of lone tildes still pairs nothing",
              markdown: "about ~5 and ~6 and ~7 apples (~8)", struck: []),
        .init(name: "single-pair-word", note: "GFM would strike this; the rule does not",
              markdown: "x ~a~ y", struck: []),
        .init(name: "single-pairs-punctuated", note: "single pairs around and after punctuation",
              markdown: "x (~a~) y ~b~", struck: []),
        .init(name: "three-tildes-alone", note: "a line of only tildes opens a fence in GFM: code, not struck",
              markdown: "~~~ three ~~~", struck: []),
        .init(name: "three-tildes-inline", note: "a run of three inside a line is text",
              markdown: "a ~~~ three ~~~ b", struck: []),
        .init(name: "double-pair", note: "the one way to strike",
              markdown: "the ~~old~~ new price", struck: ["~~old~~"]),
        .init(name: "double-pair-among-lone", note: "lone tildes around a real pair stay text",
              markdown: "about ~5, the ~~gone~~ one, (~$6)", struck: ["~~gone~~"]),
        .init(name: "two-double-pairs", note: "two pairs, then a lone tilde",
              markdown: "~~a~~ and ~~b~~ with ~3 left", struck: ["~~a~~", "~~b~~"]),
        .init(name: "code-span", note: "a code span's tilde is code; lone tildes after it stay text",
              markdown: "run `ls ~/x` and ~5 (~6)", struck: []),
        .init(name: "tilde-fence-body", note: "a tilde-fenced block keeps its body byte for byte",
              markdown: "~~~\nx ~a~ y\n~~~", struck: []),
    ]

    static func strikethrough() -> StrikethroughVectors { .init(rule: rule, harness: harness, cases: cases) }
}

@MainActor
struct ConformanceStrikethroughTests {
    @Test(arguments: ConformanceStrikethroughVectors.cases.indices)
    func everyCaseStrikesAsTheRuleSays(_ index: Int) throws {
        let c = ConformanceStrikethroughVectors.cases[index]
        let a = try CachedMarkdownParser.shared.attributedString(for: c.markdown)
        let struck = a.runs.filter { $0.inlinePresentationIntent?.contains(.strikethrough) == true }
            .map { "~~" + String(a[$0.range].characters) + "~~" }
        #expect(struck == c.struck, "\(c.name)")
        if c.struck.isEmpty {
            #expect(String(a.characters).filter { $0 == "~" }.count == c.markdown.filter { $0 == "~" }.count
                    || c.name == "three-tildes-alone" || c.name == "tilde-fence-body", "\(c.name) lost a tilde")
        }
    }

    @Test func itsKitVersion() { #expect(ConformanceVectors.kitVersion(for: "strikethrough") == "0.1.0") }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("strikethrough.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "strikethrough"), fixtureClass: "strikethrough",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceStrikethroughVectors.strikethrough()))
        #expect(committed == fresh, "conformance/strikethrough.json is stale: run make conformance")
    }
}
