//
//  JumpToLatest.swift
//  teemoon
//
//  Jump to the latest message (1.1.2), ported from Android 541d440d and 2832817a: a round chevron floating over the text
//  8pt above the composer panel, its right edge on the send disc's (the maintainer, pm 2026-11-28, "Right-aligned
//  (Recommended)"); no band fades the text under it. The rule, the sizes and the tap's glide are plain values here
//  (JumpToLatestTests); TranscriptViewController feeds them from its own scroll view.
//

/// Final wording (the maintainer, pm 2026-11-27: "jump to latest"); change only with his go. VoiceOver reads it.
/// Outside the iOS guard: JumpCharacterAccess reads it on every platform.
enum JumpToLatestCopy {
    static let label = "jump to latest"
}

#if os(iOS)

import SwiftUI
import UIKit

/// When the button shows: past one viewport from the end; once up, until the end is back within the follow's own
/// re-attach distance, so a reader scrolling back down can still take the jump.
struct JumpToLatestState: Equatable {
    private(set) var visible = false

    static let appearScreens: CGFloat = 1
    static let atEnd: CGFloat = TranscriptViewport.interruptionThreshold

    /// The last message row: none (an empty chat), not laid out (UIKit has not dequeued it), or its bottom.
    enum LastRow: Equatable { case none, notLaidOut, bottom(CGFloat) }

    /// How far the last row's bottom sits below the visible end. A row not laid out counts as far.
    static func distance(lastRow: LastRow, visibleEnd: CGFloat) -> CGFloat {
        switch lastRow {
        case .none: return 0
        case .notLaidOut: return .infinity
        case .bottom(let y): return max(0, y - visibleEnd)
        }
    }

    /// `landing`: the transcript is moving itself (a thread opening, a turn settling, the tap's own glide) and may
    /// only hide the button. Returns whether `visible` changed.
    @discardableResult
    mutating func onGeometry(distance: CGFloat, viewport: CGFloat, landing: Bool = false) -> Bool {
        let was = visible
        if distance <= Self.atEnd {
            visible = false
        } else if distance > viewport * Self.appearScreens, !landing {
            visible = true
        }
        return visible != was
    }

    /// The tap: the button goes at once; the transcript is on its way to the end.
    mutating func onTap() { visible = false }
}

/// The geometry the pick fixed, in points. Font scale is the body style's size over its default 17pt.
enum JumpToLatestGeometry {
    /// The disc's bottom above the composer panel's top.
    static let gap: CGFloat = 8
    /// The send disc's right edge from the screen's: the panel's 16, the send target's 4, half of 44 − 34.
    static let trailing: CGFloat = 25
    static let minTarget: CGFloat = 44
    static let chevronFraction: CGFloat = 0.4
    /// A far tap glides only its last screen; the rest is one snap (`JumpPlan`).
    static let glideScreens: CGFloat = 1

    /// UIKit's body size at each Dynamic Type size (JumpToLatestTests checks it against `UIFont`).
    static func bodyPointSize(_ size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: return 14
        case .small: return 15
        case .medium: return 16
        case .large: return 17
        case .xLarge: return 19
        case .xxLarge: return 21
        case .xxxLarge: return 23
        case .accessibility1: return 28
        case .accessibility2: return 33
        case .accessibility3: return 40
        case .accessibility4: return 47
        case .accessibility5: return 53
        @unknown default: return 17
        }
    }

    static func fontScale(_ size: DynamicTypeSize) -> CGFloat { bodyPointSize(size) / 17 }

    /// 44pt at the default size, 12pt more per step of font scale, capped at 56pt.
    static func disc(fontScale: CGFloat) -> CGFloat { min(max(44 + (fontScale - 1) * 12, 44), 56) }
    static func target(fontScale: CGFloat) -> CGFloat { max(minTarget, disc(fontScale: fontScale)) }

    /// The composer panel's top in the transcript view's coordinates: where the bottom fade cuts the panel's hole.
    static func panelTop(viewHeight: CGFloat, home: CGFloat, band: ChatFadeBand) -> CGFloat {
        viewHeight - home - band.insetHeight + band.chipTop
    }

    /// The touch target with the disc centred in it: the disc's right edge `trailing` in from the screen's, its bottom
    /// `gap` above the panel.
    static func buttonFrame(panelTop: CGFloat, width: CGFloat, fontScale: CGFloat) -> CGRect {
        let disc = disc(fontScale: fontScale), side = target(fontScale: fontScale)
        let midX = width - trailing - disc / 2, midY = panelTop - gap - disc / 2
        return CGRect(x: midX - side / 2, y: midY - side / 2, width: side, height: side)
    }

}

/// The tap's plan (pm 2026-12-03, the Claude/ChatGPT pattern; Android e945e6ec): past `snapScreens` from the end, one
/// unanimated snap to a screen above it, then one glide of that last screen; nearer, the glide alone; Reduce Motion, one
/// snap to the end. The glide starts from rest: a curve that starts at speed lurches out of the snap's long frame.
struct JumpPlan: Equatable {
    /// Written before anything moves; nil leaves the offset where it is.
    let snapTo: CGFloat?
    /// Where the glide starts; nil when the snap is the whole jump.
    let glideFrom: CGFloat?
    let end: CGFloat

    static let snapScreens: CGFloat = 2
    /// pm's cap is 300 ms; Android glides 0.4 s. The cap: the snap's frame already delays the first movement.
    static let duration: CFTimeInterval = 0.3

    static func make(offset: CGFloat, end: CGFloat, viewport: CGFloat, reduceMotion: Bool) -> JumpPlan {
        guard abs(end - offset) > 0.5 else { return JumpPlan(snapTo: nil, glideFrom: nil, end: end) }
        if reduceMotion { return JumpPlan(snapTo: end, glideFrom: nil, end: end) }
        if end - offset > viewport * snapScreens {
            let start = end - viewport * JumpToLatestGeometry.glideScreens
            return JumpPlan(snapTo: start, glideFrom: start, end: end)
        }
        return JumpPlan(snapTo: nil, glideFrom: offset, end: end)
    }

    /// The glide from `from` to `to` (the end, re-read once the snap's rows measured): smoothstep, zero speed at t = 0.
    static func ride(from: CGFloat, to: CGFloat, start: CFTimeInterval) -> FollowGlide {
        FollowGlide(from: from, to: to, start: start, duration: duration, curve: .jump)
    }
}

/// A far jump's rows, built before its snap (Android 4b75502b, JumpPrefetch): the snap's frame built two screens of rich
/// cells at once. Hidden under a still copy of the screen, the offset climbs from below the end to the ride's start a
/// quarter screen a frame, so a frame builds about one row and the ride brings in rows already built. Each step is read
/// against the end as it is that frame: rows realise on the way.
struct JumpBuildAhead: Equatable {
    /// A quarter screen: at most about one tall row a frame; eight frames from below the end to the ride's start.
    static let stepScreens: CGFloat = 0.25
    let viewport: CGFloat
    private(set) var frames = 0

    struct Step: Equatable {
        let offset: CGFloat
        /// The ride's start, a screen above the end: lay it out, show it, and ride from it.
        let landed: Bool
    }

    static var frameCount: Int { Int((1 + JumpToLatestGeometry.glideScreens) / stepScreens) }

    mutating func next(end: CGFloat) -> Step {
        frames += 1
        let start = end - viewport * JumpToLatestGeometry.glideScreens
        let y = end + viewport - viewport * Self.stepScreens * CGFloat(frames)
        return y <= start + 0.5 ? Step(offset: start, landed: true) : Step(offset: y, landed: false)
    }
}

/// The motion: Android's 200 ms in / 150 ms out, eased out and in; Reduce Motion keeps the fade and drops the scale.
enum JumpToLatestMotion {
    static let fadeIn: TimeInterval = 0.2
    static let fadeOut: TimeInterval = 0.15
    static let hiddenScale: CGFloat = 0.8
}

/// The dark disc below iOS 26 and the plate under the glass on 26: the edge is the control's boundary on black.
enum JumpToLatestColors {
    static let fillRGB: UInt32 = 0x3A3A3C
    static let edgeRGB: UInt32 = 0x636366
    static let edgeWidth: CGFloat = 1

    /// Dark: the raised fill (systemGray4's dark value) and its edge. Light: the composer's own surface and hairline.
    static let fill = UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: fillRGB) : .secondarySystemBackground.resolvedColor(with: $0) }
    static let edge = UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: edgeRGB) : .separator.resolvedColor(with: $0) }

}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

struct JumpToLatestButton: View {
    var disc: CGFloat
    var target: CGFloat
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            JumpChevron()
                .stroke(JumpDiscLook.glassAvailable ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(.label)),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: disc * JumpToLatestGeometry.chevronFraction, height: disc * JumpToLatestGeometry.chevronFraction)
                .frame(width: disc, height: disc)
                .modifier(JumpDiscSurface())
                .frame(width: target, height: target)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(JumpToLatestCopy.label)
        .accessibilityIdentifier("chat.jumpToLatest")
    }
}

/// The disc's surface: a plain value, so a test can pin that iOS 26 draws no opaque plate under the glass.
enum JumpDiscLook: Equatable {
    /// iOS 26, both modes (the maintainer, pm 2026-11-28, "True glass, both modes"): Liquid Glass alone, interactive, no plate
    /// under it, so the reply blurs through; the chevron takes the glass's own vibrant label.
    case glass
    /// Before iOS 26, dark: the raised #3A3A3C disc with its edge.
    case solidDark
    /// Before iOS 26, light: the composer's Lift surface, hairline and float.
    case solidLift

    static func of(dark: Bool, glassAvailable: Bool) -> JumpDiscLook {
        if glassAvailable { return .glass }
        return dark ? .solidDark : .solidLift
    }

    @MainActor static var glassAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }
}

/// Draws `JumpDiscLook`: glass alone on iOS 26; before it, the raised dark disc or the light Lift disc.
private struct JumpDiscSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let fill = Color(uiColor: JumpToLatestColors.fill)
        switch JumpDiscLook.of(dark: scheme == .dark, glassAvailable: JumpDiscLook.glassAvailable) {
        case .glass:
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(), in: Circle())
            } else {
                content.background(Circle().fill(fill))
            }
        case .solidDark:
            content.background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(Color(uiColor: JumpToLatestColors.edge), lineWidth: JumpToLatestColors.edgeWidth))
        case .solidLift:
            content.modifier(ComposerSurface(shape: Circle(), fallback: fill, lift: .lift))
                .liftFloat(.lift, shape: Circle(), shadow: \.controlShadow)
        }
    }
}

/// Android's chevron path, point for point.
private struct JumpChevron: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.16, y: rect.minY + rect.height * 0.34))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.68))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.84, y: rect.minY + rect.height * 0.34))
        return p
    }
}

/// The button over the transcript, a sibling of the collection view like its fades. Its frame comes from
/// `JumpToLatestGeometry`; the controller decides when it shows. No band under it: the text runs on behind the disc.
@MainActor
final class JumpToLatestLayer {
    private let host: UIHostingController<JumpToLatestButton>
    private(set) var isShown = false
    private var fontScale: CGFloat?

    init(onTap: @escaping () -> Void) {
        host = UIHostingController(rootView: JumpToLatestButton(disc: 44, target: 44, action: onTap))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        host.view.accessibilityIdentifier = "chat.jumpToLatest.host"
        host.view.alpha = 0
        apply(shown: false)
    }

    func install(in parent: UIViewController) {
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
    }

    func layout(bounds: CGRect, panelTop: CGFloat, fontScale: CGFloat) {
        if fontScale != self.fontScale {
            self.fontScale = fontScale
            host.rootView = JumpToLatestButton(disc: JumpToLatestGeometry.disc(fontScale: fontScale),
                                               target: JumpToLatestGeometry.target(fontScale: fontScale),
                                               action: host.rootView.action)
        }
        let button = JumpToLatestGeometry.buttonFrame(panelTop: panelTop, width: bounds.width, fontScale: fontScale)
        // `bounds` + `center`, not `frame`: the hidden state is a scale transform.
        if host.view.bounds.size != button.size { host.view.bounds = CGRect(origin: .zero, size: button.size) }
        let center = CGPoint(x: button.midX, y: button.midY)
        if host.view.center != center { host.view.center = center }
    }

    func setShown(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        apply(shown: shown)
        let scale = UIAccessibility.isReduceMotionEnabled ? 1 : (shown ? 1 : JumpToLatestMotion.hiddenScale)
        let changes = {
            self.host.view.alpha = shown ? 1 : 0
            self.host.view.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        guard animated else { changes(); return }
        if shown, !UIAccessibility.isReduceMotionEnabled {
            host.view.transform = CGAffineTransform(scaleX: JumpToLatestMotion.hiddenScale, y: JumpToLatestMotion.hiddenScale)
        }
        UIView.animate(withDuration: shown ? JumpToLatestMotion.fadeIn : JumpToLatestMotion.fadeOut,
                       delay: 0,
                       options: [shown ? .curveEaseOut : .curveEaseIn, .beginFromCurrentState, .allowUserInteraction],
                       animations: changes)
    }

    private func apply(shown: Bool) {
        host.view.isUserInteractionEnabled = shown
        host.view.accessibilityElementsHidden = !shown
    }
}

#endif
