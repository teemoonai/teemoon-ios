//
//  StickerTitleTests.swift
//  teemoonTests
//
//  the maintainer's iPhone (nap cat, dark, pm 2026-11-30, evidence/1.2.0-ui/ios/maintainer-phone/2026-11-30_1317_napcat-jump-and-title.png):
//  "finding beef shin in yok…" read as a blurred green glow. Dark drew the light edge, white and 5 pt wide with a drop
//  shadow, and at 17 pt the stroke filled the gaps between glyphs. Dark's edge is thin, in the ground's colour, with no
//  shadow; a long title shrinks before it truncates.
//

import SwiftUI
import Testing
@testable import teemoon

@Suite("The sticker title")
struct StickerTitleTests {
    @Test func darksEdgeIsThinGroundColouredAndUnshadowed() {
        let e = StickerTitle.edge(dark: true)
        #expect(e.groundColoured)
        #expect(e.shadowOpacity == 0)
        // Half the stroke reaches past each glyph; the display faces' gaps at 17 pt are ~1.5–2 pt, so a radius over 1
        // closes them.
        #expect(e.stroke / 2 <= 1)
    }

    @Test func lightsEdgeIsUnchanged() {
        #expect(StickerTitle.edge(dark: false) == .init(stroke: 5, groundColoured: false, shadowOpacity: 0.22))
    }

    @Test func aLongTitleShrinksBeforeItTruncates() {
        #expect(StickerTitle.minScale < 1 && StickerTitle.minScale >= 0.7)
    }

    /// The title's fill over the pattern at full strength, in every theme with one: dark's thin edge is decoration and
    /// counts for nothing. Mochi dark read 4.38, so its dots fade 0x27 → 0x24 (pm's rule: fade the dots, keep the colours).
    @Test func theTitleReadsOverThePatternInEveryTheme() {
        var misses: [String] = []
        for t in Themes.all { for dark in [false, true] {
            // Light's sticker title sits on its own white edge (ThemeContrastTests' "title on its white stroke").
            guard let b = t.background, dark || t.title != .sticker else { continue }
            let c = t.tokens(dark: dark)
            let r = LiftRGB.contrast(c.title, b.colour(dark: dark).over(c.ground))
            if r < 4.5 { misses.append("\(t.id.label) \(dark ? "dark" : "light") \(r)") }
        } }
        #expect(misses.isEmpty, "\(misses)")
    }
}
