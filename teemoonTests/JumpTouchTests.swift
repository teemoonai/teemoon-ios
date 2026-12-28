//
//  JumpTouchTests.swift
//  teemoonTests
//
//   (the maintainer): holding the character opened the theme row ~0.66 s later with the keyboard down than up.
//  Measured on a test phone, one clock (2026-12-13): keyboard up,
//  touch-down → delivery 0.12 s, row 0.33 s; keyboard down, delivery 0.78 s, row 0.99 s, each press logging UIKit's
//  "Gesture: System gesture gate timed out." The window's _UISystemGestureGateGestureRecognizer (delaysTouchesBegan)
//  holds a touch near the bottom edge from VIEWS until it times out; SwiftUI's DragGesture is fed by the hosting
//  view's touches, so it waited too. Setting delaysTouchesBegan = false on the gate is refused by UIKit.
//
//  Geometry (keyboard down, one-line panel: 17 + 22 + 17 + 34 row + 8 = 98 tall, its bottom 8 over the 34 safe inset):
//  every character's hit area lies 105–208 pt above the window's bottom on both 6.3" (402×874) and 6.9" (440×956), far
//  above the 34 pt home-indicator inset, and the drawn character has no part outside that band. So the gate's zone
//  reaches at least ~125 pt up and lifting the hit area inside the character cannot leave it.
//
//  The fix: the touch is read by a UIKit recognizer (JumpTouchGesture, a UIGestureRecognizerRepresentable), which the
//  gate does not hold: delaysTouchesBegan suspends delivery to the view, not to gesture recognizers. It cancels and
//  prevents nothing (the home swipe is unchanged) and never recognizes. The hold's timer starts at touch-down
//  (JumpTouchSession). On the phone the jump-press log shows a "recognizer delivery" lag near 0. These tests pin the
//  pure parts; the device timing is the Mac's to read.
//
//  The hold that never opened (two earlier builds; a test phone and JumpCharacterTapUITests.testHoldOnTheCharacter…):
//  attached with .gesture(...), the recognizer sits in SwiftUI's gesture graph, which fails it mid-press whatever
//  canBePrevented says. UIKit then sends it no more of the touch and calls reset(); both builds turned that reset into
//  a cancel, so the press ended before the 0.2 s hold (no row) or put the row back the moment it opened. The second
//  build's `state = .began` at the hold also asked SwiftUI's delegate to let it begin. Now the drag (1.2.1's, which held
//  fine but late) reports the same touch, a reset only marks the recognizer lost, and the drag carries the press.
//  The tap that opened the row (int/122-ios, 2026-12-20, "the click char to scroll down to last message doesnt work
//  anymore"): after such a reset the lift reaches the app only through the drag, ~0.7 s late with the keyboard down,
//  and the 0.2 s timer, counting on the wall clock, opened the row before it. Now a hold due while nothing sees the
//  finger (JumpTouchTracker.awaitingDrag) opens nothing; the drag decides it when it joins, and its lift is the tap.
//  (The first cut laid a UIViewRepresentable over the hit area; ImageRenderer drew it as a placeholder box and
//  JumpCharacterChatTests.testTheMoonGlowsInDarkOnly found a 129.5-px "disc" and a 242-off light ring.)
//

import CoreGraphics
import Foundation
import Testing
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif
@testable import teemoon

@MainActor
struct JumpTouchTests {
    private let o = CGPoint(x: 340, y: 700)

    /// A touch's timestamp is the touch-down, on the boot clock: a press seen 0.75 s after it starts 0.75 s ago.
    /// Every value is exact in binary (0.75 = 3/4, `now` at the reference date), so the check is `==`: a `now` like
    /// 1970+1000 s is ~1e9 s from Date's 2001 reference, where a Double's step is ~1.2e-7 s, and 0.78 is not exact
    /// either (it measured 2.86e-8 off and failed a 1e-9 tolerance).
    @Test func theTouchClockCountsFromTouchDown() {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        #expect(JumpTouchClock.date(touchTime: 500.0, uptime: 500.75, now: now) == now.addingTimeInterval(-0.75))
        #expect(JumpTouchClock.date(touchTime: 500.0, uptime: 500.75, now: now).timeIntervalSince(now) == -0.75)
        // the touch's age, not the boot clock's reading: the same lag at another uptime gives the same start
        #expect(JumpTouchClock.date(touchTime: 9000.25, uptime: 9001.0, now: now) == now.addingTimeInterval(-0.75))
        #expect(JumpTouchClock.date(touchTime: 42, uptime: 42, now: now) == now)
    }

    /// Started at touch-down, the hold opens the row 0.2 s after the finger lands, not 0.2 s after a late delivery.
    @Test func theHoldCountsFromTheTouch() {
        let now = Date(timeIntervalSince1970: 1000)
        var press = JumpPress(start: JumpTouchClock.date(touchTime: 10.0, uptime: 10.01, now: now), origin: o)
        let opened = press.held(at: now.addingTimeInterval(JumpPress.hold - 0.01 + 0.001))
        #expect(opened, "the row did not open 0.2 s after touch-down")
    }

    @Test func aTouchEndsAsATapAHoldOrNothing() {
        let t0 = Date(timeIntervalSince1970: 0)
        let tap = JumpPress(start: t0, origin: o)
        #expect(JumpPress.end(tap, at: t0.addingTimeInterval(0.1), cancelled: false, below: false, composerTakesBelow: true) == .tap)
        #expect(JumpPress.end(tap, at: t0.addingTimeInterval(0.1), cancelled: false, below: true, composerTakesBelow: true) == .focusComposer)
        #expect(JumpPress.end(tap, at: t0.addingTimeInterval(0.1), cancelled: false, below: true, composerTakesBelow: false) == .tap)

        var hold = JumpPress(start: t0, origin: o)
        _ = hold.held(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(JumpPress.end(hold, at: t0.addingTimeInterval(1), cancelled: false, below: true, composerTakesBelow: true) == .releaseRow)

        #expect(JumpPress.end(nil, at: t0, cancelled: false, below: false, composerTakesBelow: true) == .nothing)
        #expect(JumpPress.end(tap, at: t0.addingTimeInterval(0.6), cancelled: false, below: false, composerTakesBelow: true) == .nothing)
    }

    /// The system takes the touch (a home swipe from the character): an open row is put back, a tap never fires.
    @Test func aCancelledTouchNeverTapsAndPutsTheRowBack() {
        let t0 = Date(timeIntervalSince1970: 0)
        let early = JumpPress(start: t0, origin: o)
        #expect(JumpPress.end(early, at: t0.addingTimeInterval(0.05), cancelled: true, below: false, composerTakesBelow: true) == .nothing)
        var hold = JumpPress(start: t0, origin: o)
        _ = hold.held(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(JumpPress.end(hold, at: t0.addingTimeInterval(0.5), cancelled: true, below: false, composerTakesBelow: true) == .cancelRow)
    }

    /// The hold: due `hold` after touch-down, so a delivery 0.05 s late waits 0.15 s and one past the hold fires at once.
    @Test func theHoldTimerCountsFromTouchDown() {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        #expect(JumpTouchClock.holdDelay(start: now, now: now) == JumpPress.hold)
        #expect(abs(JumpTouchClock.holdDelay(start: now.addingTimeInterval(-0.05), now: now) - (JumpPress.hold - 0.05)) < 1e-9)
        #expect(JumpTouchClock.holdDelay(start: now.addingTimeInterval(-0.8), now: now) == 0)
    }

    /// A hold through the recognizer alone: the timer opens the row under the finger, once; the slide and lift are the row's.
    @Test func aHoldOfTheRowsThresholdOpensTheRowThroughTheRecognizer() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        let began = tracker.began(at: o, time: t0)
        #expect(began?.phase == .began)
        // a finger held still on glass jitters
        let jitter = tracker.moved(to: CGPoint(x: o.x + 2, y: o.y - 1), time: t0.addingTimeInterval(0.1))
        #expect(jitter?.phase == .moved)

        let due = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        let hold = try #require(due, "the hold's timer did not open the row")
        #expect(hold.phase == .held)
        #expect(hold.location == CGPoint(x: o.x + 2, y: o.y - 1), "the row opens under the finger")
        let again = tracker.holdDue(at: t0.addingTimeInterval(1))
        #expect(again == nil, "the row opens once")

        let moved = tracker.moved(to: CGPoint(x: 120, y: o.y), time: t0.addingTimeInterval(0.6))
        #expect(moved?.phase == .moved)

        let ended = tracker.ended(at: CGPoint(x: 120, y: o.y), time: t0.addingTimeInterval(0.9))
        let lift = try #require(ended)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .releaseRow)
        #expect(tracker.press == nil)
        tracker.recognizerReset()
        #expect(!tracker.awaitingDrag, "UIKit's reset after the lift is nothing")
    }

    /// The regression (an earlier build failed testHoldOnTheCharacterOpensTheRowAndATapStillJumps): SwiftUI fails the
    /// recognizer mid-press and UIKit resets it. The press goes on; the drag, late behind the gate, joins the same touch,
    /// opens the deferred hold and carries the slide and the lift, which picks.
    @Test func aRecognizerResetMidPressIsNotTheTouchsEnd() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        tracker.recognizerReset()
        #expect(tracker.press != nil, "the reset ended the press: no row")
        #expect(tracker.awaitingDrag)
        // nothing sees the finger until the drag joins: the hold waits for it (aTapWhoseRecognizerWasResetStillTaps)
        let unseen = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(unseen == nil)

        // the gate lets the drag through 0.7 s after touch-down, at the press's origin (global == window points)
        let first = tracker.dragChanged(origin: o, at: o, time: t0.addingTimeInterval(0.7))
        #expect(first?.phase == .moved, "the drag did not join the press")
        #expect(!tracker.awaitingDrag)
        let due = tracker.holdDue(at: t0.addingTimeInterval(0.75))
        #expect(due?.phase == .held, "the hold did not open the row once the drag joined")
        // a dropped recognizer reports nothing more, even if UIKit sends a stray touch
        let r1 = tracker.moved(to: CGPoint(x: 300, y: o.y), time: t0.addingTimeInterval(0.75))
        #expect(r1 == nil)
        let r2 = tracker.ended(at: CGPoint(x: 300, y: o.y), time: t0.addingTimeInterval(0.75))
        #expect(r2 == nil)

        let slid = tracker.dragChanged(origin: o, at: CGPoint(x: 40, y: o.y), time: t0.addingTimeInterval(1.0))
        #expect(slid?.phase == .moved && slid?.location == CGPoint(x: 40, y: o.y))
        let ended = tracker.dragEnded(origin: o, at: CGPoint(x: 40, y: o.y), time: t0.addingTimeInterval(1.5))
        let lift = try #require(ended, "the drag's lift did not end the press")
        #expect(lift.phase == .ended)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .releaseRow)
        #expect(tracker.press == nil)
    }

    /// The recognizer reset and the drag never came (the system took the touch): the orphan check puts the row back.
    @Test func anOrphanedPressIsCancelled() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        _ = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        tracker.recognizerReset()
        let r3 = tracker.orphaned(at: t0.addingTimeInterval(1.7))
        let orphan = try #require(r3)
        #expect(orphan.phase == .cancelled)
        #expect(JumpPress.end(orphan.press, at: orphan.time, cancelled: true, below: false, composerTakesBelow: true) == .cancelRow)
        // a press the drag joined is never an orphan
        _ = tracker.began(at: o, time: t0.addingTimeInterval(3))
        tracker.recognizerReset()
        _ = tracker.dragChanged(origin: o, at: o, time: t0.addingTimeInterval(3.7))
        let r4 = tracker.orphaned(at: t0.addingTimeInterval(4.6))
        #expect(r4 == nil)
    }

    /// A tap with the keyboard down: the recognizer's lift taps at once; the drag's copy, 0.7 s late, taps nothing more.
    @Test func theDragsLateCopyOfATapIsDropped() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        let ended = tracker.ended(at: o, time: t0.addingTimeInterval(0.1))
        let lift = try #require(ended)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .tap)
        let r5 = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(r5 == nil)

        let r6 = tracker.dragChanged(origin: o, at: o, time: t0.addingTimeInterval(0.7))
        #expect(r6 == nil, "the late drag began a second press")
        let r7 = tracker.dragEnded(origin: o, at: o, time: t0.addingTimeInterval(0.7))
        #expect(r7 == nil, "the late drag tapped twice")
        // the next touch through the drag alone is a press again
        let next = tracker.dragChanged(origin: o, at: o, time: t0.addingTimeInterval(2))
        #expect(next?.phase == .began)
    }

    /// The drag first (no gate) or alone (the recognizer never had the touch): the drag is the press, and the
    /// recognizer's late copy changes nothing.
    @Test func theDragAloneHoldsAndTaps() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        let began = tracker.dragChanged(origin: o, at: o, time: t0)
        #expect(began?.phase == .began)
        let r8 = tracker.began(at: o, time: t0.addingTimeInterval(0.01))
        #expect(r8 == nil)
        #expect(!tracker.awaitingDrag)
        let r9 = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(r9?.phase == .held)
        let r10 = tracker.ended(at: o, time: t0.addingTimeInterval(0.3))
        #expect(r10 == nil, "the recognizer's copy ended the drag's press")
        let r11 = tracker.dragEnded(origin: o, at: o, time: t0.addingTimeInterval(0.5))
        let lift = try #require(r11)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .releaseRow)

        _ = tracker.dragChanged(origin: o, at: o, time: t0.addingTimeInterval(1))
        let r12 = tracker.dragEnded(origin: o, at: o, time: t0.addingTimeInterval(1.1))
        let tap = try #require(r12)
        #expect(JumpPress.end(tap.press, at: tap.time, cancelled: false, below: false, composerTakesBelow: true) == .tap)
    }

    /// The timer is the hold: a fire a hair early on the wall clock still opens the row.
    @Test func theHoldTimerIsTheHold() {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        let early = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold - 0.002))
        #expect(early?.phase == .held)
    }

    /// A tap still taps: the lift before the hold reads as the tap; the timer then finds no press.
    @Test func aTapThroughTheRecognizerStillTaps() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        let ended = tracker.ended(at: o, time: t0.addingTimeInterval(0.1))
        let lift = try #require(ended)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .tap)
        let late = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(late == nil)
    }

    /// The tap that opened the row (int/122-ios, 2026-12-20): SwiftUI resets the recognizer early in a tap, the lift then
    /// comes only through the drag, ~0.7 s late behind the gate, and the 0.2 s timer used to open the row first. The
    /// timer cannot see the finger then: no row; the drag's lift is the tap; its late arrival changes nothing.
    @Test func aTapWhoseRecognizerWasResetStillTaps() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        tracker.recognizerReset()
        let due = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(due == nil, "the hold opened the row while no source could see whether the finger was down")
        let first = tracker.dragChanged(origin: o, at: o, time: t0)
        #expect(first?.phase == .moved, "the drag did not join the press")
        let ended = tracker.dragEnded(origin: o, at: o, time: t0.addingTimeInterval(0.1))
        let lift = try #require(ended)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .tap)
        #expect(tracker.press == nil)
    }

    /// The same reset under a real hold: once the drag joins with the finger still down, the deferred hold opens the row.
    @Test func aHoldWhoseRecognizerWasResetOpensOnceTheDragJoins() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        tracker.recognizerReset()
        let unseen = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(unseen == nil)
        _ = tracker.dragChanged(origin: o, at: o, time: t0.addingTimeInterval(0.05))
        let due = tracker.holdDue(at: t0.addingTimeInterval(0.75))
        #expect(due?.phase == .held, "the drag joined with the finger down and the row did not open")
        _ = tracker.dragChanged(origin: o, at: CGPoint(x: 120, y: o.y), time: t0.addingTimeInterval(1.0))
        let ended = tracker.dragEnded(origin: o, at: CGPoint(x: 120, y: o.y), time: t0.addingTimeInterval(1.2))
        let lift = try #require(ended)
        #expect(JumpPress.end(lift.press, at: lift.time, cancelled: false, below: false, composerTakesBelow: true) == .releaseRow)
    }

    /// A touch that travels before the hold (a scroll from the character) never opens the row.
    @Test func aSlideBeforeTheHoldNeverOpensTheRow() {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        _ = tracker.moved(to: CGPoint(x: o.x, y: o.y - 14), time: t0.addingTimeInterval(0.1))
        let late = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(late == nil)
    }

    /// The system takes a held touch (a home swipe, UIKit's touchesCancelled): the row is put back.
    @Test func aCancelledHoldPutsTheRowBack() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var tracker = JumpTouchTracker()
        _ = tracker.began(at: o, time: t0)
        _ = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
        let cancelled = tracker.cancelled(time: t0.addingTimeInterval(0.4))
        let cancel = try #require(cancelled)
        #expect(cancel.phase == .cancelled)
        #expect(JumpPress.end(cancel.press, at: cancel.time, cancelled: true, below: false, composerTakesBelow: true) == .cancelRow)
    }

    #if os(iOS)
    /// The recognizer neither prevents nor can be prevented (canBePrevented alone did not keep it alive under SwiftUI:
    /// aRecognizerResetMidPressIsNotTheTouchsEnd).
    @Test func noOtherRecognizerCanFailTheCharactersTouch() {
        let recognizer = JumpTouchRecognizer(target: nil, action: nil)
        for other in [UILongPressGestureRecognizer(), UIPanGestureRecognizer(), UITapGestureRecognizer(), UIGestureRecognizer()] {
            #expect(!recognizer.canBePrevented(by: other), "\(type(of: other)) can fail the character's touch")
            #expect(!recognizer.canPrevent(other), "the character's touch prevents \(type(of: other))")
        }
    }
    #endif

    /// SwiftUI stamps a DragGesture value with the touch's boot-clock time as seconds since 2001 (the Mac's trace,
    /// 2026-12-14, read the drag 818,723,965 s "after the touch"); it goes on the wall clock like a UITouch's timestamp.
    @Test func theDragsStampGoesOnTheWallClock() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = Date(timeIntervalSinceReferenceDate: 247_000.0)
        #expect(JumpTouchClock.date(dragTime: stamp, uptime: 247_000.75, now: now) == now.addingTimeInterval(-0.75))
        let wall = now.addingTimeInterval(-0.5)
        #expect(JumpTouchClock.date(dragTime: wall, uptime: 247_000.75, now: now) == wall, "a wall-clock stamp passes through")
    }

    #if os(iOS)
    /// The slide XCUITest's press-then-drag could not prove (testHoldOnTheCharacter… failed at the pick on 1.2.1
    /// too): mochi held 0.35 s through the session opens the row; a slide to the first slot previews teemoon and the
    /// lift saves it. Real clocks: the session's hold timer is the one the app runs.
    @Test func aHoldThenASlideThroughTheSessionPicksTheSlot() async throws {
        let (model, settings, session, outcomes) = sessionRig(suite: "jump-touch-session-recognizer")
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        session.recognizerBegan(at: p0, time: Date(), lag: 0)
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.row != nil, "the hold did not open the row")
        session.recognizerMoved(to: CGPoint(x: 16 + rigLayout.x(3), y: p0.y), time: Date())
        session.recognizerMoved(to: CGPoint(x: 16 + rigLayout.x(0), y: p0.y), time: Date())
        #expect(outcomes.list.last == .preview(.teemoon))
        session.recognizerEnded(at: CGPoint(x: 16 + rigLayout.x(0), y: p0.y), time: Date())
        #expect(settings.appTheme == .teemoon && settings.themePreview == nil, "the lift on the first slot did not save it")
    }

    /// The same slide when SwiftUI drops the recognizer after the hold: the drag (boot-clock stamps) carries it.
    @Test func aHoldThenASlideCarriedByTheDragPicksTheSlot() async throws {
        let (model, settings, session, _) = sessionRig(suite: "jump-touch-session-drag")
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        session.recognizerBegan(at: p0, time: Date(), lag: 0)
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.row != nil, "the hold did not open the row")
        session.recognizerReset()
        let stamp = { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) }
        session.dragChanged(origin: p0, at: p0, time: stamp())
        session.dragChanged(origin: p0, at: CGPoint(x: 16 + rigLayout.x(0), y: p0.y), time: stamp())
        session.dragEnded(origin: p0, at: CGPoint(x: 16 + rigLayout.x(0), y: p0.y), time: stamp())
        #expect(settings.appTheme == .teemoon, "the drag's lift on the first slot did not save it")
    }

    /// The maintainer, 2026-12-20: "the click char to scroll down to last message doesnt work anymore". Real clocks, as
    /// on the phone: touch-down, the recognizer reset by SwiftUI, the lift at 0.1 s reported only by the gated drag at
    /// 0.7 s. The tap jumps and no row opens.
    @Test func aTapThroughTheSessionJumpsWhenTheRecognizerIsReset() async throws {
        let (model, settings, session, outcomes) = sessionRig(suite: "jump-touch-session-tap-reset")
        model.jumpAvailable = true
        let jumps = Outcomes()
        model.performJump = { jumps.list.append(.tap) }
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        let down = Date()
        session.recognizerBegan(at: p0, time: down, lag: 0)
        session.recognizerReset()
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.row == nil, "the hold opened the row before the tap's lift reached the app")
        session.dragChanged(origin: p0, at: p0, time: down)
        session.dragEnded(origin: p0, at: p0, time: down.addingTimeInterval(0.1))
        #expect(outcomes.list.last == .tap, "the lift was not a tap (\(outcomes.list))")
        // the view's `.tap`: JumpCharacterView.tapCharacter
        if outcomes.list.last == .tap {
            model.tapCharacter(current: settings.appTheme, character: rigLayout.characters[1], reduceMotion: false,
                               now: Date(), switcher: ThemeSwitcher(settings: settings))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(jumps.list.count == 1, "the tap did not jump")
        #expect(model.row == nil, "the tap opened the row")
    }

    /// A 0.1 s tap through the recognizer alone (it survived): a tap, at once; the timer then does nothing.
    @Test func aQuickTapThroughTheSessionIsATapNotTheRow() async throws {
        let (model, _, session, outcomes) = sessionRig(suite: "jump-touch-session-tap")
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        let down = Date()
        session.recognizerBegan(at: p0, time: down, lag: 0)
        try await Task.sleep(for: .milliseconds(100))
        session.recognizerEnded(at: p0, time: Date())
        #expect(outcomes.list.last == .tap)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.row == nil, "the hold timer opened the row after the tap")
    }

    /// The deferred hold through the session: reset, the drag joins 0.7 s in with the finger down, the row opens; the
    /// slide and lift pick as before.
    @Test func aHoldWhoseRecognizerWasResetOpensThroughTheSession() async throws {
        let (model, settings, session, _) = sessionRig(suite: "jump-touch-session-hold-reset")
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        let down = Date()
        session.recognizerBegan(at: p0, time: down, lag: 0)
        session.recognizerReset()
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.row == nil)
        session.dragChanged(origin: p0, at: p0, time: down)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.row != nil, "the drag joined with the finger down and the row did not open")
        session.dragChanged(origin: p0, at: CGPoint(x: 16 + rigLayout.x(0), y: p0.y), time: Date())
        session.dragEnded(origin: p0, at: CGPoint(x: 16 + rigLayout.x(0), y: p0.y), time: Date())
        #expect(settings.appTheme == .teemoon, "the lift on the first slot did not save it")
    }

    /// 2026-12-20 (the maintainer's "the click char to scroll down to last message", matching Android): a tap
    /// always jumps. A quick tap through the session, then what the view does with `.tap` (JumpCharacterView.tapCharacter).
    private func tapThroughTheSession(jumpAvailable: Bool, suite: String) async throws -> (JumpCharacterModel, Int) {
        let (model, settings, session, outcomes) = sessionRig(suite: suite)
        model.jumpAvailable = jumpAvailable
        var jumps = 0
        model.performJump = { jumps += 1 }
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        session.recognizerBegan(at: p0, time: Date(), lag: 0)
        try await Task.sleep(for: .milliseconds(80))
        session.recognizerEnded(at: p0, time: Date())
        #expect(outcomes.list.last == .tap, "the lift was not a tap (\(outcomes.list))")
        if outcomes.list.last == .tap {
            model.tapCharacter(current: settings.appTheme, character: rigLayout.characters[1], reduceMotion: false,
                               now: Date(), switcher: ThemeSwitcher(settings: settings))
        }
        // past the hold: the timer opens nothing after the lift
        try await Task.sleep(for: .milliseconds(300))
        return (model, jumps)
    }

    /// At the end (the jump not available) a tap jumps (the transcript lands where it is and resumes the follow) and
    /// opens no row. Up to an earlier commit it opened the row.
    @Test func aTapAtTheEndJumpsAndOpensNoRow() async throws {
        let (model, jumps) = try await tapThroughTheSession(jumpAvailable: false, suite: "jump-touch-tap-end")
        #expect(jumps == 1, "the tap at the end did not jump")
        #expect(model.row == nil && !model.stickyRowOpen, "the tap at the end opened the theme row")
    }

    /// A little way up, short of the jump's threshold (`jumpAvailable` still false): the tap jumps back to the end.
    @Test func aTapALittleWayUpBelowTheThresholdJumpsBack() async throws {
        let (model, jumps) = try await tapThroughTheSession(jumpAvailable: false, suite: "jump-touch-tap-little")
        #expect(jumps == 1, "below the threshold the tap opened the row instead of jumping back")
        #expect(model.row == nil)
    }

    @Test func aTapFarUpJumps() async throws {
        let (model, jumps) = try await tapThroughTheSession(jumpAvailable: true, suite: "jump-touch-tap-far")
        #expect(jumps == 1)
        #expect(model.row == nil)
    }

    /// The hold opens the row at the end too (the one way in for a finger) and takes no jump.
    @Test func aHoldAtTheEndOpensTheRowAndDoesNotJump() async throws {
        let (model, settings, session, _) = sessionRig(suite: "jump-touch-hold-end")
        var jumps = 0
        model.performJump = { jumps += 1 }
        let p0 = CGPoint(x: 16 + rigLayout.x(6), y: rigLayout.panelMinY - 30)
        session.recognizerBegan(at: p0, time: Date(), lag: 0)
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.row != nil, "the hold did not open the row")
        session.recognizerEnded(at: p0, time: Date())
        #expect(jumps == 0, "the hold's lift jumped")
        #expect(settings.appTheme == .mochi, "a lift on the start saves nothing")
    }

    /// VoiceOver's activation at the end opens the row (sticky) and a second one closes it; scrolled up it jumps.
    @Test func theVoiceOverActivationAtTheEndOpensTheRow() {
        let (model, settings, _, _) = sessionRig(suite: "jump-touch-voiceover")
        var jumps = 0
        model.performJump = { jumps += 1 }
        let open = model.activateForVoiceOver(current: settings.appTheme, character: rigLayout.characters[1],
                                              reduceMotion: false, now: Date(), switcher: ThemeSwitcher(settings: settings))
        #expect(open == .openedRow && model.stickyRowOpen && jumps == 0)
        let close = model.activateForVoiceOver(current: settings.appTheme, character: rigLayout.characters[1],
                                               reduceMotion: false, now: Date(), switcher: ThemeSwitcher(settings: settings))
        #expect(close == .closedRow && !model.stickyRowOpen && jumps == 0)
    }

    private let rigLayout = ThemeRowLayout(width: 370, panelMinX: 16, screenWidth: 402,
                                           characters: Themes.shown.compactMap(\.jumpCharacter),
                                           homeSizes: Themes.shown.compactMap { $0.jumpCharacter?.peek })

    final class Outcomes { var list: [JumpCharacterModel.TouchOutcome] = [] }

    /// The view's wiring without the view: mochi saved, the session's events into the model.
    private func sessionRig(suite: String) -> (JumpCharacterModel, AppSettings, JumpTouchSession, Outcomes) {
        UserDefaults().removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.appTheme = .mochi
        let model = JumpCharacterModel()
        model.rowLayout = rigLayout
        let session = JumpTouchSession()
        let outcomes = Outcomes()
        let mochi = rigLayout.characters[1]
        session.onTouch = { event in
            let outcome = model.touch(event, current: settings.appTheme, character: mochi, reduceMotion: false,
                                      edgeY: .infinity, composerTakesBelow: true, switcher: ThemeSwitcher(settings: settings),
                                      now: Date())
            outcomes.list.append(outcome)
            if case .preview(let id) = outcome { ThemeSwitcher(settings: settings).preview(id) }
        }
        return (model, settings, session, outcomes)
    }
    #endif

    /// The line the Mac reads on the phone: the window point, its height over the window's bottom, and the lag.
    @Test func theTraceLineCarriesWhereAndHowLate() {
        let line = JumpTouchClock.trace(path: "recognizer", window: CGPoint(x: 340, y: 700), windowHeight: 874,
                                        safeBottom: 34, touchTime: 100.0, uptime: 100.012)
        #expect(line == "recognizer delivery: window (340.0, 700.0), 174.0 above the window's bottom (safe inset 34.0), lag 0.012 s")
    }
}
