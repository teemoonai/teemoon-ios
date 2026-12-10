//
//  Themes.swift
//  teemoon
//
//  The 1.2.0 themes (the maintainer, pm 2026-11-29: "Lets include themes in 1.2"; scope pm features/themes-1.1.md), ported
//  as data from android Themes.kt at a72975c9 — values, re-solved values and all; the reasons for each re-solve are
//  there. The eight cute themes of round 2 (the maintainer 2026-12-01, "Add to 1.2.0", themes-1.1.md:475; names WORDING GO :476)
//  from android 6e60748d, except the placeholder: ink2's hue and chroma at ~3.1:1 on what iOS's composer draws (light the
//  surface, dark the glass: ThemeContrastTests.iosDarkGlass), as the first seven's. ThemeContrastTests holds every pair; ThemeEngineTests the values the commits name. Never edit a value here
//  without android's.
//

import Foundation

enum Themes {
    /// teemoon: the 1.2.0 design system's pair, exactly today's tokens (ThemeTokensTests pins them).
    static let teemoon = ThemeTokens.default

    static let mochi = ThemeTokens(
        id: .mochi,
        identity: LiftRGB(hex: 0xFF8FA3),
        light: .roles(dark: false, ground: 0xFFF4F2, panel: 0xFFE1E4, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xFFE1E4, separator: 0xD8CCC9, outline: 0x3B2A24, ink: 0x3B2A24, ink2: 0x7A5E58, ink3: 0x927974, placeholder: 0xAA8B85, fill: 0xF3E8E6, accentFill: 0xFF8FA3, onAccent: 0x3B2A24, accentText: 0xB4235A, accentOnFill: 0xB4235A, link: 0xB4235A, title: 0xC93D61, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x927974, platter: 0xFFFFFF, alertMessage: 0x7A5E58),
        dark: .roles(dark: true, ground: 0x2A1E26, panel: 0x362730, card: 0x362730, raised: 0x4A3240, bubble: 0x4A3240, separator: 0x4E3743, outline: 0x7A5566, ink: 0xFFF1F3, ink2: 0xD9BEC6, ink3: 0x9A848C, placeholder: 0x967E85, fill: 0x53424B, accentFill: 0xFF9DB0, onAccent: 0x3B2A24, accentText: 0xFFA8BB, accentOnFill: 0xFFA8BB, link: 0xFFA8BB, title: 0xFF6F8E, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFE7A6B, sheetGround: 0x362730, sheetCard: 0x4A3240, sheetRaised: 0x5C4552, raisedEdge: 0x9A848C, platter: 0x5C4552, alertMessage: 0xD9BEC6),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0xFF8FA3, alpha: 0x26 / 255.0), dark: LiftRGB(hex: 0xFF9DB0, alpha: 0x24 / 255.0), size: 2, spacing: 22),
        mascot: ThemeMascot(asset: "ThemeMascotMochi", reaction: .squishHop, seat: .peek, ink: 0.03...0.96)
    )

    static let napCat = ThemeTokens(
        id: .napCat,
        identity: LiftRGB(hex: 0xA8C686),
        light: .roles(dark: false, ground: 0xF4F6EE, panel: 0xE2EAD5, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xE2EAD5, separator: 0xCDCFC6, outline: 0x2F3328, ink: 0x2F3328, ink2: 0x5D6552, ink3: 0x7B8271, placeholder: 0x8C9581, fill: 0xE8EAE2, accentFill: 0xA8C686, onAccent: 0x2F3328, accentText: 0x4D6B2A, accentOnFill: 0x4D6B2A, link: 0x4D6B2A, title: 0x3B5C0E, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x7B8271, platter: 0xFFFFFF, alertMessage: 0x5D6552),
        dark: .roles(dark: true, ground: 0x1D2219, panel: 0x262D21, card: 0x262D21, raised: 0x33402B, bubble: 0x33402B, separator: 0x394430, outline: 0x5B6E4C, ink: 0xF1F5E9, ink2: 0xBCC8AD, ink3: 0x86907B, placeholder: 0x7D886E, fill: 0x41493A, accentFill: 0xB5D394, onAccent: 0x1D2219, accentText: 0xC3DCA6, accentOnFill: 0xC3DCA6, link: 0xC3DCA6, title: 0x9CC46F, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFF8172, sheetGround: 0x262D21, sheetCard: 0x33402B, sheetRaised: 0x46523E, raisedEdge: 0x86907B, platter: 0x46523E, alertMessage: 0xBCC8AD),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x7FAF4E, alpha: 0x1D / 255.0), dark: LiftRGB(hex: 0xB5D394, alpha: 0x1F / 255.0), size: 2, spacing: 24),
        mascot: ThemeMascot(asset: "ThemeMascotNapCat", reaction: .wakeHopPat, seat: .peek, ink: 0.05...0.95)
    )

    // MARK: - the cute themes of round 2: cloud sheep's axes, values only (kit 0.2.0 proposal, "Round 2")

    static let pond = ThemeTokens(
        id: .pond,
        identity: LiftRGB(hex: 0x7FD19B),
        light: .roles(dark: false, ground: 0xF1F8F3, panel: 0xD9F0E0, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xD9F0E0, separator: 0xC7D1CA, outline: 0x1F3326, ink: 0x1F3326, ink2: 0x4F6656, ink3: 0x788A7D, placeholder: 0x809987, fill: 0xE5ECE7, accentFill: 0x7FD19B, onAccent: 0x1F3326, accentText: 0x1D7941, accentOnFill: 0x1D7941, link: 0x1D7941, title: 0x046132, ok: 0x137939, warning: 0xA84D08, danger: 0xD30E19, raisedEdge: 0x788A7D, platter: 0xFFFFFF, alertMessage: 0x4F6656),
        dark: .roles(dark: true, ground: 0x13221A, panel: 0x1B2E23, card: 0x1B2E23, raised: 0x24402F, bubble: 0x24402F, separator: 0x2D4236, outline: 0x3F6A50, ink: 0xEAF7EE, ink2: 0xA9C9B4, ink3: 0x708A79, placeholder: 0x6D8B77, fill: 0x36483D, accentFill: 0x8BDDA6, onAccent: 0x13221A, accentText: 0x8BDDA6, accentOnFill: 0x8BDDA6, link: 0x8BDDA6, title: 0x5FCB86, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFE7D6E, sheetGround: 0x1B2E23, sheetCard: 0x24402F, sheetRaised: 0x385242, raisedEdge: 0x708A79, platter: 0x385242, alertMessage: 0xA9C9B4),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x3DB36A, alpha: 0x1F / 255.0), dark: LiftRGB(hex: 0x8BDDA6, alpha: 0x1F / 255.0), size: 3, spacing: 28),
        mascot: ThemeMascot(asset: "JumpPond", reaction: .leap, seat: .peek, ink: 0.27...0.95)
    )

    static let slowSloth = ThemeTokens(
        id: .slowSloth,
        identity: LiftRGB(hex: 0x86CDB8),
        light: .roles(dark: false, ground: 0xF2F8F5, panel: 0xDCEEE8, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xDCEEE8, separator: 0xCACECA, outline: 0x2A2620, ink: 0x2A2620, ink2: 0x5E5A50, ink3: 0x87867E, placeholder: 0x979388, fill: 0xE6ECE9, accentFill: 0x86CDB8, onAccent: 0x2A2620, accentText: 0x1F6E5E, accentOnFill: 0x1F6E5E, link: 0x1F6E5E, title: 0x01604E, ok: 0x137939, warning: 0xA84D08, danger: 0xD30E19, raisedEdge: 0x87867E, platter: 0xFFFFFF, alertMessage: 0x5E5A50),
        dark: .roles(dark: true, ground: 0x15211F, panel: 0x1D2C29, card: 0x1D2C29, raised: 0x283C38, bubble: 0x283C38, separator: 0x30413D, outline: 0x4E6E66, ink: 0xEEF7F4, ink2: 0xB3CBC4, ink3: 0x748782, placeholder: 0x728982, fill: 0x394845, accentFill: 0x8FD3C1, onAccent: 0x15211F, accentText: 0x9EDCCB, accentOnFill: 0x9EDCCB, link: 0x9EDCCB, title: 0x62C2A8, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFD796A, sheetGround: 0x1D2C29, sheetCard: 0x283C38, sheetRaised: 0x3C4F4B, raisedEdge: 0x748782, platter: 0x3C4F4B, alertMessage: 0xB3CBC4),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x3FAE92, alpha: 0x21 / 255.0), dark: LiftRGB(hex: 0x8FD3C1, alpha: 0x1F / 255.0), size: 2, spacing: 24),
        mascot: ThemeMascot(asset: "JumpSlowSloth", reaction: .slowSway, seat: .peek, ink: 0.11...0.96)
    )

    static let axolotl = ThemeTokens(
        id: .axolotl,
        identity: LiftRGB(hex: 0xFF9EC4),
        light: .roles(dark: false, ground: 0xFFF3F8, panel: 0xFFE0EC, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xFFE0EC, separator: 0xD8CAD0, outline: 0x3A2430, ink: 0x3A2430, ink2: 0x6E5662, ink3: 0x947F89, placeholder: 0xA68C99, fill: 0xF3E7EC, accentFill: 0xFF9EC4, onAccent: 0x3A2430, accentText: 0xB0306A, accentOnFill: 0xB0306A, link: 0xB0306A, title: 0xC63A78, ok: 0x117838, warning: 0xA84D08, danger: 0xD10817, raisedEdge: 0x947F89, platter: 0xFFFFFF, alertMessage: 0x6E5662),
        dark: .roles(dark: true, ground: 0x22161D, panel: 0x2D1D27, card: 0x2D1D27, raised: 0x3E2735, bubble: 0x3E2735, separator: 0x43323C, outline: 0x6E4A5E, ink: 0xFFF0F6, ink2: 0xD8BCC9, ink3: 0x8F7A84, placeholder: 0x967C88, fill: 0x4C3C45, accentFill: 0xFFA6C9, onAccent: 0x22161D, accentText: 0xFFB0CF, accentOnFill: 0xFFB0CF, link: 0xFFB0CF, title: 0xFF7FB4, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFD6254, sheetGround: 0x2D1D27, sheetCard: 0x3E2735, sheetRaised: 0x513B48, raisedEdge: 0x8F7A84, platter: 0x513B48, alertMessage: 0xD8BCC9),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x50AAC8, alpha: 0x28 / 255.0), dark: LiftRGB(hex: 0x78C8DC, alpha: 0x22 / 255.0), size: 3, spacing: 26),
        mascot: ThemeMascot(asset: "JumpAxolotl", reaction: .wiggle, seat: .peek, ink: 0.41...0.96)
    )

    static let shiba = ThemeTokens(
        id: .shiba,
        identity: LiftRGB(hex: 0xF2A65E),
        light: .roles(dark: false, ground: 0xFFF6EC, panel: 0xFBE3C8, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xFBE3C8, separator: 0xD8CCC1, outline: 0x3A2614, ink: 0x3A2614, ink2: 0x6E553E, ink3: 0x95806D, placeholder: 0xA98E75, fill: 0xF3EAE0, accentFill: 0xF2A65E, onAccent: 0x3A2614, accentText: 0x9A4A0E, accentOnFill: 0x9A4A0E, link: 0x9A4A0E, title: 0xAC5D07, ok: 0x0E7737, warning: 0xA84D08, danger: 0xD00516, raisedEdge: 0x95806D, platter: 0xFFFFFF, alertMessage: 0x6E553E),
        dark: .roles(dark: true, ground: 0x241910, panel: 0x302217, card: 0x302217, raised: 0x42301F, bubble: 0x42301F, separator: 0x46362A, outline: 0x7A5638, ink: 0xFFF1E2, ink2: 0xD6BFA6, ink3: 0x8F7D6A, placeholder: 0x958068, fill: 0x4D3F32, accentFill: 0xF4AE6B, onAccent: 0x241910, accentText: 0xF7B97E, accentOnFill: 0xF7B97E, link: 0xF7B97E, title: 0xF09A4C, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFF6D5E, sheetGround: 0x302217, sheetCard: 0x42301F, sheetRaised: 0x554332, raisedEdge: 0x8F7D6A, platter: 0x554332, alertMessage: 0xD6BFA6),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0xE58A3A, alpha: 0x29 / 255.0), dark: LiftRGB(hex: 0xF4AE6B, alpha: 0x1F / 255.0), size: 2, spacing: 24),
        mascot: ThemeMascot(asset: "JumpShiba", reaction: .earFlickHop, part: "JumpShibaEars", seat: .peek, ink: 0.16...0.95)
    )

    /// Card order on the appearance page: pm's set, as listed (themes-1.1.md, 2026-11-29); butter tin removed (:492); then
    /// the round-2 cute themes in the order the maintainer approved (:475-476).
    #if TEEMOON_HIDDEN_THEMES
    static let all: [ThemeTokens] = [teemoon, blue, mono, coconutCan, mochi, napCat, cloudSheep,
                                     littleBao, momo, pond, slowSloth, axolotl, shiba, onigiri, boba]
    #else
    /// The store build compiles only what 1.2.0 shows (pm themes-1.1.md:504; cloud sheep hidden pm 2026-12-03); the rest
    /// are teemoon/HiddenThemes.
    static let all: [ThemeTokens] = [teemoon, mochi, napCat, pond, slowSloth, axolotl, shiba]
    #endif

    static var shown: [ThemeTokens] { all.filter { ThemeID.shown.contains($0.id) } }

    static func of(_ id: ThemeID) -> ThemeTokens { all.first { $0.id == id } ?? teemoon }
}
