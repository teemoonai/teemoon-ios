//
//  AppTintWindowTests.swift
//  teemoonTests
//
//  The maintainer (2026-10-21): "settings appearance tint shows the orange color before
//  applying the selected color. Sometimes it stays orange". Menu-style pickers
//  are UIKit buttons: they read the window's tintColor, which SwiftUI's `.tint`
//  never sets, so they drew the orange AccentColor asset whatever was chosen.
//  An already-drawn one also keeps its colour, hence the `.id` on the
//  appearance form (checked on the simulator with screenshots, not here).
//

#if os(iOS)
import Testing
import UIKit
import SwiftUI
@testable import teemoon

@Suite("App tint reaches UIKit")
@MainActor
struct AppTintWindowTests {

    /// 1.2.0: the theme's accent text is the window's tint (the tints retired with the theme cards).
    @Test func theChosenThemesAccentIsTheWindowsTint() throws {
        let window = try #require(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first, "the test host has no window")
        let before = window.tintColor
        defer { window.tintColor = before }

        for theme in [Themes.napCat, Themes.shiba] {
            theme.applyToWindows()
            for style in [UIUserInterfaceStyle.light, .dark] {
                let t = UITraitCollection(userInterfaceStyle: style)
                #expect(window.tintColor.resolvedColor(with: t) == theme.uiColor(\.accentText).resolvedColor(with: t), "\(theme.id) \(style.rawValue)")
            }
        }
    }
}
#endif
