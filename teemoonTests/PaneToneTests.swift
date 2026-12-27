//
//  PaneToneTests.swift
//  teemoonTests
//
//  , the maintainer's call 2026-12-20, accepted on Android first: at regular width the chats sidebar and the settings
//  list column take their own tone of each theme, and the hairline between the panes goes. The rule is Android's
//  PaneTone.kt: the background of the screen beside the pane, in CIELAB (D65, sRGB matrices to four places, no
//  adaptation), L* moved -4 in light and +6 in dark, a* and b* kept, each channel clamped and rounded to 8 bits.
//  2026-12-27, the maintainer: where rounding leaves a pane nearer the chat than teemoon's light or mochi's dark is, the
//  step goes on by a hair until it measures the same (PanelToneTests); at most one level a channel off Android's.
//
//  iOS's settings page draws the theme's ground in dark too (the default's: systemGroupedBackground, #000000), where
//  Android's draws the panel; so iOS's settings list starts from the chat's ground, and Android's dark settings-list
//  column is checked only where the two backgrounds match (none today).
//

import Foundation
import Testing
@testable import teemoon

struct PaneToneTests {
    struct Case: CustomStringConvertible, Sendable {
        let theme: ThemeID
        let dark: Bool
        let beside: PaneTone.Beside
        var description: String { "\(theme) \(dark ? "dark" : "light") \(beside)" }
    }

    static let cases: [Case] = Themes.all.flatMap { theme in
        [false, true].flatMap { dark in
            [PaneTone.Beside.chat, .settings].map { Case(theme: theme.id, dark: dark, beside: $0) }
        }
    }

    /// Android's values, from → to: light (sidebar and settings list), dark sidebar, dark settings list.
    static let android: [ThemeID: (light: (UInt32, UInt32), sidebar: (UInt32, UInt32), settings: (UInt32, UInt32))] = [
        .teemoon: ((0xF5F4F2, 0xEAE9E7), (0x000000, 0x131313), (0x1C1C1E, 0x28282A)),
        .mochi: ((0xFFF4F2, 0xF3E9E7), (0x2A1E26, 0x372B33), (0x362730, 0x44343D)),
        .napCat: ((0xF4F6EE, 0xE9EBE3), (0x1D2219, 0x292F25), (0x262D21, 0x333A2E)),
        .pond: ((0xF1F8F3, 0xE6EDE8), (0x13221A, 0x1F2F26), (0x1B2E23, 0x283B30)),
        .slowSloth: ((0xF2F8F5, 0xE7EDEA), (0x15211F, 0x212E2B), (0x1D2C29, 0x2A3936)),
        .axolotl: ((0xFFF3F8, 0xF3E8ED), (0x22161D, 0x2F2229), (0x2D1D27, 0x3A2A34)),
        .shiba: ((0xFFF6EC, 0xF3EBE1), (0x241910, 0x31251D), (0x302217, 0x3E2F23)),
    ]

    static func channels(_ c: LiftRGB) -> [Int] { [Int(c.hex >> 16 & 0xFF), Int(c.hex >> 8 & 0xFF), Int(c.hex & 0xFF)] }
    static func within1(_ a: LiftRGB, _ b: LiftRGB) -> Bool {
        zip(channels(a), channels(b)).allSatisfy { abs($0 - $1) <= 1 }
    }

    /// The colours the pane draws that the rule moves, as (name, the chat's, the pane's).
    static func moved(_ c: Case) -> [(String, LiftRGB, LiftRGB)] {
        let theme = Themes.of(c.theme)
        let base = theme.tokens(dark: c.dark)
        let pane = PaneTone.tokens(theme, dark: c.dark, beside: c.beside)
        var out = [("ground", PaneTone.source(theme, dark: c.dark, beside: c.beside), pane.ground),
                   ("secondaryBackground", base.secondaryBackground, pane.secondaryBackground)]
        if base.fill.alpha == 1 { out.append(("fill", base.fill, pane.fill)) }
        if c.dark {
            out += [("card", base.card, pane.card), ("surface", base.surface, pane.surface), ("raised", base.raised, pane.raised)]
        }
        return out
    }

    @Test(arguments: cases)
    func theStepIsFourInLightAndSixInDark(_ c: Case) {
        let want = c.dark ? 6.0 : -4.0
        for (name, from, to) in Self.moved(c) {
            let step = CIELab.of(to).l - CIELab.of(from).l
            #expect(abs(step - want) <= 0.5, "\(c) \(name): \(String(from.hex, radix: 16)) → \(String(to.hex, radix: 16)) moved \(step) L*")
        }
    }

    @Test(arguments: cases)
    func theHueHoldsAndTheSaturationStays(_ c: Case) {
        for (name, from, to) in Self.moved(c) {
            let (a, b) = (CIELab.of(from), CIELab.of(to))
            #expect(b.chroma >= 0.8 * a.chroma, "\(c) \(name): chroma \(a.chroma) → \(b.chroma)")
            // A grey's hue angle is rounding noise (#000000 has none).
            guard a.chroma >= 2 else { continue }
            let turn = abs((b.hue - a.hue + 540).truncatingRemainder(dividingBy: 360) - 180)
            #expect(turn < 6, "\(c) \(name): hue moved \(turn)°")
        }
    }

    @Test(arguments: cases)
    func textAndTheSelectedTitleRead(_ c: Case) {
        let theme = Themes.of(c.theme)
        let pane = PaneTone.tokens(theme, dark: c.dark, beside: c.beside)
        #expect(LiftRGB.contrast(pane.ink, pane.ground) >= 4.5, "\(c): ink")
        #expect(LiftRGB.contrast(pane.ink2, pane.ground) >= 4.5, "\(c): ink2")
        let look = SidebarSelectionLook.of(PaneTone.theme(theme, beside: c.beside), dark: c.dark)
        #expect(LiftRGB.contrast(look.title(pane), look.fill) >= 4.5, "\(c): the selected title")
        #expect(LiftRGB.contrast(look.meta(pane), look.fill) >= 4.5, "\(c): the selected meta")
    }

    @Test(arguments: cases)
    func matchesAndroidWhereTheBackgroundsMatch(_ c: Case) throws {
        let row = try #require(Self.android[c.theme], "\(c.theme) has no Android row")
        let (from, to) = c.dark ? (c.beside == .chat ? row.sidebar : row.settings) : row.light
        let theme = Themes.of(c.theme)
        let source = PaneTone.source(theme, dark: c.dark, beside: c.beside)
        guard source.hex == from else {
            // iOS's dark settings page is the ground, not Android's panel: the rule still runs from iOS's own.
            #expect(c.dark && c.beside == .settings, "\(c): iOS's background \(String(source.hex, radix: 16)) is not Android's")
            return
        }
        let got = PaneTone.tokens(theme, dark: c.dark, beside: c.beside).ground
        #expect(Self.within1(got, LiftRGB(hex: to)), "\(c): \(String(got.hex, radix: 16)), android \(String(to, radix: 16))")
    }

    @Test func theRuleItselfMatchesAndroidsWholeTable() {
        for (id, row) in Self.android {
            for (from, to, step) in [(row.light.0, row.light.1, -4.0), (row.sidebar.0, row.sidebar.1, 6.0),
                                     (row.settings.0, row.settings.1, 6.0)] {
                let got = PaneTone.shifted(LiftRGB(hex: from), by: step)
                #expect(Self.within1(got, LiftRGB(hex: to)), "\(id) \(String(from, radix: 16)): \(String(got.hex, radix: 16))")
            }
        }
    }

    @Test(arguments: [false, true])
    func lightKeepsWhiteCardsAndDarkMovesThem(dark: Bool) {
        for theme in Themes.all {
            let base = theme.tokens(dark: dark)
            let pane = PaneTone.tokens(theme, dark: dark, beside: .chat)
            if dark {
                #expect(pane.card != base.card, "\(theme.id): dark's card moves with the pane")
            } else {
                #expect(pane.card == base.card && pane.surface == base.surface && pane.raised == base.raised, "\(theme.id)")
            }
            #expect(pane.ink == base.ink && pane.ink2 == base.ink2 && pane.accentFill == base.accentFill, "\(theme.id)")
            if base.fill.alpha < 1 { #expect(pane.fill == base.fill, "\(theme.id): a translucent fill composites over the pane") }
        }
    }

    @Test(arguments: cases)
    func theHairlineGoes(_ c: Case) {
        let theme = Themes.of(c.theme)
        #expect(!PaneTone.showsHairline(theme, dark: c.dark, beside: c.beside), "\(c)")
        if c.beside == .chat { #expect(SidebarPaneLook.divider(theme, dark: c.dark) == nil, "\(c)") }
    }

    /// The hairline comes back only for tones under 3 L* apart, which the rule never leaves.
    @Test func theHairlineThresholdIsThreeLStar() {
        #expect(PaneTone.hairlineBelow == 3)
        #expect(PaneTone.showsHairline(pane: LiftRGB(hex: 0xF5F4F2), beside: LiftRGB(hex: 0xF0EFED)))
        #expect(!PaneTone.showsHairline(pane: LiftRGB(hex: 0xEAE9E7), beside: LiftRGB(hex: 0xF5F4F2)))
    }

    @Test func darkSelectionWashesOverThePane() {
        for theme in Themes.all {
            let pane = PaneTone.theme(theme, beside: .chat)
            let t = pane.tokens(dark: true)
            #expect(SidebarSelectionLook.of(pane, dark: true).fill == t.accentFill.opacity(SidebarSelectionLook.tintOpacity).over(t.ground),
                    "\(theme.id)")
        }
    }

    /// Identity, type, shape and motion stay the theme's: only the two appearances' colours change.
    @Test func onlyTheColoursChange() {
        for theme in Themes.all {
            var pane = PaneTone.theme(theme, beside: .settings)
            #expect(pane.id == theme.id && pane.isDefault == theme.isDefault)
            pane.light = theme.light
            pane.dark = theme.dark
            #expect(pane == theme, "\(theme.id)")
        }
    }
}
