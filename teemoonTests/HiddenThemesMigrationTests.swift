//
//  HiddenThemesMigrationTests.swift
//  teemoonTests
//
//  1.2.0 ships teemoon and six animals only (the maintainer, review features/themes-1.1.md:504, 2026-12-02). Blue, mono, the coconut
//  can, little bao, momo, onigiri, boba and (2026-12-03) cloud sheep were hidden, then deleted from the code (
//  item 11, the maintainer 2026-12-09: "Delete them"; recoverable at tag archive/hidden-themes). A saved choice of one, of the
//  removed butter tin, or a 1.1.x tint must read as a SHOWN theme, decided by explicit tables with no chains; the stored
//  value is read, never rewritten. android ThemeMigration.hidden / .tints (Themes.kt).
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct HiddenThemesMigrationTests {
    private func defaults() -> UserDefaults {
        let suite = "hidden-themes-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    @Test func theShownThemesAreTeemoonAndTheSixAnimalsInOrder() {
        #expect(ThemeID.shown == [.teemoon, .mochi, .napCat, .pond, .slowSloth, .axolotl, .shiba])
        // every shown theme has its record in every build, in the cards' order
        #expect(Themes.all.map(\.id).filter { ThemeID.shown.contains($0) } == ThemeID.shown)
        #expect(Themes.shown.map(\.id) == ThemeID.shown)
    }

    /// The removed ids, as plain strings (they are no longer cases), each to its final theme.
    @Test func aSavedHiddenOrRemovedThemeReadsAsItsShownTheme() {
        let expected: [String: ThemeID] = [
            "blue": .teemoon, "mono": .teemoon, "coconutCan": .teemoon, "littleBao": .teemoon,
            "onigiri": .teemoon, "boba": .teemoon, "momo": .mochi,
            "cloudSheep": .teemoon,   // hidden 2026-12-03 (review: the maintainer did not find the sheep cute)
            "butterTin": .teemoon,   // removed 2026-12-01 (:492), read as blue until blue was hidden
        ]
        #expect(ThemeMigration.hidden == expected)
        for (stored, theme) in expected {
            #expect(ThemeID.from(stored, defined: ThemeID.shown) == theme, "\(stored)")
            #expect(ThemeID.from(stored.lowercased(), defined: ThemeID.shown) == theme, "\(stored) lowercased")
            #expect(ThemeID.from(stored.uppercased(), defined: ThemeID.shown) == theme, "\(stored) uppercased")
        }
    }

    @Test func aShownThemeReadsAsItselfAndAnUnknownIdAsNothing() {
        for id in ThemeID.shown { #expect(ThemeID.from(id.rawValue, defined: ThemeID.shown) == id) }
        #expect(ThemeID.from("neon", defined: ThemeID.shown) == nil)
        #expect(ThemeID.from(nil, defined: ThemeID.shown) == nil)
    }

    /// Every 1.1.x tint, explicitly (the maintainer's release notes 2026-12-02; the rest as android's table: a tint whose theme is hidden goes
    /// where that theme's saved choices go).
    @Test func everyTintLandsOnItsExplicitShownTheme() {
        let expected: [AppTintColor: ThemeID] = [
            .orange: .teemoon, .brown: .teemoon,
            .yellow: .teemoon, .blue: .teemoon, .teal: .teemoon, .mint: .teemoon,
            .gray: .teemoon, .monochrome: .teemoon, .indigo: .teemoon,
            .pink: .mochi, .red: .mochi, .green: .napCat, .purple: .teemoon,
        ]
        #expect(Set(expected.keys) == Set(AppTintColor.allCases))
        #expect(ThemeMigration.tints == expected)
        for (tint, theme) in expected { #expect(ThemeMigration.of(tint) == theme, "\(tint)") }
    }

    @Test func everyMigrationTargetIsAShownTheme() {
        for (stored, theme) in ThemeMigration.hidden { #expect(ThemeID.shown.contains(theme), "\(stored) → \(theme)") }
        for tint in AppTintColor.allCases { #expect(ThemeID.shown.contains(ThemeMigration.of(tint)), "\(tint)") }
        // every id this build compiles is shown: a removed theme lives only as a row
        #expect(ThemeID.allCases == ThemeID.shown)
        // no chains: a target is never itself a key
        #expect(Set(ThemeMigration.hidden.values.map(\.rawValue)).isDisjoint(with: Set(ThemeMigration.hidden.keys)))
    }

    /// The sheep is hidden in 1.2.0 (2026-12-03). A 1.1.x build never had a cloudSheep id, but a 1.2.0 TestFlight did,
    /// and every 1.1.x purple tint was going to land on it: both read as teemoon in the store build's table.
    @Test func aSavedCloudSheepOrPurpleReadsAsTeemoonInTheStoreBuild() {
        #expect(ThemeID.from("cloudSheep", defined: ThemeID.shown) == .teemoon)
        #expect(ThemeID.from("cloudsheep", defined: ThemeID.shown) == .teemoon)
        #expect(ThemeMigration.of(.purple) == .teemoon)
        #expect(!ThemeID.shown.map(\.rawValue).contains("cloudSheep"))
        let d = defaults()
        d.set("purple", forKey: UserDefaultsKey.appTintColor)
        let s = AppSettings(defaults: d)
        #expect(s.appTheme == .teemoon)
        s.settleThemeFromTint()
        #expect(d.string(forKey: UserDefaultsKey.appTheme) == "teemoon")
    }

    /// Every theme id the app ever saved and no longer ships, through the saved setting itself: it reads as a shipping
    /// theme, the rows are exactly the deleted ids, and none of them is a case again (a case would shadow its row).
    @Test func everyDeletedThemesSavedIdReadsAsAShippingTheme() {
        let deleted = ["blue", "mono", "coconutCan", "cloudSheep", "littleBao", "momo", "onigiri", "boba", "butterTin"]
        #expect(Set(ThemeMigration.hidden.keys) == Set(deleted))
        #expect(Set(ThemeID.allCases.map(\.rawValue)).isDisjoint(with: deleted))
        for id in deleted {
            let d = defaults()
            d.set(id, forKey: UserDefaultsKey.appTheme)
            let s = AppSettings(defaults: d)
            #expect(ThemeID.shown.contains(s.appTheme), "\(id) → \(s.appTheme)")
            #expect(s.appTheme == ThemeMigration.hidden[id], "\(id)")
            #expect(Themes.shown.contains { $0.id == s.appTheme }, "\(id): its theme has a card")
            #expect(d.string(forKey: UserDefaultsKey.appTheme) == id, "\(id): the saved value is rewritten")
        }
    }

    /// Read, never rewritten: a theme that comes back later brings its users with it.
    @Test func theStoredValueIsReadNeverRewritten() {
        let d = defaults()
        d.set("butterTin", forKey: UserDefaultsKey.appTheme)
        d.set("pink", forKey: UserDefaultsKey.appTintColor)
        let s = AppSettings(defaults: d)
        #expect(s.appTheme == .teemoon)
        s.settleThemeFromTint()
        #expect(s.appTheme == .teemoon)
        #expect(d.string(forKey: UserDefaultsKey.appTheme) == "butterTin")
    }

    @Test func anUpgradeFromATintWhoseThemeIsHiddenSettlesOnAShownTheme() {
        for (tint, theme) in [("monochrome", ThemeID.teemoon), ("indigo", .teemoon), ("yellow", .teemoon), ("blue", .teemoon), ("purple", .teemoon), ("green", .napCat)] {
            let d = defaults()
            d.set(tint, forKey: UserDefaultsKey.appTintColor)
            let s = AppSettings(defaults: d)
            #expect(s.appTheme == theme, "\(tint)")
            s.settleThemeFromTint()
            #expect(d.string(forKey: UserDefaultsKey.appTheme) == theme.rawValue, "\(tint)")
            #expect(d.string(forKey: UserDefaultsKey.appTintColor) == tint)
        }
    }
}
