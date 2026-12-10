//
//  ThemeMotionTests.swift
//  teemoonTests
//
//  Per-theme motion, 1.2.0 (pm 2026-11-30, after the maintainer saw the feel clips: "I honestly cant tell much difference"):
//  every theme ships teemoon's set, and teemoon's set IS the motion the app had before themes. Each token is pinned
//  here against the literal animation its call sites wrote before slice B (`Motion.fade`, `.swap`, `.spatial`,
//  `.playful`, `.grow`, the paragraph fade and the request card's disclosure), so moving a site onto `\.themeMotion`
//  changes nothing. Reduce Motion is the old behaviour: fades and swaps kept, movement and growth removed. A trust
//  surface and the E2EE lock always move with teemoon's set.
//

import Foundation
import SwiftUI
import Testing
@testable import teemoon

struct ThemeMotionTests {

    // MARK: - one set, today's values

    @Test func everyThemeShipsTeemoonsSet() {
        #expect(Set(Themes.all.map(\.id)) == Set(ThemeID.allCases))
        for theme in Themes.all {
            #expect(theme.motion == ThemeMotion.teemoon, "\(theme.id)")
        }
        #expect(Themes.teemoon.motion == .teemoon)
    }

    /// The literals the call sites held before slice B, one per token.
    @Test func teemoonsSetIsTheAnimationsTheCallSitesHadBefore() {
        let m = ThemeMotion.teemoon
        #expect(m.fade == MotionTiming(curve: .easeOut, seconds: 0.2))
        #expect(m.fade.animation == .easeOut(duration: 0.2))
        #expect(m.paragraphFade.animation == .easeOut(duration: 0.3))
        #expect(m.paragraphFade.animation == .easeOut(duration: StreamReveal.fadeMs / 1000))
        #expect(m.swap.animation == .smooth(duration: 0.2))
        #expect(m.disclosure.animation == .easeInOut(duration: 0.15))
        #expect(m.spatial == .smooth)
        #expect(m.playful == .spring(Spring(duration: 0.35, bounce: 0.3)))
        #expect(m.playful == .spring(duration: 0.35, bounce: 0.3))
        #expect(m.style == .grow)
        #expect(m.reduceMotion == false)
    }

    /// `Motion.grow(from:anchor:)` was opacity + scale from the site's value at its anchor.
    @Test func teemoonsArrivalIsTheCallSitesOwnGrow() {
        let m = ThemeMotion.teemoon
        #expect(m.arrivalKind(growFrom: 0.95, anchor: .leading) == .grow(scale: 0.95, anchor: .leading))
        #expect(m.arrivalKind(growFrom: 0.8) == .grow(scale: 0.8, anchor: .center))
    }

    // MARK: - the token types reproduce the system's curves exactly

    @Test func eachCurveIsTheSystemsOwn() {
        #expect(MotionTiming(curve: .easeOut, seconds: 0.25).animation == .easeOut(duration: 0.25))
        #expect(MotionTiming(curve: .easeInOut, seconds: 0.28).animation == .easeInOut(duration: 0.28))
        #expect(MotionTiming(curve: .linear, seconds: 0.4).animation == .linear(duration: 0.4))
        #expect(MotionTiming(curve: .smooth, seconds: 0.2).animation == .smooth(duration: 0.2))
        let c = CubicBezier.m3Standard
        #expect(MotionTiming(curve: .bezier(c), seconds: 0.3).animation == .timingCurve(0.2, 0, 0, 1, duration: 0.3))
        #expect(c.unitCurve.value(at: 0.5) > 0.5)
        #expect(CubicBezier.m3Exit.unitCurve.value(at: 0.5) < 0.5)
    }

    @Test func eachSpringIsTheSystemsOwn() {
        #expect(MotionSpring.smooth.animation == .smooth)
        #expect(MotionSpring.durationBounce(duration: 0.4, bounce: 0.1).animation == .spring(duration: 0.4, bounce: 0.1))
    }

    /// A later theme may write a Compose spring: unit mass, response = 2π / √stiffness, dampingFraction = the ratio.
    @Test func aComposeSpringConvertsWithUnitMass() {
        let spatial = MotionSpring.compose(damping: 1.0, stiffness: 400).spring
        #expect(abs(spatial.response - 2 * .pi / 20) < 1e-12)
        #expect(abs(spatial.stiffness - 400) < 1e-6)
        #expect(abs(spatial.damping - 40) < 1e-6)

        let mochi = MotionSpring.compose(damping: 0.6, stiffness: 300).spring
        let byCoefficients = Spring(mass: 1, stiffness: 300, damping: 2 * 0.6 * 300.0.squareRoot())
        for t in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(abs(mochi.value(target: 1.0, time: t) - byCoefficients.value(target: 1.0, time: t)) < 1e-6)
        }
    }

    // MARK: - the rules above every theme

    /// The behaviour before themes: `Motion.spatial`/`.playful` were nil, `.grow` was `.opacity`, fades and the swap
    /// unchanged.
    @Test func reduceMotionIsTodaysBehaviourForEveryTheme() {
        for theme in Themes.all {
            let m = ThemeMotion.effective(theme: theme, reduceMotion: true, onTrustSurface: false)
            #expect(m.spatial == nil, "\(theme.id)")
            #expect(m.playful == nil, "\(theme.id)")
            #expect(m.arrivalKind(growFrom: 0.95, anchor: .leading) == .opacity, "\(theme.id)")
            #expect(m.fade.animation == .easeOut(duration: 0.2), "\(theme.id)")
            #expect(m.paragraphFade.animation == .easeOut(duration: 0.3), "\(theme.id)")
            #expect(m.swap.animation == .smooth(duration: 0.2), "\(theme.id)")
            #expect(m.disclosure.animation == .easeInOut(duration: 0.15), "\(theme.id)")
        }
    }

    @Test func withoutReduceMotionOffATrustSurfaceAThemeKeepsItsOwnSet() {
        for theme in Themes.all {
            #expect(ThemeMotion.effective(theme: theme, reduceMotion: false, onTrustSurface: false) == theme.motion)
        }
    }

    /// Holds once a theme has its own set: a trust screen moves with teemoon's regardless.
    @Test func aTrustSurfaceAlwaysMovesWithTeemoonsSet() {
        var custom = Themes.mochi
        custom.motion.swap = MotionTiming(curve: .linear, seconds: 1)
        custom.motion.style = .scale
        for theme in Themes.all + [custom] {
            #expect(ThemeMotion.effective(theme: theme, reduceMotion: false, onTrustSurface: true) == .teemoon,
                    "\(theme.id)")
            #expect(ThemeMotion.effective(theme: theme, reduceMotion: true, onTrustSurface: true) == ThemeMotion.teemoon.reduced,
                    "\(theme.id)")
        }
        #expect(ThemeMotion.effective(theme: custom, reduceMotion: false, onTrustSurface: false) == custom.motion)
    }

    /// The lock and caption in the chat title read `trustMark`, never the environment's themed set.
    @Test func theE2EELockAndCaptionAlwaysMoveWithTeemoonsSet() {
        #expect(ThemeMotion.trustMark(reduceMotion: false) == .teemoon)
        #expect(ThemeMotion.trustMark(reduceMotion: true) == ThemeMotion.teemoon.reduced)
    }

    @Test func aLaterThemesArrivalStylesAreAndroidsRiseAndGrow() {
        var m = ThemeMotion.teemoon
        m.style = .slide
        #expect(m.arrivalKind(growFrom: 0.95) == .rise(12))
        m.style = .scale
        #expect(m.arrivalKind(growFrom: 0.95, anchor: .leading) == .grow(scale: 0.9, anchor: .leading))
        m.style = .fade
        #expect(m.arrivalKind(growFrom: 0.95) == .opacity)
        #expect(m.reduced.arrivalKind(growFrom: 0.95) == .opacity)
    }

    @Test func theEnvironmentDefaultIsTeemoonsSet() {
        #expect(EnvironmentValues().themeMotion == .teemoon)
    }
}
