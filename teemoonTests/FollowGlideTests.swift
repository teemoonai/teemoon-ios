#if os(iOS)

import Foundation
import Testing
@testable import teemoon

@Suite("Follow glide")
struct FollowGlideTests {

    private let wrap: CGFloat = 23

    @Test func aWrapSizedDeltaStartsAGlide_settleDoesNot() {
        #expect(FollowGlide.shouldStart(delta: wrap, mode: .throttled))
        #expect(!FollowGlide.shouldStart(delta: wrap, mode: .immediate))
        #expect(!FollowGlide.shouldStart(delta: wrap, mode: .off))
        #expect(!FollowGlide.shouldStart(delta: 4, mode: .throttled))
    }

    @Test func aReserveSizedDeltaIsAJump_aWrapBurstIsNot() {
        #expect(FollowGlide.isJump(delta: 475))
        #expect(!FollowGlide.isJump(delta: 46))
        #expect(!FollowGlide.isJump(delta: wrap))
    }

    @Test func aWrapLandsWithinAFewFramesAndIsMovingOnTheFirst() {
        let glide = FollowGlide(from: 100, to: 100 + wrap, start: 0, spring: FollowGlide.followSpring)
        #expect(glide.offset(at: 1.0 / 60) > 100.5)
        #expect(glide.duration < 0.3, "\(glide.duration)")
        #expect(abs(glide.offset(at: glide.duration) - 123) < 0.01)
        #expect(glide.isFinished(at: glide.duration))
    }

    /// Claude iOS's send, measured on the iPhone 16 Pro (2026-11-26, tools/motion/scroll_curve.py): 95% of the
    /// travel at 0.24-0.27 s, 99% by 0.30 s, under 1% overshoot. The 0.40 s smoothstep it replaced reached 95% at
    /// ~0.33 s and covered 0.1% in its first 120 Hz frame: an ease-in read as the content lagging the tap.
    @Test(arguments: [196, 475, 670] as [CGFloat])
    func theSendMoveHasClaudesCurve(travel: CGFloat) {
        let glide = FollowGlide.pin(from: 0, to: travel, start: 0)
        #expect(glide.curve == .spring(FollowGlide.jumpSpring))
        func reached(_ share: CGFloat) -> CFTimeInterval {
            var t: CFTimeInterval = 0
            while glide.offset(at: t) < share * travel { t += 1.0 / 1_000 }
            return t
        }
        #expect(glide.offset(at: 1.0 / 120) / travel >= 0.02, "first 120 Hz frame: \(glide.offset(at: 1.0 / 120) / travel)")
        #expect((0.24...0.30).contains(reached(0.95)), "95% at \(reached(0.95)) s")
        #expect(reached(0.99) <= 0.34, "99% at \(reached(0.99)) s")
        #expect(glide.duration < 0.6, "\(glide.duration)")
        #expect(glide.offset(at: glide.duration) == travel)
    }

    /// Claude's send overshoots under 1% of the travel; so does ours (0.95%: 1.9pt on 196pt, 6.4pt on 670pt). Accepted
    /// motion for 1.1.2: a stiffer bounce reads as a wobble, none reads slower than the reference.
    @Test(arguments: [196, 475, 670] as [CGFloat])
    func theSendMoveOvershootsUnderOnePercent(travel: CGFloat) {
        let glide = FollowGlide.pin(from: 0, to: travel, start: 0)
        var peak: CGFloat = 0, t: CFTimeInterval = 0
        while t < glide.duration { peak = max(peak, glide.offset(at: t)); t += 1.0 / 1_000 }
        #expect(peak >= travel, "the spring reaches the end")
        #expect((peak - travel) / travel < 0.01, "overshoot \(peak - travel)pt")
    }

    /// A re-aim is continuous in position AND velocity: the restarts that dropped speed are gone.
    @Test func aReAimKeepsPositionAndVelocity() {
        let glide = FollowGlide(from: 0, to: 23, start: 0, spring: FollowGlide.followSpring)
        let t: CFTimeInterval = 0.045
        let aimed = glide.retargeted(to: 69, at: t)
        #expect(abs(aimed.offset(at: t) - glide.offset(at: t)) < 0.01)
        #expect(abs(aimed.velocity(at: t) - glide.velocity(at: t)) < 0.01)
        #expect(aimed.velocity(at: t) > 0)
    }

    /// The reply grows a line every 45 ms; chasing it never reverses and never passes the end of the content.
    @Test func aChaseOfAGrowingReplyNeverPassesTheEndOrReverses() {
        var target: CGFloat = 23
        var glide = FollowGlide(from: 0, to: target, start: 0, spring: FollowGlide.followSpring)
        var last: CGFloat = 0
        var t: CFTimeInterval = 0
        var nextWrap: CFTimeInterval = 0.045
        while t < 1.5 {
            t += 1.0 / 120
            if t >= nextWrap, t < 1.0 {
                target += 23
                glide = glide.retargeted(to: target, at: t)
                nextWrap += 0.045
            }
            let y = glide.offset(at: t)
            #expect(y <= target + 0.01, "past the end at \(t): \(y) > \(target)")
            #expect(y >= last - 0.01, "reversed at \(t)")
            last = y
        }
        #expect(abs(last - target) < 0.01)
    }

    /// Even thrown at the end faster than it would settle, a spring stops AT the end, not past it.
    @Test func aFastSpringStopsAtTheEndNotPastIt() {
        let glide = FollowGlide(from: 0, to: 100, start: 0, velocity: 5_000, spring: FollowGlide.jumpSpring)
        for i in 0...240 {
            #expect(glide.offset(at: Double(i) / 240) <= 100.0001)
        }
    }

    @Test func theKeyboardRideStillEasesOnItsOwnClock() {
        let ride = FollowGlide(from: 0, to: 335, start: 0, duration: PinningCollectionView.resizeGlideDuration)
        #expect(ride.eased)
        #expect(abs(ride.offset(at: 0.125) - 167.5) < 0.01)
        #expect(ride.isFinished(at: 0.25))
    }

    /// The jump's ride re-aimed mid-way (a reply landing under it moves the end): no step on the frame it is re-aimed, it
    /// keeps its clock, and it lands on the new end. Moving `to` alone stepped (new - old) × progress in one frame.
    @Test func theJumpRideReAimsWhereItIs() {
        let ride = JumpPlan.ride(from: 0, to: 874, start: 0)
        let now = ride.duration / 2
        let here = ride.offset(at: now)
        let moved = ride.retargeted(to: 1_074, at: now)
        #expect(abs(moved.offset(at: now) - here) < 0.01, "stepped \(moved.offset(at: now) - here) pt on the re-aim")
        let frame = 1.0 / 120
        #expect(moved.offset(at: now + frame) - here < 2.5 * (here - ride.offset(at: now - frame)),
                "the next frame leapt \(moved.offset(at: now + frame) - here) pt")
        #expect(moved.isFinished(at: ride.duration))
        #expect(moved.offset(at: ride.duration) == 1_074)
    }
}

#endif
