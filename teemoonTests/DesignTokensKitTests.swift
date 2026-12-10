//
//  DesignTokensKitTests.swift
//  teemoonTests
//
//  conformance/design/tokens.json (docs/DESIGN_SYSTEM.md): every theme's every role, light and dark, plus its type,
//  shape, title, background and mascot, written from Themes.all by `make conformance` (ConformanceEmitTests). Android
//  vendors it byte-identical and pins its sha256. Here: the committed bytes are what Themes.all writes, every value read
//  back equals Swift's, every ColorTokens property is a role, the kit's own contrast pairs hold on the JSON alone, and
//  the stamp (kitVersion + sha256) moves only together.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

/// A JSON value with sorted, stable output (ConformanceEncoder's options).
indirect enum DesignJSON: Encodable, Equatable {
    case string(String), number(Double), bool(Bool), null, array([DesignJSON]), object([String: DesignJSON])

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

enum DesignTokensKit {
    static let fixtureClass = "designtokens"
    static var kitVersion: String { ConformanceVectors.kitVersion(for: fixtureClass) }
    /// The committed kit's sha256. A change to tokens.json moves this and `kitVersionByClass["designtokens"]` together.
    static let sha256 = "8cb8eb0213ffb990e3bed556240dffd3ee741573de5ff167731de6f7c84a990b"
    static let path = "design/tokens.json"

    struct Role {
        let name: String
        let android: String
        let tier: String
        let about: String
        let token: KeyPath<ColorTokens, LiftRGB>
    }

    /// Every opaque-or-translucent role, in ColorTokens order. `onAccent` is the resolved ink on the accent fill.
    static let roles: [Role] = [
        Role(name: "ground", android: "ground", tier: "surface", about: "The chat's and a grouped page's ground; everything else floats on it.", token: \.ground),
        Role(name: "surface", android: "LightStyle.surface (dark: card)", tier: "surface", about: "The floating controls: the composer, header capsules, search.", token: \.surface),
        Role(name: "card", android: "card", tier: "surface", about: "A group of rows (settings, the chats list, trust evidence).", token: \.card),
        Role(name: "raised", android: "raised", tier: "surface", about: "The lightest rung: a sheet's card in dark, white in light.", token: \.raised),
        Role(name: "secondaryBackground", android: "panel", tier: "surface", about: "The second background: the composer panel, chips, the user's bubble in light.", token: \.secondaryBackground),
        Role(name: "fill", android: "fill", tier: "surface", about: "The quiet fill: chips, the sources chip. Translucent in some dark sets: measure it over secondaryBackground.", token: \.fill),
        Role(name: "separator", android: "separator", tier: "line", about: "Hairlines between rows and around dark panels.", token: \.separator),
        Role(name: "ink", android: "ink", tier: "text", about: "Body text and row icons (row icons are always ink).", token: \.ink),
        Role(name: "ink2", android: "ink2", tier: "text", about: "Secondary text, captions; still 4.5:1.", token: \.ink2),
        Role(name: "ink3", android: "ink3", tier: "glyph", about: "Chevrons, disabled glyphs, the seam rule. A glyph tier at 3:1: never text.", token: \.ink3),
        Role(name: "placeholder", android: "placeholder", tier: "hint", about: "The composer's placeholder: a hint at ~3.1:1 (3.0-3.3) on what the composer draws, dimmer than ink2, ink2's OKLCH hue and chroma. Light: on the bare surface. iOS glass: iOS keeps its Liquid Glass dark composer, so iOS's dark values are solved on the drawn glass (about #353536 over the theme's ground), not on Android's opaque panel.", token: \.placeholder),
        Role(name: "hairline", android: "LightStyle.hairline (dark: separator)", tier: "line", about: "The 0.5 pt edge every light control uses.", token: \.hairline),
        Role(name: "hairlineStrong", android: "LightStyle.hairlineStrong (dark: separator)", tier: "line", about: "A selected chip's or choice's edge.", token: \.hairlineStrong),
        Role(name: "chipSelectedFill", android: "LightStyle.chipSelectedFill (dark: raised)", tier: "surface", about: "A selected chip's faint fill.", token: \.chipSelectedFill),
        Role(name: "bubbleFill", android: "bubble", tier: "surface", about: "The user's turn, the only bubble.", token: \.bubbleFill),
        Role(name: "bubbleEdge", android: "LightStyle.bubbleEdge", tier: "line", about: "The bubble's edge (transparent in 1.2.0; the outlined themes draw `outline` instead).", token: \.bubbleEdge),
        Role(name: "panelEdge", android: "LightStyle.panelEdge (dark: separator)", tier: "line", about: "The developer card's 1 pt edge on the ground.", token: \.panelEdge),
        Role(name: "ok", android: "ok", tier: "trust", about: "Verified. Trust hue fixed across themes; only its lightness is re-solved.", token: \.ok),
        Role(name: "warning", android: "warning", tier: "trust", about: "The warning, trust or not. Hue fixed across themes.", token: \.warning),
        Role(name: "red", android: "danger", tier: "trust", about: "Failure and destructive actions. Hue fixed across themes.", token: \.red),
        Role(name: "accentFill", android: "accentFill", tier: "accent", about: "What a fill takes: the send, primary pills, toggles on, \"choose where\".", token: \.accentFill),
        Role(name: "accentText", android: "accentText", tier: "text", about: "The accent as text: text actions; the window tint.", token: \.accentText),
        Role(name: "accentOnFill", android: "accentOnFill", tier: "text", about: "The accent as text on secondaryBackground, bubbleFill and fill. accent as text on neutral fills; never on accentFill (use onAccent)", token: \.accentOnFill),
        Role(name: "onAccent", android: "onAccent", tier: "text", about: "The ink on accentFill: the theme's own, else white where it reads 4.5:1, else black.", token: \.onAccent),
        Role(name: "sendIdle", android: "LightStyle.sendIdle", tier: "surface", about: "The send's disc with nothing to send.", token: \.sendIdle),
        Role(name: "sendIdleGlyph", android: "LightStyle.sendIdleGlyph", tier: "glyph", about: "The idle send's arrow.", token: \.sendIdleGlyph),
        Role(name: "stopFill", android: "LightStyle.stopFill", tier: "surface", about: "The stop button's disc while a reply streams. Light: the ink. Dark: an alias of the theme's `fill` ($alias).", token: \.stopFill),
        Role(name: "stopGlyph", android: "LightStyle.stopGlyph", tier: "glyph", about: "The stop button's square.", token: \.stopGlyph),
        Role(name: "outline", android: "outline", tier: "line", about: "The outlined themes' stroke (bubble, composer, ringed send) and the mascot's ink.", token: \.outline),
        Role(name: "link", android: "link", tier: "text", about: "Links, always underlined.", token: \.link),
        Role(name: "title", android: "title", tier: "text", about: "The display title's colour.", token: \.title),
        Role(name: "sheetGround", android: "sheetGround", tier: "surface", about: "Dark sheet ladder, bottom rung. iOS sheets keep system chrome; measured so our text on them holds.", token: \.sheetGround),
        Role(name: "sheetCard", android: "sheetCard", tier: "surface", about: "Dark sheet ladder, a sheet's card.", token: \.sheetCard),
        Role(name: "sheetRaised", android: "sheetRaised", tier: "surface", about: "Dark sheet ladder, top rung.", token: \.sheetRaised),
        Role(name: "raisedEdge", android: "raisedEdge", tier: "glyph", about: "A raised disc's 3:1 edge on the ground.", token: \.raisedEdge),
        Role(name: "platter", android: "platter", tier: "surface", about: "A segmented control's selected segment.", token: \.platter),
        Role(name: "alertMessage", android: "alertMessage", tier: "text", about: "An alert's message (measured over sheetCard; iOS alerts are system chrome).", token: \.alertMessage),
    ]

    /// ColorTokens roles the committed kit does not carry yet (android DesignTokensKitTest's pending-kit). Empty since 0.2.0.
    static let pendingKit: Set<String> = []

    /// Themes the committed kit does not carry yet. Empty since 0.2.0: all of Themes.all is in the kit.
    static let pendingThemes: Set<ThemeID> = []

    /// The dark sheet ladder: dark-only. A light record carries null for these (pm 2026-12-01).
    static let darkOnly: Set<String> = ["sheetGround", "sheetCard", "sheetRaised"]

    /// The themes the kit writes, in `Themes.all`'s order.
    static var themes: [ThemeTokens] { Themes.all.filter { !pendingThemes.contains($0.id) } }

    /// The two roles a theme may leave out: no rim, no word-art.
    static let optionalRoles: [(name: String, android: String, about: String)] = [
        ("rim", "rim", "A 2 pt ring round every accent fill (the coconut can). Absent: none."),
        ("titleCycle", "titleCycle", "Word-art: the chat title's characters cycle these, spaces skipped, keys 1, 2, … in order. Absent: the one `title`."),
    ]

    // MARK: building

    static func colour(_ c: LiftRGB) -> DesignJSON {
        .object(["$type": .string("color"), "$value": .string(String(format: "#%06X", c.hex & 0xFFFFFF)), "alpha": .number(c.alpha)])
    }

    static func colours(_ c: ColorTokens, dark: Bool) -> DesignJSON {
        var o: [String: DesignJSON] = [:]
        for r in roles { o[r.name] = !dark && darkOnly.contains(r.name) ? .null : colour(c[keyPath: r.token]) }
        // Dark's stop disc is the theme's fill (pm 2026-11-30): written as an alias so android maps one to the other.
        if dark, case .object(var stop) = colour(c.stopFill) { stop["$alias"] = .string("fill"); o["stopFill"] = .object(stop) }
        if let rim = c.rim { o["rim"] = colour(rim) }
        if !c.titleCycle.isEmpty {
            o["titleCycle"] = .object(Dictionary(uniqueKeysWithValues: c.titleCycle.enumerated().map { ("\($0.offset + 1)", colour($0.element)) }))
        }
        return .object(o)
    }

    static func font(_ f: ThemeFont?) -> DesignJSON {
        guard let f else { return .null }
        return .object(["id": .string("\(f)"), "postScriptName": .string(f.rawValue)])
    }

    /// The title axis: a poster's banner, else the sticker or plain lettering (a palette `titleCycle` is word-art on a
    /// plain title).
    static func titleStyle(_ t: ThemeTokens) -> String {
        if t.poster != nil { return "banner" }
        return t.title == .sticker ? "sticker" : "plain"
    }

    /// The reply axis iOS draws: a poster sets the lead line and the enlarged numbers.
    static func replies(_ t: ThemeTokens) -> [String] { t.poster == nil ? [] : ["lead", "numbers"] }

    static func ink(_ i: PosterInk) -> DesignJSON { .object(["fill": colour(i.fill), "ink": colour(i.ink)]) }

    static func banner(_ b: BannerInk) -> DesignJSON {
        .object(["fill": colour(b.fill), "ink": colour(b.ink), "frame": b.frame.map(colour) ?? .null])
    }

    /// A poster's own block inks (android BlockInks); a theme without a poster writes null and derives them
    /// (rules.blocksDerived, `derivedBlocks`).
    static func blocks(_ t: ThemeTokens, dark: Bool) -> DesignJSON {
        guard let p = t.poster else { return .null }
        let g = p.ground(dark: dark)
        return .object([
            "frame": colour(p.frame), "outline": colour(p.heroOutline),
            "title": ink(p.title), "providerCell": ink(p.providerCell), "captionCell": ink(p.captionCell), "dateCell": ink(p.dateCell),
            "stamp": ink(p.stamp),
            "panels": .array(p.panels.map { panel in
                .object(["fill": colour(panel.fill), "ink": colour(panel.ink), "ink2": colour(panel.ink2), "link": colour(panel.link),
                         "lead": colour(panel.lead), "leadOutline": panel.leadOutline.map(colour) ?? .null,
                         "number": colour(panel.number), "finePrint": ink(panel.finePrint)])
            }),
            "sticker": ink(PosterInk(fill: p.userSticker.fill, ink: p.userSticker.ink)), "stickerShadow": colour(p.userSticker.shadow),
            "leftColumn": ink(p.leftColumn), "rightColumn": ink(p.rightColumn),
            "hero": ink(p.hero), "heroShadow": colour(p.heroShadow),
            "faceProvider": ink(p.faceProvider), "faceCaption": ink(p.faceCaption), "faceGround": .array(p.faceGround.map(colour)),
            "faceClaims": .array(p.faceClaims.map { ink($0.ink) }),
            "composer": colour(p.composerGround), "chip": colour(p.control.fill),
            "headings": .array(p.headings.map(banner)), "sections": .array(p.sections.map(banner)),
            "marker": colour(g.marker), "markerNumber": ink(p.markerNumber), "quoteBar": colour(p.quoteBar), "code": ink(p.code),
            "lead": colour(g.lead),
        ])
    }

    /// The character's own size: a mascot's, or a character sized off the 40 pt object (the B3 moon's 76).
    static func slotted(_ t: ThemeTokens) -> ThemeMascot? {
        t.mascot ?? t.character.flatMap { $0.peek != ThemeMascot.objectSize ? $0 : nil }
    }

    static func theme(_ t: ThemeTokens, order: Int) -> DesignJSON {
        func layer(_ b: ThemeBackground, art: Bool) -> DesignJSON {
            var o: [String: DesignJSON] = ["light": colour(b.light), "dark": colour(b.dark),
                                           "size": .number(Double(b.size)), "spacing": .number(Double(b.spacing))]
            if art {
                o["asset"] = b.art.map(DesignJSON.string) ?? .null
                o["place"] = b.place.map { p in .object(["width": .number(Double(p.width)), "overhang": .number(Double(p.overhang)),
                                                         "bottom": .number(Double(p.bottom)), "maxHeight": .number(Double(p.maxHeight))]) } ?? .null
            } else {
                o["kind"] = .string("\(b.kind)")
            }
            return .object(o)
        }
        let background: DesignJSON = .object([
            "pattern": t.background.flatMap { $0.kind == .art ? nil : layer($0, art: false) } ?? .null,
            "art": t.background.flatMap { $0.kind == .art ? layer($0, art: true) : nil } ?? .null,
        ])
        let character: DesignJSON = t.jumpCharacter.map { c in
            .object(["asset": .string(c.asset), "reaction": .string("\(c.reaction)"), "cue": .string("\(JumpBeckon.still)"),
                     "part": c.part.map(DesignJSON.string) ?? .null, "size": .number(Double(ThemeMascot.objectSize)),
                     "seat": .string(c.seat.rawValue),
                     "ink": .array([.number(Double(c.ink.lowerBound)), .number(Double(c.ink.upperBound))]),
                     "hides": c.hides.map { .number(Double($0)) } ?? .null,
                     "glow": c.glow.map { g in .object(["colour": colour(g.color), "blur": .number(Double(g.blur)), "opacity": .number(g.opacity)]) } ?? .null,
                     "mascotSlots": slotted(t).map { m in .object(["peek": .number(Double(m.peek)), "empty": .number(Double(m.peek))]) } ?? .null])
        } ?? .null
        let block: DesignJSON = t.poster.map { p in
            .object(["id": .string("\(p.font)"), "postScriptName": .string(p.font.rawValue), "weight": .number(Double(p.font.weight))])
        } ?? .null
        let wordArt = !t.light.titleCycle.isEmpty && t.poster == nil
        var record: [String: DesignJSON] = [
            "name": .string(t.id.label),
            "order": .number(Double(order)),
            "identity": colour(t.identity),
            "light": .object(["color": colours(t.light, dark: false), "blocks": blocks(t, dark: false)]),
            "dark": .object(["color": colours(t.dark, dark: true), "blocks": blocks(t, dark: true)]),
            "typography": .object(["display": font(t.type.display), "body": font(t.type.body), "block": block]),
            "shape": .object([
                "radius": .object(["bubble": .number(Double(t.shape.bubbleRadius)), "panel": .number(Double(t.shape.panelRadius))]),
                "outlineWidth": .number(Double(t.shape.outlineWidth)),
                "bubbleStyle": .string("\(t.shape.bubble)"),
                "sendShape": .string("\(t.shape.send)"),
                "corners": .string(t.poster == nil ? "round" : "square"),
                "flat": .bool(t.poster != nil),
            ]),
            "layout": .string(t.poster == nil ? "plain" : "poster"),
            "title": .object(["style": .string(titleStyle(t)), "wordArtPlace": wordArt ? .string("chat") : .null]),
            "replies": .array(replies(t).map(DesignJSON.string)),
            "hero": t.poster.map { .object(["full": .string($0.art), "peek": .string($0.artPeek)]) } ?? .null,
            "background": background,
            "character": character,
        ]
        if !ThemeID.shown.contains(t.id) { record["hidden"] = .bool(true) }   // absent = shown (kit 0.2.2)
        return .object(record)
    }

    /// ThemeMigration's tables as written, so the kit and the code cannot drift (kit 0.2.2).
    static func themeMigration() -> DesignJSON {
        .object([
            "$description": .string("A saved theme id that is hidden or removed, or a 1.1.x tint, reads as the theme named here. Every value is a shown theme in this kit (no chains). The stored value is read through these maps, never rewritten."),
            "hidden": .object(ThemeMigration.hidden.mapValues { .string($0.rawValue) }),
            "tints": .object(Dictionary(uniqueKeysWithValues: ThemeMigration.tints.map { ($0.key.rawValue, .string($0.value.rawValue)) })),
        ])
    }

    /// One contrast rule. `fg`/`bg` name roles (or a literal "#RRGGBB"); `titleCycle` expands to every cycle colour; a
    /// translucent side is composited over `fgOver`/`bgOver` first; `when` limits it to themes whose title style matches.
    struct Pair {
        let fg: String, bg: String, floor: String, modes: [String]
        var fgOver: String? = nil, bgOver: String? = nil, when: String? = nil, control: String? = nil

        var json: DesignJSON {
            var o: [String: DesignJSON] = ["fg": .string(fg), "bg": .string(bg), "floor": .string(floor), "modes": .array(modes.map(DesignJSON.string))]
            if let fgOver { o["fgOver"] = .string(fgOver) }
            if let bgOver { o["bgOver"] = .string(bgOver) }
            if let when { o["when"] = .string(when) }
            if let control { o["control"] = .string(control) }
            return .object(o)
        }
    }

    /// ThemeContrastTests' pairs (android ThemeContrastTest at a72975c9) as data: 715 over the seven themes.
    static let pairs: [Pair] = {
        let both = ["light", "dark"], dark = ["dark"], light = ["light"]
        var p: [Pair] = []
        for g in ["ground", "card", "secondaryBackground", "raised", "bubbleFill"] {
            p += [Pair(fg: "ink", bg: g, floor: "text", modes: both), Pair(fg: "ink2", bg: g, floor: "text", modes: both), Pair(fg: "ink3", bg: g, floor: "glyph", modes: both)]
        }
        for g in ["sheetGround", "sheetCard"] {
            p += [Pair(fg: "ink", bg: g, floor: "text", modes: dark), Pair(fg: "ink2", bg: g, floor: "text", modes: dark), Pair(fg: "ink3", bg: g, floor: "glyph", modes: dark)]
        }
        for (g, m) in [("ground", both), ("card", both), ("raised", both), ("sheetGround", dark), ("sheetCard", dark)] {
            p += [Pair(fg: "accentText", bg: g, floor: "text", modes: m), Pair(fg: "link", bg: g, floor: "text", modes: m)]
        }
        p += [Pair(fg: "accentOnFill", bg: "secondaryBackground", floor: "text", modes: dark),
              Pair(fg: "accentOnFill", bg: "sheetCard", floor: "text", modes: dark),
              Pair(fg: "accentOnFill", bg: "bubbleFill", floor: "text", modes: light),
              Pair(fg: "accentOnFill", bg: "fill", floor: "text", modes: light, bgOver: "secondaryBackground"),
              Pair(fg: "ink", bg: "fill", floor: "text", modes: both, bgOver: "secondaryBackground"),
              Pair(fg: "onAccent", bg: "accentFill", floor: "text", modes: both)]
        for fg in ["title", "titleCycle"] {
            p += [Pair(fg: fg, bg: "ground", floor: "text", modes: both), Pair(fg: fg, bg: "card", floor: "text", modes: both),
                  Pair(fg: fg, bg: "sheetGround", floor: "text", modes: dark)]
        }
        p.append(Pair(fg: "title", bg: "#FFFFFF", floor: "text", modes: light, when: "sticker"))
        for hue in ["ok", "warning", "red"] {
            p += [Pair(fg: hue, bg: "ground", floor: "text", modes: both), Pair(fg: hue, bg: "card", floor: "text", modes: both),
                  Pair(fg: hue, bg: "sheetCard", floor: "text", modes: dark)]
        }
        p += [Pair(fg: "raisedEdge", bg: "ground", floor: "glyph", modes: both),
              Pair(fg: "ink", bg: "platter", floor: "text", modes: dark),
              Pair(fg: "alertMessage", bg: "sheetCard", floor: "text", modes: dark, fgOver: "sheetCard"),
              Pair(fg: "ink2", bg: "surface", floor: "text", modes: light),
              Pair(fg: "sendIdleGlyph", bg: "sendIdle", floor: "glyph", modes: light, bgOver: "surface"),
              Pair(fg: "stopGlyph", bg: "stopFill", floor: "glyph", modes: light),
              // pm 2026-11-30: dark's stop disc must stand off the composer panel (raised #2C2C2E read 1.07–1.29).
              Pair(fg: "stopFill", bg: "secondaryBackground", floor: "disc", modes: dark, fgOver: "secondaryBackground"),
              Pair(fg: "stopGlyph", bg: "stopFill", floor: "glyph", modes: dark, bgOver: "secondaryBackground")]
        // "pattern": the theme's background colour (dots, the palm) at full strength over the ground; none, no pair.
        // The title too, but not light's sticker: its white edge is what sits on the dots (the "#FFFFFF" pair above).
        p += [Pair(fg: "title", bg: "pattern", floor: "text", modes: dark, bgOver: "ground"),
              Pair(fg: "title", bg: "pattern", floor: "text", modes: light, bgOver: "ground", when: "plain"),
              Pair(fg: "title", bg: "pattern", floor: "text", modes: light, bgOver: "ground", when: "wordArt")]
        for fg in ["ink", "ink2", "accentText", "link", "ok", "warning", "red"] {
            p.append(Pair(fg: fg, bg: "pattern", floor: "text", modes: both, bgOver: "ground"))
        }
        p.append(Pair(fg: "ink3", bg: "pattern", floor: "glyph", modes: both, bgOver: "ground"))
        // contrast.sheetControl (WCAG 1.4.11, pm + android 2026-12-02): a sheet's close/back glyph on its disc and on the ground.
        let c = sheetControl
        p += [Pair(fg: "ink", bg: "sheetCard", floor: "glyph", modes: dark, control: c),
              Pair(fg: "ink", bg: "sheetGround", floor: "glyph", modes: dark, control: c),
              Pair(fg: "ink", bg: "surface", floor: "glyph", modes: light, control: c),
              Pair(fg: "ink", bg: "ground", floor: "glyph", modes: light, control: c)]
        return p
    }()

    /// The sheet close/back control's tag on its pairs, and its rule (android SheetControlSurface, kit 0.2.0).
    static let sheetControl = "sheetCloseBack"
    static let sheetControlNearGround = 1.5

    /// The block pairs (android ThemeAxesTest.everyPalettesBlockInksRead): `x` is x.ink on x.fill, `[*]` every entry.
    static let blocksPairs = [
        "title.ink/title.fill", "providerCell", "captionCell", "dateCell", "stamp", "sticker", "leftColumn", "rightColumn", "hero",
        "faceProvider", "faceCaption", "faceClaims[*]", "markerNumber", "code", "headings[*]", "sections[*]",
        "panels[*].ink/fill", "panels[*].ink2/fill", "panels[*].link/fill", "panels[*].lead/fill", "panels[*].number/fill",
        "panels[*].finePrint", "lead/ground", "marker/ground",
    ]

    /// The poster's sizes and approved copy (PosterStyle, CanTitleLayout, CanTitleFit, CanHero).
    static func poster(_ p: PosterStyle) -> DesignJSON {
        func n(_ v: CGFloat) -> DesignJSON { .number(Double(v)) }
        return .object([
            "frame": n(p.frameWidth),
            "title": .object(["maxSp": n(p.titleMax), "minSp": n(p.titleMin), "maxLines": .number(Double(CanTitleFit.maxLines))]),
            "numberScale": n(p.numberScale), "leadScale": n(p.leadScale),
            "sticker": .object(["tilt": .number(p.userSticker.tilt), "shadow": n(p.userSticker.shadowSize)]),
            "column": n(p.columnWidth),
            "stamp": .object(["size": n(CanTitleLayout.stamp), "min": n(CanTitleLayout.stampMin), "textSp": n(CanTitleLayout.stampText),
                              "tilt": .number(p.stampTilt)]),
            "captionSp": n(CanTitleLayout.captionText),
            "face": .object(["heroMaxSp": n(CanHero.maxSize), "heroFloorSp": n(CanHero.minSize), "artMin": n(CanHero.artMinGround)]),
            "peek": .object(["max": n(CanTitleLayout.peekMax), "besideStamp": n(CanTitleLayout.peekBesideStamp)]),
            // the maintainer's final wording, pm 2026-11-30 (PosterStyle.can names what establishes each line).
            "copy": .object(["sideLine": .string(p.sideLine), "faceClaims": .array(p.faceClaims.map { .string($0.text) }),
                             "stampWord": .string(p.stampWord), "hero": .string(CanHero.word)]),
        ])
    }

    /// contrast.capsuleInk (kit 0.2.5; pm's 0.2.1 proposal, android CapsuleInk): the derived ink wherever it differs from
    /// the tone, with the tone's ratio before and the ink's after on each of the kit's cards.
    static func capsuleInk() -> DesignJSON {
        func r2(_ x: Double) -> DesignJSON { .number((x * 100).rounded() / 100) }
        func hex(_ c: LiftRGB) -> DesignJSON { .string(String(format: "#%06X", c.hex & 0xFFFFFF)) }
        var resolved: [String: DesignJSON] = [:]
        for t in themes {
            var modes: [String: DesignJSON] = [:]
            for dark in [false, true] {
                let c = t.tokens(dark: dark)
                let named = dark ? [("card", c.card), ("sheetCard", c.sheetCard)] : [("card", c.card)]
                let cards = named.enumerated().filter { i, x in !named[..<i].contains { $0.1 == x.1 } }.map(\.element)
                var tones: [String: DesignJSON] = [:]
                for tone in CapsuleInk.Tone.allCases {
                    let raw = c[keyPath: tone.token]
                    let ink = CapsuleInk.ink(raw, cards: cards.map(\.1))
                    guard ink != raw else { continue }
                    var on: [String: DesignJSON] = [:]
                    for (name, card) in cards {
                        let fill = CapsuleInk.fill(raw, over: card)
                        on[name] = .object(["before": r2(LiftRGB.contrast(raw, fill)), "after": r2(LiftRGB.contrast(ink, fill)), "fill": hex(fill)])
                    }
                    tones[tone.rawValue] = .object(["tone": hex(raw), "ink": hex(ink), "on": .object(on)])
                }
                if !tones.isEmpty { modes[dark ? "dark" : "light"] = .object(tones) }
            }
            if !modes.isEmpty { resolved[t.id.rawValue] = .object(modes) }
        }
        return .object([
            "cards": .object(["light": .array([.string("card")]), "dark": .array([.string("card"), .string("sheetCard")])]),
            "deviceBlend": .object([
                "floor": .number(CapsuleInk.floor),
                "note": .string("The ink also reads the floor (4.5) with the fill a unit off on every channel toward the ink: the device's blend of the 15% tint can land there (mochi dark read #654337 on the Pixel where the tokens say #654238)."),
            ]),
            "fillAlpha": .number(CapsuleInk.fillAlpha),
            "floor": .string("text"),
            "note": .string("A capsule tag (the chats list's 'may have been exposed' badge; the trust ladder's 'unverified' / tag-pinned provenance tags and 'primary \u{00B7} own quote') draws its trust hue at fillAlpha over the card it sits on, and its text in the capsule ink. The pair is the capsule ink on the fill COMPOSITED over every surface a capsule is drawn on (cards: dark, the card and the sheet card, since the chats list and the trust ladder are sheets; light, the card). Filter B's menu and its search-field token draw no capsule (a row's capsule is hidden while the exposure filter is on). ONE ink per theme, mode and tone, solved against the worst of those fills to the target 4.6, so device antialiasing and the blend cannot take it under 4.5. The fill is composited with fillAlpha as an 8-bit channel (38/255), as a colour's alpha is stored. 'resolved' lists, per theme, mode and tone, the derived ink wherever it differs from the tone, with the tone's ratio before and the ink's after on each card; every other tone is its own ink."),
            "resolved": .object(resolved),
            "source": .string("Android Pixel smoke tour 2026-12-02: 'may have been exposed' (#FF9F0A on its 15% tint over the dark sheet card) read 4.14:1 in nap cat, 4.24 mochi, 4.30 pond, 4.39 slow sloth, 4.42 momo. The token check then found the dark trust red at 3.49-3.77:1 on every theme's sheet card, the light red at 4.10-4.42 and the light green at 4.39-4.45 on the light card. Android: CapsuleInk (ThemeEngine.kt), ThemeContrastTest.everyCapsuleInkReadsOnItsCompositedFill. iOS: CapsuleInk (teemoon/Settings/CapsuleInk.swift), CapsuleInkTests and, on the pixels, CapsuleInkRenderedTests (the exposure badge as a chats-list row). Margin (Android fix/120-capsule-margin): solved to 4.52 against each card, mochi dark's badge read 4.49:1 on the Pixel (#FFA737 on #654337); the target is now 4.6 over the worst card."),
            "target": .number(CapsuleInk.target),
            "tones": .array(CapsuleInk.Tone.allCases.map { .string($0.rawValue) }),
        ])
    }

    /// What the default shipped below its floor before themes; listed, not moved (ThemeContrastTests.defaultsKnown).
    static let knownBelow: [(theme: String, mode: String, fg: String, bg: String)] = [("teemoon", "dark", "red", "sheetCard")]

    static func document() -> DesignJSON {
        var roleDocs: [String: DesignJSON] = [:]
        for r in roles {
            var doc: [String: DesignJSON] = ["$description": .string(r.about), "tier": .string(r.tier), "android": .string(r.android), "optional": .bool(false)]
            if darkOnly.contains(r.name) { doc["modes"] = .array([.string("dark")]) }
            roleDocs[r.name] = .object(doc)
        }
        for r in optionalRoles {
            roleDocs[r.name] = .object(["$description": .string(r.about), "tier": .string(r.name == "rim" ? "line" : "text"), "android": .string(r.android), "optional": .bool(true)])
        }
        let themes = Dictionary(uniqueKeysWithValues: Self.themes.enumerated().map { ($0.element.id.rawValue, theme($0.element, order: $0.offset)) })
        return .object([
            "fixtureClass": .string(fixtureClass),
            "kitVersion": .string(kitVersion),
            "sourceOfTruth": .string("teemoon-ios"),
            "spec": .string("docs/DESIGN_SYSTEM.md"),
            "generatedFrom": .string("teemoon/Settings/Themes.swift (Themes.all) through teemoonTests/DesignTokensKitTests.swift; regenerate with make conformance"),
            "format": .string("DTCG-style: a colour is {\"$type\": \"color\", \"$value\": \"#RRGGBB\" (sRGB), \"alpha\": 0…1}. Lengths are points (iOS) = dp (Android). Keys are sorted; theme order is `order` (the appearance page's cards)."),
            "rules": .object([
                "ownSurfacesOnly": .string("A theme colours the app's own surfaces only. Never Liquid Glass or system chrome: navigation bars, system sheets' chrome, alerts, menus, pickers and the keyboard keep the platform's look."),
                "contrast": .string("Text 4.5:1 (WCAG AA), glyphs and controls 3:1, per theme and mode. A translucent side is composited over the role the pair names first. Trust hues (ok, warning, red) keep their OKLCH hue in every theme; only lightness moves. A pair whose bg is \"pattern\" is the theme's background colour (background.light or .dark: dots or placed art) at full strength over bgOver; a theme with no background has no such pair. The title is checked over the pattern too (the background runs full-bleed under the title and the composer), except a light sticker title, whose white edge is what sits on the dots. A sticker title's edge is white in light and thin in the ground's colour with no shadow in dark (engine.sticker.dark); every display title shrinks to engine.sticker.minScale before it truncates."),
                "noAccentOverride": .string("No accent override inside a theme: it would break the theme's tuned contrast."),
                "decor": .string("Trust screens take the theme's colours but never its pattern, art, character, hero, word-art or banner."),
                "axes": .string("A theme is values on ten independent axes: palette (light/dark roles plus blocks), typography (display, body, block), shape (radii, outline, bubble, send, corners, flat), background (pattern and art layers), layout (plain | poster), title (plain | sticker | banner), replies (any of lead, numbers, markers, headings), character, hero (art or null) and motion. Any theme may take any value on any axis; the engine never asks which theme is in force."),
                "blocksDerived": .string("A palette whose blocks is null derives them from its roles: loud blocks are accentFill under onAccent; quiet blocks ink on ground; captionCell accentText on card; dateCell ink on panel; panels [card with ink/ink2/link, lead title, number accentText, finePrint loud] and [bubble with ink/ink2, link/lead/number accentOnFill, finePrint ink on ground]; sticker loud with an ink shadow; columns inverse and loud; hero title on card with an accentFill shadow; face ground [panel, card]; claims [ink on card, loud]; composer accentFill, chip card; headings and sections [loud, accentText on card framed accentText]; marker accentText, markerNumber and code loud, quoteBar accentFill; lead accentText; frame outline, outline ground."),
                "trustAxes": .string("On a trust surface every axis but palette, typography, corners and flat takes its plain value (plain layout, plain title, no replies, no outline, no background, no character, no hero). While a trust surface is up over the chat only background, character and hero hide."),
                "surfaceInk": .string("Each surface takes the ink for that surface: a poster panel's inks are for the panel's fill; anything inside it with a fill of its own (code, chips, cards, menus, alerts) and every sheet takes the screen's palette."),
                "sealStamp": .string("The poster's \"sealed\" stamp shows only when the trust chip mode is verified and no incident colours the lock; the face's verdict line follows the same rule."),
                "bannerCaption": .string("On a banner title the trust caption sits in the banner only while ok or verifying with no incident; any degraded state draws it under the banner in its trust colour."),
                "hero": .string("hero names the art the poster face stands in its ground ({full, peek}: the figure, and its head-and-shoulders peek at the banner's end); null draws nothing, never a placeholder, silhouette or stock glyph. It yields to the \"teemoon\" hero lettering: under the keyboard the art gives way first (gone under engine.poster.face.artMin of ground), then the lettering shrinks, then hides. Never on a trust surface. Never covered by the jump character."),
                "square": .string("corners square: every card, group, menu, alert, control and field the theme draws is square (palm, moon and art excepted); flat: no shadow under a card or control and no disc under the title bar's glyphs."),
                "characterSeat": .string("A peeker (character.seat \"peek\") hides character.hides (null: 1 − engine.mascot.peekFraction) of its DRAWING behind the panel's top edge, never of its box: character.ink is where the drawing's ink starts and ends down its square box (0 top, 1 bottom), so the box sinks (1 − ink[1] + hides × (ink[1] − ink[0])) × size below the edge. A stander's box ends on the edge. The part above the edge keeps a 44 pt target. character.glow, when not null, is drawn in dark only, behind the character: the ink's disc (ink[0]…ink[1] across, centred) filled glow.colour, blurred glow.blur × size, at glow.opacity; never a ring, never in light."),
                "mascotFit": .string("The mascot is full size while the band leaves engine.mascot.minBand under its strip; a shorter band (the keyboard up) shrinks it to the size that does, never under engine.mascot.minSize, and never hides it."),
                "rowIcons": .string("Row icons are ink, never a tint."),
                "capsuleInk": .string("A capsule tag's text is the engine's capsule ink, ONE per theme, mode and tone, solved against the capsule's fill composited over every surface a capsule is drawn on (contrast.capsuleInk.cards), the worst of them: the trust tone itself where it reads contrast.capsuleInk.target (4.6) on each, else the tone's OKLCH lightness moved away from the cards (lighter on dark, darker on light) to the least change that reads 4.6 on the 8-bit colour, at the tone's hue (within 2 degrees after rounding), its chroma kept unless sRGB cannot hold it at that lightness (then the chroma comes down, never the hue). 4.6, not 4.5: the device's blend and antialiasing take a few hundredths (mochi dark read 4.49 on the Pixel at a 4.52 solve). The fill keeps the tone. No theme sets it and no theme id is checked, so a new theme is solved the same way. A platform that draws a capsule on a surface of its own as well (iOS: the system's grouped row panel) solves over that surface too."),
            ]),
            "roles": .object(roleDocs),
            "contrast": .object([
                "floors": .object(["text": .number(4.5), "glyph": .number(3), "disc": .number(1.3)]),
                "pairs": .array(pairs.map(\.json)),
                "blocksPairs": .object([
                    "floor": .string("text"), "modes": .array([.string("light"), .string("dark")]),
                    "note": .string("Every theme's blocks (its own, or derived by rules.blocksDerived) is held to these pairs, ink on fill; \"/ground\" is on the theme's ground. pairCount includes them."),
                    "pairs": .array(blocksPairs.map(DesignJSON.string)),
                ]),
                "sheetControl": .object([
                    "control": .string(sheetControl), "nearGround": .number(sheetControlNearGround),
                    "note": .string("A sheet's close and back controls (the circle's xmark / chevron.left, and a close, back or cancel pill), non-text, WCAG 1.4.11, all themes x modes x font scales (the control is 44 with a 22 glyph at every scale). The glyph is ink; the disc is sheetCard in dark and the light style's surface in light; the ground is sheetGround in dark and ground in light. A flat shape draws the circle's glyph bare (no disc: the glyph/ground pair only). The pairs tagged control: sheetCloseBack hold the glyph on its disc and the glyph on the ground. The disc against the ground is not itself a pair while it stays under nearGround (a surface tone, near-ground by design: 1.06-1.29 in every 1.2.0 theme); a disc at nearGround or more is a circle meant to be seen and must reach the glyph floor (3) on the ground."),
                    "source": .string("iOS 5f9e3c76 dev install (pm 2026-12-02): pond dark at AX3 read 1.65:1 beside the close glyph. Android: SheetControlSurface (DesignKit.kt), ThemeContrastTest.everySheetCloseAndBackControlReads, and the rendered sweep (ThemeSweep.sheetControls)."),
                ]),
                "capsuleInk": capsuleInk(),
                "knownBelow": .array(knownBelow.map { .object(["theme": .string($0.theme), "mode": .string($0.mode), "fg": .string($0.fg), "bg": .string($0.bg)]) }),
            ]),
            "engine": .object([
                "rimWidth": .number(Double(ThemeDecor.rimWidth)),
                "sticker": .object(["stroke": .number(Double(StickerTitle.stroke)), "drop": .number(Double(StickerTitle.drop)), "shadowOpacity": .number(StickerTitle.shadowOpacity),
                                     "dark": .object(["stroke": .number(Double(StickerTitle.darkStroke)), "edge": .string("ground"), "shadowOpacity": .number(0)]),
                                     "minScale": .number(Double(StickerTitle.minScale))]),
                "mascot": .object(["peekFraction": .number(Double(MascotPlacement.peek)), "minBand": .number(Double(MascotPlacement.minBand)), "minSize": .number(Double(MascotPlacement.minimum)), "end": .number(Double(MascotPlacement.end)),
                                   "bob": .number(Double(MascotMotion.bob)), "bobPeriod": .number(MascotMotion.period)]),
                "migrationAchromaticChroma": .number(ThemeMigration.achromatic),
                "poster": poster(PosterStyle.can),
            ]),
            "order": .array(Self.themes.map { .string($0.id.rawValue) }),
            "themes": .object(themes),
            "themeMigration": themeMigration(),
        ])
    }

    /// The document with `contrast.pairCount`: what the rules expand to over these themes, measured on the JSON.
    static func stamped() throws -> DesignJSON {
        guard case .object(var top) = document(), case .object(var contrast)? = top["contrast"] else { fatalError() }
        let parsed = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(document())) as? [String: Any])
        contrast["pairCount"] = .number(Double(try measure(parsed).count))
        top["contrast"] = .object(contrast)
        return .object(top)
    }

    static func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(stamped()) + Data("\n".utf8)
    }

    static func write(into out: URL) throws {
        let url = out.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encode().write(to: url)
        print("[conformance] wrote \(url.path)")
    }

    // MARK: reading (the JSON alone, as android would)

    /// rules.blocksDerived on a mode's colours (android BlockInks.derive), in the kit's blocks shape.
    static func derivedBlocks(_ c: [String: Any]) -> [String: Any] {
        func ink(_ fill: String, _ ink: String) -> [String: Any] { ["fill": c[fill] as Any, "ink": c[ink] as Any] }
        let loud = ink("accentFill", "onAccent"), inverse = ink("ink", "ground")
        let banners: [[String: Any]] = [loud, ink("card", "accentText").merging(["frame": c["accentText"] as Any]) { $1 }]
        return [
            "frame": c["outline"] as Any, "outline": c["ground"] as Any,
            "title": loud, "providerCell": inverse, "captionCell": ink("card", "accentText"), "dateCell": ink("secondaryBackground", "ink"),
            "stamp": inverse,
            "panels": [
                ["fill": c["card"] as Any, "ink": c["ink"] as Any, "ink2": c["ink2"] as Any, "link": c["link"] as Any,
                 "lead": c["title"] as Any, "number": c["accentText"] as Any, "finePrint": loud],
                ["fill": c["bubbleFill"] as Any, "ink": c["ink"] as Any, "ink2": c["ink2"] as Any, "link": c["accentOnFill"] as Any,
                 "lead": c["accentOnFill"] as Any, "number": c["accentOnFill"] as Any, "finePrint": inverse],
            ] as [[String: Any]],
            "sticker": loud, "stickerShadow": c["ink"] as Any, "leftColumn": inverse, "rightColumn": loud,
            "hero": ink("card", "title"), "heroShadow": c["accentFill"] as Any,
            "faceProvider": inverse, "faceCaption": loud, "faceGround": [c["secondaryBackground"] as Any, c["card"] as Any],
            "faceClaims": [ink("card", "ink"), loud], "composer": c["accentFill"] as Any, "chip": c["card"] as Any,
            "headings": banners, "sections": banners,
            "marker": c["accentText"] as Any, "markerNumber": loud, "quoteBar": c["accentFill"] as Any, "code": loud,
            "lead": c["accentText"] as Any,
        ]
    }

    /// Every pair the rules expand to over a kit, keyed "<theme name> <mode>: <fg> on <bg>".
    struct Measured { let key: String; let ratio: Double; let floor: Double }

    static func measure(_ kit: [String: Any]) throws -> [Measured] {
        let contrast = try #require(kit["contrast"] as? [String: Any])
        let floors = try #require(contrast["floors"] as? [String: Double])
        let rules = try #require(contrast["pairs"] as? [[String: Any]])
        let themes = try #require(kit["themes"] as? [String: [String: Any]])
        var out: [Measured] = []
        for id in try #require(kit["order"] as? [String]) {
            let t = try #require(themes[id])
            let name = try #require(t["name"] as? String)
            let style = try #require((t["title"] as? [String: Any])?["style"] as? String)
            for mode in ["light", "dark"] {
                let c = try #require((t[mode] as? [String: Any])?["color"] as? [String: Any])
                func rgb(_ leaf: Any?) throws -> LiftRGB {
                    let l = try #require(leaf as? [String: Any])
                    let value = try #require(l["$value"] as? String)
                    let hex = try #require(UInt32(value.dropFirst(), radix: 16))
                    return LiftRGB(hex: hex, alpha: try #require(l["alpha"] as? Double))
                }
                func resolve(_ name: String) throws -> [LiftRGB] {
                    if name.hasPrefix("#") { return [LiftRGB(hex: try #require(UInt32(name.dropFirst(), radix: 16)))] }
                    if name == "pattern" {
                        let b = t["background"] as? [String: Any]
                        guard let layer = (b?["pattern"] as? [String: Any]) ?? (b?["art"] as? [String: Any]) else { return [] }
                        return [try rgb(layer[mode])]
                    }
                    if name == "titleCycle" {
                        guard let cycle = c["titleCycle"] as? [String: Any] else { return [] }
                        return try cycle.keys.sorted { Int($0)! < Int($1)! }.map { try rgb(cycle[$0]) }
                    }
                    return [try rgb(c[name])]
                }
                for r in rules {
                    guard (r["modes"] as? [String])?.contains(mode) == true else { continue }
                    if let when = r["when"] as? String, when != style { continue }
                    let fgName = try #require(r["fg"] as? String), bgName = try #require(r["bg"] as? String)
                    let tier = try #require(r["floor"] as? String)
                    let floor = try #require(floors[tier])
                    guard var bg = try resolve(bgName).first else { continue }
                    if let over = r["bgOver"] as? String { bg = bg.over(try #require(try resolve(over).first)) }
                    for (i, raw) in try resolve(fgName).enumerated() {
                        var fg = raw
                        if let over = r["fgOver"] as? String { fg = raw.over(try #require(try resolve(over).first)) }
                        let what = fgName == "titleCycle" ? "titleCycle.\(i + 1)" : fgName
                        out.append(Measured(key: "\(name) \(mode): \(what) on \(bgName)", ratio: LiftRGB.contrast(fg, bg), floor: floor))
                    }
                }
                // The block pairs, over the theme's own blocks or the ones its roles derive.
                let bp = try #require(contrast["blocksPairs"] as? [String: Any])
                guard (bp["modes"] as? [String])?.contains(mode) == true else { continue }
                let tier = try #require(bp["floor"] as? String)
                let floor = try #require(floors[tier])
                let blocks = (t[mode] as? [String: Any])?["blocks"] as? [String: Any] ?? derivedBlocks(c)
                let ground = try rgb(c["ground"])
                func on(_ i: Any?) throws -> (LiftRGB, LiftRGB) {
                    let o = try #require(i as? [String: Any])
                    return (try rgb(o["ink"]), try rgb(o["fill"]))
                }
                for spec in try #require(bp["pairs"] as? [String]) {
                    var found: [(LiftRGB, LiftRGB)] = []
                    if spec.hasSuffix("/ground") {
                        found = [(try rgb(blocks[String(spec.dropLast("/ground".count))]), ground)]
                    } else if spec.hasPrefix("panels[*].") {
                        let rest = String(spec.dropFirst("panels[*].".count))
                        for panel in try #require(blocks["panels"] as? [[String: Any]]) {
                            if rest.hasSuffix("/fill") {
                                found.append((try rgb(panel[String(rest.dropLast("/fill".count))]), try rgb(panel["fill"])))
                            } else {
                                found.append(try on(panel[rest]))
                            }
                        }
                    } else if spec.hasSuffix("[*]") {
                        found = try #require(blocks[String(spec.dropLast(3))] as? [Any]).map(on)
                    } else {
                        found = [try on(blocks[String(spec.split(separator: ".").first!)])]
                    }
                    for (i, (fg, bg)) in found.enumerated() {
                        let what = found.count > 1 ? "\(spec) \(i + 1)" : spec
                        out.append(Measured(key: "\(name) \(mode): blocks \(what)", ratio: LiftRGB.contrast(fg, bg), floor: floor))
                    }
                }
            }
        }
        return out
    }
}

@Suite("Design tokens kit — conformance/design/tokens.json")
struct DesignTokensKitTests {
    static var url: URL { ConformanceEmitTests.outputDirectory().appendingPathComponent(DesignTokensKit.path) }

    static func committed() throws -> Data { try Data(contentsOf: url) }
    static func kit() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: committed()) as? [String: Any])
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theCommittedKitIsWhatThemesAllWrites() throws {
        let fresh = try DesignTokensKit.encode()
        #expect(try Self.committed() == fresh, "conformance/design/tokens.json is stale: run make conformance")
    }

    /// Dark's stopFill is written as an alias of the theme's `fill` (pm 2026-11-30), so android maps one to the other.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func darkStopFillAliasesFill() throws {
        let themes = try #require(try Self.kit()["themes"] as? [String: [String: Any]])
        for t in DesignTokensKit.themes {
            let dark = try #require(((themes[t.id.rawValue]?["dark"] as? [String: Any])?["color"]) as? [String: Any])
            let stop = try #require(dark["stopFill"] as? [String: Any]), fill = try #require(dark["fill"] as? [String: Any])
            #expect(stop["$alias"] as? String == "fill", "\(t.id.rawValue): dark stopFill is not an alias of fill")
            #expect(stop["$value"] as? String == fill["$value"] as? String, "\(t.id.rawValue)")
            #expect(stop["alpha"] as? Double == fill["alpha"] as? Double, "\(t.id.rawValue)")
        }
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func everyValueEqualsSwift() throws {
        let themes = try #require(try Self.kit()["themes"] as? [String: [String: Any]])
        #expect(Set(themes.keys) == Set(DesignTokensKit.themes.map(\.id.rawValue)))
        func check(_ leaf: Any?, _ want: LiftRGB, _ at: String) {
            let l = leaf as? [String: Any]
            #expect(l?["$type"] as? String == "color", "\(at)")
            #expect(l?["$value"] as? String == String(format: "#%06X", want.hex & 0xFFFFFF), "\(at)")
            // JSONSerialization can read a 17-digit alpha one ulp off; the bytes themselves are pinned by the freshness test.
            #expect(abs((l?["alpha"] as? Double ?? -1) - want.alpha) < 1e-12, "\(at) alpha")
        }
        for (order, t) in DesignTokensKit.themes.enumerated() {
            let j = try #require(themes[t.id.rawValue])
            let id = t.id.rawValue
            #expect(j["name"] as? String == t.id.label)
            #expect(j["order"] as? Int == order)
            check(j["identity"], t.identity, "\(id).identity")
            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                let c = t.tokens(dark: dark)
                let colours = try #require((j[mode] as? [String: Any])?["color"] as? [String: Any])
                for r in DesignTokensKit.roles {
                    if !dark && DesignTokensKit.darkOnly.contains(r.name) {
                        #expect(colours[r.name] is NSNull, "\(id).light.\(r.name): the sheet ladder is dark-only")
                    } else {
                        check(colours[r.name], c[keyPath: r.token], "\(id).\(mode).\(r.name)")
                    }
                }
                if let rim = c.rim { check(colours["rim"], rim, "\(id).\(mode).rim") } else { #expect(colours["rim"] == nil) }
                let cycle = colours["titleCycle"] as? [String: Any] ?? [:]
                #expect(cycle.count == c.titleCycle.count, "\(id).\(mode).titleCycle")
                for (i, w) in c.titleCycle.enumerated() { check(cycle["\(i + 1)"], w, "\(id).\(mode).titleCycle.\(i + 1)") }
                #expect(colours.count == DesignTokensKit.roles.count + (c.rim == nil ? 0 : 1) + (c.titleCycle.isEmpty ? 0 : 1))
            }
            let type = try #require(j["typography"] as? [String: Any])
            #expect((type["display"] as? [String: Any])?["postScriptName"] as? String == t.type.display?.rawValue)
            #expect((type["body"] as? [String: Any])?["postScriptName"] as? String == t.type.body?.rawValue)
            let shape = try #require(j["shape"] as? [String: Any])
            #expect((shape["radius"] as? [String: Any])?["bubble"] as? Double == Double(t.shape.bubbleRadius))
            #expect((shape["radius"] as? [String: Any])?["panel"] as? Double == Double(t.shape.panelRadius))
            #expect(shape["outlineWidth"] as? Double == Double(t.shape.outlineWidth))
            #expect(shape["bubbleStyle"] as? String == (t.shape.bubble == .outline ? "outline" : "fill"))
            #expect(shape["sendShape"] as? String == (t.shape.send == .ringed ? "ringed" : "disc"))
            let title = try #require((j["title"] as? [String: Any])?["style"] as? String)
            #expect(title == (t.poster != nil ? "banner" : t.title == .sticker ? "sticker" : "plain"), "\(id).title.style")
            #expect(j["layout"] as? String == (t.poster != nil ? "poster" : "plain"), "\(id).layout")
            #expect(j["replies"] as? [String] == (t.poster != nil ? ["lead", "numbers"] : []), "\(id).replies")
            #expect(shape["corners"] as? String == (t.poster != nil ? "square" : "round"), "\(id).shape.corners")
            #expect(shape["flat"] as? Bool == (t.poster != nil), "\(id).shape.flat")
            let block = type["block"] as? [String: Any]
            #expect(block?["postScriptName"] as? String == t.poster?.font.rawValue, "\(id).typography.block")
            #expect(block?["weight"] as? Int == t.poster?.font.weight, "\(id).typography.block.weight")
            // The hero is the poster's art: the coconut can's pin-up (pm 2026-12-01, option a; themes-1.1.md:455).
            if let p = t.poster {
                let hero = try #require(j["hero"] as? [String: Any])
                #expect(hero["full"] as? String == p.art && hero["peek"] as? String == p.artPeek)
            } else { #expect(j["hero"] is NSNull, "\(id).hero") }
            let bg = try #require(j["background"] as? [String: Any])
            let layer = (t.background?.kind == .art ? bg["art"] : bg["pattern"]) as? [String: Any]
            #expect((t.background?.kind == .art ? bg["pattern"] : bg["art"]) is NSNull, "\(id).background: one layer only")
            if let b = t.background {
                let jb = try #require(layer)
                if b.kind == .art { #expect(jb["asset"] as? String == b.art) } else { #expect(jb["kind"] as? String == "\(b.kind)") }
                #expect(jb["size"] as? Double == Double(b.size))
                #expect(jb["spacing"] as? Double == Double(b.spacing))
                check(jb["light"], b.light, "\(id).background.light")
                check(jb["dark"], b.dark, "\(id).background.dark")
            } else { #expect(bg["pattern"] is NSNull && bg["art"] is NSNull) }
            #expect(j["mascot"] == nil, "\(id): mascot is character.mascotSlots since 0.2.0")
            let ch = try #require(j["character"] as? [String: Any], "\(id): every theme has a character")
            let jc = try #require(t.jumpCharacter)
            #expect(ch["asset"] as? String == jc.asset && ch["reaction"] as? String == "\(jc.reaction)", "\(id).character")
            #expect(ch["part"] as? String == jc.part && ch["cue"] as? String == "still" && ch["size"] as? Double == 40, "\(id).character")
            #expect(ch["seat"] as? String == jc.seat.rawValue, "\(id).character.seat (kit 0.2.1)")
            let ink = try #require(ch["ink"] as? [Double], "\(id).character.ink (kit 0.2.4)")
            #expect(ink == [Double(jc.ink.lowerBound), Double(jc.ink.upperBound)], "\(id).character.ink")
            #expect(jc.hides.map { ch["hides"] as? Double == Double($0) } ?? (ch["hides"] is NSNull), "\(id).character.hides")
            if let g = jc.glow {
                let jg = try #require(ch["glow"] as? [String: Any])
                check(jg["colour"], g.color, "\(id).character.glow")
                #expect(jg["blur"] as? Double == Double(g.blur) && jg["opacity"] as? Double == g.opacity, "\(id).character.glow")
            } else { #expect(ch["glow"] is NSNull, "\(id).character.glow") }
            if let m = DesignTokensKit.slotted(t) {
                let slots = try #require(ch["mascotSlots"] as? [String: Any])
                // kit 0.2.7 (pm 2026-12-05, one size): `empty` stays in the shape and equals `peek`
                #expect(slots["peek"] as? Double == Double(m.peek) && slots["empty"] as? Double == Double(m.peek), "\(id).character.mascotSlots")
            } else { #expect(ch["mascotSlots"] is NSNull, "\(id).character.mascotSlots") }
            for mode in ["light", "dark"] {
                let blocks = (j[mode] as? [String: Any])?["blocks"]
                if let p = t.poster {
                    let jb = try #require(blocks as? [String: Any])
                    let g = p.ground(dark: mode == "dark")
                    check(jb["lead"], g.lead, "\(id).\(mode).blocks.lead")
                    check(jb["marker"], g.marker, "\(id).\(mode).blocks.marker")
                    check((jb["title"] as? [String: Any])?["fill"], p.title.fill, "\(id).\(mode).blocks.title.fill")
                    check((jb["hero"] as? [String: Any])?["ink"], p.hero.ink, "\(id).\(mode).blocks.hero.ink")
                    #expect((jb["panels"] as? [Any])?.count == p.panels.count && (jb["headings"] as? [Any])?.count == p.headings.count)
                } else { #expect(blocks is NSNull, "\(id).\(mode).blocks: null derives them") }
            }
        }
    }

    /// engine.poster is PosterStyle.can's sizes, and its copy is the maintainer's approved wording (pm 2026-11-30), verbatim.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func thePosterEngineIsPosterStyles() throws {
        let engine = try #require(try Self.kit()["engine"] as? [String: Any])
        let p = try #require(engine["poster"] as? [String: Any])
        let can = PosterStyle.can
        #expect(p["frame"] as? Double == Double(can.frameWidth))
        #expect(p["numberScale"] as? Double == Double(can.numberScale) && p["leadScale"] as? Double == Double(can.leadScale))
        #expect(p["column"] as? Double == Double(can.columnWidth))
        #expect((p["title"] as? [String: Any])?["maxSp"] as? Double == 30 && (p["title"] as? [String: Any])?["minSp"] as? Double == 20)
        #expect((p["stamp"] as? [String: Any])?["size"] as? Double == 58 && (p["stamp"] as? [String: Any])?["tilt"] as? Double == -12)
        #expect((p["face"] as? [String: Any])?["artMin"] as? Double == Double(CanHero.artMinGround))
        let copy = try #require(p["copy"] as? [String: Any])
        #expect(copy["sideLine"] as? String == "there is no teemoon server")
        #expect(copy["faceClaims"] as? [String] == ["no account · no analytics", "chats are saved on this phone"])
        #expect(copy["stampWord"] as? String == "sealed")
        #expect(copy["hero"] as? String == "teemoon")
        #expect(copy["sideLine"] as? String == can.sideLine && copy["faceClaims"] as? [String] == can.faceClaims.map(\.text))
    }

    /// 0.2.0's rules: the axis rules join, decor names every decor axis, and the hero's three conditions are written.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theAxisRulesAreWritten() throws {
        let rules = try #require(try Self.kit()["rules"] as? [String: String])
        #expect(Set(["axes", "blocksDerived", "trustAxes", "surfaceInk", "sealStamp", "bannerCaption", "hero", "square"]).isSubset(of: rules.keys))
        #expect(rules["decor"]?.contains("hero") == true && rules["decor"]?.contains("banner") == true)
        let hero = try #require(rules["hero"])
        #expect(hero.contains("keyboard") && hero.contains("trust surface") && hero.contains("jump character"))
        // corners and flat hold on trust surfaces; the outline does not.
        #expect(rules["trustAxes"]?.contains("corners and flat") == true && rules["trustAxes"]?.contains("no outline") == true)
        let roles = try #require(try Self.kit()["roles"] as? [String: [String: Any]])
        #expect((roles["accentOnFill"]?["$description"] as? String)?.hasSuffix("accent as text on neutral fills; never on accentFill (use onAccent)") == true)
        #expect((roles["ink2"]?["$description"] as? String)?.contains("placeholder") == false)
        for r in DesignTokensKit.darkOnly { #expect(roles[r]?["modes"] as? [String] == ["dark"], "\(r)") }
    }

    /// The pending themes are the ones Themes.all has past the kit, every one a real theme; the kit's own come first, so
    /// its `order` is unchanged until the cut.
    @Test func everyThemeIsInTheKit() {
        #expect(DesignTokensKit.pendingThemes.isEmpty && DesignTokensKit.pendingKit.isEmpty)
        #expect(DesignTokensKit.themes.map(\.id) == Themes.all.map(\.id))
        #expect(DesignTokensKit.themes.count == 15)
    }

    /// A ColorTokens property added without a kit role fails here (onAccentOverride is published resolved, as onAccent).
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func everyColorTokensPropertyIsARole() throws {
        let stored = Set(Mirror(reflecting: Themes.teemoon.light).children.compactMap(\.label))
        let expected = stored.subtracting(["onAccentOverride"]).subtracting(DesignTokensKit.pendingKit).union(["onAccent"])
        let roles = try #require(try Self.kit()["roles"] as? [String: Any])
        #expect(Set(roles.keys) == expected)
        // A pending role that lands in the kit leaves the pending list in the same change.
        #expect(DesignTokensKit.pendingKit.isDisjoint(with: roles.keys), "a pending-kit role is in the kit: drop it from pendingKit")
        #expect(DesignTokensKit.pendingKit.isSubset(of: stored), "a pending-kit role is not a ColorTokens property")
    }

    /// The kit's own pairs, measured on the JSON alone: ThemeContrastTests' 1571 over the fifteen themes plus the block
    /// pairs, every one at its floor but the listed gap.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theKitsContrastPairsHoldOnTheJSON() throws {
        let kit = try Self.kit()
        let measured = try DesignTokensKit.measure(kit)
        #expect(measured.count == 2620, "pairs over the fifteen themes, block and sheet-control pairs included")
        #expect((kit["contrast"] as? [String: Any])?["pairCount"] as? Int == measured.count)
        let known = Set(DesignTokensKit.knownBelow.map { "\($0.theme) \($0.mode): \($0.fg) on \($0.bg)" })
        let under = measured.filter { $0.ratio < $0.floor && !known.contains($0.key) }
        #expect(under.isEmpty, "\(under.map { String(format: "\($0.key) %.2f < %.1f", $0.ratio, $0.floor) })")
        for k in known { #expect(measured.contains { $0.key == k && $0.ratio < $0.floor }, "\(k) is no longer below: drop it") }
    }

    /// The stamp: the kit's version is the class's, and its bytes are the pinned sha256 (android pins the same).
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theKitStampIsPinned() throws {
        let kit = try Self.kit()
        #expect(kit["fixtureClass"] as? String == DesignTokensKit.fixtureClass)
        #expect(kit["kitVersion"] as? String == DesignTokensKit.kitVersion)
        #expect(ConformanceVectors.kitVersionByClass[DesignTokensKit.fixtureClass] != nil, "designtokens carries its own stamp")
        #expect(Data(SHA256.hash(data: try Self.committed())).hexString == DesignTokensKit.sha256)
    }

    /// kit 0.2.2 (0.2.3 hides cloud sheep): a hidden theme's record says `"hidden": true`; a shown one has no key (absent = shown).
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func aHiddenThemeIsMarkedAndAShownOneHasNoKey() throws {
        let themes = try #require(try Self.kit()["themes"] as? [String: [String: Any]])
        let hidden = Set(["blue", "mono", "coconutCan", "cloudSheep", "littleBao", "momo", "onigiri", "boba"])
        for (id, t) in themes {
            if hidden.contains(id) { #expect(t["hidden"] as? Bool == true, "\(id) is hidden") }
            else { #expect(t["hidden"] == nil, "\(id) is shown: no key") }
        }
        #expect(Set(themes.keys).subtracting(ThemeID.shown.map(\.rawValue)) == hidden)
    }

    /// kit 0.2.2: `themeMigration` is ThemeMigration's tables, closed: every target is a theme in the kit and shown (no
    /// chains), and every hidden theme has its row.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theMigrationMapsAreClosedOnShownThemes() throws {
        let kit = try Self.kit()
        let themes = try #require(kit["themes"] as? [String: [String: Any]])
        let migration = try #require(kit["themeMigration"] as? [String: Any])
        let hidden = try #require(migration["hidden"] as? [String: String])
        let tints = try #require(migration["tints"] as? [String: String])
        #expect(hidden == Dictionary(uniqueKeysWithValues: ThemeMigration.hidden.map { ($0.key, $0.value.rawValue) }))
        #expect(tints == Dictionary(uniqueKeysWithValues: ThemeMigration.tints.map { ($0.key.rawValue, $0.value.rawValue) }))
        #expect(Set(tints.keys) == Set(AppTintColor.allCases.map(\.rawValue)), "every 1.1.x tint has a row")
        for (from, to) in hidden.merging(tints.map { ("tint." + $0.key, $0.value) }, uniquingKeysWith: { a, _ in a }) {
            let target = try #require(themes[to], "\(from) → \(to) is a theme in the kit")
            #expect(target["hidden"] == nil, "\(from) → \(to) is shown")
        }
        for (id, t) in themes where t["hidden"] as? Bool == true { #expect(hidden[id] != nil, "hidden \(id) has a row") }
        #expect(kit["kitVersion"] as? String == "0.2.8")
    }

    /// kit 0.2.5: contrast.capsuleInk holds on the JSON alone: every theme × mode × tone, its ink (resolved, else the
    /// tone) reads the target on the tone's fill over each named card, and a unit off it still reads the floor.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theCapsuleInkHoldsOnTheJSON() throws {
        let kit = try Self.kit()
        let ci = try #require((kit["contrast"] as? [String: Any])?["capsuleInk"] as? [String: Any])
        let target = try #require(ci["target"] as? Double), floor = try #require((ci["deviceBlend"] as? [String: Any])?["floor"] as? Double)
        let fillAlpha = try #require(ci["fillAlpha"] as? Double)
        let alpha = (fillAlpha * 255).rounded() / 255
        let cards = try #require(ci["cards"] as? [String: [String]])
        let resolved = try #require(ci["resolved"] as? [String: [String: [String: [String: Any]]]])
        let themes = try #require(kit["themes"] as? [String: [String: Any]])
        func rgb(_ s: Any?) throws -> LiftRGB {
            let str = try #require(s as? String)
            return LiftRGB(hex: try #require(UInt32(str.dropFirst(), radix: 16)))
        }
        var out: [String] = [], moved = 0
        for (id, t) in themes { for mode in ["light", "dark"] {
            let c = try #require((t[mode] as? [String: Any])?["color"] as? [String: Any])
            for tone in try #require(ci["tones"] as? [String]) {
                let raw = try rgb((c[tone == "danger" ? "red" : tone] as? [String: Any])?["$value"])
                let r = resolved[id]?[mode]?[tone]
                let ink = try r.map { try rgb($0["ink"]) } ?? raw
                if r != nil { moved += 1 }
                for name in try #require(cards[mode]) {
                    let fill = raw.opacity(alpha).over(try rgb((c[name] as? [String: Any])?["$value"]))
                    let step: Int = ink.luminance > fill.luminance ? 1 : -1
                    func ch(_ v: UInt32) -> UInt32 { UInt32(min(255, max(0, Int(v) + step))) }
                    let off = LiftRGB(hex: ch((fill.hex >> 16) & 0xFF) << 16 | ch((fill.hex >> 8) & 0xFF) << 8 | ch(fill.hex & 0xFF))
                    if LiftRGB.contrast(ink, fill) < target || LiftRGB.contrast(ink, off) < floor { out.append("\(id) \(mode) \(tone) on \(name)") }
                }
            }
        } }
        #expect(out.isEmpty, "\(out)")
        #expect(moved > 0, "some tone moves")
        #expect((try #require(kit["rules"] as? [String: String]))["capsuleInk"]?.contains("4.6") == true)
    }

    @Test func generationIsByteStable() throws {
        #expect(try DesignTokensKit.encode() == DesignTokensKit.encode())
    }
}
