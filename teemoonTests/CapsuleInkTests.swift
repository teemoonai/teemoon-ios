//
//  CapsuleInkTests.swift
//  teemoonTests
//
//  A capsule tag draws its trust tone at 15% over its card and its text on that fill (the chats list's "may have been
//  exposed", the trust ladder's "primary · own quote", "unverified" and tag-pinned tags). Nothing checked the text on
//  the composited fill: android's Pixel tour read "may have been exposed" at 4.14-4.46:1 in dark (nap cat, mochi, pond,
//  slow sloth, momo), and its token check found 59 pairs under 4.5:1, the dark red on every sheet card at 3.49-3.77
//  (pm kit 0.2.1 proposal, "the capsule ink"; android 19d18077, f59a716e). iOS drew the system orange and red, which
//  read about 2:1 in light.
//
//  CapsuleInk solves one ink per theme, mode and tone over every surface a capsule sits on: the kit's cards (the card;
//  in dark the sheet card too) and the system's grouped row panel iOS draws. The tone where it reads 4.6, else its OKLCH
//  lightness moved at its hue. Held here at 4.6 as solved, 4.5 with the fill a unit off toward the ink (the device's
//  blend) and 4.5 with the float 0.15 alpha; in pixels by CapsuleInkRenderedTests.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Capsule ink — trust tags read on their own fill")
struct CapsuleInkTests {
    static func hex(_ c: LiftRGB) -> String { String(format: "#%06X", c.hex & 0xFFFFFF) }

    /// Every theme the build defines (Debug: the hidden ones too) × light/dark × ok/warning/danger × every surface.
    @Test func everyCapsuleInkReadsOnItsCompositedFill() {
        var out: [String] = [], checked = 0
        for t in Themes.all { for dark in [false, true] { for tone in CapsuleInk.Tone.allCases {
            let raw = t.tokens(dark: dark)[keyPath: tone.token]
            let ink = CapsuleInk.ink(tone, theme: t, dark: dark)
            for card in CapsuleInk.surfaces(t, dark: dark) {
                checked += 1
                let key = "\(t.id.label) \(dark ? "dark" : "light") \(tone.rawValue) on \(Self.hex(card))"
                let fill = CapsuleInk.fill(raw, over: card)
                let r = LiftRGB.contrast(ink, fill)
                if r < CapsuleInk.target { out.append(String(format: "%@: %.2f < 4.6 (%@ on %@)", key, r, Self.hex(ink), Self.hex(fill))) }
                // the device's blend: the fill a unit off on every channel, toward the ink
                let step: Int = ink.luminance > fill.luminance ? 1 : -1
                func ch(_ v: UInt32) -> UInt32 { UInt32(min(255, max(0, Int(v) + step))) }
                let off = LiftRGB(hex: ch((fill.hex >> 16) & 0xFF) << 16 | ch((fill.hex >> 8) & 0xFF) << 8 | ch(fill.hex & 0xFF))
                let ro = LiftRGB.contrast(ink, off)
                if ro < CapsuleInk.floor { out.append(String(format: "%@: %.2f < 4.5 with the fill a unit off", key, ro)) }
                let rf = LiftRGB.contrast(ink, raw.opacity(CapsuleInk.fillAlpha).over(card))
                if rf < CapsuleInk.floor { out.append(String(format: "%@: %.2f < 4.5 at alpha 0.15", key, rf)) }
            }
            // lightness only: the hue stays within 2° after 8-bit rounding
            if ink != raw {
                let d = abs(Oklch.of(ink).h - Oklch.of(raw).h)
                if min(d, 360 - d) > 2 { out.append(String(format: "\(t.id.label) \(dark ? "dark" : "light") \(tone.rawValue): hue moved %.2f°", min(d, 360 - d))) }
            }
        } } }
        #expect(out.isEmpty, "\(out.count) of \(checked) capsules:\n\(out.joined(separator: "\n"))")
        #expect(Set(ThemeID.shown).isSubset(of: Set(Themes.all.map(\.id))), "every shown theme is checked")
        #expect(checked >= ThemeID.shown.count * (1 + 3) * 3, "light and dark surfaces, three tones")
    }

    /// The tone is its own ink where it already reads: only the tones that miss move.
    @Test func aToneThatReadsIsItsOwnInk() {
        for t in Themes.all { for dark in [false, true] { for tone in CapsuleInk.Tone.allCases {
            let raw = t.tokens(dark: dark)[keyPath: tone.token]
            let reads = CapsuleInk.surfaces(t, dark: dark).allSatisfy { LiftRGB.contrast(raw, CapsuleInk.fill(raw, over: $0)) >= CapsuleInk.target }
            if reads { #expect(CapsuleInk.ink(tone, theme: t, dark: dark) == raw, "\(t.id.rawValue) \(dark) \(tone)") }
        } } }
    }

    /// The kit's cards give android's inks (pm's 0.2.1 proposal, contrast.capsuleInk.resolved).
    @Test func theKitsCardsGiveAndroidsInks() {
        let want: [(ThemeTokens, Bool, CapsuleInk.Tone, UInt32)] = [
            (Themes.teemoon, false, .ok, 0x0D7637), (Themes.teemoon, false, .warning, 0xA64C05),
            (Themes.teemoon, false, .danger, 0xC80013), (Themes.teemoon, true, .danger, 0xFF7869),
            (Themes.mochi, true, .warning, 0xFFA93E), (Themes.napCat, true, .warning, 0xFFAE4E),
            (Themes.pond, true, .danger, 0xFF9C8E), (Themes.shiba, true, .ok, 0x5EC98D),
        ]
        for (t, dark, tone, hex) in want {
            let c = t.tokens(dark: dark)
            let got = CapsuleInk.ink(c[keyPath: tone.token], cards: CapsuleInk.cards(c, dark: dark))
            #expect(got == LiftRGB(hex: hex), "\(t.id.rawValue) \(dark ? "dark" : "light") \(tone): \(Self.hex(got))")
        }
    }
}

#if os(iOS)
import SwiftUI
import XCTest

/// The exposure badge as the chats list draws it, a row of an inset-grouped list, measured in pixels at every theme ×
/// light/dark × the default and an accessibility size: on a sheet (iPhone, the elevated panel) and on the page (iPad).
final class CapsuleInkRenderedTests: SheetContrastCase {
    /// The badge's text, not the card showing at a wrapped capsule's curve: ink darker than its fill on a light card,
    /// lighter on a dark one.
    private static func badge(_ m: ContrastMiss) -> Bool {
        guard m.label == IncidentExposureCopy.badge else { return false }
        let (g, f) = (RenderedContrast.luminance(m.glyph), RenderedContrast.luminance(m.ground))
        return f > 0.18 ? g < f : g > f
    }

    private static func row() -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("a chat").font(.body)
                    ExposureCapsule()
                }
            }
        }
        .listStyle(.insetGrouped)
        .themePage()
    }

    func testTheExposureBadgeReadsOnItsFillInASheet() {
        sweep("capsule-exposure-sheet", pick: Self.badge) { h in
            h.host(Self.row(), height: 320, sheet: true, settle: 4)
        }
    }

    func testTheExposureBadgeReadsOnItsFillOnAPage() {
        sweep("capsule-exposure-page", sizes: [.large], pick: Self.badge) { h in
            h.host(Self.row(), height: 320, sheet: false, settle: 4)
        }
    }
}
#endif

/// Trust surfaces keep teemoon's look (motion already resets there): a capsule on one takes the default theme's ink and
/// fill whatever theme is picked; off one it takes the picked theme's.
struct CapsuleOnTrustSurfaceTests {
    @Test func aCapsuleOnATrustSurfaceUsesTheDefaultTheme() {
        #expect(CapsuleInk.palette(Themes.mochi, onTrustSurface: true).id == ThemeTokens.default.id)
        #expect(CapsuleInk.palette(Themes.mochi, onTrustSurface: false).id == Themes.mochi.id)
    }
}
