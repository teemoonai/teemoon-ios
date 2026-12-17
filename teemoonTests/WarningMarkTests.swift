//
//  WarningMarkTests.swift
//  teemoonTests
//
//  Backlog #9 (pm design call on the maintainer 2026-12-12, "the attestation lock and the title lock should have same color";
//  android b14bd09): every orange MARK (the incident sheet's triangle, the title lock's orange, the trust hero's shield,
//  the expert row's and the ladder's triangles) is one token, Apple's systemOrange, the same in every theme. Orange TEXT
//  keeps the theme's `warning` (#A84D08 light): #FF9500 reads only 2.0:1 on the light ground.
//

import Foundation
import Testing
@testable import teemoon

struct WarningMarkTests {
    @Test func theTokenIsSystemOrangeInEveryTheme() {
        for t in Themes.all {
            #expect(t.warningMark(dark: false).hex == 0xFF9500, "\(t.id) light")
            #expect(t.warningMark(dark: true).hex == 0xFF9F0A, "\(t.id) dark")
        }
    }

    /// Why text keeps `warning`: the mark fails 3:1 as text on the light ground, the text orange passes 4.5.
    @Test func orangeTextStaysTheThemesWarning() {
        let t = ThemeTokens.default
        #expect(LiftRGB.contrast(t.warningMark(dark: false), t.light.ground) < 3)
        #expect(t.light.warning.hex == 0xA84D08)
        #expect(LiftRGB.contrast(t.light.warning, t.light.ground) >= 4.5)
    }

    /// The hero's orange is the token, so the title lock that equals the hero is too.
    @Test func theHerosOrangeIsTheToken() {
        #expect(TitleLockTint.hero(.advisory) == .warningMark)
    }
}
