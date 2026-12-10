//
//  ThemeGridTests.swift
//  teemoonTests
//
//  Settings → appearance opens on the theme grid (the maintainer's pick "A", 2026-12-01 in pm; variants in
//  pm/evidence/1.2.0-ui/android/appearance-variants/; android d36b7a88, ThemeGridTest and ThemeGridGeometryTest). Theme
//  first, then mode, then font; every shown theme once, in `Themes.shown`'s order (android a19aa443); one selected,
//  labelled "<name> theme"; a tap applies the theme and it persists; two columns at the default text size, one at the
//  accessibility sizes.
//
//  Columns: two while the miniature chat's 17 pt body, scaled to its cell, reads at 6 pt × the text scale or more
//  (the text scale is the body's size at the reader's Dynamic Type size over 17). Android's numbers hold for the same
//  page widths (411: 183.5 pt cells, the switch at 1.44; 360: at 1.24). iPhone 17 Pro (402): 179 pt cells, a 0.497
//  scale, the body at 8.45 pt: two columns through xxxLarge (23 pt, ×1.35), one from AX1 (28 pt, ×1.65). 375 pt: the
//  switch falls between xxLarge and xxxLarge.
//

import Foundation
import SwiftUI
import Testing
@testable import teemoon

@MainActor
struct ThemeGridTests {
    private typealias G = ThemeGridGeometry

    // MARK: geometry (android ThemeGridGeometryTest)

    @Test func theMeasuresAreAndroids() {
        #expect(G.miniWidth == 360)
        #expect(G.miniHeight == 470)
        #expect(G.side == 16)
        #expect(G.gap == 12)
        #expect(G.rowGap == 16)
        #expect(G.bodyPoints == 17)
        #expect(G.minBodyPoints == 6)
        #expect(G.maxColumns == 2)
        #expect(G.oneColumnMax == 300)
        #expect(G.ring == 1)
        #expect(G.selectedRing == 3)
    }

    @Test func androidsThresholdsHoldAtTheSamePageWidths() {
        // 411: two 183.5 cells, a 0.51 scale, the body at 8.66 — two columns up to a text scale of 1.44
        #expect(abs(G.cellWidth(room: G.room(page: 411), columns: 2) - 183.5) < 0.01)
        #expect(G.reads(cell: G.cellWidth(room: G.room(page: 411), columns: 2), textScale: 1.44))
        #expect(!G.reads(cell: G.cellWidth(room: G.room(page: 411), columns: 2), textScale: 1.45))
        #expect(G.columns(page: 411, textScale: 1) == 2)
        #expect(G.columns(page: 411, textScale: 1.3) == 2)
        #expect(G.columns(page: 411, textScale: 1.5) == 1)
        #expect(G.columns(page: 411, textScale: 2) == 1)
        // 360: two 158 cells — the switch at 1.24
        #expect(G.reads(cell: G.cellWidth(room: G.room(page: 360), columns: 2), textScale: 1.24))
        #expect(!G.reads(cell: G.cellWidth(room: G.room(page: 360), columns: 2), textScale: 1.25))
    }

    @Test func theTextScaleIsTheBodysSizeOverSeventeen() {
        let body: [(DynamicTypeSize, CGFloat)] = [(.xSmall, 14), (.small, 15), (.medium, 16), (.large, 17), (.xLarge, 19),
            (.xxLarge, 21), (.xxxLarge, 23), (.accessibility1, 28), (.accessibility2, 33), (.accessibility3, 40),
            (.accessibility4, 47), (.accessibility5, 53)]
        for (size, points) in body { #expect(abs(G.textScale(size) - points / 17) < 0.0001, "\(size)") }
    }

    @Test func anIPhone17ProHasTwoColumnsThroughXXXLargeAndOneAtEveryAccessibilitySize() {
        #expect(abs(G.cellWidth(room: G.room(page: 402), columns: 2) - 179) < 0.01)
        for size in DynamicTypeSize.allCases {
            #expect(G.columns(page: 402, textScale: G.textScale(size)) == (size.isAccessibilitySize ? 1 : 2), "\(size)")
        }
        // the smallest and the largest phones: one column at every accessibility size too
        for page: CGFloat in [375, 440] {
            #expect(G.columns(page: page, textScale: G.textScale(.large)) == 2, "\(page)")
            #expect(G.columns(page: page, textScale: G.textScale(.accessibility1)) == 1, "\(page)")
        }
        // 375: two at xxLarge, one at xxxLarge
        #expect(G.columns(page: 375, textScale: G.textScale(.xxLarge)) == 2)
        #expect(G.columns(page: 375, textScale: G.textScale(.xxxLarge)) == 1)
    }

    @Test func aSmallTextSizeNeverAddsColumnsAndOneColumnIsCappedAndReads() {
        #expect(G.columns(page: 402, textScale: G.textScale(.xSmall)) == G.columns(page: 402, textScale: 1))
        #expect(G.miniWidth(room: G.room(page: 402), columns: 1) == 300)
        #expect(G.miniWidth(room: G.room(page: 320), columns: 1) == 288)
        #expect(G.miniWidth(room: G.room(page: 402), columns: 2) == 179)
        // one column reads at Android's 2.0 and at AX3 (40 pt)
        #expect(G.reads(cell: 300, textScale: 2))
        #expect(G.reads(cell: 300, textScale: G.textScale(.accessibility3)))
    }

    // MARK: the grid (android ThemeGridTest)

    @Test func everyShownThemeOnceInOrderTheSelectedOneAlone() {
        let items = ThemeGrid.items(selected: .pond)
        #expect(items.map(\.id) == [.teemoon, .mochi, .napCat, .pond, .slowSloth, .axolotl, .shiba])
        #expect(items.map(\.id) == Themes.shown.map(\.id))
        #expect(Set(items.map(\.id)).count == items.count)
        #expect(items.filter(\.selected).map(\.id) == [.pond])
        #expect(items.map(\.identifier) == items.map { "theme.grid.\($0.id.rawValue)" })
        #expect(items.map(\.label) == items.map { "\($0.id.label) theme" })
    }

    @Test func rowsOfTwoTheOddOneAtTheStart() {
        let rows = ThemeGrid.rows(ThemeGrid.items(selected: .teemoon), columns: 2)
        #expect(rows.map(\.count) == [2, 2, 2, 1])
        #expect(rows.flatMap { $0 }.map(\.id) == Themes.shown.map(\.id))
        #expect(ThemeGrid.rows(ThemeGrid.items(selected: .teemoon), columns: 1).map(\.count) == Array(repeating: 1, count: 7))
    }

    @Test func aTapAppliesTheThemeAndItPersists() {
        let suite = "theme-grid-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.appTheme == .teemoon)
        ThemeGrid.pick(.mochi, settings: settings)
        #expect(settings.appTheme == .mochi)
        #expect(AppSettings(defaults: UserDefaults(suiteName: suite)!).appTheme == .mochi, "a fresh read of the store")
        #expect(ThemeGrid.items(selected: settings.appTheme).filter(\.selected).map(\.id) == [.mochi])
    }

    @Test func theGridComesFirstThenModeThenFont() {
        #expect(AppearanceSection.order == [.theme, .mode, .font])
    }
}
