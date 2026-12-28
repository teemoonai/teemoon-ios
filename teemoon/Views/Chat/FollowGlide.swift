//
//  FollowGlide.swift
//  teemoon
//

#if os(iOS) || os(visionOS)

import SwiftUI
import UIKit

/// The follow's offset over time. Extracted so the glides can be asserted without standing up a collection view.
struct FollowGlide: Equatable {
    enum Curve: Equatable {
        /// Smoothstep at a fixed length: the keyboard ride, which must share the keyboard's clock.
        case eased
        /// Smoothstep at a fixed length that re-aims where it is: the jump's ride (`JumpPlan`).
        case jump
        /// `ThemeMotion.disclosure`: a card section unfolding, and the chat with it.
        case disclosure
        /// Apple's spring, started at `velocity`; its length is when it settles or reaches `to`.
        case spring(Spring)
    }

    var from: CGFloat
    var to: CGFloat
    var start: CFTimeInterval
    var duration: CFTimeInterval
    var curve: Curve
    /// Points per second at `start`. A retarget hands over the velocity it had; a spring has no other memory.
    var velocity: CGFloat = 0

    /// Fixed-length eased ride (the keyboard resize; `.jump` for the jump's).
    init(from: CGFloat, to: CGFloat, start: CFTimeInterval, duration: CFTimeInterval, curve: Curve = .eased) {
        self.from = from; self.to = to; self.start = start; self.duration = duration; self.curve = curve
    }

    /// A spring from `from` (moving at `velocity`) to `to`.
    init(from: CGFloat, to: CGFloat, start: CFTimeInterval, velocity: CGFloat = 0, spring: Spring) {
        self.from = from; self.to = to; self.start = start; self.velocity = velocity
        self.curve = .spring(spring)
        self.duration = Self.arrival(spring, travel: Double(to - from), velocity: Double(velocity))
    }

    /// A pin's glide: a send-sized move takes the send's spring and launch, a wrap the follow's.
    static func pin(from: CGFloat, to: CGFloat, start: CFTimeInterval) -> FollowGlide {
        guard isJump(delta: to - from) else { return FollowGlide(from: from, to: to, start: start, spring: followSpring) }
        return FollowGlide(from: from, to: to, start: start, velocity: jumpLaunch * (to - from), spring: jumpSpring)
    }

    /// The settle after a turn, as on Android: 0.12 s, or 0.40 s past `jumpThreshold`. Smoothstep that re-aims from
    /// where it is, so an end that moves mid-ride never steps it.
    static func settle(from: CGFloat, to: CGFloat, start: CFTimeInterval) -> FollowGlide {
        FollowGlide(from: from, to: to, start: start, duration: to - from > jumpThreshold ? 0.40 : 0.12, curve: .jump)
    }

    /// The chat's ride with a card section that unfolds: the section's own clock and curve.
    static func disclosure(from: CGFloat, to: CGFloat, start: CFTimeInterval) -> FollowGlide {
        FollowGlide(from: from, to: to, start: start, duration: ThemeMotion.teemoon.disclosure.seconds, curve: .disclosure)
    }

    /// When the spring first reaches `to` (it stops there) or is within half a point of it for good.
    private static func arrival(_ spring: Spring, travel: Double, velocity: Double) -> CFTimeInterval {
        let step = 1.0 / 240
        var last = 0.0, t = step
        while t < 4 {
            let left = travel - spring.value(target: travel, initialVelocity: velocity, time: t)
            if travel * left <= 0 { return min(t, last + step) }
            if abs(left) >= 0.5 || abs(spring.velocity(target: travel, initialVelocity: velocity, time: t)) >= 30 { last = t }
            t += step
        }
        return last + step
    }

    /// The keyboard ride keeps its clock and follows a moving `to`; a spring is re-aimed with `retargeted`.
    var eased: Bool { curve == .eased }

    /// The send's move. Claude iOS on the iPhone 16 Pro: 95% of travel at ~0.25 s, 99% at ~0.29 s, <1% overshoot
    /// (tools/motion/scroll_curve.py; the numbers are pinned in FollowGlideTests).
    static let jumpSpring = Spring(duration: 0.48, bounce: 0.17)
    /// The send's starting speed, in travels per second: no ease-in on the first frame.
    static let jumpLaunch: CGFloat = 2.5
    /// The streaming follow: stiff enough that the newest line stays on screen while the reply grows.
    static let followSpring = Spring(duration: 0.16, bounce: 0)

    /// A wrap is ~22pt. Smaller than this is sub-pixel / kerning noise.
    static let startThreshold: CGFloat = 8
    static func shouldStart(delta: CGFloat, mode: PinningCollectionView.PinMode) -> Bool {
        mode == .throttled && delta > startThreshold
    }

    /// Above this the move takes the send's spring. A turn-start move is a reserve, not a wrap
    /// (TranscriptHandoffTests).
    static let jumpThreshold: CGFloat = 80

    static func isJump(delta: CGFloat) -> Bool {
        delta > jumpThreshold
    }

    func progress(at now: CFTimeInterval) -> CGFloat {
        guard duration > 0 else { return 1 }
        return min(1, max(0, CGFloat((now - start) / duration)))
    }

    func offset(at now: CFTimeInterval) -> CGFloat { sample(at: now).y }

    /// Points per second at `now`.
    func velocity(at now: CFTimeInterval) -> CGFloat { sample(at: now).v }

    /// The same spring, re-aimed at `target` from where it is and as fast as it is going: no step, no velocity drop.
    func retargeted(to target: CGFloat, at now: CFTimeInterval) -> FollowGlide {
        if curve == .jump || curve == .disclosure {
            // Same clock, and `from` moved so the curve passes through where it is now: a new `to` alone steps by
            // (new - old) × progress in one frame.
            var g = self; g.to = target
            let p = shaped(progress(at: now))
            if p < 1 { g.from = (offset(at: now) - target * p) / (1 - p) }
            return g
        }
        guard case .spring(let spring) = curve else { var g = self; g.to = target; return g }
        let s = sample(at: now)
        return FollowGlide(from: s.y, to: target, start: now, velocity: s.v, spring: spring)
    }

    private func sample(at now: CFTimeInterval) -> (y: CGFloat, v: CGFloat) {
        switch curve {
        case .eased, .jump:
            let t = progress(at: now)
            // Smoothstep: the keyboard's shape in two multiplies; not its private curve to the last decimal.
            let shaped = Self.smoothstep(t)
            let v = duration > 0 && t < 1 ? (to - from) * 6 * t * (1 - t) / CGFloat(duration) : 0
            return (from + (to - from) * shaped, v)
        case .disclosure:
            let t = Double(progress(at: now)), curve = UnitCurve.easeInOut
            let v = duration > 0 && t < 1 ? (to - from) * CGFloat(curve.velocity(at: t) / duration) : 0
            return (from + (to - from) * shaped(CGFloat(t)), v)
        case .spring(let spring):
            let t = max(0, now - start)
            guard t < duration else { return (to, 0) }
            let travel = Double(to - from)
            let moved = CGFloat(spring.value(target: travel, initialVelocity: Double(velocity), time: t))
            // NEVER PAST `to`: it is the end of the content, and beyond it is blank screen.
            if (to - from) * (to - from - moved) <= 0 { return (to, 0) }
            return (from + moved, CGFloat(spring.velocity(target: travel, initialVelocity: Double(velocity), time: t)))
        }
    }

    /// To the microsecond: `(start + duration) - start` is not always `duration` in floating point.
    func isFinished(at now: CFTimeInterval) -> Bool { duration <= 0 || now - start >= duration - 1e-6 }

    private func shaped(_ t: CGFloat) -> CGFloat {
        curve == .disclosure ? CGFloat(UnitCurve.easeInOut.value(at: Double(t))) : Self.smoothstep(t)
    }

    private static func smoothstep(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
}

#endif
