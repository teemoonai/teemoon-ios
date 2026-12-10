//
//  HiddenThemes.swift
//  teemoon
//
//  The themes 1.2.0 keeps in the repo but not in the store build (the maintainer, pm features/themes-1.1.md:504; pm/release
//  2026-12-02, App Review 2.3.1 and the 4+ rating): blue, mono, the coconut can (its poster and pin-up), little bao, momo,
//  onigiri, boba and (pm 2026-12-03) cloud sheep. Compiled only with TEEMOON_HIDDEN_THEMES (the app's Debug configuration, which the tests build);
//  Release also leaves out this folder's art and fonts (EXCLUDED_SOURCE_FILE_NAMES; tools/check_release_binary.sh).
//  A saved id of one reads through ThemeMigration.hidden. Never edit a value here without android's.
//

#if TEEMOON_HIDDEN_THEMES
import Foundation

extension Themes {
    static let blue = ThemeTokens(
        id: .blue,
        identity: LiftRGB(hex: 0x3B93FE),
        light: .roles(dark: false, ground: 0xF1F2F4, panel: 0xE6E8EC, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xE6E8EC, separator: 0xDFE2E7, outline: 0xDFE2E7, ink: 0x0F1318, ink2: 0x5D6470, ink3: 0x7B808A, placeholder: 0x8B939F, fill: 0xE3E5E7, accentFill: 0x066CD2, onAccent: 0xFFFFFF, accentText: 0x066CD2, accentOnFill: 0x0265C7, link: 0x066CD2, title: 0x0F1318, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x7B808A, platter: 0xFFFFFF, alertMessage: 0x5D6470),
        dark: .roles(dark: true, ground: 0x000000, panel: 0x1C1C1E, card: 0x1C1C1E, raised: 0x2C2C2E, bubble: 0x1C1C1E, separator: 0x38383A, outline: 0x38383A, ink: 0xFFFFFF, ink2: 0x98989F, ink3: 0x78787C, placeholder: 0x7F7F86, fill: 0x5C787880, accentFill: 0x3B93FE, onAccent: 0x000000, accentText: 0x3B93FE, accentOnFill: 0x3B93FE, link: 0x3B93FE, title: 0xFFFFFF, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFF594C),
        character: .object("JumpBoat", .bobAndSail, ink: 0.18...0.92)
    )

    static let mono = ThemeTokens(
        id: .mono,
        identity: LiftRGB(hex: 0x808080),
        light: .roles(dark: false, ground: 0xF4F4F4, panel: 0xE9E9E9, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xE9E9E9, separator: 0xE2E2E2, outline: 0xE2E2E2, ink: 0x111111, ink2: 0x5E5E5E, ink3: 0x7F7F7F, placeholder: 0x929292, fill: 0xE6E6E6, accentFill: 0x111111, onAccent: 0xF4F4F4, accentText: 0x111111, accentOnFill: 0x111111, link: 0x111111, title: 0x111111, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x7F7F7F, platter: 0xFFFFFF, alertMessage: 0x5E5E5E),
        dark: .roles(dark: true, ground: 0x000000, panel: 0x1A1A1A, card: 0x1A1A1A, raised: 0x2A2A2A, bubble: 0x1A1A1A, separator: 0x363636, outline: 0x363636, ink: 0xFFFFFF, ink2: 0x9E9E9E, ink3: 0x787878, placeholder: 0x808080, fill: 0x323232, accentFill: 0xFFFFFF, onAccent: 0x000000, accentText: 0xFFFFFF, accentOnFill: 0xFFFFFF, link: 0xFFFFFF, title: 0xFFFFFF, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFE5548, sheetGround: 0x1A1A1A, sheetCard: 0x2A2A2A, sheetRaised: 0x3F3F3F, raisedEdge: 0x787878, platter: 0x3F3F3F, alertMessage: 0x9E9E9E),
        character: .object("JumpInkDrop", .stretchAndDrip, ink: 0.10...0.94)
    )

    static let coconutCan = ThemeTokens(
        id: .coconutCan,
        identity: LiftRGB(hex: 0xFFE100),
        light: .roles(dark: false, ground: 0xFFFDF4, panel: 0xF3EEDC, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xF3EEDC, separator: 0xE7E0CB, outline: 0xE7E0CB, ink: 0x14110C, ink2: 0x5E5747, ink3: 0x888274, placeholder: 0x999280, fill: 0xF1EFE6, accentFill: 0xFFE100, onAccent: 0x000000, accentText: 0xB00010, accentOnFill: 0xB00010, link: 0x1D4ED8, title: 0xB00010, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x888274, platter: 0xFFFFFF, alertMessage: 0x5E5747, rim: 0xE60012, titleCycle: [0xB00010, 0x857501, 0x1D4ED8, 0x14110C]),
        dark: .roles(dark: true, ground: 0x000000, panel: 0x141414, card: 0x141414, raised: 0x1E1B12, bubble: 0x1E1B12, separator: 0x2A2A2A, outline: 0x2A2A2A, ink: 0xFFFFFF, ink2: 0xB9B4A6, ink3: 0x6F6C64, placeholder: 0x848072, fill: 0x32312E, accentFill: 0xFFE100, onAccent: 0x000000, accentText: 0xFFE100, accentOnFill: 0xFFE100, link: 0x5B8CFF, title: 0xFFE100, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFF453A, sheetGround: 0x141414, sheetCard: 0x1E1B12, sheetRaised: 0x34322A, raisedEdge: 0x6F6C64, platter: 0x34322A, alertMessage: 0xB9B4A6, rim: 0xE60012, titleCycle: [0xF52524, 0xFFE100, 0x5B8CFF, 0xFFFFFF]),
        type: ThemeType(display: .archivoBlack),
        background: ThemeBackground(kind: .art, light: LiftRGB(hex: 0x1D4ED8, alpha: 0x17 / 255.0), dark: LiftRGB(hex: 0xFFE100, alpha: 0x21 / 255.0), size: 200, spacing: 0, art: "ThemeBackdropCoconutPalm",
                                    place: ArtPlace(width: 260.0 / 340, overhang: 30.0 / 260, bottom: 60.0 / 560, maxHeight: 338.0 / 560)),
        character: .object("JumpCoconut", .bounceAndSplash, part: "JumpCoconutSplash", ink: 0.26...0.90),
        // the packed poster; its title is one colour, so the word-art cycle above is not drawn
        poster: .can
    )

    // MARK: - the hidden cute themes

    /// Hidden 2026-12-03 (pm: the maintainer did not find the sheep cute); a saved id reads as teemoon.
    static let cloudSheep = ThemeTokens(
        id: .cloudSheep,
        identity: LiftRGB(hex: 0xB9A8FF),
        light: .roles(dark: false, ground: 0xF6F4FF, panel: 0xE6E1FF, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xE6E1FF, separator: 0xCDCBD9, outline: 0x2B2740, ink: 0x2B2740, ink2: 0x5D5878, ink3: 0x7F7A96, placeholder: 0x938EB0, fill: 0xEAE8F4, accentFill: 0xB9A8FF, onAccent: 0x2B2740, accentText: 0x5B3FC4, accentOnFill: 0x5B3FC4, link: 0x5B3FC4, title: 0x765DD3, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x7F7A96, platter: 0xFFFFFF, alertMessage: 0x5D5878),
        dark: .roles(dark: true, ground: 0x1B1930, panel: 0x24213D, card: 0x24213D, raised: 0x312C52, bubble: 0x312C52, separator: 0x363258, outline: 0x56508A, ink: 0xF3F1FF, ink2: 0xBDB7DC, ink3: 0x7F7B9B, placeholder: 0x8580A2, fill: 0x403C5A, accentFill: 0xC4B6FF, onAccent: 0x1B1930, accentText: 0xC4B6FF, accentOnFill: 0xC4B6FF, link: 0xC4B6FF, title: 0xA894FF, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFF6657, sheetGround: 0x24213D, sheetCard: 0x312C52, sheetRaised: 0x444063, raisedEdge: 0x7F7B9B, platter: 0x444063, alertMessage: 0xBDB7DC),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x8F78F0, alpha: 0x17 / 255.0), dark: LiftRGB(hex: 0xC4B6FF, alpha: 0x21 / 255.0), size: 2, spacing: 22),
        mascot: ThemeMascot(asset: "ThemeMascotCloudSheep", reaction: .floatDown, seat: .peek, ink: 0.37...0.96)
    )

    static let littleBao = ThemeTokens(
        id: .littleBao,
        identity: LiftRGB(hex: 0xF2C879),
        light: .roles(dark: false, ground: 0xFFF8EC, panel: 0xF6E7CC, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xF6E7CC, separator: 0xD8CEC1, outline: 0x3A2716, ink: 0x3A2716, ink2: 0x6E5A44, ink3: 0x92826E, placeholder: 0xA58F78, fill: 0xF3ECE0, accentFill: 0xF2C879, onAccent: 0x3A2716, accentText: 0x8A5212, accentOnFill: 0x8A5212, link: 0x8A5212, title: 0x9B680B, ok: 0x117838, warning: 0xA84D08, danger: 0xD20C18, raisedEdge: 0x92826E, platter: 0xFFFFFF, alertMessage: 0x6E5A44),
        dark: .roles(dark: true, ground: 0x241A12, panel: 0x2F2219, card: 0x2F2219, raised: 0x3E2D20, bubble: 0x3E2D20, separator: 0x44372B, outline: 0x6E5440, ink: 0xFFF4E2, ink2: 0xD4C0A3, ink3: 0x8E7E69, placeholder: 0x938165, fill: 0x4C4033, accentFill: 0xF4CD84, onAccent: 0x241A12, accentText: 0xF4CD84, accentOnFill: 0xF4CD84, link: 0xF4CD84, title: 0xF2B84B, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFD6758, sheetGround: 0x2F2219, sheetCard: 0x3E2D20, sheetRaised: 0x514133, raisedEdge: 0x8E7E69, platter: 0x514133, alertMessage: 0xD4C0A3),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0xE9A53A, alpha: 0x2E / 255.0), dark: LiftRGB(hex: 0xF4CD84, alpha: 0x1D / 255.0), size: 2, spacing: 22),
        mascot: ThemeMascot(asset: "JumpLittleBao", reaction: .steamPuff, part: "JumpLittleBaoSteam", seat: .peek, ink: 0.44...0.95)
    )

    static let momo = ThemeTokens(
        id: .momo,
        identity: LiftRGB(hex: 0xFFA98A),
        light: .roles(dark: false, ground: 0xFFF5EF, panel: 0xFFE2D3, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xFFE2D3, separator: 0xD8CCC6, outline: 0x3D2620, ink: 0x3D2620, ink2: 0x74574E, ink3: 0x977E76, placeholder: 0xAC8C82, fill: 0xF3E9E3, accentFill: 0xFFA98A, onAccent: 0x3D2620, accentText: 0xB0442A, accentOnFill: 0xB0442A, link: 0xB0442A, title: 0xC34926, ok: 0x117838, warning: 0xA84D08, danger: 0xD10817, raisedEdge: 0x977E76, platter: 0xFFFFFF, alertMessage: 0x74574E),
        dark: .roles(dark: true, ground: 0x2A1C18, panel: 0x362520, card: 0x362520, raised: 0x48302A, bubble: 0x48302A, separator: 0x4B3933, outline: 0x7A5348, ink: 0xFFF0E9, ink2: 0xD9BCB0, ink3: 0x937C73, placeholder: 0x997E73, fill: 0x52413B, accentFill: 0xFFB49A, onAccent: 0x2A1C18, accentText: 0xFFB49A, accentOnFill: 0xFFB49A, link: 0xFFB49A, title: 0xFF8F6E, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFD7465, sheetGround: 0x362520, sheetCard: 0x48302A, sheetRaised: 0x5A433D, raisedEdge: 0x937C73, platter: 0x5A433D, alertMessage: 0xD9BCB0),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0xFF7F5C, alpha: 0x29 / 255.0), dark: LiftRGB(hex: 0xFFB49A, alpha: 0x21 / 255.0), size: 2, spacing: 22),
        mascot: ThemeMascot(asset: "JumpMomo", reaction: .squishHop, seat: .stand, ink: 0.14...0.95)
    )

    static let onigiri = ThemeTokens(
        id: .onigiri,
        identity: LiftRGB(hex: 0xE0717A),
        light: .roles(dark: false, ground: 0xF7F7F2, panel: 0xE9EEE4, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xE9EEE4, separator: 0xCCCDC8, outline: 0x1F2620, ink: 0x1F2620, ink2: 0x555E55, ink3: 0x828981, placeholder: 0x8C958C, fill: 0xEBEBE6, accentFill: 0xE0717A, onAccent: 0x1F2620, accentText: 0xA3303B, accentOnFill: 0xA3303B, link: 0xA3303B, title: 0xC64351, ok: 0x147A3A, warning: 0xA84D08, danger: 0xD70015, raisedEdge: 0x828981, platter: 0xFFFFFF, alertMessage: 0x555E55),
        dark: .roles(dark: true, ground: 0x161A17, panel: 0x1F2520, card: 0x1F2520, raised: 0x2B332C, bubble: 0x2B332C, separator: 0x333934, outline: 0x4D5A4F, ink: 0xF2F5EF, ink2: 0xB9C2B7, ink3: 0x787F77, placeholder: 0x7D857B, fill: 0x3B413C, accentFill: 0xF08890, onAccent: 0x161A17, accentText: 0xF59AA1, accentOnFill: 0xF59AA1, link: 0xF59AA1, title: 0xF0717C, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFE6859, sheetGround: 0x1F2520, sheetCard: 0x2B332C, sheetRaised: 0x3F4640, raisedEdge: 0x787F77, platter: 0x3F4640, alertMessage: 0xB9C2B7),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x2E3A31, alpha: 0x0F / 255.0), dark: LiftRGB(hex: 0xF08890, alpha: 0x1A / 255.0), size: 2, spacing: 24),
        mascot: ThemeMascot(asset: "JumpOnigiri", reaction: .squish, seat: .stand, ink: 0.16...0.95)
    )

    static let boba = ThemeTokens(
        id: .boba,
        identity: LiftRGB(hex: 0xC9A27E),
        light: .roles(dark: false, ground: 0xFBF4EE, panel: 0xF1E2D3, card: 0xFFFFFF, raised: 0xFFFFFF, bubble: 0xF1E2D3, separator: 0xD3CBC4, outline: 0x35261D, ink: 0x35261D, ink2: 0x6C5848, ink3: 0x907F72, placeholder: 0xA58F7D, fill: 0xEFE8E2, accentFill: 0xC9A27E, onAccent: 0x35261D, accentText: 0x7A4A26, accentOnFill: 0x7A4A26, link: 0x7A4A26, title: 0x996438, ok: 0x0D7637, warning: 0xA64B04, danger: 0xCC0F19, raisedEdge: 0x907F72, platter: 0xFFFFFF, alertMessage: 0x6C5848),
        dark: .roles(dark: true, ground: 0x1F1813, panel: 0x2A211A, card: 0x2A211A, raised: 0x3A2D23, bubble: 0x3A2D23, separator: 0x40362E, outline: 0x6A5242, ink: 0xFBF1E8, ink2: 0xD2C0B0, ink3: 0x8A7D71, placeholder: 0x908071, fill: 0x483F37, accentFill: 0xD8B48F, onAccent: 0x1F1813, accentText: 0xE2C29F, accentOnFill: 0xE2C29F, link: 0xE2C29F, title: 0xD49A66, ok: 0x5CC78C, warning: 0xFF9F0A, danger: 0xFD6758, sheetGround: 0x2A211A, sheetCard: 0x3A2D23, sheetRaised: 0x4D4137, raisedEdge: 0x8A7D71, platter: 0x4D4137, alertMessage: 0xD2C0B0),
        type: ThemeType(display: .mochiyPopOne, body: .mPlusRounded1c),
        shape: ThemeShape(bubbleRadius: 22, panelRadius: 26, outlineWidth: 2, bubble: .outline, send: .ringed),
        title: .sticker,
        background: ThemeBackground(kind: .dots, light: LiftRGB(hex: 0x35261D, alpha: 0x15 / 255.0), dark: LiftRGB(hex: 0xD8B48F, alpha: 0x1F / 255.0), size: 3, spacing: 26),
        mascot: ThemeMascot(asset: "JumpBoba", reaction: .strawBob, part: "JumpBobaStraw", seat: .stand, ink: 0.06...0.95)
    )
}

extension PosterStyle {
    static let yellow = LiftRGB(hex: 0xFFE100), red = LiftRGB(hex: 0xE60012), blue = LiftRGB(hex: 0x1F3FA8)
    static let black = LiftRGB(hex: 0x000000), white = LiftRGB(hex: 0xFFFFFF)
    /// Red TEXT on yellow: #B00010 (5.61); #E60012 would be 3.66.
    static let textRed = LiftRGB(hex: 0xB00010)

    /// The coconut can (pm mock v4). Every text pair is ≥4.5:1 (ThemeContrastTests).
    static let can = PosterStyle(
        font: .notoSansSCBlack,
        frame: yellow, frameWidth: 2.75,
        title: PosterInk(fill: yellow, ink: black), titleMax: 30, titleMin: 20,
        providerCell: PosterInk(fill: red, ink: white), captionCell: PosterInk(fill: white, ink: blue),
        dateCell: PosterInk(fill: blue, ink: yellow),
        panels: [
            PanelStyle(fill: blue, ink: white, ink2: LiftRGB(hex: 0xDCE3F7), link: white, lead: yellow, leadOutline: black,
                       number: yellow, finePrint: PosterInk(fill: yellow, ink: black)),
            PanelStyle(fill: white, ink: LiftRGB(hex: 0x14181F), ink2: LiftRGB(hex: 0x4A5060), link: LiftRGB(hex: 0x1D4ED8),
                       lead: blue, leadOutline: nil, number: red, finePrint: PosterInk(fill: red, ink: white)),
        ],
        numberScale: 1.45, leadScale: 1.45,
        userSticker: StickerStyle(fill: red, ink: white, shadow: yellow, tilt: -1.2, shadowSize: 4),
        leftColumn: PosterInk(fill: black, ink: yellow), rightColumn: PosterInk(fill: blue, ink: white), columnWidth: 20,
        stamp: PosterInk(fill: yellow, ink: textRed), stampTilt: -12,
        hero: PosterInk(fill: blue, ink: yellow), heroOutline: black, heroShadow: red,
        faceProvider: PosterInk(fill: red, ink: white), faceCaption: PosterInk(fill: yellow, ink: textRed),
        faceGround: [blue, LiftRGB(hex: 0x2448B8)],
        composerGround: red, control: PosterInk(fill: yellow, ink: black),
        // The pin-up (pinup.png): made by the maintainer with Grok Imagine, cut out by pm; ships in 1.2.0 (pm themes-1.1.md:455).
        art: "ThemePosterPinup", artPeek: "ThemePosterPinupPeek",
        // established by: the app talks to the providers directly; there is no teemoon host in the request path.
        sideLine: "there is no teemoon server",
        faceClaims: [
            // established by: no sign-in anywhere in the app, and no analytics or crash-reporting SDK.
            PosterClaim(text: "no account · no analytics", ink: PosterInk(fill: white, ink: blue)),
            // established by: chat history is the on-device SwiftData store; nothing syncs it off the phone.
            PosterClaim(text: "chats are saved on this phone", ink: PosterInk(fill: blue, ink: yellow)),
        ],
        stampWord: "sealed",
        // android Themes.kt's coconut blocks (feat/120-theme-axes 5530e0b7): kit data, not drawn on iOS
        headings: [BannerInk(fill: yellow, ink: textRed), BannerInk(fill: white, ink: blue, frame: blue)],
        sections: [BannerInk(fill: yellow, ink: textRed), BannerInk(fill: white, ink: blue, frame: blue)],
        markerNumber: PosterInk(fill: red, ink: white), code: PosterInk(fill: yellow, ink: black), quoteBar: red,
        groundLight: GroundInks(marker: LiftRGB(hex: 0x857501), lead: textRed), groundDark: GroundInks(marker: yellow, lead: yellow))
}
#endif
