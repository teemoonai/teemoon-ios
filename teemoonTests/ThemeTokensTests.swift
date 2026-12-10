//
//  ThemeTokensTests.swift
//  teemoonTests
//
//  The 1.2.0 default theme (the maintainer's picks in pm 2026-11-29): android PaletteContrastTest and TintFillContrastTest at
//  d8088fe4, the same pairs and floors — text 4.5:1, glyphs and controls 3:1 — and the values each pick named.
//

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import teemoon

struct ThemeTokensTests {
    private let theme = ThemeTokens.default
    private var l: ColorTokens { theme.light }
    private var d: ColorTokens { theme.dark }
    private func c(_ a: LiftRGB, _ b: LiftRGB) -> Double { LiftRGB.contrast(a, b) }
    private func r(_ a: LiftRGB, _ b: LiftRGB) -> String { String(format: "%.2f", c(a, b)) }
    private static let darkGrounds = [LiftRGB(hex: 0x000000), LiftRGB(hex: 0x1C1C1E), LiftRGB(hex: 0x2C2C2E)]
    private static let black = LiftRGB(hex: 0x000000), white = LiftRGB(hex: 0xFFFFFF)

    // MARK: - the picks' values

    /// The warm light pair (android 1a3328d0): ground #F5F4F2, ink #17140F; the bubble a flat #ECEAE6.
    /// pm 2026-11-30 (android's ThemeColors): dark's stop disc is the theme's own `fill`, tinted per theme, never one grey.
    @Test(arguments: Themes.all.map(\.id.rawValue))
    func darkStopFillIsTheThemesFill(_ id: String) throws {
        let t = try #require(Themes.all.first { $0.id.rawValue == id })
        #expect(t.dark.stopFill == t.dark.fill, "\(id): dark stopFill \(t.dark.stopFill) is not its fill \(t.dark.fill)")
    }

    @Test func lightIsTheWarmPair() {
        #expect(l.ground.hex == 0xF5F4F2 && l.ink.hex == 0x17140F && l.ink2.hex == 0x68625A && l.ink3.hex == 0x8A847B)
        #expect(l.separator.hex == 0xE6E3DE && l.secondaryBackground.hex == 0xECEAE6 && l.fill.hex == 0xEEECE8)
        #expect(l.bubbleFill.hex == 0xECEAE6 && l.bubbleEdge.alpha == 0 && l.panelEdge.hex == 0xDCD7CF)
        #expect(l.hairline == LiftRGB(hex: 0x17140F, alpha: 0.14) && l.sendIdle == LiftRGB(hex: 0x17140F, alpha: 0.08))
    }

    /// Dark is 1.1.1's but the tertiary, #78787C (android 109f9779: #636366 was 2.33 on #2C2C2E).
    @Test func darkIsOneOneOnesButTheTertiary() {
        #expect(d.ground.hex == 0x000000 && d.card.hex == 0x1C1C1E && d.raised.hex == 0x2C2C2E)
        #expect(d.ink.hex == 0xFFFFFF && d.ink2.hex == 0x98989F && d.ink3.hex == 0x78787C)
        #expect(d.ok.hex == 0x5CC78C && d.warning.hex == 0xFF9F0A)
    }

    /// The split accent (the maintainer's "C", android b6b91d59): fill #FF7A1A under black in both modes; text #B65200 / #FF7A1A.
    @Test func theAccentSplits() {
        #expect(l.accentFill.hex == 0xFF7A1A && d.accentFill.hex == 0xFF7A1A)
        #expect(l.accentText.hex == 0xB65200 && d.accentText.hex == 0xFF7A1A && l.accentOnFill.hex == 0xAC4D00)
        #expect(l.onAccent == Self.black && d.onAccent == Self.black)
        #expect(r(Self.black, l.accentFill) == "8.05")
        #expect(c(l.accentFill, Self.white) < 4.5, "the brand orange fails as text on white: fill and text are two tokens")
    }

    // MARK: - contrast (android PaletteContrastTest)

    @Test func theSpecsLowestPairsAreTheNumbersInTheTable() {
        #expect(r(l.ink, l.ground) == "16.71")
        #expect(r(l.ink2, l.ground) == "5.48")
        #expect(r(l.ink3, l.surface) == "3.71")
        #expect(r(l.accentText, l.ground) == "4.55")
        #expect(r(l.ok, l.ground) == "4.93")
    }

    @Test func everyLightTextPairReadsAtAA() {
        let pairs: [(String, LiftRGB, LiftRGB)] = [
            ("reply on the ground", l.ink, l.ground), ("user bubble text", l.ink, l.bubbleFill),
            ("secondary on the ground", l.ink2, l.ground), ("secondary on a card", l.ink2, l.card),
            ("secondary on the bubble fill", l.ink2, l.secondaryBackground),
            ("accent text on the ground", l.accentText, l.ground), ("accent text on a card", l.accentText, l.card),
            ("green on the ground", l.ok, l.ground), ("green on a card", l.ok, l.card),
            ("warning on the ground", l.warning, l.ground), ("warning on a card", l.warning, l.card),
            ("red on a card", l.red, l.card), ("ink on the selected chip", l.ink, l.chipSelectedFill.over(l.surface)),
        ]
        let failing = pairs.filter { c($0.1, $0.2) < 4.5 }.map { "\($0.0) \(r($0.1, $0.2))" }
        #expect(failing.isEmpty, "under 4.5:1 → \(failing)")
    }

    @Test func everyLightControlReadsAtThreeToOne() {
        let pairs: [(String, LiftRGB, LiftRGB)] = [
            ("send arrow on accent.fill", l.onAccent, l.accentFill), ("stop square on its disc", l.stopGlyph, l.stopFill),
            ("stop disc on the composer", l.stopFill, l.surface),
            ("idle arrow on the idle disc", l.sendIdleGlyph, l.sendIdle.over(l.surface)),
        ]
        let failing = pairs.filter { c($0.1, $0.2) < 3 }.map { "\($0.0) \(r($0.1, $0.2))" }
        #expect(failing.isEmpty, "under 3:1 → \(failing)")
    }

    /// The secondary ink is text on every ground; the tertiary is a glyph tier at 3:1 (android 109f9779).
    @Test func theSecondaryReadsAtAAAndTheTertiaryAtThreeToOneOnEveryGround() {
        var failing: [String] = []
        for (t, grounds) in [(l, [l.ground, l.card, l.secondaryBackground]), (d, Self.darkGrounds)] {
            for g in grounds {
                if c(t.ink2, g) < 4.5 { failing.append("secondary on \(String(g.hex, radix: 16)) \(r(t.ink2, g))") }
                if c(t.ink3, g) < 3 { failing.append("tertiary on \(String(g.hex, radix: 16)) \(r(t.ink3, g))") }
            }
        }
        #expect(failing.isEmpty, "under the floor → \(failing)")
    }

    // MARK: - on a tint fill (android TintFillContrastTest)

    /// Every theme's ink on its accent fill (the default's by the rule: black on #FF7A1A; a theme may name its own).
    @Test func theInkOnEveryThemesAccentFillReadsAtAAInBothModes() {
        var failing: [String] = []
        for t in Themes.all { for dark in [false, true] {
            let fill = t.accentFill(dark: dark), ink = t.onAccent(dark: dark)
            if c(ink, fill) < 4.5 { failing.append("\(t.id) dark=\(dark) \(r(ink, fill))") }
        } }
        #expect(failing.isEmpty, "under 4.5:1 → \(failing)")
        #expect(theme.accentFill(dark: false).hex == 0xFF7A1A && theme.onAccent(dark: false) == Self.black)
        #expect(theme.onAccent(dark: true) == Self.black, "dark orange's white was 2.61:1")
        #expect(Themes.blue.onAccent(dark: false) == Self.white)
    }

    /// The ready send is accent.fill under the on-accent ink in both modes: black on #FF7A1A (dark's white was 2.61:1).
    @Test func theReadySendIsAccentFillUnderItsInk() {
        for dark in [false, true] {
            #expect(Self.rgb(SendLook.fill(theme, dark: dark, ready: true), .light) == LiftRGB(hex: 0xFF7A1A), "dark=\(dark)")
            #expect(Self.rgb(SendLook.glyph(theme, dark: dark, ready: true), .light) == Self.black, "dark=\(dark)")
        }
    }

    /// The ready send is the user's tint fill under its ink in light as in dark (pm 2026-11-29 pick 3, android a304ec7e;
    /// b6b91d59 split orange only); dark's idle disc is that fill at 30 % under the same ink (android a72975c9).
    @Test func theSendFollowsTheThemeInBothModes() {
        var wrong: [String] = []
        for t in Themes.all { for dark in [false, true] {
            let fill = Self.rgb(SendLook.fill(t, dark: dark, ready: true), .light)
            let glyph = Self.rgb(SendLook.glyph(t, dark: dark, ready: true), .light)
            if fill != t.accentFill(dark: dark) { wrong.append("\(t.id) dark=\(dark) fill \(String(fill.hex, radix: 16))") }
            if glyph != t.onAccent(dark: dark) { wrong.append("\(t.id) dark=\(dark) glyph \(String(glyph.hex, radix: 16))") }
            if dark, Self.rgb(SendLook.glyph(t, dark: true, ready: false), .light) != t.onAccent(dark: true) {
                wrong.append("\(t.id) dark idle glyph")
            }
        } }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    /// The verified green is one value, the token's ok: #147A3A light, #5CC78C dark (pm 2026-11-29 pick 8, android
    /// 13282cae; light was #388F61, 4.02:1 on the ground).
    @Test func theVerifiedGreenIsTheOkToken() {
        #expect(Self.rgb(teeVerified, .light) == l.ok, "light \(String(Self.rgb(teeVerified, .light).hex, radix: 16))")
        #expect(Self.rgb(teeVerified, .dark) == d.ok)
    }

    /// Non-trust warnings have their own role (pm 2026-11-29 pick 5, android 1b9fbd72), at AA as text in light.
    @Test func theWarningRoleResolvesToTheTokens() {
        #expect(Self.rgb(WarningTone.color, .light) == l.warning && Self.rgb(WarningTone.color, .dark) == d.warning)
        #expect(c(l.warning, l.surface) >= 4.5 && c(l.warning, l.ground) >= 4.5)
    }

    /// The sources chip is the quiet chip (android d2e45b7f): words at AA and the globe at 3:1 on its fill over the
    /// chat's ground, both modes; never the tint and never a blue (it was white on blue at 75 %, 3.72:1 in light).
    @Test func theSourcesChipIsQuietAndReads() {
        let blues = [LiftRGB(hex: 0x007AFF), LiftRGB(hex: 0x0A84FF), LiftRGB(hex: 0x1A5FD0)]
        for t in [l, d] {
            let fill = SourcesChipColors.fill(t).over(t.ground)
            #expect(c(SourcesChipColors.text(t), fill) >= 4.5, "words \(r(SourcesChipColors.text(t), fill))")
            #expect(c(SourcesChipColors.glyph(t), fill) >= 3, "globe \(r(SourcesChipColors.glyph(t), fill))")
            for x in [SourcesChipColors.fill(t), SourcesChipColors.text(t), SourcesChipColors.glyph(t)] {
                #expect(!blues.contains(LiftRGB(hex: x.hex)) && x != t.accentText && x != t.accentFill)
            }
        }
    }

    // MARK: - what the app resolves

    private static func rgb(_ color: Color, _ style: UIUserInterfaceStyle) -> LiftRGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        let v = [r, g, b].map { UInt32(($0 * 255).rounded()) }
        return LiftRGB(hex: v[0] << 16 | v[1] << 8 | v[2])
    }

    /// The app's `.tint` is the theme's accent text in both modes.
    @Test func theAppTintIsTheThemesAccentText() {
        for t in Themes.all {
            #expect(Self.rgb(t.accentColor, .light) == t.accentText(dark: false), "\(t.id) light")
            #expect(Self.rgb(t.accentColor, .dark) == t.accentText(dark: true), "\(t.id) dark")
        }
    }

    /// Lift's light colours are the default theme's.
    @Test func liftReadsTheDefaultTheme() {
        #expect(LiftPalette.ground == l.ground && LiftPalette.label == l.ink && LiftPalette.secondaryLabel == l.ink2)
        #expect(LiftPalette.hairline == l.hairline && LiftPalette.panelEdge == l.panelEdge)
        #expect(Self.rgb(LiftTone.ground, .light) == l.ground)
    }
}

/// CIEDE2000 (Sharma, Wu, Dalal 2005), as android's PaletteContrastTest.
enum CIEDE2000 {
    static func lab(_ c: LiftRGB) -> (Double, Double, Double) {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, b) = (lin(c.r), lin(c.g), lin(c.b))
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047, y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    static func delta(_ c1: LiftRGB, _ c2: LiftRGB) -> Double {
        let (l1, a1, b1) = lab(c1), (l2, a2, b2) = lab(c2)
        let rad = Double.pi / 180
        let cb = (hypot(a1, b1) + hypot(a2, b2)) / 2
        let g = 0.5 * (1 - sqrt(pow(cb, 7) / (pow(cb, 7) + pow(25, 7))))
        let a1p = (1 + g) * a1, a2p = (1 + g) * a2
        let c1p = hypot(a1p, b1), c2p = hypot(a2p, b2)
        func hue(_ b: Double, _ a: Double) -> Double { (atan2(b, a) / rad + 360).truncatingRemainder(dividingBy: 360) }
        let h1p = hue(b1, a1p), h2p = hue(b2, a2p)
        let dL = l2 - l1, dC = c2p - c1p
        let dh: Double = c1p * c2p == 0 ? 0 : h2p - h1p > 180 ? h2p - h1p - 360 : h2p - h1p < -180 ? h2p - h1p + 360 : h2p - h1p
        let dH = 2 * sqrt(c1p * c2p) * sin(dh / 2 * rad)
        let lb = (l1 + l2) / 2, cbp = (c1p + c2p) / 2
        let hb: Double = c1p * c2p == 0 ? h1p + h2p : abs(h1p - h2p) <= 180 ? (h1p + h2p) / 2
            : h1p + h2p < 360 ? (h1p + h2p + 360) / 2 : (h1p + h2p - 360) / 2
        let t = 1 - 0.17 * cos((hb - 30) * rad) + 0.24 * cos(2 * hb * rad) + 0.32 * cos((3 * hb + 6) * rad)
            - 0.20 * cos((4 * hb - 63) * rad)
        let dTheta = 30 * exp(-pow((hb - 275) / 25, 2))
        let rc = 2 * sqrt(pow(cbp, 7) / (pow(cbp, 7) + pow(25, 7)))
        let sl = 1 + 0.015 * pow(lb - 50, 2) / sqrt(20 + pow(lb - 50, 2)), sc = 1 + 0.045 * cbp, sh = 1 + 0.015 * cbp * t
        let rt = -sin(2 * dTheta * rad) * rc
        return sqrt(pow(dL / sl, 2) + pow(dC / sc, 2) + pow(dH / sh, 2) + rt * (dC / sc) * (dH / sh))
    }
}

#endif
