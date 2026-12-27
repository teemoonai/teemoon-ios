//
//  Lift.swift
//  teemoon
//
//  Light's look, "Lift" (1.1.2; picked on Android, the maintainer 2026-11-25 "Lift is good"; android 671fb25d, f77c41b4).
//  Every Lift colour resolves to the system colour dark already drew, and `LiftStyle.current` is nil in dark:
//  never give a token a dark value of its own, or dark stops being the 1.1.1 look.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// An sRGB colour as the spec writes it: hex and alpha. Plain data, so the contrast test reads the same numbers.
struct LiftRGB: Equatable, Sendable {
    let hex: UInt32
    var alpha: Double = 1

    var r: Double { Double((hex >> 16) & 0xFF) / 255 }
    var g: Double { Double((hex >> 8) & 0xFF) / 255 }
    var b: Double { Double(hex & 0xFF) / 255 }

    func opacity(_ a: Double) -> LiftRGB { LiftRGB(hex: hex, alpha: a) }

    /// Alpha composited over an opaque ground.
    func over(_ ground: LiftRGB) -> LiftRGB {
        func ch(_ f: Double, _ b: Double) -> UInt32 { UInt32(((f * alpha + b * (1 - alpha)) * 255).rounded()) }
        return LiftRGB(hex: ch(r, ground.r) << 16 | ch(g, ground.g) << 8 | ch(b, ground.b))
    }

    /// WCAG 2.x relative luminance.
    var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func contrast(_ a: LiftRGB, _ b: LiftRGB) -> Double {
        let (la, lb) = (a.luminance, b.luminance)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

/// Lift's sizes (round2b NOTES.md "Tokens"; android LightStyle.LIFT). A shadow is Compose's elevation drawn as
/// iOS draws one: `y` down, `radius` the blur, colour the ink at `opacity`.
struct LiftStyle: Equatable, Sendable {
    struct Shadow: Equatable, Sendable { let opacity: Double; let radius: CGFloat; let y: CGFloat }

    var hairlineWidth: CGFloat = 0.5
    /// Header capsules and the composer (android 10dp), cards (3dp), the user bubble (2dp).
    var controlShadow = Shadow(opacity: 0.10, radius: 7, y: 4)
    var cardShadow = Shadow(opacity: 0.08, radius: 2, y: 1)
    /// 1.2.0: the user bubble is flat (android LiftMeasureTest pins its elevation at 0).
    var bubbleShadow = Shadow(opacity: 0, radius: 0, y: 0)
    var cardRadius: CGFloat = 14
    /// The transcript's side margins and the gap from one turn to the next (dark: 16 and 32, `.padding()` each side).
    var transcriptMargin: CGFloat = 22
    var turnGap: CGFloat = 24
    /// Replies read 17 / 26.
    var replyLineHeight: CGFloat = 26
    /// Section labels: mono 11 / 14, 0.12em, lowercase.
    var sectionLabelSize: CGFloat = 11
    var sectionLabelTracking: CGFloat = 0.12

    static let lift = LiftStyle()

    /// Lift in light, nil in dark: a call site that gets nil draws exactly what it drew through 1.1.1.
    static func current(_ scheme: ColorScheme) -> LiftStyle? { scheme == .light ? .lift : nil }
}

/// A token as a SwiftUI colour. Theme-aware surfaces read `ThemeTokens.uiSurface(_:defaultDark:)`.
enum LiftTone {
    static func of(_ rgb: LiftRGB) -> Color { Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: rgb.alpha) }
}

extension View {
    /// A Lift floating object's edge and shadow. No-op without a style.
    func liftFloat(_ lift: LiftStyle?, shape: some InsettableShape, shadow: KeyPath<LiftStyle, LiftStyle.Shadow>,
                   edge: LiftRGB? = nil) -> some View {
        modifier(LiftFloat(lift: lift, shape: shape, shadow: shadow, edge: edge))
    }
}

private struct LiftFloat<S: InsettableShape>: ViewModifier {
    let lift: LiftStyle?
    let shape: S
    let shadow: KeyPath<LiftStyle, LiftStyle.Shadow>
    /// nil: the theme's hairline.
    let edge: LiftRGB?
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let s = lift?[keyPath: shadow]
        content
            .overlay(shape.strokeBorder(LiftTone.of(edge ?? theme.light.hairline), lineWidth: lift?.hairlineWidth ?? 0)
                .opacity(lift == nil ? 0 : 1))
            .shadow(color: LiftTone.of(theme.light.ink.opacity(s?.opacity ?? 0)), radius: s?.radius ?? 0, y: s?.y ?? 0)
    }
}

/// The theme's ink on the hierarchical styles (`.primary`, `.secondary`, `.tertiary`). Light takes all three; dark keeps
/// the system's primary and secondary and takes the tertiary, #78787C, a glyph at 3:1 on #2C2C2E (1.2.0, 2026-11-29;
/// the system's was 2.33). Always the same modifier: an `if` on the scheme would rebuild the tree and drop its state.
struct LiftInk: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let lift = LiftStyle.current(scheme) != nil
        let t = theme.tokens(for: scheme)
        content.foregroundStyle(
            lift ? AnyShapeStyle(t.ink.color) : AnyShapeStyle(HierarchicalShapeStyle.primary),
            lift ? AnyShapeStyle(t.ink2.color) : AnyShapeStyle(HierarchicalShapeStyle.secondary),
            AnyShapeStyle(t.ink3.color))
    }
}

/// A transcript row's padding: the system default on every side in dark (`.padding()`), Lift's 22 margins and
/// 12 above and below (24 between turns) in light. The streaming row and the saved row must take the same one.
struct TranscriptRowPadding: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.windowLayout) private var windowLayout

    /// nil: the system's default amount, exactly what `.padding()` draws. Split's side margin is ChatColumn's in light and
    /// dark alike, so the composer that shares it is one width in both ( round 5).
    static func insets(_ lift: LiftStyle?, layout: WindowLayout = .stack) -> (horizontal: CGFloat?, vertical: CGFloat?) {
        let side: CGFloat? = layout == .split ? ChatColumn.margin : lift?.transcriptMargin
        guard let lift else { return (side, nil) }
        return (side, lift.turnGap / 2)
    }

    func body(content: Content) -> some View {
        let i = Self.insets(LiftStyle.current(colorScheme), layout: windowLayout)
        content.padding(.horizontal, i.horizontal).padding(.vertical, i.vertical)
    }
}

extension View {
    func transcriptRowPadding() -> some View { modifier(TranscriptRowPadding()) }
}

/// A grouped list's section label: Lift's mono key in light (11, 0.12 em, secondary; the text's own case). Dark gets
/// the label untouched, so it keeps whatever the call site styled.
struct LiftSectionLabel: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if let lift = LiftStyle.current(colorScheme) {
            content
                .scaledFont(size: lift.sectionLabelSize, design: .monospaced)
                .tracking(lift.sectionLabelSize * lift.sectionLabelTracking)
                .foregroundStyle(LiftTone.of(theme.light.ink2))
        } else {
            content
        }
    }
}

extension View {
    /// A grouped page's section header (settings, the chats list): never give one a font, case or ink of its own.
    func listSectionHeader() -> some View { textCase(.lowercase).modifier(LiftSectionLabel()) }
}

/// Lift's send: its idle disc is a colour of its own, so the plain style's disabled dimming must not grey it again.
/// Dark keeps `.plain`. Pressed dims as `.plain` does.
struct LiftSendButtonStyling: ViewModifier {
    let lift: Bool

    func body(content: Content) -> some View {
        if lift {
            content.buttonStyle(LiftPressStyle())
        } else {
            content.buttonStyle(.plain)
        }
    }

    private struct LiftPressStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

/// The where chip's `model · place` (android ComposerPanel.fitNameAndPlace): the name keeps its width; the place shows
/// whole beside it or drops whole (with its dot), never shortened.
/// Subviews: the name, then the dot-and-place.
struct NameThenPlaceLayout: Layout {
    var spacing: CGFloat = 6
    var placeFloor: CGFloat = 28

    /// The widths the two get in `width`: the place is 0 when it drops; the name never goes under `nameFloor`.
    static func widths(available width: CGFloat?, name: CGFloat, place: CGFloat, spacing: CGFloat,
                       floor: CGFloat, nameFloor: CGFloat = 0) -> (name: CGFloat, place: CGFloat) {
        guard let width else { return (name, place) }
        // Whole or not at all: a truncated place says less than the glyph already does (2026-12-01, both apps).
        if name + spacing + place <= width { return (name, place) }
        return (max(min(name, nameFloor), min(name, max(width, 0))), 0)
    }

    /// Never report less than the name's floor (its width at a 0 proposal): a row told 0 draws its next item on the name.
    private func split(_ width: CGFloat?, _ subviews: Subviews) -> (name: CGFloat, place: CGFloat) {
        guard subviews.count == 2 else { return (0, 0) }
        let n = subviews[0].sizeThatFits(.unspecified).width
        let p = subviews[1].sizeThatFits(.unspecified).width
        let nameFloor = subviews[0].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
        return Self.widths(available: width, name: n, place: p, spacing: spacing, floor: placeFloor, nameFloor: nameFloor)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = split(proposal.width, subviews)
        let h = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: w.name + (w.place > 0 ? spacing + w.place : 0), height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        // The bounds it was given, not the proposal: the two can differ, and the row placed its neighbours by the bounds.
        let w = split(bounds.width, subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: w.name, height: bounds.height))
        if w.place > 0 {
            subviews[1].place(at: CGPoint(x: bounds.minX + w.name + spacing, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: w.place, height: bounds.height))
        } else {
            // Dropped: a Layout cannot hide a subview, so it goes far past the chip's end, where nothing shows it.
            subviews[1].place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.midY), anchor: .leading, proposal: .zero)
        }
    }
}
