//
//  PosterNumbersTests.swift
//  teemoonTests
//
//  1.2.0: pm 2026-11-30 — on a poster panel every number, with its attached unit
//  punctuation, draws at the poster's number scale in the panel's number ink; bold takes that ink too. Never in code,
//  links, tables or headings; every theme without a poster parses byte for byte as before.
//

import SwiftUI
import Testing
@testable import teemoon

@MainActor
struct PosterNumbersTests {
    private func found(_ text: String) -> [String] {
        PosterNumbers.numberRanges(in: text).map { String(text[$0]) }
    }

    private func parse(_ markdown: String) throws -> AttributedString {
        try CachedMarkdownParser.shared.attributedString(for: markdown)
    }

    @Test func aNumberKeepsItsUnitPunctuation() {
        #expect(found("About 3 days, 4.5 volts, 10% off, $12 each, 2–3 hours, 1,000 people") ==
                ["3", "4.5", "10%", "$12", "2–3", "1,000"])
        #expect(found("36年") == ["36"])
        #expect(found("It ends at 3. Then 7, 8.") == ["3", "7", "8"])
        #expect(found("no digits here") == [])
    }

    @Test func onlyBodyTextNeverCodeLinksTablesOrHeadings() throws {
        let md = """
        Plain 3 here, `code 4` and [link 5](https://example.com) and **bold 6**.

        # Heading 7

        ```
        block 8
        ```

        | a | b |
        |---|---|
        | 9 | x |

        - item 10

        > quote 11
        """
        let s = try parse(md)
        #expect(PosterNumbers.ranges(in: s).map { String(s[$0].characters) } == ["3", "6", "10", "11"])
    }

    @Test func numbersGrowAndBoldTakesTheNumberInk() throws {
        let style = PosterNumbers.Style(size: 24.65, ink: PosterStyle.yellow)
        let s = try parse("About 3 days and **very** dry.")
        let out = PosterNumbers.applying(style, to: s)
        let three = try #require(out.characters.firstIndex(of: "3"))
        #expect(out.runs[three].font == Font.system(size: 24.65, weight: .black))
        #expect(out.runs[three].foregroundColor == PosterStyle.yellow.color)
        let bold = try #require(out.range(of: "very"))
        #expect(out[bold].runs.allSatisfy { $0.foregroundColor == PosterStyle.yellow.color && $0.font == nil })
        let plain = try #require(out.range(of: "About "))
        #expect(out[plain].runs.allSatisfy { $0.font == nil && $0.foregroundColor == nil })
    }

    @Test func onlyAPosterPanelEnlargesNumbers() throws {
        let can = try #require(Themes.coconutCan.poster)
        #expect(PosterNumbers.style(poster: can, panel: can.panel(1), bodySize: 17) ==
                .init(size: 17 * can.numberScale, ink: can.panel(1).number))
        #expect(PosterNumbers.style(poster: can, panel: nil, bodySize: 17) == nil)
        #expect(PosterNumbers.style(poster: nil, panel: can.panel(0), bodySize: 17) == nil)
    }

    /// Every theme without a poster: the reply's attributed text is exactly the shared parse.
    @Test func everyOtherThemeParsesByteForByteAsBefore() throws {
        let md = "About **3** days, `4` and [5](https://example.com); 10% of $12.\n\n- 2–3 hours"
        let plain = try parse(md)
        let others = Themes.all.filter { $0.poster == nil }
        #expect(others.count == Themes.all.count - 1)
        for theme in others {
            let style = PosterNumbers.style(poster: theme.poster, panel: theme.poster?.panel(0), bodySize: 17)
            #expect(style == nil, "\(theme.id)")
            #expect(PosterNumbers.applying(style, to: plain) == plain, "\(theme.id)")
            #expect(try PosterNumbersParser(style: style).attributedString(for: md) == plain, "\(theme.id)")
        }
        let can = try #require(Themes.coconutCan.poster)
        let style = PosterNumbers.style(poster: can, panel: can.panel(0), bodySize: 17)
        #expect(try PosterNumbersParser(style: style).attributedString(for: md) != plain)
    }
}
