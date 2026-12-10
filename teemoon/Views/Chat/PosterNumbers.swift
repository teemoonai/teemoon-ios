//
//  PosterNumbers.swift
//  teemoon
//
//  1.2.0: on a poster panel, numbers draw big in the panel's number ink and bold
//  takes that ink (pm 2026-11-30; android MarkdownBody's canAnnotator). Pins: PosterNumbersTests.
//

import SwiftUI
import Textual

enum PosterNumbers {
    struct Style: Equatable, Sendable { let size: CGFloat; let ink: LiftRGB }

    /// Only on a poster's panel; nil everywhere else, and nil leaves the parse untouched.
    static func style(poster: PosterStyle?, panel: PanelStyle?, bodySize: CGFloat) -> Style? {
        guard let poster, let panel else { return nil }
        return Style(size: bodySize * poster.numberScale, ink: panel.number)
    }

    /// A digit run with its attached punctuation: "4.5", "1,000", "10%", "$12", "2–3".
    private static let number = /[$€£¥]?\d+(?:[.,]\d+)*(?:[–-][$€£¥]?\d+(?:[.,]\d+)*)?%?/

    static func numberRanges(in text: String) -> [Range<String.Index>] {
        text.ranges(of: number)
    }

    /// The numbers in body text: never in code, links, table cells or headings.
    static func ranges(in s: AttributedString) -> [Range<AttributedString.Index>] {
        s.runs.filter(isBody).flatMap { run -> [Range<AttributedString.Index>] in
            let text = String(s[run.range].characters)
            return numberRanges(in: text).map { r in
                let lo = s.index(run.range.lowerBound, offsetByCharacters: text.distance(from: text.startIndex, to: r.lowerBound))
                return lo..<s.index(lo, offsetByCharacters: text.distance(from: r.lowerBound, to: r.upperBound))
            }
        }
    }

    static func applying(_ style: Style?, to s: AttributedString) -> AttributedString {
        guard let style else { return s }
        var out = s
        let ink = style.ink.color
        for run in s.runs where isBody(run) && run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            out[run.range].foregroundColor = ink
        }
        for range in ranges(in: s) {
            out[range].font = .system(size: style.size, weight: .black)
            out[range].foregroundColor = ink
        }
        return out
    }

    private static func isBody(_ run: AttributedString.Runs.Run) -> Bool {
        guard run.link == nil, run.inlinePresentationIntent?.contains(.code) != true else { return false }
        return !(run.presentationIntent?.components.contains { c in
            switch c.kind {
            case .header, .codeBlock, .table, .tableHeaderRow, .tableRow, .tableCell: true
            default: false
            }
        } ?? false)
    }
}

/// The transcript parse with the panel's numbers applied; a nil style is the shared parse, unchanged.
struct PosterNumbersParser: MarkupParser {
    let style: PosterNumbers.Style?

    private static let cache: NSCache<NSString, CacheEntry<AttributedString>> = {
        let cache = NSCache<NSString, CacheEntry<AttributedString>>()
        cache.countLimit = 200
        return cache
    }()

    func attributedString(for input: String) throws -> AttributedString {
        let parsed = try CachedMarkdownParser.shared.attributedString(for: input)
        guard let style else { return parsed }
        let key = "\(style.size)|\(style.ink.hex)|\(input)" as NSString
        if let hit = Self.cache.object(forKey: key) { return hit.value }
        let out = PosterNumbers.applying(style, to: parsed)
        Self.cache.setObject(CacheEntry(out), forKey: key)
        return out
    }
}

/// A reply's markdown: on a poster panel through `PosterNumbersParser`, everywhere else `StructuredText.cached`.
struct TranscriptMarkdownText: View {
    let markdown: String
    @Environment(\.posterStyle) private var poster
    @Environment(\.canPanel) private var panel
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    var body: some View {
        if let style = PosterNumbers.style(poster: poster, panel: panel, bodySize: bodySize) {
            // StructuredText memoises on the markup alone: a new style needs a new view.
            StructuredText(TranscriptMarkdown.prepared(markdown), parser: PosterNumbersParser(style: style))
                .id("\(style.size)|\(style.ink.hex)")
        } else {
            StructuredText.cached(markdown)
        }
    }
}
