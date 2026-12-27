//
//  SidebarSelectionLook.swift
//  teemoon
//
//  The sidebar's open chat at regular width ( call 4, as Android's stills 2026-12-18): light, a solid fill under
//  white text; dark, the accent at 18 % under ink with a leading accent bar; inside the row's own 20 pt inset. And the
//  sidebar's section headers in plain sans (call 7).
//

import CoreGraphics
import Foundation

enum SidebarSelectionLook: Equatable {
    /// Light: white title and meta on the accent, darkened in lightness only as far as white needs 4.5:1.
    case solid(fill: LiftRGB)
    /// Dark: the accent at 18 % under the theme's own ink, with a 3 pt accent bar at the leading edge.
    case tint(fill: LiftRGB, bar: LiftRGB)

    static let minContrast = 4.5
    static let white = LiftRGB(hex: 0xFFFFFF)
    static let tintOpacity = 0.18
    static let barWidth: CGFloat = 3
    static let cornerRadius: CGFloat = 10
    /// Room under the sidebar list's last row, above the search field at the foot.
    static let listFoot: CGFloat = 12
    /// The rows' (and so the selection's) inset from each sidebar edge, as android's; the system's is 16.
    static let rowInset: CGFloat = 20

    static func of(_ theme: ThemeTokens, dark: Bool) -> SidebarSelectionLook {
        let tokens = theme.tokens(dark: dark)
        let accent = tokens.accentFill.over(tokens.ground)
        if dark { return .tint(fill: tokens.accentFill.opacity(tintOpacity).over(tokens.ground), bar: accent) }
        return .solid(fill: darkened(accent))
    }

    /// The lightest colour at the accent's OKLCH hue under which white reads 4.5:1; never lighter than the accent.
    /// Chroma comes down only where sRGB can't hold it (Oklch.color), never the hue.
    static func darkened(_ accent: LiftRGB) -> LiftRGB {
        func reads(_ x: LiftRGB) -> Bool { LiftRGB.contrast(white, x) >= minContrast }
        if reads(accent) { return accent }
        let o = Oklch.of(accent)
        func at(_ l: Double) -> LiftRGB { Oklch.color(l: l, c: o.c, h: o.h) }
        var near = o.l, far = 0.0
        for _ in 0..<40 {
            let mid = (near + far) / 2
            if reads(at(mid)) { far = mid } else { near = mid }
        }
        var l = far, out = at(l)
        while !reads(out), l > 0 { l -= 0.001; out = at(l) }
        return reads(out) ? out : LiftRGB(hex: 0x000000)
    }

    var fill: LiftRGB {
        switch self {
        case .solid(let fill), .tint(let fill, _): return fill
        }
    }

    var bar: LiftRGB? {
        if case .tint(_, let bar) = self { return bar }
        return nil
    }

    func title(_ tokens: ColorTokens) -> LiftRGB {
        if case .solid = self { return Self.white }
        return tokens.ink
    }

    /// The date and preview.
    func meta(_ tokens: ColorTokens) -> LiftRGB {
        if case .solid = self { return Self.white }
        return tokens.ink2
    }
}

/// The sidebar's new-chat button: the theme's card and hairline, and no shadow, so it reads alike on every ground
/// (a shadow under a tinted light ground showed as a grey smudge on Android). Never give it the system glass.
enum SidebarNewChatLook {
    static let shadowOpacity = 0.0
    static let diameter: CGFloat = 36

    static func fill(_ theme: ThemeTokens, dark: Bool) -> LiftRGB { theme.tokens(dark: dark).card }
    static func edge(_ theme: ThemeTokens, dark: Bool) -> LiftRGB { theme.tokens(dark: dark).hairline }
    static func glyph(_ theme: ThemeTokens, dark: Bool) -> LiftRGB { theme.tokens(dark: dark).ink }
}

/// The sidebar's pane at regular width: its own tone of the chat's theme (PaneTone), never the system's grey panel. The
/// hairline at its trailing edge draws only where the two tones sit under 3 L* apart, which the rule never leaves.
enum SidebarPaneLook {
    static let dividerWidth: CGFloat = 1
    /// `chat` is the chat's theme, not the pane's.
    static func divider(_ chat: ThemeTokens, dark: Bool) -> LiftRGB? {
        PaneTone.showsHairline(chat, dark: dark, beside: .chat) ? chat.tokens(dark: dark).hairline : nil
    }
}

/// Split's own search field at the sidebar's foot: the system field's 44 pt, a grey pill with no border, as android's:
/// the theme's ink at 8 % over the ground, so it reads on every theme's ground in light and dark.
enum SidebarSearchLook {
    static let height: CGFloat = 44
    static let side: CGFloat = 16
    static let above: CGFloat = 8
    static let below: CGFloat = 8

    static let fillOpacity = 0.08
    /// No border: a hairline round the pill read as a white card, not android's field.
    static let bordered = false

    static func fill(_ theme: ThemeTokens, dark: Bool) -> LiftRGB {
        let t = theme.tokens(dark: dark)
        return t.ink.opacity(fillOpacity).over(t.ground)
    }
}

/// The chats list's date headers: lowercase in the sidebar too ("earlier this week"), as android and the house style.
enum ChatListHeaderCase {
    static func sidebar(_ title: String) -> String { title.lowercased() }
}
