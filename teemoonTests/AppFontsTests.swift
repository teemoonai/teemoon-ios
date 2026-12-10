//
//  AppFontsTests.swift
//  teemoonTests
//
//  The app root's fonts (AppFonts, ContentView): the user's design and width must not take a theme's bundled fonts away.
//  Measured as the width a line takes, which differs by a wide margin between SF and each bundled font.
//

#if os(iOS)

import SwiftUI
import Testing
import UIKit
@testable import teemoon

@MainActor
@Suite("App fonts")
struct AppFontsTests {
    private let line = "two days in lisbon?"

    private func width(_ view: some View) -> CGFloat {
        UIHostingController(rootView: view.fixedSize()).sizeThatFits(in: CGSize(width: 4000, height: 400)).width
    }

    /// The chat title in mochi's display font, under the root as ContentView sets it at the standard design and width:
    /// it must be drawn in Mochiy Pop One, not fall back to SF (the proof clip showed every display title in SF).
    @Test func theRootKeepsTheDisplayFont() {
        let title = Text(line).font(ThemeFont.mochiyPopOne.font(size: 17, relativeTo: .headline))
        let bare = width(title)
        #expect(abs(bare - width(Text(line).font(.headline))) > 8, "the bundled font is not drawn at all")
        let rooted = width(title.modifier(AppFonts(theme: Themes.mochi, design: .standard, width: .standard)))
        #expect(abs(rooted - bare) < 0.5, "the root's fonts took mochi's display font: \(rooted) vs \(bare)")
    }

    /// A Text that names no font takes the theme's body font from the root.
    @Test func theRootGivesTheBodyFont() {
        let rounded = width(Text(line).font(ThemeFont.mPlusRounded1c.font(size: 17, relativeTo: .body)))
        #expect(abs(rounded - width(Text(line).font(.body))) > 3, "the bundled font is not drawn at all")
        let rooted = width(Text(line).modifier(AppFonts(theme: Themes.mochi, design: .standard, width: .standard)))
        #expect(abs(rooted - rounded) < 0.5, "a plain Text under mochi's root is not in its body font: \(rooted) vs \(rounded)")
    }

    /// A design the user picked still applies to the system font (the default theme, serif).
    @Test func aPickedDesignStillApplies() {
        let plain = width(Text(line).modifier(AppFonts(theme: .default, design: .standard, width: .standard)))
        let serif = width(Text(line).modifier(AppFonts(theme: .default, design: .serif, width: .standard)))
        #expect(abs(plain - serif) > 3)
        let wide = width(Text(line).modifier(AppFonts(theme: .default, design: .standard, width: .expanded)))
        #expect(wide > plain + 3)
    }
}


/// The fonts register in code on both platforms: the Mac ignores Info.plist UIAppFonts, so the gate's plist parity
/// check failed on f3186e23 and the Mac would have drawn every theme in the system font.
@MainActor
@Suite("Bundled fonts register in code")
struct BundledFontRegistrationTests {
    @Test func everyThemeFontResolvesWithoutAPlistKey() {
        ThemeFont.registerBundled()
        for f in [ThemeFont.mochiyPopOne, .mPlusRounded1c, .archivoBlack, .notoSansSCBlack] {
            #expect(UIFont(name: f.rawValue, size: 17) != nil, "\(f.rawValue) did not register")
        }
        #expect(Bundle.main.object(forInfoDictionaryKey: "UIAppFonts") == nil, "fonts are registered in code, not the plist")
    }
}

#endif
