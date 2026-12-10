//
//  SettingsMenuPicker.swift
//  teemoon
//
//  How a Settings menu Picker is inked (review item appearance-plain-values, 2026-11-07).
//

import SwiftUI

enum SettingsMenuPicker {
    /// The value and its chevrons are information, not an action: never the accent. The theme's ink2, not `.secondary`
    /// (the system grey read 3.6:1 on the row).
    static func valueTint(_ theme: ThemeTokens) -> Color { theme.color(\.ink2) }

    /// `valueTint` on the Picker would grey the row's glyph too; the glyph is ink like every row icon (pm 2026-11-29
    /// pick 4, android 779f17d7).
    static let glyphTint = Color.primary
}
