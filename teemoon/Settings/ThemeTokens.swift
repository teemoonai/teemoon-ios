//
//  ThemeTokens.swift
//  teemoon
//
//  The app's own colours, one theme at a time (1.2.0 look; picked in pm 2026-11-29, android 1a3328d0, 781928fb,
//  109f9779, bc3ab3e9, b6b91d59). Plain data so the contrast tests read exactly what the screens draw. Views read the
//  theme from the environment (`\.theme`) and pick the appearance with `tokens(for:)`; never a value at a use site.
//  The eight 1.2.0 themes are values of this type (Themes.swift); the default is `ThemeTokens.default`. Liquid Glass and
//  system chrome are not tokens: never recolour them from here.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One appearance of one theme.
struct ColorTokens: Equatable, Sendable {
    /// The chat's and a grouped page's ground; `surface` floats on it (composer, capsules), `card` groups rows,
    /// `raised` is a sheet's card (dark's #2C2C2E).
    var ground: LiftRGB
    var surface: LiftRGB
    var card: LiftRGB
    var raised: LiftRGB
    /// The second background (the user's bubble in light) and the quiet fill (chips, the sources chip).
    var secondaryBackground: LiftRGB
    var fill: LiftRGB
    var separator: LiftRGB

    /// Text at 4.5:1: `ink` and `ink2`. `ink3` is a GLYPH tier at 3:1 (chevrons, row glyphs, the seam rule): never text.
    var ink: LiftRGB
    var ink2: LiftRGB
    var ink3: LiftRGB
    /// The composer's placeholder: a hint, not content. ~3.1:1 on what the composer draws (light: the bare surface; dark:
    /// iOS's Liquid Glass, not android's panel, pm 2026-12-01), 3.0-3.3, dimmer than ink2, ink2's hue and chroma
    /// (ComposerPlaceholderPinnedTests). Never other text.
    var placeholder: LiftRGB

    var hairline: LiftRGB
    var hairlineStrong: LiftRGB
    var chipSelectedFill: LiftRGB
    var bubbleFill: LiftRGB
    var bubbleEdge: LiftRGB
    var panelEdge: LiftRGB

    /// Trust and status: verified, the warning, the red.
    var ok: LiftRGB
    var warning: LiftRGB
    var red: LiftRGB

    /// The split accent (the maintainer's "C"): `accentFill` is what a fill takes (the send, primary pills, "choose where"),
    /// `accentText` what text and links take, `accentOnFill` the accent as text on `secondaryBackground` / `fill`.
    var accentFill: LiftRGB
    var accentText: LiftRGB
    var accentOnFill: LiftRGB

    var sendIdle: LiftRGB
    var sendIdleGlyph: LiftRGB
    var stopFill: LiftRGB
    var stopGlyph: LiftRGB

    /// The theme layer (android ThemeColors at a72975c9): the outlined shape's stroke, links (always underlined), the
    /// display title's colour.
    var outline: LiftRGB
    var link: LiftRGB
    var title: LiftRGB
    /// A theme's own ink on `accentFill` (mochi's brown); nil: the rule's (`onFill`).
    var onAccentOverride: LiftRGB? = nil
    /// Android's dark sheet ladder, a raised disc's 3:1 edge, a segmented control's selected segment and an alert's
    /// message. iOS sheets and alerts keep the system's chrome: these are measured so our text on them holds.
    var sheetGround = LiftRGB(hex: 0x1C1C1E)
    var sheetCard = LiftRGB(hex: 0x2C2C2E)
    var sheetRaised = LiftRGB(hex: 0x3A3A3C)
    var raisedEdge = LiftRGB(hex: 0x636366)
    var platter = LiftRGB(hex: 0x69696F)
    var alertMessage = LiftRGB(hex: 0xEBEBF5, alpha: 0.6)
    /// A ring round every accent fill (the coconut can's red rim, 2 pt: the send, primary pills); nil: none.
    var rim: LiftRGB? = nil
    /// Word-art: the chat title's characters cycle these, spaces skipped (the coconut can); empty: the one `title`.
    var titleCycle: [LiftRGB] = []

    /// What sits on a fill: white where it reads at 4.5:1, else black (q12's rule, every tint).
    static func onFill(_ fill: LiftRGB) -> LiftRGB {
        LiftRGB.contrast(LiftRGB(hex: 0xFFFFFF), fill) >= 4.5 ? LiftRGB(hex: 0xFFFFFF) : LiftRGB(hex: 0x000000)
    }

    var onAccent: LiftRGB { onAccentOverride ?? Self.onFill(accentFill) }

    /// A theme's tokens from android's roles (Themes.kt writes them as values, so this ports data, not a derivation).
    /// Light derives Lift's chrome from the set (android ThemeColors.liftStyle); dark draws the set's own rungs.
    static func roles(dark: Bool, ground: UInt32, panel: UInt32, card: UInt32, raised: UInt32, bubble: UInt32,
                      separator: UInt32, outline: UInt32, ink: UInt32, ink2: UInt32, ink3: UInt32, placeholder: UInt32, fill: UInt32,
                      accentFill: UInt32, onAccent: UInt32, accentText: UInt32, accentOnFill: UInt32, link: UInt32,
                      title: UInt32, ok: UInt32, warning: UInt32, danger: UInt32,
                      sheetGround: UInt32 = 0x1C1C1E, sheetCard: UInt32 = 0x2C2C2E, sheetRaised: UInt32 = 0x3A3A3C,
                      raisedEdge: UInt32 = 0x636366, platter: UInt32 = 0x69696F, alertMessage: UInt32? = nil,
                      rim: UInt32? = nil, titleCycle: [UInt32] = []) -> ColorTokens {
        let c = { (h: UInt32) in LiftRGB(hex: h) }
        let fillRGB = fill > 0xFFFFFF ? LiftRGB(hex: fill & 0xFFFFFF, alpha: Double(fill >> 24) / 255) : c(fill)
        let onAccentRGB = c(onAccent)
        return ColorTokens(
            ground: c(ground), surface: c(card), card: c(card), raised: c(raised), secondaryBackground: c(panel),
            fill: fillRGB, separator: c(separator), ink: c(ink), ink2: c(ink2), ink3: c(ink3), placeholder: c(placeholder),
            hairline: dark ? c(separator) : c(ink).opacity(0x24 / 255.0),
            hairlineStrong: dark ? c(separator) : c(ink).opacity(0x59 / 255.0),
            chipSelectedFill: dark ? c(raised) : c(ink).opacity(0x0D / 255.0),
            bubbleFill: c(bubble), bubbleEdge: dark ? c(separator).opacity(0) : c(ink).opacity(0), panelEdge: c(separator),
            ok: c(ok), warning: c(warning), red: c(danger),
            accentFill: c(accentFill), accentText: c(accentText), accentOnFill: c(accentOnFill),
            sendIdle: dark ? c(accentFill).opacity(0.3) : c(ink).opacity(0.08), sendIdleGlyph: dark ? onAccentRGB : c(ink2),
            stopFill: dark ? fillRGB : c(ink), stopGlyph: dark ? c(ink) : c(ground),
            outline: c(outline), link: c(link), title: c(title),
            onAccentOverride: onAccentRGB == onFill(c(accentFill)) ? nil : onAccentRGB,
            sheetGround: c(sheetGround), sheetCard: c(sheetCard), sheetRaised: c(sheetRaised), raisedEdge: c(raisedEdge),
            platter: c(platter), alertMessage: alertMessage.map(c) ?? LiftRGB(hex: 0xEBEBF5, alpha: 0.6),
            rim: rim.map(c), titleCycle: titleCycle.map(c))
    }
}

/// A theme (android ThemeSpec at a72975c9): its light and dark tokens, its type, shape, title, background, mascot and motion.
/// `identity` is the colour it reads as, which the tint migration matches against. No accent override inside a theme:
/// it would break the theme's tuned contrast (pm DECISION 2026-11-29, "one picker, theme cards only").
struct ThemeTokens: Equatable, Sendable {
    var id: ThemeID = .teemoon
    var identity = LiftRGB(hex: 0xFF7A1A)
    var light: ColorTokens
    var dark: ColorTokens
    var type = ThemeType()
    var shape = ThemeShape()
    var title: TitleStyle = .plain
    var background: ThemeBackground? = nil
    var mascot: ThemeMascot? = nil
    /// The jump character of a theme with no mascot (android ThemeSpec.character); a mascot is its theme's character.
    var character: ThemeMascot? = nil
    /// How it moves (ThemeMotion.swift); views read the resolved set from `\.themeMotion`, never this.
    var motion: ThemeMotion = .teemoon
    /// The packed poster chrome (PosterStyle.swift); nil: the plain chrome.
    var poster: PosterStyle? = nil

    var isDefault: Bool { id == .teemoon }
    /// The jump character drawn on the composer's edge (JumpCharacter.swift).
    var jumpCharacter: ThemeMascot? { mascot ?? character }

    /// The row's slide preview (the maintainer 2026-12-03, "they shouldt distort the screen when changing"): `other`'s colours,
    /// identity and ground over this theme's fonts, shape, title and motion, so a slide never re-wraps the transcript.
    func previewing(colorsFrom other: ThemeTokens) -> ThemeTokens {
        var t = self
        t.identity = other.identity
        t.light = other.light
        t.dark = other.dark
        t.background = other.background
        return t
    }

    /// The corners screens draw: a poster squares every bubble and panel.
    var drawnShape: ThemeShape {
        guard poster != nil else { return shape }
        var s = shape
        s.bubbleRadius = 0
        s.panelRadius = 0
        return s
    }

    func tokens(for scheme: ColorScheme) -> ColorTokens { scheme == .dark ? dark : light }
    func tokens(dark: Bool) -> ColorTokens { dark ? self.dark : light }

    /// The accent as text and links; as text on light's fills; what a fill takes; the ink on that fill.
    func accentText(dark: Bool) -> LiftRGB { tokens(dark: dark).accentText }
    func accentOnFill(dark: Bool) -> LiftRGB { tokens(dark: dark).accentOnFill }
    func accentFill(dark: Bool) -> LiftRGB { tokens(dark: dark).accentFill }
    func onAccent(dark: Bool) -> LiftRGB { tokens(dark: dark).onAccent }

    /// The default theme. Light is 1.2.0's warm pair; dark is 1.1.1's values but the tertiary (#78787C, was #636366).
    static let `default` = ThemeTokens(
        light: ColorTokens(
            ground: LiftRGB(hex: 0xF5F4F2), surface: LiftRGB(hex: 0xFFFFFF), card: LiftRGB(hex: 0xFFFFFF),
            raised: LiftRGB(hex: 0xFFFFFF), secondaryBackground: LiftRGB(hex: 0xECEAE6), fill: LiftRGB(hex: 0xEEECE8),
            separator: LiftRGB(hex: 0xE6E3DE),
            ink: LiftRGB(hex: 0x17140F), ink2: LiftRGB(hex: 0x68625A), ink3: LiftRGB(hex: 0x8A847B), placeholder: LiftRGB(hex: 0x989189),
            hairline: LiftRGB(hex: 0x17140F, alpha: 0.14), hairlineStrong: LiftRGB(hex: 0x17140F, alpha: 0.35),
            chipSelectedFill: LiftRGB(hex: 0x17140F, alpha: 0.05),
            bubbleFill: LiftRGB(hex: 0xECEAE6), bubbleEdge: LiftRGB(hex: 0x17140F, alpha: 0), panelEdge: LiftRGB(hex: 0xDCD7CF),
            ok: LiftRGB(hex: 0x147A3A), warning: LiftRGB(hex: 0xA84D08), red: LiftRGB(hex: 0xD70015),
            accentFill: LiftRGB(hex: 0xFF7A1A), accentText: LiftRGB(hex: 0xB65200), accentOnFill: LiftRGB(hex: 0xAC4D00),
            sendIdle: LiftRGB(hex: 0x17140F, alpha: 0.08), sendIdleGlyph: LiftRGB(hex: 0x6F6A62),
            stopFill: LiftRGB(hex: 0x17140F), stopGlyph: LiftRGB(hex: 0xFFFFFF),
            outline: LiftRGB(hex: 0xE6E3DE), link: LiftRGB(hex: 0xB65200), title: LiftRGB(hex: 0x17140F)),
        dark: ColorTokens(
            ground: LiftRGB(hex: 0x000000), surface: LiftRGB(hex: 0x1C1C1E), card: LiftRGB(hex: 0x1C1C1E),
            raised: LiftRGB(hex: 0x2C2C2E), secondaryBackground: LiftRGB(hex: 0x1C1C1E), fill: LiftRGB(hex: 0x787880, alpha: 0.36),
            separator: LiftRGB(hex: 0x38383A),
            ink: LiftRGB(hex: 0xFFFFFF), ink2: LiftRGB(hex: 0x98989F), ink3: LiftRGB(hex: 0x78787C), placeholder: LiftRGB(hex: 0x7F7F86),
            hairline: LiftRGB(hex: 0x38383A), hairlineStrong: LiftRGB(hex: 0x38383A),
            chipSelectedFill: LiftRGB(hex: 0x2C2C2E),
            bubbleFill: LiftRGB(hex: 0x1C1C1E), bubbleEdge: LiftRGB(hex: 0x38383A, alpha: 0), panelEdge: LiftRGB(hex: 0x38383A),
            ok: LiftRGB(hex: 0x5CC78C), warning: LiftRGB(hex: 0xFF9F0A), red: LiftRGB(hex: 0xFF453A),
            accentFill: LiftRGB(hex: 0xFF7A1A), accentText: LiftRGB(hex: 0xFF7A1A), accentOnFill: LiftRGB(hex: 0xFF7A1A),
            sendIdle: LiftRGB(hex: 0xFF7A1A, alpha: 0.3), sendIdleGlyph: LiftRGB(hex: 0x000000),
            stopFill: LiftRGB(hex: 0x787880, alpha: 0.36), stopGlyph: LiftRGB(hex: 0xFFFFFF),
            outline: LiftRGB(hex: 0x38383A), link: LiftRGB(hex: 0xFF7A1A), title: LiftRGB(hex: 0xFFFFFF)),
        // the B3 moon (the maintainer 2026-12-03 via pm, "ok lets do b3"): a moonrise, its disc r 11 of 32, 45% behind the panel
        character: ThemeMascot(asset: "JumpMoon", reaction: .tipAndDrop, peek: 76, seat: .peek,
                               ink: 0.15625...0.84375, hides: 0.45, glow: .moon))

    // MARK: - SwiftUI / UIKit

    /// An opaque token as a colour that follows the appearance, on every platform (a global built outside a view).
    func dynamic(_ token: KeyPath<ColorTokens, LiftRGB>) -> Color {
        let (l, d) = (light[keyPath: token], dark[keyPath: token])
        return PlatformColors.dynamic(light: (l.r, l.g, l.b), dark: (d.r, d.g, d.b))
    }

    /// The accent as text, following the appearance: SwiftUI's `.tint` (and, on iOS, the windows' through `applyToWindows`).
    var accentColor: Color { dynamic(\.accentText) }

    /// A system alert's tint (`.tint` on the view that presents it): the ink. The accent read 3.2:1 light, 4.3:1 dark
    /// on the alert's buttons (SheetContrastPinnedTests). A destructive button stays the system's red.
    var alertTint: Color { dynamic(\.ink) }

    #if canImport(UIKit)
    /// A token as a colour that follows the trait collection, for UIKit and for values built outside a view's body.
    func uiColor(_ token: KeyPath<ColorTokens, LiftRGB>) -> UIColor {
        let (l, d) = (light[keyPath: token], dark[keyPath: token])
        return UIColor { $0.userInterfaceStyle == .dark ? d.uiColor : l.uiColor }
    }

    func color(_ token: KeyPath<ColorTokens, LiftRGB>) -> Color { Color(uiColor: uiColor(token)) }

    /// One of our surfaces: the token in light; in dark the theme's own token, or for the default the system colour the
    /// call site drew through 1.1.1 (so the default's dark stays byte-identical and a sheet keeps its elevated pair).
    func uiSurface(_ token: KeyPath<ColorTokens, LiftRGB>, defaultDark system: UIColor) -> UIColor {
        let (l, d, own) = (light[keyPath: token], dark[keyPath: token], !isDefault)
        return UIColor { $0.userInterfaceStyle == .dark ? (own ? d.uiColor : system.resolvedColor(with: $0)) : l.uiColor }
    }

    func surface(_ token: KeyPath<ColorTokens, LiftRGB>, defaultDark system: UIColor) -> Color {
        Color(uiColor: uiSurface(token, defaultDark: system))
    }

    /// The chat's ground: dark's default is `systemBackground`, the black the screen always had.
    var uiGround: UIColor { uiSurface(\.ground, defaultDark: .systemBackground) }
    var groundColor: Color { Color(uiColor: uiGround) }

    #if os(iOS)
    /// UIKit-drawn controls (menu pickers, edit menus, alerts) take the window's tint, not SwiftUI's `.tint`.
    @MainActor func applyToWindows() {
        let color = uiColor(\.accentText)
        for window in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) {
            window.tintColor = color
        }
    }
    #endif
    #else
    /// Shared views call `color` on every platform; without UIKit it is the appearance-following `dynamic`.
    func color(_ token: KeyPath<ColorTokens, LiftRGB>) -> Color { dynamic(token) }
    #endif
}

extension LiftRGB {
    #if canImport(UIKit)
    var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: alpha) }
    #endif
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: alpha) }
}

extension EnvironmentValues {
    /// The theme every screen of ours draws with; system chrome ignores it.
    @Entry var theme: ThemeTokens = .default
}

/// The tokens a view draws with: the theme from the environment, in the view's own appearance.
struct ThemeReader<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: (_ tokens: ColorTokens, _ theme: ThemeTokens, _ dark: Bool) -> Content

    var body: some View { content(theme.tokens(for: scheme), theme, scheme == .dark) }
}

/// A warning that is not about trust (context truncated, a download reconnecting, a model retiring, an error card's
/// edge): its own role, the theme's `warning`. The trust warning stays the trust tokens'.
enum WarningTone {
    static let color = ThemeTokens.default.dynamic(\.warning)
}

/// A row's label whose icon is plain ink while its title keeps the row's colour (an action row's tint): row icons are
/// ink (the maintainer 2026-11-29, pick 4; android 779f17d7).
struct InkIconLabel: View {
    let title: String
    let systemImage: String
    init(_ title: String, systemImage: String) { self.title = title; self.systemImage = systemImage }

    var body: some View {
        Label { Text(title) } icon: { Image(systemName: systemImage).foregroundStyle(.primary) }
    }
}
