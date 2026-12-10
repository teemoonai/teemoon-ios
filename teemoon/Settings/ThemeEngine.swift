//
//  ThemeEngine.swift
//  teemoon
//
//  The 1.2.0 theme engine, ported from android ThemeEngine.kt / ThemeDecor.kt at a72975c9 (the maintainer, pm 2026-11-29: "Lets
//  include themes in 1.2"). A theme is the unit of the whole look: colour (ThemeTokens), type, shape, the title style, a
//  procedural background and a mascot. Plain data and policy; the views that draw them live in ThemeDecorViews.swift.
//

import CoreGraphics
import CoreText
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The stored id (`appTheme`) and the theme's name on its card. The names are the maintainer's WORDING GO (pm
/// features/themes-1.1.md, 2026-11-29, "Yes, as written"), and the round-2 cute themes' (WORDING GO 2026-12-01,
/// themes-1.1.md:476); ApprovedThemeWording120Tests pins them. Case order is the cards'.
enum ThemeID: String, CaseIterable, Sendable {
    #if TEEMOON_HIDDEN_THEMES
    case teemoon, blue, mono, coconutCan, mochi, napCat, cloudSheep
    case littleBao, momo, pond, slowSloth, axolotl, shiba, onigiri, boba
    #else
    case teemoon, mochi, napCat, pond, slowSloth, axolotl, shiba
    #endif

    var label: String {
        switch self {
        case .teemoon: "teemoon"
        #if TEEMOON_HIDDEN_THEMES
        case .blue: "blue"
        case .mono: "mono"
        case .coconutCan: "coconut can"
        #endif
        case .mochi: "mochi"
        case .napCat: "nap cat"
        #if TEEMOON_HIDDEN_THEMES
        case .cloudSheep: "cloud sheep"
        case .littleBao: "little bao"
        case .momo: "momo"
        #endif
        case .pond: "pond"
        case .slowSloth: "slow sloth"
        case .axolotl: "axolotl"
        case .shiba: "shiba"
        #if TEEMOON_HIDDEN_THEMES
        case .onigiri: "onigiri"
        case .boba: "boba"
        #endif
        }
    }

    /// What the store build shows (the maintainer, pm themes-1.1.md:504). The rest compile only with TEEMOON_HIDDEN_THEMES.
    static let shown: [ThemeID] = [.teemoon, .mochi, .napCat, .pond, .slowSloth, .axolotl, .shiba]

    /// A theme this build defines, else a hidden or removed id's shown theme (ThemeMigration.hidden), case-insensitive.
    static func from(_ stored: String?, defined: [ThemeID] = allCases) -> ThemeID? {
        guard let stored else { return nil }
        if let id = defined.first(where: { $0.rawValue.caseInsensitiveCompare(stored) == .orderedSame }) { return id }
        return ThemeMigration.hidden.first { $0.key.caseInsensitiveCompare(stored) == .orderedSame }?.value
    }
}

/// The theme page's words (same go as the names). "theme" is the appearance row and the page's title; it replaces "color".
enum ThemeCopy {
    static let theme = "theme"
    // WORDING GO 2026-12-01 (pm features/themes-1.1.md, "Yes, as written"): the appearance grid's words.
    /// VoiceOver's label for a theme in the grid; "selected" is the system's own, from `.isSelected`.
    static func a11y(_ themeName: String) -> String { "\(themeName) theme" }
    /// The grid's preview chat: the user's turn and the reply.
    static let previewAsk = "what's the moon doing tonight?"
    static let previewReply = "a waxing crescent, about a third lit. it sets a little before midnight."
}

/// The bubble: filled, or filled with the theme's `outline` round it (the cute themes).
enum BubbleStyle: Sendable { case fill, outline }
/// The send: the accent disc, or the disc with the outline's ring.
enum SendShape: Sendable { case disc, ringed }
/// The display title: plain lettering, or a sticker (a white stroke under the fill, and a soft shadow).
enum TitleStyle: Sendable { case plain, sticker }

/// Corners, the outline and the two shaped controls. The default's values are today's (bubble 24, composer 30).
struct ThemeShape: Equatable, Sendable {
    var bubbleRadius: CGFloat = 24
    var panelRadius: CGFloat = 30
    var outlineWidth: CGFloat = 0
    var bubble: BubbleStyle = .fill
    var send: SendShape = .disc
}

/// A bundled OFL font (teemoon/Fonts), registered in code at launch on iOS and macOS: never through Info.plist UIAppFonts,
/// which the Mac ignores (InfoPlistParityTests). Its PostScript name is what UIFont looks up.
enum ThemeFont: String, Sendable {
    case mochiyPopOne = "MochiyPopOne-Regular"
    case mPlusRounded1c = "RoundedMplus1c-Regular"
    #if TEEMOON_HIDDEN_THEMES
    /// The coconut can's (teemoon/HiddenThemes: not in the store build).
    case archivoBlack = "ArchivoBlack-Regular"
    /// The coconut can's poster face (Latin subset).
    case notoSansSCBlack = "NotoSansSC-Black"
    #endif

    /// The file's weight class (OS/2 usWeightClass): what the kit's `typography.block.weight` says.
    var weight: Int {
        #if TEEMOON_HIDDEN_THEMES
        if self == .notoSansSCBlack { return 900 }
        #endif
        return 400
    }

    /// Scales with Dynamic Type through UIFontMetrics. A script the file lacks (the Latin subsets name only Latin; the
    /// coconut can's Han word-art) falls back to the system font through CoreText's cascade.
    func font(size: CGFloat, relativeTo style: Font.TextStyle) -> Font { .custom(rawValue, size: size, relativeTo: style) }

    /// Registers every bundled .ttf for this process; call once, first thing at launch. Returns the files that failed.
    @discardableResult
    static func registerBundled(in bundle: Bundle = .main) -> [URL] {
        let urls = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        var failed: [URL] = []
        for url in urls where !CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) {
            failed.append(url)
        }
        return failed
    }

    #if canImport(UIKit)
    /// The same font for a UIKit text view, scaled by UIFontMetrics; nil if the file did not register.
    func uiFont(size: CGFloat, relativeTo style: UIFont.TextStyle) -> UIFont? {
        UIFont(name: rawValue, size: size).map { UIFontMetrics(forTextStyle: style).scaledFont(for: $0) }
    }
    #endif
}

/// The fonts: nil is the system font.
struct ThemeType: Equatable, Sendable {
    var display: ThemeFont? = nil
    var body: ThemeFont? = nil

    /// The body font the app draws in: the theme's stands in for the standard design at the standard width; a design or
    /// a width the user picked wins (android TeemoonTheme at a72975c9).
    func body(design: AppFontDesign, width: AppFontWidth) -> ThemeFont? {
        design == .standard && width == .standard ? body : nil
    }
}

/// The backgrounds: procedural patterns drawn from these params, never an image file; or `art`, one vector element (the
/// coconut can's palm) at the chat's bottom right, tinted with the pattern colour.
enum PatternKind: Sendable { case dots, stripes, tiles, glow, scanlines, art }

/// A background pattern: `light` / `dark` carry the colour and its opacity; `size` is a dot's radius or a line's width,
/// `spacing` the period. `art`: the asset, drawn `size` wide at its own aspect, `spacing` in from the right and bottom.
struct ThemeBackground: Equatable, Sendable {
    let kind: PatternKind
    let light: LiftRGB
    let dark: LiftRGB
    let size: CGFloat
    let spacing: CGFloat
    var art: String? = nil
    /// `art` placed in proportion to the screen instead of `size` / `spacing`, when given.
    var place: ArtPlace? = nil

    func colour(dark: Bool) -> LiftRGB { dark ? self.dark : light }
}

/// A background element sized to the screen as a mock draws it (android ArtPlace): `width` of the screen's width,
/// overhanging the right edge by `overhang` of its own width, its bottom `bottom` of the screen's height up; never taller
/// than `maxHeight` of the screen (a short or landscape screen keeps the aspect and shrinks it).
struct ArtPlace: Equatable, Sendable {
    let width: CGFloat, overhang: CGFloat, bottom: CGFloat, maxHeight: CGFloat

    /// Where an element of `aspect` (height / width) goes on a `root`-sized screen, in root coordinates.
    func rect(in root: CGSize, aspect: CGFloat) -> CGRect {
        let w = min(root.width * width, root.height * maxHeight / aspect), h = w * aspect
        let right = root.width + w * overhang, bottomY = root.height * (1 - bottom)
        return CGRect(x: right - w, y: bottomY - h, width: w, height: h)
    }

    /// How far up a mark (top `markTop`, height `mark`) moves so its bottom stands `gap` above the element; 0 when clear.
    func lift(in root: CGSize, aspect: CGFloat, markTop: CGFloat, mark: CGFloat, gap: CGFloat) -> CGFloat {
        max(0, markTop + mark + gap - rect(in: root, aspect: aspect).minY)
    }
}

/// How a character sits on the composer (the maintainer via pm 2026-12-02: "animals peek, objects whole"; kit character.seat): a
/// creature peeks `MascotPlacement.peek` of itself over the panel's top edge, the rest BEHIND the panel (never clipped);
/// an object stands whole on the edge.
enum CharacterSeat: String, Sendable { case peek, stand }

/// A mascot: a vector asset, its size over the composer (one size everywhere, the empty chat's too), and its tap reaction. The mascot is the
/// theme's jump character (JumpCharacter.swift); a theme without one keeps the plain jump button.
struct ThemeMascot: Equatable, Sendable {
    let asset: String
    let reaction: JumpReaction
    /// The size on every chat, empty or not; never a second, larger size (pm 2026-12-05).
    var peek: CGFloat = 62
    /// Drawn over it in the same frame, posed by the reaction's part values (the coconut's splash).
    var part: String? = nil
    /// Peek (a creature) or stand (an object): every character names its own.
    let seat: CharacterSeat
    /// Where the drawing's ink starts and ends down its art box (0 top, 1 bottom): its dark outline, not the soft shadow
    /// (CharacterInkRowsTests measures every asset). A peeker hides a share of THIS, never of the box.
    var ink: ClosedRange<CGFloat> = 0...1
    /// The share of a peeker's drawing behind the panel; nil is the kit's 1 − `MascotPlacement.peek`.
    var hides: CGFloat? = nil
    /// A soft copy of the ink's disc behind it, in dark only (the moon's). Never a ring halo, never in light.
    var glow: MascotGlow? = nil

    /// A character that is no mascot (android ThemeCharacter without MascotSlots): an object at its own 40 pt, never on
    /// the theme's card.
    static func object(_ asset: String, _ reaction: JumpReaction, part: String? = nil,
                       ink: ClosedRange<CGFloat> = 0...1) -> ThemeMascot {
        ThemeMascot(asset: asset, reaction: reaction, peek: objectSize, part: part, seat: .stand, ink: ink)
    }

    /// A character's size when it is no mascot; a mascot's `peek` stands in for it.
    static let objectSize: CGFloat = 40
}

/// A dark-mode glow: the ink's disc (its `ink` span, centred) filled `color`, blurred `blur` × size, at `opacity`.
struct MascotGlow: Equatable, Sendable {
    let color: LiftRGB
    let blur: CGFloat
    let opacity: Double

    /// The B3 moon's (pm 2026-12-03, moon-b3.svg): #eef0f2, blur 1.5 of its 32, 0.32.
    static let moon = MascotGlow(color: LiftRGB(hex: 0xEEF0F2), blur: 1.5 / 32, opacity: 0.32)
}

// MARK: - the tint → theme migration

/// The tints retire in 1.2.0 (pm DECISION 2026-11-29). A UserDefaults key only (`appTheme`): no SwiftData. Both tables
/// are explicit and land on a shown theme with no chains (android ThemeMigration); never drop a row, a saved id must keep
/// reading. The stored value is read through them, never rewritten, so a theme that comes back brings its users with it.
enum ThemeMigration {
    /// The kit's `migrationAchromaticChroma` (DesignTokensKitTests emits it).
    static let achromatic = 0.04

    /// Hidden and removed theme ids (plain strings: they are not cases in the store build) → the theme they read as.
    static let hidden: [String: ThemeID] = [
        "blue": .teemoon, "mono": .teemoon, "coconutCan": .teemoon, "littleBao": .teemoon,
        "onigiri": .teemoon, "boba": .teemoon, "momo": .mochi,
        "cloudSheep": .teemoon,   // hidden 2026-12-03 (pm)
        "butterTin": .teemoon,   // removed 2026-12-01 (pm themes-1.1.md:492)
    ]

    /// Every 1.1.x tint → its theme (pm/release 2026-12-02; android ThemeMigration.tints).
    static let tints: [AppTintColor: ThemeID] = [
        .yellow: .teemoon, .blue: .teemoon, .teal: .teemoon, .mint: .teemoon, .gray: .teemoon, .indigo: .teemoon,
        .orange: .teemoon, .brown: .teemoon, .monochrome: .teemoon,
        .pink: .mochi, .red: .mochi, .green: .napCat, .purple: .teemoon,
    ]

    static func of(_ tint: AppTintColor) -> ThemeID { tints[tint] ?? .teemoon }
}

/// OKLCH (Björn Ottosson's OKLab, polar): the trust-hue tests and CapsuleInk's lightness-only solve.
enum Oklch {
    struct Lch { let l: Double; let c: Double; let h: Double }

    static func of(_ rgb: LiftRGB) -> Lch {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, b) = (lin(rgb.r), lin(rgb.g), lin(rgb.b))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let ll = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return Lch(l: ll, c: hypot(a, bb), h: (atan2(bb, a) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
    }

    /// The 8-bit sRGB colour at `l`, `c`, `h` (degrees). Where sRGB can't hold `c` the chroma comes down, never the hue.
    static func color(l: Double, c: Double, h: Double) -> LiftRGB {
        let hr = h * .pi / 180
        func rgb(_ cc: Double) -> [Double] {
            let a = cc * cos(hr), b = cc * sin(hr)
            func cube(_ x: Double) -> Double { x * x * x }
            let l1 = cube(l + 0.3963377774 * a + 0.2158037573 * b)
            let m1 = cube(l - 0.1055613458 * a - 0.0638541728 * b)
            let s1 = cube(l - 0.0894841775 * a - 1.2914855480 * b)
            return [4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1,
                    -1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1,
                    -0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1]
        }
        func inGamut(_ v: [Double]) -> Bool { v.allSatisfy { $0 >= -1e-6 && $0 <= 1 + 1e-6 } }
        var lin = rgb(c)
        if !inGamut(lin) {
            var lo = 0.0, hi = c
            for _ in 0..<40 { let mid = (lo + hi) / 2; if inGamut(rgb(mid)) { lo = mid } else { hi = mid } }
            lin = rgb(lo)
        }
        func enc(_ v: Double) -> UInt32 {
            let x = min(max(v, 0), 1)
            let e = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
            return UInt32(min(max((e * 255).rounded(.toNearestOrEven), 0), 255))
        }
        return LiftRGB(hex: enc(lin[0]) << 16 | enc(lin[1]) << 8 | enc(lin[2]))
    }
}

// MARK: - the title

/// Where a title stands. Only the chat's own title takes word-art (the maintainer, pm 2026-11-29: "Add word-art title").
enum TitlePlace: Sendable { case chat, settings, appearance, chatsList, trust, page }

/// Word-art (the coconut can's chat title): each character takes the next colour of the cycle — red, yellow, blue, white
/// — and a space takes none, so the cycle runs on through the words.
enum WordArt {
    struct Run: Equatable { let character: Character; let colour: LiftRGB? }

    static func cycle(_ theme: ThemeTokens, dark: Bool, place: TitlePlace) -> [LiftRGB] {
        // a poster's title is one colour, black on its banner (the maintainer: "Its not a rainbow effect")
        place == .chat && theme.poster == nil ? theme.tokens(dark: dark).titleCycle : []
    }

    static func colours(_ text: String, cycle: [LiftRGB]) -> [Run] {
        var i = 0
        return text.map { ch in
            if ch.isWhitespace || cycle.isEmpty { return Run(character: ch, colour: nil) }
            defer { i += 1 }
            return Run(character: ch, colour: cycle[i % cycle.count])
        }
    }
}

/// The sticker's white stroke: 5 pt centred on the outline (pm's cute themes: "white stroke ~5px under the fill").
enum StickerTitle {
    static let stroke: CGFloat = 5
    static let drop: CGFloat = 1.5
    static let shadowOpacity = 0.22
    /// Dark's edge: thin, in the ground's own colour, no shadow. Never dark's white 5 pt edge: it fills the gaps between
    /// glyphs and the title reads as a glow (StickerTitleTests).
    static let darkStroke: CGFloat = 1.5
    /// Every display title shrinks to this before it truncates.
    static let minScale: CGFloat = 0.75

    struct Edge: Equatable {
        let stroke: CGFloat
        /// The ground's colour; false: white.
        let groundColoured: Bool
        let shadowOpacity: Double
    }

    static func edge(dark: Bool) -> Edge {
        dark ? Edge(stroke: darkStroke, groundColoured: true, shadowOpacity: 0)
             : Edge(stroke: stroke, groundColoured: false, shadowOpacity: shadowOpacity)
    }
}

// MARK: - decoration

/// Trust screens (the trust ladder, the incident sheet, the send gate and the E2EE asks) take the theme's colours but
/// NEVER its mascot or its pattern (themes-1.1.md guardrail 8): nothing decorative on one, or while one is up over the chat.
enum ThemeDecor {
    static func allowed(onTrustSurface: Bool, trustPresented: Bool) -> Bool { !onTrustSurface && !trustPresented }
    /// The coconut can's rim round an accent fill.
    static let rimWidth: CGFloat = 2
}

/// Where the character goes: at the panel's right, by its seat (a stander's foot on the top edge, a peeker's `peek` of
/// it above the edge), one size on an empty chat and in a chat. A short window shrinks it, never under `minimum`, never
/// away; neither the keyboard nor the first send resizes it.
enum MascotPlacement {
    /// How much of a peeker's drawing shows over the panel's top edge (kit rules.mascot.peekFraction); a stander shows all.
    static let peek: CGFloat = 0.78
    static let minBand: CGFloat = 200
    /// From the panel's right edge to the mascot's.
    static let end: CGFloat = 12

    static func size(_ m: ThemeMascot) -> CGFloat { m.peek }
    static func reserve(_ size: CGFloat, _ m: ThemeMascot) -> CGFloat { JumpCharacterGeometry.visible(size, m) }
    /// `band` (in `fit`): the window's height less the bars, the keyboard, the title block and the composer.
    /// The mascot is the jump button and the theme switcher: never smaller than a tap target.
    static let minimum: CGFloat = 44
    /// Full size while the band leaves `minBand` under its strip; else the size that does, never under `minimum` (a
    /// character smaller by nature keeps its own size).
    static func fit(band: CGFloat, size: CGFloat) -> CGFloat {
        max(min(minimum, size), min(size, band - minBand))
    }

    /// The composer inset's padding (16 above the panel, 8 below) and the chat's title block.
    static let composerPadding: CGFloat = 24
    static let titleBlock: CGFloat = 60

    /// The mascot's size on the chat, or nil: no mascot, or a trust screen up. `chat` is the chat's height at rest (the
    /// keyboard down: ChatRestHeight) WITH the composer's inset, and `composer` the panel's without the strip, so neither
    /// the keyboard nor the strip the answer adds feeds back into it. Never pass a keyboard-up height here.
    static func shown(_ mascot: ThemeMascot?, trustPresented: Bool, chat: CGFloat, composer: CGFloat) -> CGFloat? {
        guard let mascot, !trustPresented else { return nil }
        return fit(band: chat - composer - composerPadding - titleBlock, size: size(mascot))
    }

    /// The transcript's end over the panel's top edge (pm 2026-12-03): the character's drawing above the edge plus
    /// `endClear`, or `endBare` with none. The inset holds `insetTop`, the strip, and the last row's `rowEnd` under it.
    static let endClear: CGFloat = 12
    static let endBare: CGFloat = 16
    static let insetTop: CGFloat = 16
    static let rowEnd: CGFloat = 16
    /// How far the transcript's end may run into the composer's inset (ChatFadeBand.endTrim).
    static func endTrim(_ size: CGFloat?, _ m: ThemeMascot?) -> CGFloat {
        guard let size, let m else { return insetTop + rowEnd - endBare }
        let drawn = JumpCharacterGeometry.visible(size, m) - m.ink.lowerBound * size
        return insetTop + reserve(size, m) + rowEnd - (drawn + endClear)
    }
}

/// The chat's height at rest, the keyboard down: what MascotPlacement.shown reads. Read from the chat's top on screen
/// to the window's safe bottom, which no keyboard moves; never from keyboard notifications (on the device the safe
/// area moved before keyboardWillShow landed, and the character still shrank).
struct ChatRestHeight: Equatable {
    private(set) var height: CGFloat = 0
    /// `frame`: the chat on screen; `safeBottom`: the window's height less its own bottom safe area (nil: no window).
    mutating func measured(_ frame: CGRect, safeBottom: CGFloat?) {
        height = max(frame.height, (safeBottom ?? 0) - frame.minY)
    }
}

/// The idle's bob, the first version's, at all times: up to 2×`bob` above the edge and back over `period` seconds
/// (JumpCharacterMotion.bob).
enum MascotMotion {
    static let bob: CGFloat = 3
    static let period: Double = 2.4
}

/// How many trust screens are up (android TrustPresence): while one is, the chat behind it draws no mascot or pattern.
@Observable final class TrustPresence: @unchecked Sendable {
    var count = 0
}

extension EnvironmentValues {
    /// True inside a trust screen: no mascot, no pattern, no word-art.
    @Entry var onTrustSurface = false
    @Entry var trustPresence = TrustPresence.shared
    /// The theme's body font where it applies (ThemeType.body(design:width:)), for the UIKit composer; nil: the system's.
    @Entry var themeBodyFont: ThemeFont? = nil
    /// The chat's own copy of "a trust screen is up over it" (ChatView.trustPresented): its UIKit transcript, the poster
    /// face's figure and the banner's peek read it.
    @Entry var chatDecorHidden = false
}

extension TrustPresence {
    /// One per app: trust screens are sheets, and a sheet must reach the chat it covers.
    static let shared = TrustPresence()
}

/// Marks a trust screen while it is shown: nothing decorative inside it, and none round it; teemoon's motion inside it.
struct TrustSurfaceMark: ViewModifier {
    @Environment(\.trustPresence) private var presence

    func body(content: Content) -> some View {
        content
            .modifier(ThemeMotionScope())
            .environment(\.onTrustSurface, true)
            .onAppear { presence.count += 1 }
            .onDisappear { presence.count = max(0, presence.count - 1) }
    }
}

extension View {
    func trustSurface() -> some View { modifier(TrustSurfaceMark()) }
}
