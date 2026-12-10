//
//  LiftPaletteTests.swift
//  teemoonTests
//
//  Lift (1.1.2 light; picked on Android 2026-11-25): android PaletteContrastTest's Lift pairs and thresholds (text
//  4.5:1, icons and controls 3:1, the idle send and hairlines exempt), the spec table's lowest ratios, the pick's
//  numbers, and dark resolving to exactly the system colours it drew through 1.1.1.
//

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import teemoon

struct LiftPaletteTests {
    private typealias P = LiftPalette
    private func c(_ a: LiftRGB, _ b: LiftRGB) -> Double { LiftRGB.contrast(a, b) }

    private let texts: [(String, LiftRGB, LiftRGB)] = [
        ("reply text on the ground", P.label, P.ground),
        ("user bubble text", P.label, P.bubbleFill),
        ("secondary on the ground", P.secondaryLabel, P.ground),
        ("secondary on a card", P.secondaryLabel, P.card),
        ("secondary on a capsule", P.secondaryLabel, P.surface),
        ("accent text (re-verify) on the ground", P.accentText, P.ground),
        ("accent text on a card", P.accentText, P.card),
        ("sealed green on the ground", P.green, P.ground),
        ("sealed green on a card", P.green, P.card),
        ("warning on the ground", P.warning, P.ground),
        ("warning on a card", P.warning, P.card),
        ("red on a card", P.red, P.card),
        ("blue on a card", P.blue, P.card),
        ("chip label (ink) on the selected fill", P.label, P.chipSelectedFill.over(P.surface)),
    ]

    private let controls: [(String, LiftRGB, LiftRGB)] = [
        ("send arrow on the ready disc", P.sendReadyGlyph, P.sendReady),
        ("idle arrow on the idle disc", P.sendIdleGlyph, P.sendIdle.over(P.surface)),
        // the ready disc's own edge (#FF7A1A on white, 2.6:1) is the accepted trade-off of the maintainer's "C": it reads by its glyph
        ("stop square on the stop disc", P.stopGlyph, P.stopFill),
        ("stop disc on the composer", P.stopFill, P.surface),
        ("chrome glyphs (ink) on a capsule", P.label, P.surface),
        ("chip glyph (ink) on the composer", P.label, P.surface),
    ]

    @Test func everyLiftTextPairReadsAtAA() {
        let failing = texts.filter { c($0.1, $0.2) < 4.5 }.map { "\($0.0) \(String(format: "%.2f", c($0.1, $0.2)))" }
        #expect(failing.isEmpty, "under 4.5:1 → \(failing)")
    }

    @Test func everyLiftControlReadsAtThreeToOne() {
        let failing = controls.filter { c($0.1, $0.2) < 3 }.map { "\($0.0) \(String(format: "%.2f", c($0.1, $0.2)))" }
        #expect(failing.isEmpty, "under 3:1 → \(failing)")
    }

    /// The spec table's lowest pairs, to two decimals (android theSpecsLowestPairsAreTheNumbersInTheTable).
    @Test func theSpecsLowestPairsAreTheNumbersInTheTable() {
        func r(_ a: LiftRGB, _ b: LiftRGB) -> String { String(format: "%.2f", c(a, b)) }
        // 1.2.0's warm light (pm 2026-11-29, android 1a3328d0): the tertiary is a glyph tier, 3.71 on white, not text.
        #expect(r(P.label, P.ground) == "16.71")
        #expect(r(P.secondaryLabel, P.ground) == "5.48")
        #expect(r(P.placeholder, P.surface) == "3.71")
        #expect(r(P.accentText, P.ground) == "4.55")
        #expect(r(P.green, P.ground) == "4.93")
        // 1.1.2 light polish (android 782bb0d3; the maintainer 2026-11-28 "Park themes, fix light", "Keep the changes" in pm):
        // the ready disc was #E25B0B (3.66), the placeholder the tertiary ink (4.08 on the ground).
        // the maintainer's "C" (pm 2026-11-29, android b6b91d59): the ready disc is accent.fill #FF7A1A under black.
        #expect(r(P.sendReadyGlyph, P.sendReady) == "8.05")
        #expect(c(P.sendIdleGlyph, P.sendIdle.over(P.surface)) >= 3)
        // The composer's placeholder is a hint (pm 2026-11-30): it read 6.03 on the composer as the secondary ink.
        #expect(r(P.composerPlaceholder, P.surface) == "3.11")
    }

    /// The brand orange fails as text on white, which is why the tint and the send fill are separate tokens.
    @Test func theBrandOrangeFailsAsTextOnWhite() {
        #expect(c(LiftRGB(hex: 0xFF7A1A), P.surface) < 4.5)
    }

    /// The tokens a layout can't show (android liftsTokensAreThePicksNumbers).
    @Test func liftsTokensAreThePicksNumbers() {
        let s = LiftStyle.lift
        #expect(s.hairlineWidth == 0.5)
        #expect(s.cardRadius == 14)
        #expect([s.transcriptMargin, s.turnGap, s.replyLineHeight] == [22, 24, 26])
        #expect(s.sectionLabelSize == 11)
        #expect(P.sendReady.hex == 0xFF7A1A && P.sendReadyGlyph.hex == 0x000000 && P.ground.hex == 0xF5F4F2)
        #expect(P.sendIdle == LiftRGB(hex: 0x17140F, alpha: 0.08) && P.composerPlaceholder.hex == 0x989189)
        #expect(P.hairline == LiftRGB(hex: 0x17140F, alpha: 0.14))
        #expect(P.hairlineStrong.alpha == 0.35 && P.chipSelectedFill.alpha == 0.05)
    }

    // MARK: - appearance

    private static func rgba(_ c: UIColor, _ style: UIUserInterfaceStyle, level: UIUserInterfaceLevel = .base) -> [Int] {
        let traits = UITraitCollection(traitsFrom: [.init(userInterfaceStyle: style), .init(userInterfaceLevel: level)])
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a].map { Int(($0 * 255).rounded()) }
    }

    private static func hex(_ rgb: LiftRGB) -> [Int] {
        [rgb.r, rgb.g, rgb.b, rgb.alpha].map { Int(($0 * 255).rounded()) }
    }

    /// Light can be drawn: no `UIUserInterfaceStyle` pin in the app's Info.plist (the mode setting sets the window's).
    @Test func lightFollowsTheSystem() throws {
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let info = try #require(NSDictionary(contentsOf: repo.appending(path: "teemoon/Info.plist")) as? [String: Any])
        #expect(info["UIUserInterfaceStyle"] == nil, "the app pins \(String(describing: info["UIUserInterfaceStyle"]))")
        #expect(LiftStyle.current(.light) == .lift)
    }

    /// Dark is the 1.1.1 look: no Lift style, and every Lift colour resolves to the system colour drawn before.
    @Test func darkResolvesToWhatItDrewBefore() {
        #expect(LiftStyle.current(.dark) == nil)
        for level in [UIUserInterfaceLevel.base, .elevated] {
            #expect(Self.rgba(LiftTone.groundUI, .dark, level: level) == Self.rgba(.systemBackground, .dark, level: level))
            #expect(Self.rgba(ThemeTokens.default.uiSurface(\.ink, defaultDark: .label), .dark, level: level)
                    == Self.rgba(.label, .dark, level: level))
            #expect(Self.rgba(ThemeTokens.default.uiSurface(\.ink2, defaultDark: .secondaryLabel), .dark, level: level)
                    == Self.rgba(.secondaryLabel, .dark, level: level))
        }
        #expect(Self.rgba(UIColor(ThemeTokens.default.accentColor), .dark) == [255, 122, 26, 255])
        #expect(TranscriptRowPadding.insets(nil).horizontal == nil && TranscriptRowPadding.insets(nil).vertical == nil,
                "dark rows keep `.padding()`'s system amount")
    }

    /// The orange tint is the text orange in light (links, re-verify), the brand orange in dark.
    @Test func theOrangeTintResolvesToTheTextShadePerAppearance() {
        let tint = UIColor(ThemeTokens.default.accentColor)
        #expect(Self.rgba(tint, .light) == Self.hex(P.accentText))
        #expect(Self.rgba(tint, .dark) == [255, 122, 26, 255])
        #expect(Self.rgba(LiftTone.groundUI, .light) == Self.hex(P.ground))
    }
}

#endif
