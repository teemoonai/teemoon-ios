//
//  CapsuleInk.swift
//  teemoon
//
//  A capsule tag's text colour (kit contrast.capsuleInk and rules.capsuleInk; android CapsuleInk).
//

import Foundation
import os

/// The trust tone a capsule tag draws at `fillAlpha` over its card, and the ink its text takes on that fill.
/// The ink is derived here, never a theme value: views draw `ink`, and the fill keeps the tone.
enum CapsuleInk {
    enum Tone: String, CaseIterable, Sendable {
        case ok, warning, danger
        var token: KeyPath<ColorTokens, LiftRGB> {
            switch self {
            case .ok: \.ok
            case .warning: \.warning
            case .danger: \.red
            }
        }
    }

    static let fillAlpha = 0.15
    /// The alpha as a colour channel stores it (38/255): android's composite and the kit's resolved values use this.
    static let drawnAlpha = (fillAlpha * 255).rounded() / 255
    static let floor = 4.5
    /// Room over the floor for the device's blend and antialiasing (android read 4.49 on a 4.52 solve).
    static let target = 4.6

    /// The kit's cards (contrast.capsuleInk.cards): the card, and in dark the sheet card.
    static func cards(_ c: ColorTokens, dark: Bool) -> [LiftRGB] { unique(dark ? [c.card, c.sheetCard] : [c.card]) }

    /// What iOS draws under a capsule besides the kit's cards: the system's grouped row panel, base and elevated.
    static func systemCards(dark: Bool) -> [LiftRGB] {
        dark ? [LiftRGB(hex: 0x1C1C1E), LiftRGB(hex: 0x2C2C2E)] : [LiftRGB(hex: 0xFFFFFF)]
    }

    static func surfaces(_ theme: ThemeTokens, dark: Bool) -> [LiftRGB] {
        unique(cards(theme.tokens(dark: dark), dark: dark) + systemCards(dark: dark))
    }

    static func fill(_ tone: LiftRGB, over card: LiftRGB) -> LiftRGB { tone.opacity(drawnAlpha).over(card) }

    /// The theme a capsule draws with: teemoon's on a trust surface, which never takes the picked theme.
    static func palette(_ theme: ThemeTokens, onTrustSurface: Bool) -> ThemeTokens { onTrustSurface ? .default : theme }

    static func ink(_ tone: Tone, theme: ThemeTokens, dark: Bool) -> LiftRGB {
        ink(theme.tokens(dark: dark)[keyPath: tone.token], cards: surfaces(theme, dark: dark))
    }

    /// `tone` where it reads `target` on its fill over every one of `cards`, else its OKLCH lightness moved at its hue.
    static func ink(_ tone: LiftRGB, cards: [LiftRGB]) -> LiftRGB {
        let key = Key(tone: tone.hex, cards: cards.map(\.hex))
        if let hit = solved.withLock({ $0[key] }) { return hit }
        let out = solve(tone, cards)
        solved.withLock { $0[key] = out }
        return out
    }

    private struct Key: Hashable { let tone: UInt32; let cards: [UInt32] }
    private static let solved = OSAllocatedUnfairLock<[Key: LiftRGB]>(initialState: [:])

    private static func solve(_ tone: LiftRGB, _ cards: [LiftRGB]) -> LiftRGB {
        let fills = cards.map { fill(tone, over: $0) }
        func reads(_ x: LiftRGB) -> Bool { fills.allSatisfy { LiftRGB.contrast(x, $0) >= target } }
        if reads(tone) { return tone }
        let o = Oklch.of(tone)
        let lighter = (cards.first?.luminance ?? 1) < 0.18   // dark cards: the ink moves toward white
        func at(_ l: Double) -> LiftRGB { Oklch.color(l: l, c: o.c, h: o.h) }
        var near = o.l, far = lighter ? 1.0 : 0.0
        if !reads(at(far)) { return LiftRGB(hex: lighter ? 0xFFFFFF : 0x000000) }
        for _ in 0..<40 {
            let mid = (near + far) / 2
            if reads(at(mid)) { far = mid } else { near = mid }
        }
        var l = far, out = at(l)
        while !reads(out), (0...1).contains(l) { l += lighter ? 0.001 : -0.001; out = at(l) }
        return out
    }

    private static func unique(_ c: [LiftRGB]) -> [LiftRGB] {
        c.enumerated().filter { i, x in !c[..<i].contains(x) }.map(\.element)
    }
}
