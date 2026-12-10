//
//  ThemeEngineTests.swift
//  teemoonTests
//
//  The 1.2.0 theme engine, ported from android ThemeEngineTest at a72975c9 (the maintainer, pm 2026-11-29: "Lets include themes
//  in 1.2"): the default theme IS today's look, value for value; a saved 1.1.x tint migrates to the nearest theme through
//  a UserDefaults key only (no SwiftData); the coconut can's word-art; the mascot's place and motion.
//

import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import teemoon

@MainActor
struct ThemeEngineTests {
    private func defaults() -> UserDefaults {
        let suite = "theme-engine-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    // MARK: - the default changes nothing

    /// The tokens a screen reads under teemoon are the ones 1.2.0's look shipped (ThemeTokensTests pins those values).
    @Test func theDefaultThemeIsTodaysTokensAndAddsNoShapeTypeOrDecoration() {
        let t = Themes.teemoon
        #expect(t == ThemeTokens.default)
        #expect(t.shape == ThemeShape(bubbleRadius: 24, panelRadius: 30, outlineWidth: 0, bubble: .fill, send: .disc))
        #expect(t.type == ThemeType())
        #expect(t.title == .plain)
        #expect(t.background == nil && t.mascot == nil)
        #expect(t.isDefault)
    }

    /// Android's role set for teemoon derives the same tokens iOS draws, wherever the two share a role.
    @Test func theDefaultsRolesAreTheTokensIOSAlreadyDraws() {
        for dark in [false, true] {
            let c = ThemeTokens.default.tokens(dark: dark)
            #expect(c.title == c.ink && c.link == c.accentText && c.outline == c.separator, "dark=\(dark)")
            #expect(c.rim == nil && c.titleCycle.isEmpty, "dark=\(dark)")
        }
    }

    /// A theme names its own ink on the fill; the default's is the rule's (black on #FF7A1A).
    @Test func aThemesOnAccentIsItsOwnAndTheDefaultsIsTheRules() {
        #expect(Themes.mochi.dark.onAccent == LiftRGB(hex: 0x3B2A24))
        #expect(Themes.teemoon.light.onAccentOverride == nil)
        #expect(Themes.teemoon.light.onAccent == LiftRGB(hex: 0x000000))
    }

    @Test func aThemesDarkSheetsAreItsOwnLadder() {
        #expect(Themes.mochi.dark.sheetGround == LiftRGB(hex: 0x362730) && Themes.mochi.dark.sheetCard == LiftRGB(hex: 0x4A3240))
    }

    /// The re-solved values android's commits name (1a060ad6): mochi's dark trust red, mochi's light title.
    @Test func theReSolvedValuesAreAndroids() {
        #expect(Themes.mochi.dark.red == LiftRGB(hex: 0xFE7A6B))
        #expect(Themes.mochi.light.title == LiftRGB(hex: 0xC93D61))
    }

    @Test func theShapesAreAndroids() {
        #expect(Themes.mochi.shape.bubbleRadius == 22 && Themes.mochi.shape.panelRadius == 26)
        #expect(Themes.mochi.shape.outlineWidth == 2 && Themes.mochi.shape.bubble == .outline && Themes.mochi.shape.send == .ringed)
    }

    /// Card order: pm's set as listed (themes-1.1.md, 2026-11-29), less butter tin (the maintainer, pm themes-1.1.md:492,
    /// 2026-12-01: "Get rid of cookie theme"), then the eight cute themes of round 2 in the kit 0.2.0 proposal's order
    /// (the maintainer 2026-12-01, "Add to 1.2.0", themes-1.1.md:475). The store build compiles only the shown ones (:504), so the
    /// order is checked over whichever this build defines.
    @Test func theCardsAreInPmsOrder() {
        let order = ["teemoon", "blue", "mono", "coconutCan", "mochi", "napCat", "cloudSheep",
                     "littleBao", "momo", "pond", "slowSloth", "axolotl", "shiba", "onigiri", "boba"]
        let here = Set(ThemeID.allCases.map(\.rawValue))
        #expect(Themes.all.map(\.id.rawValue) == order.filter(here.contains))
        #expect(Themes.all.count == ThemeID.allCases.count)
        #expect(here.isSubset(of: Set(order)))
    }

    // MARK: - the tint → theme migration (red-first: a 1.1.x tint must not reset to the default; the tables themselves
    // are HiddenThemesMigrationTests')

    @Test func anUpgradeWithASavedTintReadsAsItsTheme() {
        let d = defaults()
        d.set("purple", forKey: UserDefaultsKey.appTintColor)
        #expect(AppSettings(defaults: d).appTheme == .teemoon)   // cloud sheep hidden (pm 2026-12-03)
    }

    @Test func theFirstLaunchWritesTheMigratedThemeOnceAndLeavesTheTintKey() {
        let d = defaults()
        d.set("pink", forKey: UserDefaultsKey.appTintColor)
        d.set(40, forKey: UserDefaultsKey.numberOfVisits)
        let s = AppSettings(defaults: d)
        s.settleThemeFromTint()
        #expect(d.string(forKey: UserDefaultsKey.appTheme) == "mochi")
        #expect(d.string(forKey: UserDefaultsKey.appTintColor) == "pink")
        // a later tint write (an older build run again) never re-migrates a settled theme
        d.set("blue", forKey: UserDefaultsKey.appTintColor)
        s.settleThemeFromTint()
        #expect(s.appTheme == .mochi)
    }

    @Test func aChosenThemeWinsOverTheTintAndANewInstallIsTheDefault() {
        #expect(AppSettings(defaults: defaults()).appTheme == .teemoon)
        let d = defaults()
        d.set("blue", forKey: UserDefaultsKey.appTintColor)
        let s = AppSettings(defaults: d)
        s.appTheme = .mochi
        #expect(AppSettings(defaults: d).appTheme == .mochi)
        #expect(d.string(forKey: UserDefaultsKey.appTheme) == "mochi")
    }

    @Test func anUnreadableStoredThemeReadsAsTheTintsAndStaysStored() {
        let d = defaults()
        d.set("neon", forKey: UserDefaultsKey.appTheme)
        d.set("green", forKey: UserDefaultsKey.appTintColor)
        let s = AppSettings(defaults: d)
        #expect(s.appTheme == .napCat)
        s.settleThemeFromTint()
        #expect(d.string(forKey: UserDefaultsKey.appTheme) == "neon")
    }

    // MARK: - word-art

    /// The coconut can's word-art: one colour per character in order, spaces skipped, so the cycle runs on across words.
    @Test func wordArtCyclesPerCharacterAndSkipsSpaces() {
        let (r, y, b, w) = (LiftRGB(hex: 0xFF0000), LiftRGB(hex: 0xFFFF00), LiftRGB(hex: 0x0000FF), LiftRGB(hex: 0xFFFFFF))
        let runs = WordArt.colours("glm 5.1", cycle: [r, y, b, w])
        #expect(runs.count == 7)
        #expect(runs[0...2].map(\.colour) == [r, y, b])
        #expect(runs[3].colour == nil)   // the space
        #expect(runs[4...6].map(\.colour) == [w, r, y])
        #expect(Themes.coconutCan.dark.titleCycle.count == 4)
        #expect(Themes.all.filter { $0.id != .coconutCan }.allSatisfy { $0.light.titleCycle.isEmpty && $0.dark.titleCycle.isEmpty })
    }

    /// Only the chat's own title takes word-art (the maintainer, pm 2026-11-29: "Add word-art title"); never on a trust surface.
    @Test func onlyTheChatTitleTakesWordArt() {
        let c = Themes.coconutCan
        // the poster's title is one colour, so the can draws no word-art anywhere
        #expect(WordArt.cycle(c, dark: false, place: .chat).isEmpty)
        #expect(WordArt.cycle(c, dark: true, place: .chat).isEmpty)
        for place in [TitlePlace.settings, .appearance, .chatsList, .trust] {
            #expect(WordArt.cycle(c, dark: false, place: place).isEmpty, "\(place)")
            #expect(WordArt.cycle(c, dark: true, place: place).isEmpty, "\(place)")
        }
        #expect(WordArt.cycle(Themes.mochi, dark: false, place: .chat).isEmpty)
    }

    // MARK: - the mascot's place and motion

    /// The strip is what shows over the panel: a stander's whole self, a peeker's peek share (pm 2026-12-02). One size on
    /// an empty chat and in a chat (pm 2026-12-05).
    @Test func theMascotHasOneSizeAndReservesWhatShows() {
        let m = Themes.mochi.mascot!
        #expect(MascotPlacement.size(m) == 62)
        #expect(MascotPlacement.reserve(62, .object("JumpMoon", .tipAndDrop)) == 62)
        #expect(abs(MascotPlacement.reserve(62, m) - (m.ink.lowerBound + 0.78 * (m.ink.upperBound - m.ink.lowerBound)) * 62) < 1e-9)
    }

    /// A short band (the keyboard up, landscape) shrinks the mascot until what is left under its strip is 200 pt, but
    /// never below 44 pt and never away: it is the jump button and the theme switcher (the maintainer, pm 2026-11-30: "with
    /// keyboard showing we lose the cat etc icons on composer").
    @Test func aShortBandShrinksTheMascotButNeverHidesIt() {
        #expect(MascotPlacement.fit(band: 600, size: 62) == 62)
        #expect(MascotPlacement.fit(band: 262, size: 62) == 62)                          // 262 − 62 ≥ 200
        #expect(MascotPlacement.fit(band: 250, size: 62) == 50)                          // shrinks to leave 200
        #expect(MascotPlacement.fit(band: 100, size: 62) == MascotPlacement.minimum)    // never under 44
        #expect(MascotPlacement.minimum == 44)
    }

    /// `chat` is measured with the composer's inset (874 pt window: 702 of chat, a 99 pt panel): the strip the answer adds
    /// cannot change the question, so it can never flip on and off.
    @Test func theMascotsBandIsTheChatLessTheComposerAndTheTitle() {
        let m = Themes.mochi.mascot!
        #expect(MascotPlacement.shown(m, trustPresented: false, chat: 702, composer: 99) == 62)
        // 667 pt (an iPhone SE): 495 of chat leaves 312, over 200
        #expect(MascotPlacement.shown(m, trustPresented: false, chat: 495, composer: 99) == 62)
        // a 360 pt band (a 16 Pro less a 336 pt keyboard, were it ever passed in) leaves 177: the 44 pt floor
        #expect(MascotPlacement.shown(m, trustPresented: false, chat: 360, composer: 99) == 44)
        // only a trust screen, or no mascot, removes it
        #expect(MascotPlacement.shown(m, trustPresented: true, chat: 702, composer: 99) == nil)
        #expect(MascotPlacement.shown(nil, trustPresented: false, chat: 702, composer: 99) == nil)
    }

    /// The theme's body font stands in for the standard design at the standard width; a design or width the user picked
    /// wins (android TeemoonTheme). The bundled file registers, so it never falls back to the system font silently.
    @Test func theThemesBodyFontStandsInForTheStandardDesignOnly() {
        #expect(Themes.mochi.type.body(design: .standard, width: .standard) == .mPlusRounded1c)
        #expect(Themes.mochi.type.body(design: .serif, width: .standard) == nil)
        #expect(Themes.mochi.type.body(design: .standard, width: .condensed) == nil)
        #expect(ThemeTokens.default.type.body(design: .standard, width: .standard) == nil)
        #if canImport(UIKit)
        #expect(ThemeFont.mPlusRounded1c.uiFont(size: 17, relativeTo: .body)?.fontName == "RoundedMplus1c-Regular")
        #endif
    }

    /// Reduce Motion: no bob; a still cue while scrolled up (JumpCharacterLogicTests has the rest).
    @Test func reduceMotionStopsTheBob() {
        #expect(JumpBeckon.of(jumpAvailable: true, reduceMotion: true) != .moving)
        #expect(JumpBeckon.of(jumpAvailable: true, reduceMotion: false) == .moving)
        #expect(MascotMotion.bob == 3 && MascotMotion.period == 2.4)
    }

    /// Decoration never draws on a trust surface, or round one that is up over the chat.
    @Test func decorationNeverDrawsOnOrRoundATrustSurface() {
        #expect(ThemeDecor.allowed(onTrustSurface: false, trustPresented: false))
        #expect(!ThemeDecor.allowed(onTrustSurface: true, trustPresented: false))
        #expect(!ThemeDecor.allowed(onTrustSurface: false, trustPresented: true))
    }
}
