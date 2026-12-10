//
//  SettingsMenuPickerTests.swift
//  teemoonTests
//
//  appearance-plain-values (2026-11-07): a Settings menu Picker's value and its chevrons are secondary, not the
//  tint; the row's glyph is ink, as every row icon is (pm 2026-11-29 pick 4, android 779f17d7). The value is the theme's
//  ink2, light and dark (pm 2026-11-30: the system's grey read 3.6:1; InkContrastPinnedTests measures it).
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import Testing
@testable import teemoon

@Suite("Settings menu pickers")
struct SettingsMenuPickerTests {
    @Test func theValueIsInk2AndTheGlyphIsInk() {
        #expect(SettingsMenuPicker.glyphTint == Color.primary)
        #if canImport(UIKit)
        for theme in Themes.all {
            for dark in [false, true] {
                let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
                var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
                UIColor(SettingsMenuPicker.valueTint(theme)).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
                let want = theme.tokens(dark: dark).ink2
                #expect(abs(r - want.r) < 0.01 && abs(g - want.g) < 0.01 && abs(b - want.b) < 0.01,
                        "\(theme.id.rawValue) \(dark ? "dark" : "light")")
            }
        }
        #endif
    }
}
