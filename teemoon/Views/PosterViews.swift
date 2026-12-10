//
//  PosterViews.swift
//  teemoon
//
//  1.2.0: the packed poster's pieces (android CoconutV4.kt at b8da5ec0). Layout
//  only; the data and every rule (the starburst, the caption's place, the lead, the fit, the right end) are
//  PosterStyle.swift. Never decide trust here.
//

import SwiftUI

extension EnvironmentValues {
    /// The poster in force, for views hosted outside the chat's environment (transcript rows); nil: the plain chrome.
    @Entry var posterStyle: PosterStyle? = nil
}

extension PosterStyle {
    func face(_ size: CGFloat) -> Font { .custom(font.rawValue, fixedSize: size) }
}

/// The packed title block: ONE frame round the banner and the cells strip (lock · provider, the caption, the date); the
/// starburst and the peek over the banner's right end.
struct CanTitleBar: View {
    let poster: PosterStyle
    let title: String
    let caption: String?
    /// A degraded trust state (soft degrade, hard block, mismatch, degraded, incident).
    let captionAlert: Bool
    /// The caption's trust colour (the plain title's), for a degraded state.
    var captionColor: Color = .secondary
    let captionInBanner: Bool
    let stamp: Bool
    let place: String?
    let date: String?
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.chatDecorHidden) private var decorHidden
    @State private var banner = CGSize(width: 0, height: 44)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                bannerView
                cells
            }
            .overlay(Rectangle().strokeBorder(poster.frame.color, lineWidth: poster.frameWidth))
            // A degraded trust state leaves the poster, in its own trust colour; never the poster's red (rule "a").
            if captionAlert, let caption {
                Text(caption).font(.caption).foregroundStyle(captionColor).lineLimit(2).padding(.leading, 6)
            }
        }
        .padding(.horizontal, 6)
    }

    private var bannerView: some View {
        let room = CanTitleLayout.titleEndRoom(stamp: stamp, scale: scale)
        let text = title.lowercased()
        let fit = CanTitleFit.fit(room: banner.width - 11 - room, max: poster.titleMax * scale, min: poster.titleMin * scale) {
            PosterMeasure.lineWidth(text, font: poster.font, size: $0)
        }
        let frames = CanTitleLayout.frames(width: banner.width, banner: banner.height, scale: scale, stamp: stamp)
        return Text(text)
            .font(poster.face(fit.size))
            .foregroundStyle(poster.title.ink.color)
            .lineLimit(fit.lineLimit).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 11).padding(.top, 5).padding(.bottom, 4).padding(.trailing, room)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(poster.title.fill.color)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { banner = $0 }
            .overlay(alignment: .topLeading) {
                // The pin-up is never on a trust surface: none while one is up over the chat.
                if !decorHidden {
                    Image(poster.artPeek).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: frames.peek.width, height: frames.peek.height)
                        .offset(x: frames.peek.minX, y: frames.peek.minY)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                if let s = frames.stamp {
                    CanStarburst(word: poster.stampWord, ink: poster.stamp, side: s.width, tilt: poster.stampTilt,
                                 wordSize: CanTitleLayout.stampWordSize(scale: scale, banner: banner.height), font: poster)
                        .offset(x: s.minX, y: s.minY)
                        .accessibilityIdentifier("poster.stamp")
                }
            }
    }

    /// The strip: lock · provider, the where-line, the date. At accessibility sizes a where-line that does not fit whole
    /// takes its own line under the ends, still on the strip's white.
    private var cells: some View {
        Group {
            if typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { placeCell; captionCell(lines: 1, minScale: 1); dateCell }
                    VStack(spacing: 0) {
                        HStack(spacing: 0) { placeCell; poster.captionCell.fill.color.frame(maxWidth: .infinity); dateCell }
                        captionCell(lines: 2, minScale: CanTitleLayout.captionMinScale)
                    }
                }
            } else {
                HStack(spacing: 0) { placeCell; captionCell(lines: 1, minScale: CanTitleLayout.captionMinScale); dateCell }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var placeCell: some View {
        if let place {
            HStack(spacing: 4) {
                Image(systemName: captionInBanner ? "lock.fill" : "lock.open.fill").font(.system(size: 11 * scale, weight: .bold))
                Text(place.lowercased()).font(poster.face(13 * scale)).lineLimit(1)
            }
            .foregroundStyle(poster.providerCell.ink.color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxHeight: .infinity)
            .background(poster.providerCell.fill.color)
            .layoutPriority(1)
        }
    }

    /// The where-line never draws under the frame; the ends keep their width, it shrinks to `minScale`, then is cut.
    private func captionCell(lines: Int, minScale: CGFloat) -> some View {
        Text(captionAlert ? "" : caption ?? "")
            .font(poster.face(CanTitleLayout.captionText * scale))
            .lineLimit(lines).minimumScaleFactor(minScale).truncationMode(.tail)
            .foregroundStyle(poster.captionCell.ink.color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(poster.captionCell.fill.color)
    }

    @ViewBuilder private var dateCell: some View {
        if let date {
            Text(date).font(poster.face(13 * scale)).lineLimit(1)
                .foregroundStyle(poster.dateCell.ink.color)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .frame(maxHeight: .infinity)
                .background(poster.dateCell.fill.color)
                .layoutPriority(1)
                .accessibilityIdentifier("poster.date")
        }
    }
}

/// The mock's starburst polygon.
struct StarburstShape: Shape {
    private static let points: [CGFloat] = [50,0, 61,13, 77,6, 80,22, 96,25, 89,40, 100,52, 88,63, 94,79, 77,81, 72,97, 58,89,
                                            45,100, 36,86, 19,93, 17,76, 2,70, 11,56, 0,43, 13,34, 8,18, 25,17, 30,2, 44,11]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        for i in stride(from: 0, to: Self.points.count, by: 2) {
            let pt = CGPoint(x: rect.minX + Self.points[i] / 100 * rect.width, y: rect.minY + Self.points[i + 1] / 100 * rect.height)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

struct CanStarburst: View {
    let word: String
    let ink: PosterInk
    let side: CGFloat
    let tilt: Double
    let wordSize: CGFloat
    let font: PosterStyle

    var body: some View {
        // Its own ink as an edge: a yellow burst on the yellow banner is otherwise invisible.
        StarburstShape().fill(ink.fill.color)
            .overlay { StarburstShape().stroke(ink.ink.color, lineWidth: 2) }
            .overlay { Text(word).font(font.face(wordSize)).foregroundStyle(ink.ink.color).lineLimit(1).fixedSize() }
            .frame(width: side, height: side)
            .rotationEffect(.degrees(tilt))
    }
}

/// A column down a screen edge: vertical text of the chat's real facts, reading top to bottom.
struct CanColumn: View {
    let text: String
    let ink: PosterInk
    let width: CGFloat
    let poster: PosterStyle
    @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 11

    var body: some View {
        Rectangle().fill(ink.fill.color).frame(width: width)
            .overlay(alignment: .topLeading) {
                Text(text).font(poster.face(size)).tracking(1.5).foregroundStyle(ink.ink.color).lineLimit(1).fixedSize()
                    .rotationEffect(.degrees(90), anchor: .topLeading)
                    .offset(x: (width + size * 1.35) / 2, y: 6)
            }
            .clipped()
            .accessibilityElement().accessibilityLabel(text)
    }
}

/// A sticker: tilted, with a hard offset shadow (a solid copy behind it). The tilt is static: nothing for Reduce Motion.
struct CanSticker: ViewModifier {
    let style: StickerStyle

    func body(content: Content) -> some View {
        content
            .foregroundStyle(style.ink.color)
            .background(style.fill.color)
            .background(style.shadow.color.offset(x: style.shadowSize, y: style.shadowSize))
            .rotationEffect(.degrees(style.tilt))
    }
}

/// A reply on its panel (`index` picks the panel in the cycle), the panel's inks inside, its fine print under it.
struct CanReplyPanel<Content: View>: View {
    let poster: PosterStyle
    let index: Int
    let finePrint: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var appScheme

    var body: some View {
        let panel = poster.panel(index)
        VStack(spacing: 0) {
            content()
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(panel.ink.color)
                .tint(panel.link.color)
                .environment(\.colorScheme, panel.fill.luminance < 0.4 ? .dark : .light)
                .environment(\.canPanel, panel)
                .environment(\.appColorScheme, appScheme)
                .background(panel.fill.color)
            if let finePrint {
                Text(finePrint).font(poster.face(11)).lineLimit(1)
                    .foregroundStyle(panel.finePrint.ink.color)
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(panel.finePrint.fill.color)
            }
        }
    }
}

/// The width a reply panel's content last measured: a new row starts from it instead of 0.
@MainActor enum CanPanelWidth { static var last: CGFloat = 0 }

extension EnvironmentValues {
    /// The reply panel a body sits on (its lead colour); nil off a panel.
    @Entry var canPanel: PanelStyle? = nil
    /// The app's own colour scheme, kept by a panel that overrides `colorScheme` for its content (OffPanel).
    @Entry var appColorScheme: ColorScheme? = nil
}

/// Content presented FROM a panel (a sheet, a full-screen cover) takes the app's own surface back: its colour scheme,
/// primary ink and the theme's tint. A sheet inherits its presenter's environment, and the panel's dark ink on the
/// app's dark sheet left the sources unreadable (the maintainer's phone, pm 2026-11-30 18:20; OffPanelTests).
struct OffPanel: ViewModifier {
    @Environment(\.canPanel) private var panel
    @Environment(\.appColorScheme) private var app
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if panel != nil, let app {
            content
                .environment(\.canPanel, nil)
                .environment(\.colorScheme, app)
                .foregroundStyle(Color.primary)
                .tint(theme.accentColor)
        } else {
            content
        }
    }
}

extension View {
    /// The presented content's root, when it can be presented from inside a reply panel.
    func offPanel() -> some View { modifier(OffPanel()) }
}

/// The lead line: the reply's own first words, big, on its panel's lead colour, outlined where the panel says.
struct CanLeadLine: View {
    let text: String
    let size: CGFloat
    let panel: PanelStyle
    let poster: PosterStyle

    var body: some View {
        let base = Text(text).font(poster.face(size))
        base.foregroundStyle(panel.lead.color)
            .background {
                if let outline = panel.leadOutline {
                    ZStack {
                        ForEach(0..<8, id: \.self) { i in
                            let a = Double(i) * .pi / 4
                            base.foregroundStyle(outline.color).offset(x: 1.5 * cos(a), y: 1.5 * sin(a))
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The empty chat as a can face: the hero, a banner for each thing TRUE of this chat (where it goes; the verdict's own
/// caption only when verified), the approved claims, then the striped ground with the figure.
struct CanFace: View {
    let poster: PosterStyle
    let place: String?
    let verifiedCaption: String?
    /// The hero's step for a short band (CanHero.scales; ChatView's ViewThatFits): 1 full, -1 the smallest, 0 none.
    var heroScale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.chatDecorHidden) private var decorHidden
    @State private var width: CGFloat = 340

    private var heroSize: CGFloat {
        CanHero.size(width: width, widthAtMax: PosterMeasure.lineWidth(CanHero.word, font: poster.font, size: CanHero.maxSize),
                     scale: heroScale)
    }

    var body: some View {
        VStack(spacing: 0) {
            if heroScale != 0 { ZStack {
                hero.foregroundStyle(poster.heroShadow.color).offset(x: 5, y: 5)
                hero.foregroundStyle(poster.hero.ink.color)
                    .background { ForEach(0..<8, id: \.self) { i in
                        let a = Double(i) * .pi / 4
                        hero.foregroundStyle(poster.heroOutline.color).offset(x: 3 * cos(a), y: 3 * sin(a))
                    } }
            }
            .frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 10)
            .background(poster.hero.fill.color)
            .accessibilityHidden(true) }
            if let place { line(place.lowercased(), size: 26, ink: poster.faceProvider) }
            if let verifiedCaption { line(verifiedCaption, size: 20, ink: poster.faceCaption).accessibilityIdentifier("poster.faceCaption") }
            ForEach(poster.faceClaims, id: \.text) { line($0.text, size: 17, ink: $0.ink, lines: 2) }
            ground
        }
        .overlay(Rectangle().strokeBorder(poster.frame.color, lineWidth: poster.frameWidth))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var hero: some View {
        Text(CanHero.word).font(poster.face(heroSize)).lineLimit(1).fixedSize()
    }

    private func line(_ text: String, size: CGFloat, ink: PosterInk, lines: Int = 1) -> some View {
        Text(text).font(poster.face(size * scale)).lineLimit(lines).minimumScaleFactor(lines == 1 ? 0.6 : 1)
            .foregroundStyle(ink.ink.color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ink.fill.color)
    }

    private var ground: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(poster.faceGround[0].color))
            let w: CGFloat = 19
            var x = -size.height
            while x < size.width {
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                p.addLine(to: CGPoint(x: x + size.height + w, y: 0)); p.addLine(to: CGPoint(x: x + w, y: size.height))
                p.closeSubpath()
                ctx.fill(p, with: .color(poster.faceGround[1].color))
                x += 2 * w
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The mock's figure, a little right of centre, standing in the ground: its head no higher than the ground's top
        // (CanTitleLayout.figureHeight) and cut at the face's frame, so it never covers a claim line or shows under the
        // composer.
        .overlay(alignment: .bottom) {
            GeometryReader { g in
                let h = CanHero.artHeight(ground: g.size.height, decorHidden: decorHidden)
                Image(poster.art).resizable().aspectRatio(contentMode: .fit)
                    .frame(height: h)
                    .rotationEffect(.degrees(-3))
                    .position(x: g.size.width * 0.58, y: g.size.height - h / 2 + CanTitleLayout.figureDrop)
                    .accessibilityHidden(true)
            }
            .clipped()
        }
    }
}

/// The controls row above a poster's title block: plain square glyphs, a 44 pt target each.
struct CanControl: View {
    let systemImage: String
    var id: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 18, weight: .regular))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityIdentifier(id ?? "")
    }
}

/// The composer on the poster's framed red panel, the light palette inside it (a white field, black ink). Nothing
/// without a poster.
struct PosterComposerFrame: ViewModifier {
    let poster: PosterStyle?
    /// The red panel's top above the field: the edge the jump character stands on.
    static let topInset: CGFloat = 11

    func body(content: Content) -> some View {
        if let poster {
            content
                .environment(\.colorScheme, .light)
                .padding(.horizontal, 12).padding(.top, Self.topInset).padding(.bottom, 15)
                .background(poster.composerGround.color)
                .overlay(Rectangle().strokeBorder(poster.frame.color, lineWidth: poster.frameWidth))
        } else {
            content
        }
    }
}

#if os(iOS)
/// The chats list: inset-grouped, or square plain rows under a poster.
struct PosterListStyle: ViewModifier {
    let squared: Bool

    func body(content: Content) -> some View {
        if squared { content.listStyle(.plain) } else { content.listStyle(.insetGrouped) }
    }
}

/// A row under a poster: a square card inset by the page margin, the ground showing at both sides (android v4's list).
/// A plain list's own row fill runs edge to edge, so the card is drawn here and the system separator is off.
struct PosterListRow: ViewModifier {
    let squared: Bool
    @Environment(\.theme) private var theme
    private static let margin: CGFloat = 16

    func body(content: Content) -> some View {
        if squared {
            content
                .listRowInsets(EdgeInsets(top: 8, leading: Self.margin + 16, bottom: 8, trailing: Self.margin + 16))
                .listRowSeparator(.hidden)
                .listRowBackground(
                    Rectangle().fill(theme.dynamic(\.card))
                        // not .hairline: dynamic() drops its alpha, which drew solid ink
                        .overlay(Rectangle().strokeBorder(theme.dynamic(\.separator), lineWidth: 1))
                        .padding(.horizontal, Self.margin))
        } else {
            content
        }
    }
}
#endif
