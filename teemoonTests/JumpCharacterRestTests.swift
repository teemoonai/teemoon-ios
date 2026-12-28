//
//  JumpCharacterRestTests.swift
//  teemoonTests
//
//  The character rests when nobody is using the chat (the maintainer 2026-12-07 via review, "Rest when idle"): its idle bob and its
//  beckon stopped only under Reduce Motion, so a chat on screen redrew the character every frame forever (battery, and
//  the smoke tour's idle waits). Now both finish the cycle they are in once JumpCharacterMotion.restAfter has passed
//  with no touch, scroll or reply, landing on their seat (the curves' zero-velocity point, so no snap), and a wake
//  starts them again from there.
//

import Testing
import Foundation
import Observation
@testable import teemoon

@MainActor
struct JumpCharacterRestTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func fresh() -> JumpCharacterModel {
        let m = JumpCharacterModel()
        m.wake(now: t0)
        return m
    }

    /// The first cycle boundary at or after `restAfter`: 4 s idle ends on the bob's second seat, 4.8 s.
    var restsAt: TimeInterval {
        (JumpCharacterMotion.restAfter / MascotMotion.period).rounded(.up) * MascotMotion.period
    }

    @Test func anIdleChatStopsMovingAtTheEndOfTheCycleThatPassesTheRestTime() {
        let m = fresh()
        #expect(m.isMoving(at: at(1), reduceMotion: false))
        #expect(m.isMoving(at: at(restsAt - 0.05), reduceMotion: false))
        #expect(!m.isMoving(at: at(restsAt), reduceMotion: false), "rests at \(restsAt) s")
        #expect(!m.isMoving(at: at(60), reduceMotion: false))
    }

    @Test func theBobEasesOntoItsSeatWithNoSnap() {
        let m = fresh()
        let before = m.bob(at: at(restsAt - 1.0 / 120), reduceMotion: false)
        #expect(abs(before) < 0.05, "one frame before rest the bob is \(before) pt off its seat")
        #expect(m.bob(at: at(restsAt), reduceMotion: false) == 0)
        #expect(m.bob(at: at(30), reduceMotion: false) == 0)
    }

    @Test func aWakeAfterRestStartsFromTheSeat() {
        let m = fresh()
        m.wake(now: at(20))
        #expect(m.isMoving(at: at(20.1), reduceMotion: false))
        #expect(abs(m.bob(at: at(20), reduceMotion: false)) < 0.001, "the bob restarts from its seat")
        #expect(!m.isMoving(at: at(20 + restsAt), reduceMotion: false), "and rests again after the same idle")
    }

    @Test func aWakeWhileMovingKeepsThePhaseAndPushesTheRestOut() {
        let m = fresh()
        let mid = m.bob(at: at(1.3), reduceMotion: false)
        m.wake(now: at(1.3))
        #expect(m.bob(at: at(1.3), reduceMotion: false) == mid, "a touch mid-bob never jumps it")
        #expect(m.isMoving(at: at(restsAt + 0.1), reduceMotion: false), "the rest moved out past the touch")
        #expect(!m.isMoving(at: at(1.3 + restsAt + MascotMotion.period), reduceMotion: false))
    }

    @Test func theBeckonRestsTooOnItsOwnCycle() {
        let m = fresh()
        m.jumpAvailable = true
        m.wake(now: at(2))   // the jump became available: the beckon starts now
        #expect(m.isMoving(at: at(2 + restsAt - 0.05), reduceMotion: false))
        #expect(!m.isMoving(at: at(2 + restsAt + MascotMotion.period), reduceMotion: false))
        let resting = m.pose(.tipAndDrop, at: at(40), reduceMotion: false)
        #expect(resting == JumpReactions.beckon(.tipAndDrop, 0), "at rest the beckon holds its cycle's start, as at each loop")
    }

    @Test func aReactionStillPlaysWhileResting() {
        let m = fresh()
        m.tap(reduceMotion: false, now: at(30))
        #expect(m.isMoving(at: at(30.1), reduceMotion: false))
    }

    /// The view pauses its timeline on `resting`; `rest(now:)` is what its task calls at `restsAt`.
    @Test func restMarksRestingOnlyWhenDueAndAWakeClearsIt() {
        let m = fresh()
        m.rest(now: at(1))
        #expect(!m.resting, "too early: still moving")
        #expect(m.restsAt == at(restsAt), "and the view is asked again at the real rest time")
        m.rest(now: at(restsAt))
        #expect(m.resting)
        m.wake(now: at(30))
        #expect(!m.resting, "a touch, scroll or reply wakes it")
    }

    /// A scroll wakes on every frame: while moving, a wake writes nothing the view observes.
    @Test func aWakeWhileMovingDoesNotRedrawTheCharacter() {
        let m = fresh()
        m.rest(now: at(1))   // the view's first ask schedules the real rest time
        let scheduled = m.restsAt
        var observed = 0
        withObservationTracking { _ = m.resting; _ = m.restsAt } onChange: { observed += 1 }
        for f in 0..<60 { m.wake(now: at(1 + Double(f) / 120)) }
        #expect(observed == 0, "a scroll's wakes redrew the character")
        #expect(m.restsAt == scheduled, "the task finds the later rest itself when it fires")
    }

    /// 2026-12-08: typing in the composer is someone using the screen.
    @Test func typingKeepsTheCharacterMoving() {
        let m = fresh()
        for k in 0..<50 { m.typed(now: at(Double(k) * 0.2)) }
        #expect(m.isMoving(at: at(10), reduceMotion: false), "ten seconds of typing and the character rested")
    }

    /// At most one wake a second: keystrokes in between do not move the rest.
    @Test func typingWakesAtMostOnceASecond() {
        let m = fresh()
        m.typed(now: at(0.5))
        m.typed(now: at(0.9))   // inside the same second: no wake, so the rest is 0.5 + 4 s, on the cycle at 4.8 s
        #expect(m.isMoving(at: at(4.7), reduceMotion: false))
        #expect(!m.isMoving(at: at(restsAt), reduceMotion: false), "the 0.9 s keystroke pushed the rest out")
        m.typed(now: at(1.6))   // a second later: a wake
        #expect(m.isMoving(at: at(restsAt), reduceMotion: false))
    }

    @Test func reduceMotionIsUnchanged() {
        let m = fresh()
        #expect(!m.isMoving(at: at(1), reduceMotion: true))
        #expect(m.bob(at: at(1), reduceMotion: true) == 0)
    }
}
