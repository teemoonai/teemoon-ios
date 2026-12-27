//
//  PaneTone.swift
//  teemoon
//
//  The chats sidebar's, the settings list's and the trailing panel's own tone at regular width, ported from android
//  PaneTone.kt; the measured floor and the panel are the maintainer's of 2026-12-27.
//  PaneToneTests pins the rule and every theme's values; never tune a theme's pane by hand.
//

import Foundation

enum PaneTone {
    /// The screen the pane sits beside, whose background it takes its tone from.
    enum Beside: Sendable { case chat, settings }

    static let lightStep = -4.0
    static let darkStep = 6.0
    /// The hairline between the panes draws only for tones closer than this in L*.
    static let hairlineBelow = 3.0

    /// How far a pane must measure from the chat, in L*: what teemoon's light and mochi's dark have (the maintainer,
    /// 2026-12-27). Rounding to 8 bits leaves the plain step a hair under it in some themes.
    static let lightFloor = 3.84
    static let darkFloor = 6.14
    static func floor(dark: Bool) -> Double { dark ? darkFloor : lightFloor }

    static func step(dark: Bool) -> Double { dark ? darkStep : lightStep }

    /// The step for one ground: the rule's, taken further only until the pane measures the floor.
    static func step(from ground: LiftRGB, dark: Bool) -> Double {
        var delta = step(dark: dark)
        while distance(ground, shifted(ground, by: delta)) < floor(dark: dark), abs(delta) < 10 { delta += dark ? 0.05 : -0.05 }
        return delta
    }

    /// Two tones' distance in L*.
    static func distance(_ a: LiftRGB, _ b: LiftRGB) -> Double { abs(CIELab.of(a).l - CIELab.of(b).l) }

    /// The background of the screen beside the pane. iOS's settings page draws the theme's ground in both appearances
    /// (the default's dark: systemGroupedBackground, #000000), so both read the ground; android's settings reads its panel.
    static func source(_ theme: ThemeTokens, dark: Bool, beside: Beside) -> LiftRGB {
        switch beside {
        case .chat, .settings: theme.tokens(dark: dark).ground
        }
    }

    /// The pane's tokens. Dark moves everything drawn on the pane; light keeps its white cards.
    static func tokens(_ theme: ThemeTokens, dark: Bool, beside: Beside) -> ColorTokens {
        var t = theme.tokens(dark: dark)
        let ground = source(theme, dark: dark, beside: beside)
        let delta = step(dark: dark)
        func move(_ c: LiftRGB) -> LiftRGB { c.alpha < 1 ? c : shifted(c, by: delta) }
        // Only the pane itself is held to the floor: a card or a near-grey fill moved further with it rounds its hue away.
        t.ground = shifted(ground, by: step(from: ground, dark: dark))
        t.secondaryBackground = move(t.secondaryBackground)
        t.fill = move(t.fill)
        if dark {
            t.surface = move(t.surface)
            t.card = move(t.card)
            t.raised = move(t.raised)
            t.chipSelectedFill = move(t.chipSelectedFill)
        }
        return t
    }

    /// The theme a pane's views draw with: its two appearances toned, everything else the theme's own.
    static func theme(_ theme: ThemeTokens, beside: Beside) -> ThemeTokens {
        var t = theme
        t.light = tokens(theme, dark: false, beside: beside)
        t.dark = tokens(theme, dark: true, beside: beside)
        return t
    }

    /// The trailing panel's theme (where, trust and their pages): the list's tone exactly, and the accent as text at the
    /// value the theme keeps for its fills, since the plain one reads 4.1:1 on the default's light pane.
    static func panel(_ theme: ThemeTokens) -> ThemeTokens {
        var t = self.theme(theme, beside: .chat)
        for side in [\ThemeTokens.light, \ThemeTokens.dark] {
            t[keyPath: side].accentText = t[keyPath: side].accentOnFill
            t[keyPath: side].link = t[keyPath: side].accentOnFill
        }
        return t
    }

    /// A card on a pane: the theme's card, or its next step up where the two would need a hairline to be told apart.
    static func card(_ pane: ThemeTokens, dark: Bool) -> LiftRGB {
        let t = pane.tokens(dark: dark)
        return showsHairline(pane: t.card, beside: t.ground) ? t.raised : t.card
    }

    static func showsHairline(_ theme: ThemeTokens, dark: Bool, beside: Beside) -> Bool {
        showsHairline(pane: tokens(theme, dark: dark, beside: beside).ground, beside: source(theme, dark: dark, beside: beside))
    }

    static func showsHairline(pane: LiftRGB, beside: LiftRGB) -> Bool {
        distance(pane, beside) < hairlineBelow
    }

    /// L* moved by `step`, a* and b* kept, each channel clamped and rounded to 8 bits. Alpha is dropped: opaque only.
    static func shifted(_ c: LiftRGB, by step: Double) -> LiftRGB {
        let lab = CIELab.of(c)
        return CIELab.color(l: lab.l + step, a: lab.a, b: lab.b)
    }
}

/// CIELAB as android's PaneTone computes it: D65 white, the sRGB matrices to four places, no white-point adaptation.
/// Never swap in OKLab or a system converter: the values must match android's to the channel.
struct CIELab: Equatable, Sendable {
    var l: Double
    var a: Double
    var b: Double

    static let whiteX = 0.95047, whiteY = 1.0, whiteZ = 1.08883

    var chroma: Double { (a * a + b * b).squareRoot() }
    /// Degrees, 0 ..< 360.
    var hue: Double {
        let h = atan2(b, a) * 180 / .pi
        return h < 0 ? h + 360 : h
    }

    private static let delta = 6.0 / 29

    private static func f(_ t: Double) -> Double {
        t > delta * delta * delta ? cbrt(t) : t / (3 * delta * delta) + 4.0 / 29
    }

    private static func finv(_ t: Double) -> Double {
        t > delta ? t * t * t : 3 * delta * delta * (t - 4.0 / 29)
    }

    static func of(_ c: LiftRGB) -> CIELab {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, b) = (lin(c.r), lin(c.g), lin(c.b))
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / whiteX
        let y = (0.2126 * r + 0.7152 * g + 0.0722 * b) / whiteY
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / whiteZ
        let (fx, fy, fz) = (f(x), f(y), f(z))
        return CIELab(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    static func color(l: Double, a: Double, b: Double) -> LiftRGB {
        let fy = (l + 16) / 116
        let x = finv(fy + a / 500) * whiteX
        let y = finv(fy) * whiteY
        let z = finv(fy - b / 200) * whiteZ
        let r = 3.2406 * x - 1.5372 * y - 0.4986 * z
        let g = -0.9689 * x + 1.8758 * y + 0.0415 * z
        let bl = 0.0557 * x - 0.2040 * y + 1.0570 * z
        func enc(_ v: Double) -> UInt32 {
            let c = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            return UInt32((min(max(c, 0), 1) * 255).rounded())
        }
        return LiftRGB(hex: enc(r) << 16 | enc(g) << 8 | enc(bl))
    }
}
