//
//  ApprovedThemeWording120Tests.swift
//  teemoonTests
//
//  1.2.0 themes: the appearance row and page "theme" (replacing "color") and the theme names, approved by the maintainer
//  2026-11-29 in review ("Yes, as written"; review features/themes-1.1.md, WORDING GO 2026-11-29). android
//  ApprovedThemeWording120Test. The round-2 cute themes' names are his WORDING GO 2026-12-01 (review features/themes-1.1.md
//  line 476, "Yes, as written": "little bao", "momo", "pond", "slow sloth", "axolotl", "shiba", "onigiri", "boba",
//  lowercase). A change here is a new go.
//

import Testing
@testable import teemoon

struct ApprovedThemeWording120Tests {
    @Test func theRowAndPageAreTheme() { #expect(ThemeCopy.theme == "theme") }

    /// The appearance grid (WORDING GO 2026-12-01, the maintainer in review, "Yes, as written"; review features/themes-1.1.md):
    /// VoiceOver's "<name> theme" (its "selected" is the system's, from `.isSelected`) and the preview chat's two lines.
    @Test func theGridsWords() {
        #expect(ThemeCopy.a11y(ThemeID.mochi.label) == "mochi theme")
        #expect(ThemeCopy.a11y(ThemeID.napCat.label) == "nap cat theme")
        #expect(ThemeCopy.previewAsk == "what's the moon doing tonight?")
        #expect(ThemeCopy.previewReply == "a waxing crescent, about a third lit. it sets a little before midnight.")
    }

    @Test func theNamesAsApprovedEveryOneOfThemThatShips() {
        let approved = ["teemoon", "mochi", "blue", "mono", "coconut can", "nap cat", "cloud sheep",
                        "little bao", "momo", "pond", "slow sloth", "axolotl", "shiba", "onigiri", "boba"]
        // the store build compiles only the shown themes (review themes-1.1.md:504): every name it has is approved
        #expect(Set(ThemeID.allCases.map(\.label)).isSubset(of: Set(approved)))
        #expect(Set(ThemeID.shown.map(\.label)).isSubset(of: Set(ThemeID.allCases.map(\.label))))
    }
}
