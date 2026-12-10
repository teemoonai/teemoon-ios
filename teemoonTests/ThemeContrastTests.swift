//
//  ThemeContrastTests.swift
//  teemoonTests
//
//  Every theme × mode × pair, generated from Themes.all: android ThemeContrastTest at a72975c9, the same pairs and floors
//  (themes-1.1.md guardrail 8: "every text pair ≥4.5:1 per theme (generated test)"). Text 4.5:1: ink, ink2, the accent
//  text and the link on the grounds they sit on; the accent as text on the fills; the ink on the accent fill; the display
//  title on its ground (and on white, the sticker's stroke); the word-art cycle; the trust hues. Glyphs 3:1: ink3, a raised
//  disc's edge, the send and stop glyphs. A translucent rung is measured composited over the ground under it. Text and ink3 over the
//  pattern (dots, the palm) at full strength. 196 pairs at teemoon and mochi; 715 at all seven (the title over the pattern, pm 2026-11-30).
//

import Foundation
import Testing
@testable import teemoon

struct ThemeContrastTests {
    private struct Pair { let what: String; let fg: LiftRGB; let bg: LiftRGB; let floor: Double }
    private static let white = LiftRGB(hex: 0xFFFFFF)

    private static func pairs(_ t: ThemeTokens, dark: Bool) -> [Pair] {
        let c = t.tokens(dark: dark)
        func solid(_ x: LiftRGB, _ under: LiftRGB) -> LiftRGB { x.alpha < 1 ? x.over(under) : x }
        let fill = solid(c.fill, c.secondaryBackground)
        var grounds: [(String, LiftRGB)] = [("ground", c.ground), ("card", c.card), ("panel", c.secondaryBackground),
                                            ("raised", c.raised), ("bubble", c.bubbleFill)]
        if dark { grounds += [("sheetGround", c.sheetGround), ("sheetCard", c.sheetCard)] }
        let accentNames: Set<String> = dark ? ["ground", "card", "raised", "sheetGround", "sheetCard"] : ["ground", "card", "raised"]
        var out: [Pair] = []
        for (n, bg) in grounds {
            out += [Pair(what: "ink on \(n)", fg: c.ink, bg: bg, floor: 4.5), Pair(what: "ink2 on \(n)", fg: c.ink2, bg: bg, floor: 4.5),
                    Pair(what: "ink3 on \(n)", fg: c.ink3, bg: bg, floor: 3)]
        }
        for (n, bg) in grounds where accentNames.contains(n) {
            out += [Pair(what: "accentText on \(n)", fg: c.accentText, bg: bg, floor: 4.5), Pair(what: "link on \(n)", fg: c.link, bg: bg, floor: 4.5)]
        }
        if dark {
            out += [Pair(what: "accentOnFill on panel", fg: c.accentOnFill, bg: c.secondaryBackground, floor: 4.5),
                    Pair(what: "accentOnFill on sheetCard", fg: c.accentOnFill, bg: c.sheetCard, floor: 4.5)]
        } else {
            out += [Pair(what: "accentOnFill on bubble", fg: c.accentOnFill, bg: c.bubbleFill, floor: 4.5),
                    Pair(what: "accentOnFill on fill", fg: c.accentOnFill, bg: fill, floor: 4.5)]
        }
        out.append(Pair(what: "ink on fill", fg: c.ink, bg: fill, floor: 4.5))
        out.append(Pair(what: "onAccent on accentFill", fg: c.onAccent, bg: c.accentFill, floor: 4.5))
        out += [Pair(what: "title on ground", fg: c.title, bg: c.ground, floor: 4.5), Pair(what: "title on card", fg: c.title, bg: c.card, floor: 4.5)]
        if dark { out.append(Pair(what: "title on sheetGround", fg: c.title, bg: c.sheetGround, floor: 4.5)) }
        if t.title == .sticker && !dark { out.append(Pair(what: "title on its white stroke", fg: c.title, bg: white, floor: 4.5)) }
        for (i, w) in c.titleCycle.enumerated() {
            out += [Pair(what: "title cycle \(i) on ground", fg: w, bg: c.ground, floor: 4.5), Pair(what: "title cycle \(i) on card", fg: w, bg: c.card, floor: 4.5)]
            if dark { out.append(Pair(what: "title cycle \(i) on sheetGround", fg: w, bg: c.sheetGround, floor: 4.5)) }
        }
        for (n, hue) in [("ok", c.ok), ("warning", c.warning), ("danger", c.red)] {
            out += [Pair(what: "\(n) on ground", fg: hue, bg: c.ground, floor: 4.5), Pair(what: "\(n) on card", fg: hue, bg: c.card, floor: 4.5)]
            if dark { out.append(Pair(what: "\(n) on sheetCard", fg: hue, bg: c.sheetCard, floor: 4.5)) }
        }
        out.append(Pair(what: "raisedEdge on ground", fg: c.raisedEdge, bg: c.ground, floor: 3))
        // Over the pattern at full strength (a dot, a ring, the palm's fronds; pm 2026-11-30): text 4.5, ink3 3. The title
        // too: the background runs full-bleed under it, and dark's sticker edge is thin and ground-coloured (StickerTitle).
        if let b = t.background {
            let dot = b.colour(dark: dark).over(c.ground)
            // Light's sticker edge is white and 5 pt: that, not the dots, is what its title sits on.
            if dark || t.title != .sticker { out.append(Pair(what: "title over the pattern", fg: c.title, bg: dot, floor: 4.5)) }
            for (n, fg) in [("ink", c.ink), ("ink2", c.ink2), ("accentText", c.accentText), ("link", c.link),
                            ("ok", c.ok), ("warning", c.warning), ("danger", c.red)] {
                out.append(Pair(what: "\(n) over the pattern", fg: fg, bg: dot, floor: 4.5))
            }
            out.append(Pair(what: "ink3 over the pattern", fg: c.ink3, bg: dot, floor: 3))
        }
        if dark {
            out.append(Pair(what: "ink on platter", fg: c.ink, bg: c.platter, floor: 4.5))
            out.append(Pair(what: "alertMessage on sheetCard", fg: solid(c.alertMessage, c.sheetCard), bg: c.sheetCard, floor: 4.5))
            let disc = solid(c.stopFill, c.secondaryBackground)
            out.append(Pair(what: "stop disc on the composer panel", fg: disc, bg: c.secondaryBackground, floor: 1.3))
            out.append(Pair(what: "stop glyph on its disc", fg: c.stopGlyph, bg: disc, floor: 3))
        } else {
            out.append(Pair(what: "ink2 on surface", fg: c.ink2, bg: c.surface, floor: 4.5))
            out.append(Pair(what: "idle send glyph on its disc", fg: c.sendIdleGlyph, bg: c.sendIdle.over(c.surface), floor: 3))
            out.append(Pair(what: "stop glyph on its disc", fg: c.stopGlyph, bg: c.stopFill, floor: 3))
        }
        return out
    }

    /// What the default shipped below a floor before themes existed; the default draws today's look unchanged, so these
    /// are listed rather than moved. 1.2.0's dark trust red on the sheet card (#FF453A on #2C2C2E, 4.09:1).
    private static let defaultsKnown: Set<String> = ["teemoon dark: danger on sheetCard"]

    @Test func everyThemeModeAndPairMeetsItsFloor() {
        var failures: [String] = []
        var checked = 0
        for t in Themes.all { for dark in [false, true] { for p in Self.pairs(t, dark: dark) {
            checked += 1
            let key = "\(t.id.label) \(dark ? "dark" : "light"): \(p.what)"
            let r = LiftRGB.contrast(p.fg, p.bg)
            if r < p.floor && !Self.defaultsKnown.contains(key) { failures.append(String(format: "\(key) %.2f < %.1f", r, p.floor)) }
        } } }
        #expect(failures.isEmpty, "checked \(checked) pairs; under the floor:\n\(failures.joined(separator: "\n"))")
        #expect(checked >= Themes.all.count * 80, "the generator covers every theme (\(checked) pairs)")
    }

    /// Android's count, for parity: 196 over teemoon and mochi; 715 over the first seven (822 less butter tin's 107, removed
    /// pm themes-1.1.md:492); 1571 over all fifteen (the round-2 eight, 107 each as cloud sheep's; android's 1,766 over
    /// its sixteen counts the checks its ThemeContrastTest added since a72975c9).
    @Test func theGeneratorsCountIsAndroids() {
        let first = [Themes.teemoon, Themes.mochi]
        #expect(first.flatMap { t in [false, true].flatMap { Self.pairs(t, dark: $0) } }.count == 196)
        #expect(Themes.all.prefix(7).flatMap { t in [false, true].flatMap { Self.pairs(t, dark: $0) } }.count == 715)
        #expect(Themes.all.flatMap { t in [false, true].flatMap { Self.pairs(t, dark: $0) } }.count == 1571)
    }

    /// iOS's dark composer as drawn (Liquid Glass over the system's secondary background at 85%, on the theme's ground;
    /// ComposerPlaceholderPinnedTests reads it): the iOS glass the dark placeholder is solved on (pm 2026-12-01). Android's
    /// dark composer is its opaque panel, so its values differ (pm themes-120/placeholder/tokens.md, "iOS glass").
    static let iosDarkGlass: [ThemeID: UInt32] = [
        .teemoon: 0x353536, .blue: 0x353536, .mono: 0x353536,
        .coconutCan: 0x353536, .mochi: 0x3A383B, .napCat: 0x383939, .cloudSheep: 0x38383E,
        .littleBao: 0x393838, .momo: 0x3A3839, .pond: 0x373939, .slowSloth: 0x37393A, .axolotl: 0x39373B, .shiba: 0x393838,
        .onigiri: 0x373839, .boba: 0x383738,
    ]

    /// The composer's placeholder is a hint (pm 2026-11-30; android ThemeContrastTest): 3.0-3.3 on what the composer
    /// draws (light: the bare surface; dark: iOS's glass), dimmer than ink2, ink2's OKLCH hue and chroma (8-bit rounding aside).
    @Test func thePlaceholderIsAHintOnTheComposersFill() {
        #expect(Set(Self.iosDarkGlass.keys) == Set(Themes.all.map(\.id)))
        for t in Themes.all { for dark in [false, true] {
            let c = t.tokens(dark: dark), fill = dark ? LiftRGB(hex: Self.iosDarkGlass[t.id] ?? 0) : c.surface
            let at = "\(t.id.label) \(dark ? "dark" : "light")"
            let r = LiftRGB.contrast(c.placeholder, fill)
            #expect(r >= 3.0 && r <= 3.3, "\(at): \(String(format: "%.2f", r)):1")
            #expect(r < LiftRGB.contrast(c.ink2, fill), "\(at): not dimmer than ink2")
            let (p, i) = (Oklch.of(c.placeholder), Oklch.of(c.ink2))
            #expect(abs(p.c - i.c) < 0.002, "\(at): chroma \(p.c) vs ink2's \(i.c)")
            if i.c > 0.005 { #expect(min(abs(p.h - i.h), 360 - abs(p.h - i.h)) < 5, "\(at): hue \(p.h) vs ink2's \(i.h)") }
        } }
    }

    /// The listed default gaps are real (so the list cannot outlive a fix silently).
    @Test func theDefaultsKnownGapsAreStillThere() {
        let c = Themes.teemoon.dark
        #expect(LiftRGB.contrast(c.red, c.sheetCard) < 4.5)
    }

    /// The trust hues never move hue in a theme: a re-solved one keeps its OKLCH hue within 0.5°.
    @Test func trustHuesKeepTheirHueInEveryTheme() {
        for dark in [false, true] {
            let base = Themes.teemoon.tokens(dark: dark)
            for t in Themes.all {
                let c = t.tokens(dark: dark)
                for (n, a, b) in [("ok", base.ok, c.ok), ("warning", base.warning, c.warning), ("danger", base.red, c.red)] {
                    let d = abs(Oklch.of(a).h - Oklch.of(b).h)
                    #expect(d < 0.5, "\(t.id.label) \(n) hue moved \(String(format: "%.2f", d))°")
                }
            }
        }
    }

    // MARK: - the coconut can's poster (android README "Contrast", every pair ≥4.5)

    private static func posterPairs(_ p: PosterStyle) -> [Pair] {
        func ink(_ n: String, _ i: PosterInk) -> Pair { Pair(what: n, fg: i.ink, bg: i.fill, floor: 4.5) }
        var out = [ink("title", p.title), ink("provider cell", p.providerCell), ink("caption cell", p.captionCell),
                   ink("date cell", p.dateCell), ink("left column", p.leftColumn), ink("right column", p.rightColumn),
                   ink("starburst", p.stamp), ink("face hero", p.hero), ink("face provider", p.faceProvider),
                   ink("face caption", p.faceCaption), ink("control", p.control),
                   Pair(what: "user sticker", fg: p.userSticker.ink, bg: p.userSticker.fill, floor: 4.5)]
        out += p.faceClaims.map { ink("claim \($0.text)", $0.ink) }
        for (i, panel) in p.panels.enumerated() {
            out += [Pair(what: "panel \(i) body", fg: panel.ink, bg: panel.fill, floor: 4.5),
                    Pair(what: "panel \(i) ink2", fg: panel.ink2, bg: panel.fill, floor: 4.5),
                    Pair(what: "panel \(i) link", fg: panel.link, bg: panel.fill, floor: 4.5),
                    Pair(what: "panel \(i) lead", fg: panel.lead, bg: panel.fill, floor: 4.5),
                    Pair(what: "panel \(i) numbers", fg: panel.number, bg: panel.fill, floor: 4.5),
                    ink("panel \(i) fine print", panel.finePrint)]
        }
        return out
    }

    @Test func everyPosterTextPairMeetsFourAndAHalf() {
        let posters = Themes.all.compactMap(\.poster)
        #expect(posters == [PosterStyle.can])
        let pairs = Self.posterPairs(.can)
        #expect(pairs.count == 26)
        for pair in pairs {
            #expect(LiftRGB.contrast(pair.fg, pair.bg) >= pair.floor, "\(pair.what): \(LiftRGB.contrast(pair.fg, pair.bg))")
        }
        // red TEXT on yellow is the darker red: #E60012 there would be 3.66
        #expect(PosterStyle.can.stamp.ink == LiftRGB(hex: 0xB00010))
        #expect(LiftRGB.contrast(PosterStyle.red, PosterStyle.yellow) < 4.5)
    }
}
