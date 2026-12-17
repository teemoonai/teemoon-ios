//
//  IncidentSheetColorsTests.swift
//  teemoonTests
//
//  The incident sheet's "1 · neutral" colours (the maintainer, pm 2026-11-28; it also fixes the black-on-red "got it" iOS drew
//  under the app tint): ink "got it" (the warm #17140F under #F5F4F2 in light since 1.2.0, white in dark); the link is
//  the theme's link, underlined (pm 2026-11-29, android 3f2020d6; the link token since backlog #9, android b14bd09);
//  orange only on the triangle, the warningMark token (WarningMarkTests).
//

import Foundation
import Testing
@testable import teemoon

struct IncidentSheetColorsTests {
    private let sheetLight = LiftRGB(hex: 0xFFFFFF)
    private let sheetDark = LiftRGB(hex: 0x1C1C1E)
    private let theme = ThemeTokens.default

    @Test func thePicksValues() {
        #expect(IncidentSheetColors.gotItFill(dark: false).hex == 0x17140F && IncidentSheetColors.gotItText(dark: false).hex == 0xF5F4F2)
        #expect(IncidentSheetColors.gotItFill(dark: true).hex == 0xFFFFFF && IncidentSheetColors.gotItText(dark: true).hex == 0x000000)
        #expect(IncidentSheetColors.outlineWidth == 1)
    }

    /// The link is the theme's link colour (backlog #9, android b14bd09), never a fixed blue: #B65200 light, #FF7A1A
    /// dark for the default.
    @Test func theLinkIsTheThemesLink() {
        for t in Themes.all { for dark in [false, true] {
            #expect(IncidentSheetColors.link(t, dark: dark) == t.tokens(dark: dark).link, "\(t.id) \(dark)")
        } }
        #expect(IncidentSheetColors.link(dark: false).hex == 0xB65200)
        #expect(IncidentSheetColors.link(dark: true).hex == 0xFF7A1A)
    }

    /// The buttons are neutral: neither the warning orange nor the accent.
    @Test func orangeIsOnlyTheTriangle() {
        for dark in [false, true] {
            let t = theme.tokens(dark: dark)
            for c in [IncidentSheetColors.gotItFill(dark: dark), IncidentSheetColors.gotItText(dark: dark)] {
                #expect(c != t.warning && c != t.accentText && c != t.accentFill)
            }
        }
    }

    @Test func gotItsTextReadsOnItsFillInBothModes() {
        for dark in [false, true] {
            let c = LiftRGB.contrast(IncidentSheetColors.gotItText(dark: dark), IncidentSheetColors.gotItFill(dark: dark))
            #expect(c >= 4.5, "dark=\(dark): \(c)")
        }
    }

    @Test func theLinkReadsOnTheSheetInBothModes() {
        for t in Themes.all {
            #expect(LiftRGB.contrast(IncidentSheetColors.link(t, dark: false), sheetLight) >= 4.5, "\(t.id)")
            #expect(LiftRGB.contrast(IncidentSheetColors.link(t, dark: true), sheetDark) >= 4.5, "\(t.id)")
        }
    }

    /// On the theme's own ground too; the tightest is teemoon light, #B65200 on #F5F4F2 at 4.55 (android measured the same).
    @Test func theLinkReadsOnTheGroundInBothModes() {
        for t in Themes.all { for dark in [false, true] {
            let c = LiftRGB.contrast(IncidentSheetColors.link(t, dark: dark), t.tokens(dark: dark).ground)
            #expect(c >= 4.5, "\(t.id) dark=\(dark): \(c)")
        } }
    }

    @Test func gotItStandsOffTheSheet() {
        #expect(LiftRGB.contrast(IncidentSheetColors.gotItFill(dark: false), sheetLight) >= 3)
        #expect(LiftRGB.contrast(IncidentSheetColors.gotItFill(dark: true), sheetDark) >= 3)
    }
}
