//
//  ThemeDecorViews.swift
//  teemoon
//
//  What a theme draws beyond its colours (android ThemeDecor.kt at a dev commit): the display title (plain, sticker or
//  word-art), the procedural background. Each draws nothing extra for the default theme, and nothing
//  decorative on a trust surface. Policy lives in ThemeEngine.swift; the mascot is the jump character (JumpCharacterView.swift).
//

import SwiftUI

/// The chat's title in the theme's display font and title colour; a sticker theme draws it as outlined lettering (a
/// white stroke under the fill and a soft shadow); a palette with a `titleCycle` draws the chat title as word-art. The default
/// theme draws exactly the headline the title block always drew.
struct ThemeTitle: View {
    let text: String
    let place: TitlePlace
    /// False in the chat's title pill: on its frost the sticker's edge reads as a halo (Claude's title has none).
    var sticker = true
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.onTrustSurface) private var onTrustSurface

    var body: some View {
        if theme.type.display == nil && theme.title == .plain && theme.isDefault {
            // One line: a long host name is cut here, never pushed into the back button.
            Text(text).font(.headline).foregroundStyle(.primary).lineLimit(1)
        } else if onTrustSurface {
            // a trust screen takes the theme's colours only: no display face, sticker or word-art
            Text(text).font(.headline).foregroundStyle(theme.tokens(dark: scheme == .dark).title.color).lineLimit(1)
        } else {
            let dark = scheme == .dark
            let cycle = WordArt.cycle(theme, dark: dark, place: place)
            let fill = Self.lettering(text, cycle: cycle, title: theme.tokens(dark: dark).title)
                .font(theme.type.display?.font(size: 17, relativeTo: .headline) ?? .headline)
                .lineLimit(1)
                .minimumScaleFactor(StickerTitle.minScale)
            if theme.title == .sticker && sticker {
                let edge = StickerTitle.edge(dark: dark)
                fill.background {
                    StickerEdge(text: text, font: theme.type.display, edge: edge,
                                colour: edge.groundColoured ? theme.tokens(dark: dark).ground.color : .white)
                }
            } else {
                fill
            }
        }
    }

    /// One Text, so it truncates and reads out as one: each character its word-art colour, else the title colour.
    static func lettering(_ text: String, cycle: [LiftRGB], title: LiftRGB) -> Text {
        guard !cycle.isEmpty else { return Text(text).foregroundColor(title.color) }
        var out = AttributedString()
        for run in WordArt.colours(text, cycle: cycle) {
            var piece = AttributedString(String(run.character))
            piece.foregroundColor = (run.colour ?? title).color
            out += piece
        }
        return Text(out)
    }
}

/// The sticker's edge: the lettering stroked `edge.stroke` wide (eight offset copies — SwiftUI Text has no stroke), white
/// with a soft drop shadow in light, thin in the ground's colour in dark (StickerTitle.edge). Decoration: hidden from
/// VoiceOver. It shrinks with the fill: same text, font, line limit and scale floor in the fill's frame.
private struct StickerEdge: View {
    let text: String
    let font: ThemeFont?
    let edge: StickerTitle.Edge
    let colour: Color

    var body: some View {
        let r = edge.stroke / 2
        let base = Text(text).font(font?.font(size: 17, relativeTo: .headline) ?? .headline).foregroundStyle(colour)
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let a = Double(i) * .pi / 4
                base.offset(x: r * cos(a), y: r * sin(a))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(StickerTitle.minScale)
        .shadow(color: .black.opacity(edge.shadowOpacity), radius: edge.shadowOpacity > 0 ? StickerTitle.drop : 0,
                y: edge.shadowOpacity > 0 ? StickerTitle.drop : 0)
        .accessibilityHidden(true)
    }
}

/// The theme's pattern over the chat's ground: nothing for a theme without one, on a trust surface, or while a trust
/// screen is up over the chat (`trustPresented`). Drawn in the view's own coordinates; the art anchors to
/// its bottom.
struct ThemePattern: View {
    var trustPresented = false
    /// A tiled pattern only, never a placed element: a page draws no palm (android themePattern(art = false)).
    var tiledOnly = false
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.onTrustSurface) private var onTrustSurface

    var body: some View {
        if let bg = theme.background, !(tiledOnly && bg.kind == .art),
           ThemeDecor.allowed(onTrustSurface: onTrustSurface, trustPresented: trustPresented) {
            let colour = bg.colour(dark: scheme == .dark).color
            if bg.kind == .art, let art = bg.art, let place = bg.place {
                // Screen-sized (this view ignores the safe area): where the mock puts it, in the view's coordinates.
                GeometryReader { geo in
                    let r = place.rect(in: geo.size, aspect: ThemeArt.aspect(of: art))
                    Image(art).renderingMode(.template).resizable()
                        .foregroundStyle(colour)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .accessibilityIdentifier("theme.pattern")
            } else if bg.kind == .art, let art = bg.art {
                Image(art).renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(colour)
                    .frame(width: bg.size)
                    .padding([.trailing, .bottom], bg.spacing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("theme.pattern")
            } else {
                Canvas { ctx, size in Self.draw(bg, colour: colour, in: &ctx, size: size) }
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("theme.pattern")
            }
        }
    }

    static func draw(_ bg: ThemeBackground, colour: Color, in ctx: inout GraphicsContext, size: CGSize) {
        let sp = max(bg.spacing, 1), sz = bg.size
        let cols = Int((size.width / sp).rounded(.up)), rows = Int((size.height / sp).rounded(.up))
        switch bg.kind {
        case .dots:
            var p = Path()
            for i in 0...cols { for j in 0...rows {
                let c = CGPoint(x: CGFloat(i) * sp + sp / 2, y: CGFloat(j) * sp + sp / 2)
                p.addEllipse(in: CGRect(x: c.x - sz, y: c.y - sz, width: sz * 2, height: sz * 2))
            } }
            ctx.fill(p, with: .color(colour))
        case .tiles:
            var p = Path()
            for i in 0...cols { for j in 0...rows where (i + j) % 2 == 0 {
                p.addRect(CGRect(x: CGFloat(i) * sp, y: CGFloat(j) * sp, width: sp, height: sp))
            } }
            ctx.fill(p, with: .color(colour))
        case .scanlines:
            var p = Path()
            for j in 0...rows { p.addRect(CGRect(x: 0, y: CGFloat(j) * sp, width: size.width, height: sz)) }
            ctx.fill(p, with: .color(colour))
        case .stripes:
            var p = Path()
            for k in -1...(Int(((size.width + size.height) / sp).rounded(.up)) + 1) {
                let c = CGFloat(k) * sp
                p.move(to: CGPoint(x: c, y: 0)); p.addLine(to: CGPoint(x: c - size.height, y: size.height))
            }
            ctx.stroke(p, with: .color(colour), lineWidth: sz)
        case .glow:
            let centre = CGPoint(x: size.width / 2, y: size.height)
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .radialGradient(Gradient(colors: [colour, .clear]), center: centre, startRadius: 0,
                                           endRadius: max(size.height * 0.7, 1)))
        case .art:
            break
        }
    }
}

/// A background element's own aspect (height / width), from its asset; 1 when the asset is missing.
enum ThemeArt {
    static func aspect(of name: String) -> CGFloat {
        #if canImport(UIKit)
        guard let s = UIImage(named: name)?.size, s.width > 0 else { return 1 }
        #else
        guard let s = NSImage(named: name)?.size, s.width > 0 else { return 1 }
        #endif
        return s.height / s.width
    }
}

/// The empty chat's moon (or any mark) lifted a mark-height clear above the theme's placed background element, given
/// the pattern's frame in global coordinates. Nothing for a theme without one. Read outside the offset: no feedback.
struct ClearOfThemeArt: ViewModifier {
    let patternRoot: CGRect
    @Environment(\.theme) private var theme
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        // Measured OUTSIDE the offset: inside it the lift moves the frame it is computed from, and the moon never settles.
        content
            .offset(y: -lift)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }

    private var lift: CGFloat {
        guard let bg = theme.background, bg.kind == .art, let art = bg.art, let place = bg.place,
              patternRoot.height > 0, frame.height > 0 else { return 0 }
        return place.lift(in: patternRoot.size, aspect: ThemeArt.aspect(of: art), markTop: frame.minY - patternRoot.minY,
                          mark: frame.height, gap: frame.height)
    }
}

/// The app's fonts at its root: the user's design and width, and the theme's body font as the default of every Text
/// below that names no font of its own (android: the typography's body slots), and for the composer through
/// `\.themeBodyFont`. Nav bars, alerts and the keyboard are the system's.
struct AppFonts: ViewModifier {
    let theme: ThemeTokens
    let design: AppFontDesign
    let width: AppFontWidth

    func body(content: Content) -> some View {
        let f = theme.type.body(design: design, width: width)
        // `.font(nil)` is the default font: no branch, so a theme change never rebuilds what is under it.
        content.font(f?.font(size: 17, relativeTo: .body)).environment(\.themeBodyFont, f)
            // nil at the standard ones: a design or width in the environment, even .default / .standard, resolves every
            // font through the system's and draws a bundled font in SF (AppFontsTests).
            .fontDesign(design == .standard ? nil : design.getFontDesign())
            .fontWidth(width == .standard ? nil : width.getFontWidth())
    }
}

/// The root's body font at a size of the row's own: the theme's where AppFonts gives one, else the system's, regular as a
/// settings row label. Words in a page of ours that need a size take this, never a bare `scaledFont` (it drops the theme).
private struct ThemeBodySized: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    @Environment(\.themeBodyFont) private var face

    func body(content: Content) -> some View {
        if let face {
            content.font(face.font(size: size, relativeTo: ScaledText.nearestStyle(to: size)).weight(weight))
        } else {
            content.scaledFont(size: size, weight: weight)
        }
    }
}

extension View {
    func themeBodyFont(size: CGFloat, weight: Font.Weight = .regular) -> some View {
        modifier(ThemeBodySized(size: size, weight: weight))
    }

    /// A page's title in the theme's display face and sticker (ThemeTitle), as the chat's; the bar's own title stays for
    /// the back button and VoiceOver. The default theme draws the headline the bar always drew.
    /// `spoken`: what VoiceOver reads for it when the words alone say too little.
    func themeNavigationTitle(_ text: String, spoken: String? = nil, place: TitlePlace) -> some View {
        navigationTitle(text)
        #if os(iOS)
            .toolbar { ToolbarItem(placement: .principal) { ThemeTitle(text: text, place: place).accessibilityLabel(spoken ?? text).accessibilityAddTraits(.isHeader) } }
        #endif
    }

    /// The theme's outline round `shape` when `applies` (an outlined bubble, the composer, a ringed send); nothing at width 0.
    func themeOutline(_ theme: ThemeTokens, dark: Bool, shape: some InsettableShape, applies: Bool = true) -> some View {
        overlay(shape.strokeBorder(theme.tokens(dark: dark).outline.color,
                                   lineWidth: applies ? theme.shape.outlineWidth : 0))
    }

    /// The theme's rim round an accent fill (2 pt); nothing for a theme without one.
    func themeRim(_ theme: ThemeTokens, dark: Bool, shape: some InsettableShape, applies: Bool = true) -> some View {
        let rim = theme.tokens(dark: dark).rim
        return overlay(shape.strokeBorder(rim?.color ?? .clear, lineWidth: applies && rim != nil ? ThemeDecor.rimWidth : 0))
    }
}

#if os(iOS)
/// What the transcript's edge fades draw where they hide the text: the chat's own ground and pattern at the window's size
/// (ChatView's full-bleed background), so the theme runs under the title and the composer. Never plain ground over a
/// pattern: that is the band the maintainer saw (2026-11-30, ChatBackdropTests).
enum ChatBackdrop {
    struct Source: Equatable {
        let theme: ThemeTokens
        let dark: Bool
    }

    /// Nil: a theme with no pattern (the plain dim is the same picture), or a trust screen up over the chat.
    static func source(theme: ThemeTokens, dark: Bool, decorHidden: Bool) -> Source? {
        guard theme.background != nil, !decorHidden else { return nil }
        return Source(theme: theme, dark: dark)
    }

    @MainActor static func render(_ source: Source, size: CGSize, scale: CGFloat) -> UIImage? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        let traits = UITraitCollection(userInterfaceStyle: source.dark ? .dark : .light)
        let picture = ZStack {
            Color(uiColor: source.theme.uiGround.resolvedColor(with: traits))
            ThemePattern()
        }
        .frame(width: size.width, height: size.height)
        .environment(\.theme, source.theme)
        .environment(\.colorScheme, source.dark ? .dark : .light)
        let renderer = ImageRenderer(content: picture)
        renderer.scale = scale
        return renderer.uiImage
    }
}
#endif
