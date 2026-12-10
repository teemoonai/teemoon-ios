//
//  ThemeMotion.swift
//  teemoon
//
//  A theme's motion (the maintainer in pm, 2026-11-30: "Yes include motion settings"). 1.2.0 ships ONE set: every theme moves
//  with teemoon's, and teemoon's set is exactly the motion the app had before themes (pm 2026-11-30, after the feel
//  clips: "I honestly cant tell much difference"). A theme sets `ThemeTokens.motion` in a later release; call sites
//  ask for a job (docs/MOTION.md), never for a theme. The follow, jump, shake, breath and bob stay fixed constants.
//

import SwiftUI

/// A cubic-bezier easing, (x1, y1) and (x2, y2) as CSS and Compose write it.
struct CubicBezier: Equatable, Sendable {
    let x1: Double, y1: Double, x2: Double, y2: Double

    var unitCurve: UnitCurve {
        .bezier(startControlPoint: UnitPoint(x: x1, y: y1), endControlPoint: UnitPoint(x: x2, y: y2))
    }

    static let m3Enter = CubicBezier(x1: 0.05, y1: 0.7, x2: 0.1, y2: 1)
    static let m3Exit = CubicBezier(x1: 0.3, y1: 0, x2: 0.8, y2: 0.15)
    static let m3Standard = CubicBezier(x1: 0.2, y1: 0, x2: 0, y2: 1)
}

/// A timed animation: a curve over a duration. The system's named curves are cases so a token reproduces them exactly.
struct MotionTiming: Equatable, Sendable {
    enum Curve: Equatable, Sendable {
        case easeOut, easeInOut, linear
        /// `Animation.smooth(duration:)`: a spring with no bounce that settles in the duration.
        case smooth
        case bezier(CubicBezier)
    }

    let curve: Curve
    let seconds: Double

    var animation: Animation {
        switch curve {
        case .easeOut: .easeOut(duration: seconds)
        case .easeInOut: .easeInOut(duration: seconds)
        case .linear: .linear(duration: seconds)
        case .smooth: .smooth(duration: seconds)
        case .bezier(let c): .timingCurve(c.x1, c.y1, c.x2, c.y2, duration: seconds)
        }
    }
}

/// A spring, in whichever of SwiftUI's or Compose's terms it was specified.
enum MotionSpring: Equatable, Sendable {
    /// `Animation.smooth`, the system default (no arguments).
    case smooth
    /// `Spring(duration:bounce:)`.
    case durationBounce(duration: Double, bounce: Double)
    /// Compose: damping RATIO (1 = no overshoot) and stiffness, unit mass.
    case compose(damping: Double, stiffness: Double)

    var animation: Animation {
        switch self {
        case .smooth: .smooth
        case .durationBounce(let d, let b): .spring(Spring(duration: d, bounce: b))
        case .compose: .spring(spring)
        }
    }

    /// Unit mass: response 2π / √stiffness, dampingFraction the ratio (ThemeMotionTests).
    var spring: Spring {
        switch self {
        case .smooth: .smooth
        case .durationBounce(let d, let b): Spring(duration: d, bounce: b)
        case .compose(let damping, let stiffness): Spring(response: 2 * .pi / stiffness.squareRoot(), dampingRatio: damping)
        }
    }
}

/// What an in-place arrival adds to its fade.
enum ArrivalStyle: String, Sendable {
    /// The call site's own grow: from its scale, at its anchor (today's `grow(from:anchor:)`).
    case grow
    case fade
    /// android AppearFade: a 12 pt rise.
    case slide
    /// android AppearFade: from 0.9.
    case scale
}

struct ThemeMotion: Equatable, Sendable {
    /// Appears or disappears in place: cards, retry, chips, a caption.
    var fade: MotionTiming
    /// A streamed paragraph fading in.
    var paragraphFade: MotionTiming
    /// One thing replaced by another in place: copy confirmations, the lock glyph, the where chip's label.
    var swap: MotionTiming
    /// A section of the request card opening or closing.
    var disclosure: MotionTiming
    /// Something moves or resizes. Reduce Motion: none.
    var spatialSpring: MotionSpring
    /// A photo thumbnail arriving or leaving. Reduce Motion: none.
    var playfulSpring: MotionSpring
    var style: ArrivalStyle
    /// Set by `effective` from the system setting; never by a theme.
    var reduceMotion = false

    static let slideRise: CGFloat = 12
    static let scaleFrom: CGFloat = 0.9

    var spatial: Animation? { reduceMotion ? nil : spatialSpring.animation }
    var playful: Animation? { reduceMotion ? nil : playfulSpring.animation }

    /// An in-place arrival, as data so a test can compare it.
    enum Arrival: Equatable {
        case opacity
        case grow(scale: CGFloat, anchor: UnitPoint)
        case rise(CGFloat)

        var transition: AnyTransition {
            switch self {
            case .opacity: .opacity
            case .grow(let scale, let anchor): .opacity.combined(with: .scale(scale: scale, anchor: anchor))
            case .rise(let y): .opacity.combined(with: .offset(y: y))
            }
        }
    }

    /// An in-place arrival; Reduce Motion: the fade alone. `scale` and `anchor` are the call site's grow.
    func arrivalKind(growFrom scale: CGFloat, anchor: UnitPoint = .center) -> Arrival {
        if reduceMotion { return .opacity }
        switch style {
        case .grow: return .grow(scale: scale, anchor: anchor)
        case .fade: return .opacity
        case .slide: return .rise(Self.slideRise)
        case .scale: return .grow(scale: Self.scaleFrom, anchor: anchor)
        }
    }

    func arrival(growFrom scale: CGFloat, anchor: UnitPoint = .center) -> AnyTransition {
        arrivalKind(growFrom: scale, anchor: anchor).transition
    }

    /// Reduce Motion: what the app did before themes — fades and swaps kept, movement and growth removed.
    var reduced: ThemeMotion {
        var m = self
        m.reduceMotion = true
        return m
    }

    /// The set a view moves with. A trust screen or the E2EE lock NEVER takes a theme's feel: teemoon's, reduced or not.
    static func effective(theme: ThemeTokens, reduceMotion: Bool, onTrustSurface: Bool) -> ThemeMotion {
        let base = onTrustSurface ? ThemeTokens.default.motion : theme.motion
        return reduceMotion ? base.reduced : base
    }

    /// The E2EE lock and its caption in the chat title: teemoon's set under every theme.
    static func trustMark(reduceMotion: Bool) -> ThemeMotion {
        effective(theme: .default, reduceMotion: reduceMotion, onTrustSurface: true)
    }

    /// teemoon's set: the app's motion before themes, value for value (ThemeMotionTests pins each).
    static let teemoon = ThemeMotion(
        fade: MotionTiming(curve: .easeOut, seconds: 0.2),
        paragraphFade: MotionTiming(curve: .easeOut, seconds: StreamReveal.fadeMs / 1000),
        swap: MotionTiming(curve: .smooth, seconds: 0.2),
        disclosure: MotionTiming(curve: .easeInOut, seconds: 0.15),
        spatialSpring: .smooth,
        playfulSpring: .durationBounce(duration: 0.35, bounce: 0.3),
        style: .grow)
}

extension EnvironmentValues {
    /// The motion a view moves with, already resolved for the theme, Reduce Motion and a trust surface.
    @Entry var themeMotion: ThemeMotion = .teemoon
}

/// Resolves `\.themeMotion` from the environment below a theme or a trust mark: apply it INSIDE `.environment(\.theme, …)`
/// and inside the trust mark and every hosting root (`TranscriptRowChrome`), never at a use site.
struct ThemeMotionScope: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onTrustSurface) private var onTrustSurface

    func body(content: Content) -> some View {
        content.environment(\.themeMotion,
                            ThemeMotion.effective(theme: theme, reduceMotion: reduceMotion, onTrustSurface: onTrustSurface))
    }
}
