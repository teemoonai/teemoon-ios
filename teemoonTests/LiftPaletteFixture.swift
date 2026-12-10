//
//  LiftPaletteFixture.swift
//  teemoonTests
//
//  The default theme's light tokens under Lift's names, for the Lift tests' fixed values. The app reads `\.theme`
//  (1.2.0 themes); this is the default's, so these tests keep pinning exactly what the default draws.
//

#if os(iOS)
import SwiftUI
import UIKit
@testable import teemoon

/// Lift's colours: the default theme's light tokens (`ThemeTokens.default.light`, 1.2.0's warm pair, pm 2026-11-29).
enum LiftPalette {
    private static var t: ColorTokens { ThemeTokens.default.light }
    static var ground: LiftRGB { t.ground }
    static var surface: LiftRGB { t.surface }
    static var card: LiftRGB { t.card }
    /// The developer card's 1 pt edge on the ground (android LightStyle.panelEdge).
    static var panelEdge: LiftRGB { t.panelEdge }
    static var label: LiftRGB { t.ink }
    static var secondaryLabel: LiftRGB { t.ink2 }
    /// The tertiary: a glyph tier at 3:1 (chevrons, row glyphs), never text (android 109f9779).
    static var placeholder: LiftRGB { t.ink3 }
    /// The composer's "ask anything": its own dimmed role, a hint at ~3.1:1 on the composer (pm 2026-11-30).
    static var composerPlaceholder: LiftRGB { t.placeholder }
    static var accentText: LiftRGB { t.accentText }
    static var green: LiftRGB { t.ok }
    static var warning: LiftRGB { t.warning }
    static var red: LiftRGB { t.red }
    static let blue = LiftRGB(hex: 0x1A5FD0)
    static var ink: LiftRGB { t.ink }
    static var hairline: LiftRGB { t.hairline }
    static var hairlineStrong: LiftRGB { t.hairlineStrong }
    static var chipSelectedFill: LiftRGB { t.chipSelectedFill }
    static var bubbleFill: LiftRGB { t.bubbleFill }
    /// The ready send is accent.fill under its ink (the maintainer's "C"): #FF7A1A under black.
    static var sendReady: LiftRGB { t.accentFill }
    static var sendReadyGlyph: LiftRGB { t.onAccent }
    static var sendIdle: LiftRGB { t.sendIdle }
    static var sendIdleGlyph: LiftRGB { t.sendIdleGlyph }
    static var stopFill: LiftRGB { t.stopFill }
    static var stopGlyph: LiftRGB { t.stopGlyph }
}


extension LiftTone {
    /// The default theme's chat ground (dark: `systemBackground`).
    static var ground: Color { ThemeTokens.default.groundColor }
    static var groundUI: UIColor { ThemeTokens.default.uiGround }
}

#endif
