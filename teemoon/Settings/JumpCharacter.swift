//
//  JumpCharacter.swift
//  teemoon
//
//  The jump character (1.2.0), ported from android 980df11d, 2330ed2e and a dev commit (the maintainer picked it there): the theme's
//  character stands whole on the composer's top edge, is the jump to latest while the chat is scrolled up (it beckons
//  then), plays its reaction on every tap, and opens the theme row (ThemeRowPicker.swift) on a long press. Plain data and policy; the
//  view is JumpCharacterView.swift. Nothing here names a theme: the character is `ThemeTokens.mascot`.
//  At the end of the chat a tap opens the same row, sticky (variant A, 2026-12-12; ThemeRowStickyTests).
//

import CoreGraphics
import Foundation
import Observation

/// What the character does when tapped. Every reaction ends where it began and stays on or above the edge it stands on.
enum JumpReaction: Sendable, CaseIterable {
    /// Wakes, hops and pats down (nap cat).
    case wakeHopPat
    /// A squishy hop (mochi).
    case squishHop
    /// Tips back, rights itself, presses down and hops off (teemoon's moon).
    case tipAndDrop
    /// Crouches, leaps up stretched, lands with a squash (pond's frog).
    case leap
    /// One slow sway to the side and back, about its foot (slow sloth).
    case slowSway
    /// Rocks side to side, quick and shrinking, on its foot's corners (axolotl).
    case wiggle
    /// The ears (the part) flick up twice, then a hop (shiba).
    case earFlickHop
}

/// A pose in the character's own size: +`dy` is down (never below 0, the edge), `rotation` in degrees, scales about
/// (`pivotX`, `pivotY`) of its box, and the part's own offset, rotation, alpha and scale.
struct JumpPose: Equatable, Sendable {
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var rotation: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var pivotX: CGFloat = 0.5
    var pivotY: CGFloat = 1
    var partDy: CGFloat = 0
    var partRotation: CGFloat = 0
    var partAlpha: CGFloat = 1
    var partScale: CGFloat = 1

    /// Whether anything moves (the pivot and the part's alpha are not movement).
    var moves: Bool {
        dx != 0 || dy != 0 || rotation != 0 || scaleX != 1 || scaleY != 1 || partDy != 0 || partRotation != 0 || partScale != 1
    }
}

/// The poses (android JumpReactions at a dev commit; the round-2 seven at a dev commit), pure so every frame can be checked.
enum JumpReactions {
    /// Every reaction rests in the plain pose.
    static func rest(_ kind: JumpReaction) -> JumpPose { JumpPose() }

    /// How far a press squashes the character onto the edge (about its foot), and widens it.
    static let pressDepth: CGFloat = 0.2

    /// Reduce Motion's stand-in for the beckon: stood up 12% of its height and leaning 8 degrees, still.
    static let cueLift: CGFloat = 0.12
    static let cueLean: CGFloat = -8

    /// The beckon's first hop, in the character's height; the second is `beckonSecond` of it (android BECKON_HOP).
    static let beckonHop: CGFloat = 0.1
    static let beckonSecond: CGFloat = 0.6

    /// The beckon at `p` (0...1 through one `MascotMotion.period`), over the idle: two hops up off the seat in the first
    /// 40%, then rest. Motion only ("Keep the original face"): nothing scales, turns, swaps or shows; never below the seat.
    static func beckon(_ kind: JumpReaction, _ p: CGFloat) -> JumpPose {
        let h: CGFloat = p <= 0 || p >= 0.4 ? 0
            : p < 0.2 ? beckonHop * s(seg(p, 0, 0.2)) : beckonHop * beckonSecond * s(seg(p, 0.2, 0.4))
        return h == 0 ? rest(kind) : with(rest(kind)) { $0.dy = -h }
    }

    static func cue(_ kind: JumpReaction) -> JumpPose { onTheEdge(with(rest(kind)) { $0.dy = -cueLift; $0.rotation = cueLean }) }

    /// The pose at `p` (0...1). A turn pivots on the foot's corner it turns toward, so no corner dips below the edge.
    static func pose(_ kind: JumpReaction, _ p: CGFloat) -> JumpPose { onTheEdge(raw(kind, p)) }

    private static func onTheEdge(_ q: JumpPose) -> JumpPose {
        var q = q
        if q.rotation > 0 { q.pivotX = 1; q.pivotY = 1 } else if q.rotation < 0 { q.pivotX = 0; q.pivotY = 1 }
        return q
    }

    private static func seg(_ p: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(max((p - a) / (b - a), 0), 1) }
    private static func easeOut(_ x: CGFloat) -> CGFloat { 1 - (1 - x) * (1 - x) }
    private static func s(_ x: CGFloat) -> CGFloat { sin(x * .pi) }
    private static func press(_ a: CGFloat, _ base: JumpPose) -> JumpPose {
        var q = base; q.scaleY = 1 - pressDepth * s(a); q.scaleX = 1 + pressDepth * 0.6 * s(a); q.pivotY = 1; return q
    }
    private static func hop(_ a: CGFloat, _ h: CGFloat, _ base: JumpPose) -> JumpPose { var q = base; q.dy = -h * s(a); return q }
    private static func with(_ base: JumpPose, _ change: (inout JumpPose) -> Void) -> JumpPose { var q = base; change(&q); return q }

    private static func raw(_ kind: JumpReaction, _ p: CGFloat) -> JumpPose {
        let rest = rest(kind)
        if p <= 0 || p >= 1 { return rest }
        switch kind {
        case .wakeHopPat:
            if p < 0.2 { let a = s(seg(p, 0, 0.2)); return JumpPose(scaleX: 1 - 0.04 * a, scaleY: 1 + 0.08 * a) }
            if p < 0.5 { return JumpPose(dy: -0.3 * s(seg(p, 0.2, 0.5))) }
            if p < 0.65 { let a = s(seg(p, 0.5, 0.65)); return JumpPose(scaleX: 1 + 0.1 * a, scaleY: 1 - 0.14 * a) }
            if p < 0.8 { let a = s(seg(p, 0.65, 0.8)); return JumpPose(scaleX: 1 + 0.04 * a, scaleY: 1 - 0.06 * a) }
            return rest
        case .squishHop:
            if p < 0.2 { let a = seg(p, 0, 0.2); return JumpPose(scaleX: 1 + 0.15 * a, scaleY: 1 - 0.15 * a) }
            if p < 0.55 {
                let a = s(seg(p, 0.2, 0.55))
                return JumpPose(dy: -0.38 * a, scaleX: 1.15 - 0.23 * a, scaleY: 0.85 + 0.25 * a)
            }
            if p < 0.75 { let a = easeOut(seg(p, 0.55, 0.75)); return JumpPose(scaleX: 1.15 - 0.15 * a, scaleY: 0.85 + 0.15 * a) }
            return rest
        case .tipAndDrop:
            if p < 0.3 { return with(rest) { $0.rotation = -40 * easeOut(seg(p, 0, 0.3)) } }
            if p < 0.5 { return with(rest) { $0.rotation = -40 * (1 - easeOut(seg(p, 0.3, 0.5))) } }
            if p < 0.75 { return press(seg(p, 0.5, 0.75), rest) }
            return hop(seg(p, 0.75, 1), 0.15, rest)
        case .leap:
            if p < 0.2 { let a = s(seg(p, 0, 0.2) * 0.5); return with(rest) { $0.scaleY = 1 - 0.14 * a; $0.scaleX = 1 + 0.1 * a } }
            if p < 0.6 {
                let a = seg(p, 0.2, 0.6)
                return with(rest) { $0.dy = -0.4 * s(a); $0.scaleY = 0.86 + 0.14 * a + 0.08 * s(a); $0.scaleX = 1.1 - 0.1 * a - 0.05 * s(a) }
            }
            if p < 0.8 { let a = s(seg(p, 0.6, 0.8)); return with(rest) { $0.scaleY = 1 - 0.12 * a; $0.scaleX = 1 + 0.08 * a } }
            return rest
        case .slowSway:
            let a = seg(p, 0, 0.95)
            return with(rest) { $0.rotation = 10 * s(a * a * (3 - 2 * a)) }
        case .wiggle:
            guard p < 0.85 else { return rest }
            let a = seg(p, 0, 0.85)
            return with(rest) { $0.rotation = 9 * sin(a * 6 * .pi) * (1 - a) }
        case .earFlickHop:
            if p < 0.3 { return with(rest) { $0.partDy = -0.06 * s((seg(p, 0, 0.3) * 2).truncatingRemainder(dividingBy: 1)) } }
            if p < 0.45 { return press(seg(p, 0.3, 0.45), rest) }
            if p < 0.85 { return hop(seg(p, 0.45, 0.85), 0.25, rest) }
            return rest
        }
    }
}

/// What the character does over its idle to say "tap to jump": nothing more at the bottom, the hops while scrolled up, or
/// Reduce Motion's still cue (the maintainer 2026-12-02 via review: "Original idle everywhere", superseding 2026-12-01's still bottom).
enum JumpBeckon: Equatable, Sendable {
    case none, moving, still

    static func of(jumpAvailable: Bool, reduceMotion: Bool) -> JumpBeckon {
        guard jumpAvailable else { return .none }
        return reduceMotion ? .still : .moving
    }
}

/// The motion: the reaction's 600 ms (android MotionSpecs.reaction) and the idle's bob, which only rises.
enum JumpCharacterMotion {
    static let reaction: TimeInterval = 0.6
    /// Idle this long (no touch, scroll or reply) and the bob and beckon finish their cycle and rest (the maintainer 2026-12-07).
    static let restAfter: TimeInterval = 4

    /// The idle runs at all times, at the bottom too; never under Reduce Motion.
    static func idles(reduceMotion: Bool) -> Bool { !reduceMotion }

    /// The idle's bob at `t` seconds: from the seat up to −2×bob and back over `MascotMotion.period`, never below the edge.
    static func bob(at t: TimeInterval) -> CGFloat {
        -MascotMotion.bob * CGFloat(1 - cos(2 * .pi * t / MascotMotion.period))
    }

    /// Where the beckon is in its cycle `t` seconds after it began (0..<1).
    static func beckonPhase(at t: TimeInterval) -> CGFloat {
        CGFloat((max(0, t) / MascotMotion.period).truncatingRemainder(dividingBy: 1))
    }
}

/// The character's size and target (android JumpCharacterGeometry at a dev commit): the strip it stands in is all of it.
enum JumpCharacterGeometry {
    static let minTarget: CGFloat = 44
    /// How far a `size` character's art box reaches below the panel's top edge: none for a stander; for a peeker, the
    /// box's margin under the ink and its `hides` share of the ink.
    static func sink(_ size: CGFloat, _ m: ThemeMascot) -> CGFloat {
        guard m.seat == .peek else { return 0 }
        let hides = m.hides ?? 1 - MascotPlacement.peek
        return (1 - m.ink.upperBound + hides * (m.ink.upperBound - m.ink.lowerBound)) * size
    }
    /// How much of a `size` character's box stands above the panel.
    static func visible(_ size: CGFloat, _ m: ThemeMascot) -> CGFloat { size - sink(size, m) }
    /// The target's width.
    static func target(_ size: CGFloat) -> CGFloat { max(minTarget, size) }
    /// The target's height: a peeker's keeps 44 above the edge.
    static func height(_ size: CGFloat, _ m: ThemeMascot) -> CGFloat { max(target(size), sink(size, m) + minTarget) }

    /// The art's bounds in `pose` with the bob's `bob`, in the target's space (the art `size`-square, bottom-centred).
    static func drawn(_ pose: JumpPose, size: CGFloat, character m: ThemeMascot, bob: CGFloat = 0) -> CGRect {
        let t = target(size), h = height(size, m)
        let art = CGRect(x: (t - size) / 2, y: h - size, width: size, height: size)
        let pivot = CGPoint(x: art.minX + pose.pivotX * size, y: art.minY + pose.pivotY * size)
        let a = pose.rotation * .pi / 180, c = cos(a), s = sin(a)
        let corners = [CGPoint(x: art.minX, y: art.minY), CGPoint(x: art.maxX, y: art.minY),
                       CGPoint(x: art.minX, y: art.maxY), CGPoint(x: art.maxX, y: art.maxY)].map { p in
            // scaled, then turned (clockwise for a positive angle on screen), both about the pivot; then offset
            let x = (p.x - pivot.x) * pose.scaleX, y = (p.y - pivot.y) * pose.scaleY
            return CGPoint(x: pivot.x + x * c - y * s + pose.dx * size, y: pivot.y + x * s + y * c + pose.dy * size + bob)
        }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// The tap area, in the target's space: the target and the art in every pose it stands in (rest, the idle's peak,
    /// the beckon's hop over it, Reduce Motion's cue). A pose drawn outside the target took no taps on android.
    static func hitArea(size: CGFloat, character m: ThemeMascot) -> CGRect {
        let t = target(size)
        return JumpReaction.allCases.reduce(CGRect(x: 0, y: 0, width: t, height: height(size, m))) { area, kind in
            area.union(drawn(JumpReactions.rest(kind), size: size, character: m))
                .union(drawn(JumpReactions.rest(kind), size: size, character: m, bob: -2 * MascotMotion.bob))
                .union(drawn(JumpReactions.beckon(kind, 0.1), size: size, character: m, bob: -2 * MascotMotion.bob))
                .union(drawn(JumpReactions.cue(kind), size: size, character: m))
        }
    }

    /// The part of the tap area above the panel's top edge (the rest is behind the composer, which takes those taps).
    static func visibleHitArea(size: CGFloat, character m: ThemeMascot) -> CGRect {
        let area = hitArea(size: size, character: m), edge = height(size, m) - sink(size, m)
        return CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, edge - area.minY))
    }
}

/// One touch on the character (JumpTouchTracker): released before the hold without travelling, a tap; held, the
/// theme row. Not a long press `exclusively(before:)` a tap: the long press goes active on touch-down and the tap
/// never fires (JumpCharacterTapUITests).
struct JumpPress: Equatable {
    static let hold: TimeInterval = ThemeRowMotion.hold
    /// Travel past this before the hold and the touch is neither a tap nor a hold.
    static let slop: CGFloat = 10

    enum Release: Equatable { case tap, row, nothing }

    let start: Date
    let origin: CGPoint
    private(set) var travelled = false
    /// The hold came: the row is open for this touch.
    private(set) var holding = false
    /// The hold came due while no source could see the finger (JumpTouchTracker.holdDue): a lift reported after that
    /// was before the gate let the touch through, so it is a tap, as 1.2.1's drag read it.
    private(set) var holdUnseen = false

    init(start: Date, origin: CGPoint) {
        self.start = start
        self.origin = origin
    }

    mutating func moved(to location: CGPoint) {
        if !holding, hypot(location.x - origin.x, location.y - origin.y) > Self.slop { travelled = true }
    }

    /// The hold's moment; true when it opens the row now.
    mutating func held(at now: Date) -> Bool {
        guard !holding, !travelled, now.timeIntervalSince(start) >= Self.hold else { return false }
        holding = true
        return true
    }

    mutating func holdCameUnseen() {
        if !holding, !travelled { holdUnseen = true }
    }

    func released(at now: Date) -> Release {
        if holding { return .row }
        return !travelled && (holdUnseen || now.timeIntervalSince(start) < Self.hold) ? .tap : .nothing
    }

    /// What the touch's end does. `below`: it started under the panel's edge; `cancelled`: the system took the touch.
    enum End: Equatable { case focusComposer, tap, releaseRow, cancelRow, nothing }

    static func end(_ press: JumpPress?, at now: Date, cancelled: Bool, below: Bool, composerTakesBelow: Bool) -> End {
        guard let press else { return .nothing }
        if cancelled { return press.holding ? .cancelRow : .nothing }
        switch press.released(at: now) {
        case .tap where below && composerTakesBelow: return .focusComposer
        case .tap: return .tap
        case .row: return .releaseRow
        case .nothing: return .nothing
        }
    }
}

/// One phase of the character's touch, with the press as it stands after it (window points, wall clock).
struct JumpTouchEvent: Equatable {
    enum Phase: Equatable { case began, moved, held, ended, cancelled }
    let phase: Phase
    let press: JumpPress
    let location: CGPoint
    let time: Date
}

/// The character's one touch, reported by two sources: JumpTouchRecognizer (at touch-down, but SwiftUI's gesture graph
/// can fail it mid-press, and then UIKit sends it nothing more) and the SwiftUI drag (late behind the system gesture
/// gate, but kept to the lift). Either may start, move or end the press; the other's report of the same touch joins it
/// or is dropped. Do not make a recognizer reset an end: that is the hold that never opened (JumpTouchTests).
struct JumpTouchTracker {
    enum Source: String { case recognizer, drag }

    private(set) var press: JumpPress?
    private var location = CGPoint.zero
    /// The recognizer stopped reporting this press without its end.
    private(set) var recognizerLost = false
    /// The drag has reported this press.
    private(set) var dragJoined = false
    /// A press the recognizer ended before the drag reported it: the drag's late copy of that touch is dropped.
    private var finished: JumpPress?
    /// The drag session under way (its start location), and whether it is a dropped copy.
    private var dragOrigin: CGPoint?
    private var dragDropped = false

    /// The press is held only by a recognizer UIKit has dropped and the drag has not shown up: if the drag never
    /// does (the system took the touch), the press is an orphan (`orphaned`).
    var awaitingDrag: Bool { press != nil && recognizerLost && !dragJoined }

    private static func near(_ press: JumpPress?, _ p: CGPoint) -> Bool {
        guard let press else { return false }
        return hypot(p.x - press.origin.x, p.y - press.origin.y) <= JumpPress.slop
    }

    // MARK: the recognizer

    /// A press already under way (its recognizer was dropped, or a second finger) keeps the touch.
    mutating func began(at p: CGPoint, time: Date) -> JumpTouchEvent? {
        guard press == nil else { return nil }
        start(at: p, time: time)
        return event(.began, p, time)
    }

    mutating func moved(to p: CGPoint, time: Date) -> JumpTouchEvent? {
        guard press != nil, !recognizerLost else { return nil }
        press?.moved(to: p)
        return event(.moved, p, time)
    }

    mutating func ended(at p: CGPoint, time: Date) -> JumpTouchEvent? {
        guard !recognizerLost else { return nil }
        return finish(.ended, p, time, by: .recognizer)
    }

    /// The system took the touch (a home swipe): the press is over.
    mutating func cancelled(time: Date) -> JumpTouchEvent? {
        guard !recognizerLost else { return nil }
        return finish(.cancelled, location, time, by: .recognizer)
    }

    /// UIKit reset the recognizer while the finger was down (SwiftUI failed it): it reports nothing more of this touch.
    /// The press and its hold go on; the drag carries the rest.
    mutating func recognizerReset() {
        if press != nil { recognizerLost = true }
    }

    // MARK: the drag

    /// A drag `onChanged`: its touch started at `origin` (`time` starts the press if this source is first).
    mutating func dragChanged(origin: CGPoint, at p: CGPoint, time: Date) -> JumpTouchEvent? {
        var phase = JumpTouchEvent.Phase.moved
        if dragOrigin != origin {
            dragOrigin = origin
            if press == nil {
                dragDropped = Self.near(finished, origin)
                finished = nil
                if !dragDropped {
                    start(at: origin, time: time)
                    recognizerLost = true  // the recognizer never had this touch
                    phase = .began
                }
            } else {
                dragDropped = !Self.near(press, origin)
            }
            if !dragDropped { dragJoined = true }
        }
        guard !dragDropped, press != nil else { return nil }
        press?.moved(to: p)
        return event(phase, p, time)
    }

    /// A drag `onEnded`.
    mutating func dragEnded(origin: CGPoint, at p: CGPoint, time: Date) -> JumpTouchEvent? {
        let dropped = dragDropped || dragOrigin != origin
        dragOrigin = nil
        dragDropped = false
        guard !dropped else { return nil }
        return finish(.ended, p, time, by: .drag)
    }

    // MARK: the clock

    /// The hold's timer fired: the row's moment unless the touch travelled. The timer is the hold, so a fire a hair
    /// before `start + hold` on the wall clock still counts. While `awaitingDrag` nothing can say the finger is still
    /// down: no row (a tap's lift may be in the gate); the session asks again once the drag joins. Never open it blind.
    mutating func holdDue(at time: Date) -> JumpTouchEvent? {
        guard let start = press?.start else { return nil }
        if awaitingDrag {
            press?.holdCameUnseen()
            return nil
        }
        guard press?.held(at: max(time, start.addingTimeInterval(JumpPress.hold))) == true else { return nil }
        return event(.held, location, time)
    }

    /// The orphan check: still `awaitingDrag`, the touch is gone.
    mutating func orphaned(at time: Date) -> JumpTouchEvent? {
        guard awaitingDrag else { return nil }
        return finish(.cancelled, location, time, by: .recognizer)
    }

    private mutating func start(at p: CGPoint, time: Date) {
        press = JumpPress(start: time, origin: p)
        location = p
        recognizerLost = false
        dragJoined = false
        finished = nil
    }

    private mutating func finish(_ phase: JumpTouchEvent.Phase, _ p: CGPoint, _ time: Date, by source: Source) -> JumpTouchEvent? {
        guard let ended = press else { return nil }
        let e = event(phase, p, time)
        // the drag's own end, or a drag already joined (its later reports find no press): nothing to drop later
        finished = source == .drag || dragJoined ? nil : ended
        press = nil
        recognizerLost = false
        dragJoined = false
        return e
    }

    private mutating func event(_ phase: JumpTouchEvent.Phase, _ p: CGPoint, _ time: Date) -> JumpTouchEvent? {
        guard let press else { return nil }
        location = p
        return JumpTouchEvent(phase: phase, press: press, location: p, time: time)
    }
}

/// A touch's own time (`UITouch.timestamp`, seconds since boot) on the wall clock `JumpPress` keeps.
enum JumpTouchClock {
    static func date(touchTime: TimeInterval, uptime: TimeInterval, now: Date) -> Date {
        now.addingTimeInterval(touchTime - uptime)
    }

    /// A DragGesture value's `time` on the wall clock. SwiftUI stamps it with the touch's boot-clock timestamp as seconds
    /// since 2001 (a Mac trace, 2026-12-14, read 818,723,965 s "after the touch"); a wall-clock stamp, if a
    /// later OS sends one, passes through.
    static func date(dragTime: Date, uptime: TimeInterval, now: Date) -> Date {
        abs(dragTime.timeIntervalSince(now)) < 86_400 ? dragTime
            : date(touchTime: dragTime.timeIntervalSinceReferenceDate, uptime: uptime, now: now)
    }

    /// How long from `now` the hold of a press that started at `start` is due: it counts from touch-down, not from
    /// the delivery.
    static func holdDelay(start: Date, now: Date) -> TimeInterval {
        max(0, JumpPress.hold - now.timeIntervalSince(start))
    }

    /// The jump-press log line: where the touch landed in the window and how late it reached `path`.
    static func trace(path: String, window p: CGPoint, windowHeight: CGFloat, safeBottom: CGFloat,
                      touchTime: TimeInterval, uptime: TimeInterval) -> String {
        "\(path) delivery: " + String(format: "window (%.1f, %.1f), %.1f above the window's bottom (safe inset %.1f), lag %.3f s",
                                      p.x, p.y, windowHeight - p.y, safeBottom, uptime - touchTime)
    }
}

/// VoiceOver's theme switch (android ThemeSwitchCopy). Wording go: the maintainer 2026-11-30, review features/themes-1.1.md ("Yes, as
/// written"). Do not reword without a new go.
enum ThemeSwitchCopy {
    static let next = "next theme"
    static let previous = "previous theme"
}

/// VoiceOver: "jump to latest" (the jump button's approved label) while the jump is available; at the bottom, the theme's
/// name, and activation opens the theme row (`activateForVoiceOver`: no hold there). Two custom actions switch the theme.
enum JumpCharacterAccess {
    /// The custom actions, in the rotor's order, and the step each takes through `Themes.shown`.
    static let themeActions: [(name: String, delta: Int)] = [(ThemeSwitchCopy.next, 1), (ThemeSwitchCopy.previous, -1)]

    static func label(jumpAvailable: Bool, theme: ThemeID) -> String {
        jumpAvailable ? JumpToLatestCopy.label : theme.label
    }

    /// A button either way: the jump, or at the bottom the row.
    static func activates(jumpAvailable: Bool) -> Bool { true }
}

/// What a tap on the character, or VoiceOver's activation, did.
enum JumpCharacterTap: Equatable { case jumped, openedRow, closedRow }

/// A touch while VoiceOver's sticky row is up: it picked a theme (applied), or only closed the row; `.none` when no such row
/// is up and the touch is the screen's.
enum ThemeRowTouch: Equatable { case picked(ThemeID), closed, none }

/// VoiceOver in the open row: one element per theme, named by its approved name, in `Themes.shown`'s order.
enum ThemeRowAccess {
    static var labels: [String] { Themes.shown.map(\.id.label) }
}

/// The theme switch over the appearance page's own setter (`AppSettings.appTheme`): a preview draws without saving.
@MainActor
struct ThemeSwitcher {
    let settings: AppSettings

    func preview(_ id: ThemeID?) { settings.themePreview = id }

    func commit(_ id: ThemeID) {
        settings.appTheme = id
        settings.themePreview = nil
    }

    /// VoiceOver's theme actions: the neighbour in `Themes.shown` (wrapping), applied and saved.
    @discardableResult
    func step(by delta: Int) -> ThemeID {
        let all = Themes.shown
        let i = all.firstIndex { $0.id == settings.appTheme } ?? 0
        let id = all[((i + delta) % all.count + all.count) % all.count].id
        commit(id)
        return id
    }
}

/// The character's state, shared by the chat (which draws it) and the transcript (which knows whether the jump is
/// available and takes it). One per chat screen.
@MainActor @Observable
final class JumpCharacterModel {
    /// Written by the transcript: the chat is scrolled up past the jump's threshold.
    var jumpAvailable = false
    /// Registered by the transcript: the same jump as the plain button.
    @ObservationIgnored var performJump: (() -> Void)?
    /// Registered by the view: one soft haptic per character the finger crosses in the row (its row time).
    @ObservationIgnored var onTick: ((TimeInterval) -> Void)?
    @ObservationIgnored private var rowTicks = RowTicks()
    /// When the tap's reaction started; nil when none plays.
    private(set) var reactionStart: Date?
    /// The row a long press or VoiceOver's activation opened, and the character it was opened from (kept while the
    /// preview changes theme, so the composer's strip never moves); both stay until the close's motion ends.
    private(set) var row: ThemeRowPicker?
    private(set) var rowCharacter: ThemeMascot?
    /// The row's clock: its t = 0.
    @ObservationIgnored private(set) var rowStart = Date()
    /// Written by the chat: where the row goes. No row without it.
    @ObservationIgnored var rowLayout: ThemeRowLayout?

    func rowTime(_ now: Date) -> TimeInterval { now.timeIntervalSince(rowStart) }

    /// The row VoiceOver's activation opened: up until a pick, a second activation or a touch anywhere outside it. While
    /// `stickyRowOpen`, every touch on the screen is the row's (`stickyTouch`); none reaches the chat under it.
    private(set) var rowSticky = false
    var stickyRowOpen: Bool { rowSticky && row?.released == false }

    /// The long press: the row opens on `current` from `character`, the finger at `x` on screen.
    @discardableResult
    func openRow(current: ThemeID, character: ThemeMascot, atGlobalX x: CGFloat, reduceMotion: Bool, now: Date) -> Bool {
        open(current: current, character: character, globalX: x, reduceMotion: reduceMotion, now: now)
    }

    /// `globalX` nil: no finger (VoiceOver's row), so the start hops as the hover once the wave settles.
    private func open(current: ThemeID, character: ThemeMascot, globalX: CGFloat?, reduceMotion: Bool, now: Date) -> Bool {
        guard row == nil, let layout = rowLayout, let start = Themes.shown.firstIndex(where: { $0.id == current }),
              layout.count == Themes.shown.count else { return false }
        rowStart = now
        rowTicks = RowTicks()
        rowCharacter = character
        rowSticky = false
        row = ThemeRowPicker(start: start, layout: layout, reduceMotion: reduceMotion,
                             fingerX: globalX.map { $0 - layout.panelMinX })
        return true
    }

    func rowOpened(now: Date) { row?.opened(at: rowTime(now)) }

    /// The finger at `p` on screen: the theme to preview when the slot under it changed. Only x picks; y only decides away.
    /// A move inside one slot writes nothing the screen observes: the row is written back only when its state changed.
    func moveRow(to p: CGPoint, now: Date) -> ThemeID? {
        guard var r = row else { return nil }
        let anchored = r.anchored
        let changed = r.move(toX: p.x - r.layout.panelMinX, away: r.layout.away(p), at: rowTime(now))
        if rowTicks.due(crossed: r.crossed, at: rowTime(now)) { onTick?(rowTime(now)) }
        guard changed || r.anchored != anchored else { return nil }
        row = r
        return changed ? Themes.shown[r.hover].id : nil
    }

    /// The lift: the pick is saved; back on the start, the preview ends and nothing is saved.
    func releaseRow(now: Date, switcher: ThemeSwitcher) {
        guard row != nil else { return }
        if let pick = row?.release(at: rowTime(now)) { switcher.commit(Themes.shown[pick].id) } else { switcher.preview(nil) }
    }

    /// The close's motion ended.
    func rowClosed() {
        row = nil
        rowCharacter = nil
        rowSticky = false
    }

    /// The view went away mid-row: no theme saved.
    func cancelRow(switcher: ThemeSwitcher) {
        guard let row else { return }
        if !row.released { switcher.preview(nil) }
        rowClosed()
    }

    /// What the view still does after `touch`: animate a preview, hand a low tap to the composer, or play the tap.
    enum TouchOutcome: Equatable { case none, preview(ThemeID), focusComposer, tap }

    /// One phase of the long press (JumpTouchSession): the hold opens the row under the finger, a move previews the slot
    /// under it, the lift saves. `edgeY`: the panel's top edge on screen (a tap below it is the composer's).
    func touch(_ event: JumpTouchEvent, current: ThemeID, character: ThemeMascot, reduceMotion: Bool, edgeY: CGFloat,
               composerTakesBelow: Bool, switcher: ThemeSwitcher, now: Date) -> TouchOutcome {
        switch event.phase {
        case .began, .moved:
            return moveRow(to: event.location, now: now).map(TouchOutcome.preview) ?? .none
        case .held:
            openRow(current: current, character: character, atGlobalX: event.location.x, reduceMotion: reduceMotion, now: now)
            return .none
        case .ended, .cancelled:
            switch JumpPress.end(event.press, at: event.time, cancelled: event.phase == .cancelled,
                                 below: event.press.origin.y > edgeY, composerTakesBelow: composerTakesBelow) {
            case .focusComposer: return .focusComposer
            case .tap: return .tap
            case .releaseRow: releaseRow(now: now, switcher: switcher)
            case .cancelRow: cancelRow(switcher: switcher)
            case .nothing: break
            }
            return .none
        }
    }

    /// A finger's tap on the character: the reaction and the jump, at the end too. Never open the row here: only the hold
    /// (`touch`'s `.held`) and VoiceOver (`activateForVoiceOver`) open it.
    @discardableResult
    func tapCharacter(current: ThemeID, character: ThemeMascot, reduceMotion: Bool, now: Date,
                      switcher: ThemeSwitcher) -> JumpCharacterTap {
        if stickyRowOpen {
            closeStickyRow(now: now, switcher: switcher)
            return .closedRow
        }
        tap(reduceMotion: reduceMotion, now: now)
        return .jumped
    }

    /// VoiceOver's activation (as Android's TalkBack): at the end it opens the row, sticky, and again closes it; scrolled
    /// up it jumps. VoiceOver has no hold, so this is its way into the row.
    @discardableResult
    func activateForVoiceOver(current: ThemeID, character: ThemeMascot, reduceMotion: Bool, now: Date,
                              switcher: ThemeSwitcher) -> JumpCharacterTap {
        if !stickyRowOpen, !jumpAvailable,
           open(current: current, character: character, globalX: nil, reduceMotion: reduceMotion, now: now) {
            wake(now: now)
            rowSticky = true
            return .openedRow
        }
        return tapCharacter(current: current, character: character, reduceMotion: reduceMotion, now: now, switcher: switcher)
    }

    /// A touch at `p` on screen while VoiceOver's sticky row is up: on a slot it picks that theme, anywhere else it only
    /// closes the row.
    @discardableResult
    func stickyTouch(at p: CGPoint, now: Date, switcher: ThemeSwitcher) -> ThemeRowTouch {
        guard stickyRowOpen, let row else { return .none }
        guard let slot = row.layout.slot(at: p) else {
            closeStickyRow(now: now, switcher: switcher)
            return .closed
        }
        return pickInRow(slot, now: now, switcher: switcher)
    }

    /// Slot `index` picked in VoiceOver's sticky row: applied and saved through the switcher; the start changes nothing.
    @discardableResult
    func pickInRow(_ index: Int, now: Date, switcher: ThemeSwitcher) -> ThemeRowTouch {
        guard stickyRowOpen, var r = row else { return .none }
        let pick = r.pick(index, at: rowTime(now))
        guard r.released else { return .none }
        row = r
        guard let pick else {
            switcher.preview(nil)
            return .closed
        }
        let id = Themes.shown[pick].id
        switcher.commit(id)
        return .picked(id)
    }

    /// The sticky row closes on the start: nothing applied.
    func closeStickyRow(now: Date, switcher: ThemeSwitcher) {
        guard let start = row?.start else { return }
        pickInRow(start, now: now, switcher: switcher)
    }

    /// Every tap reacts and jumps; at the end the transcript's jump lands where it is and resumes the follow. Do not gate
    /// it on `jumpAvailable`: short of the threshold the reader is still up and the tap must bring them down. Reduce
    /// Motion: the jump, no reaction.
    func tap(reduceMotion: Bool, now: Date = Date()) {
        wake(now: now)
        // Reaction first: a far jump then holds the screen while it builds, and the hold must read as the answer.
        if !reduceMotion { reactionStart = now }
        performJump?()
    }

    /// Clears a finished reaction.
    func settle(now: Date) {
        if reactionStart != nil, !isReacting(at: now) { reactionStart = nil }
    }

    func isReacting(at now: Date) -> Bool {
        guard let start = reactionStart else { return false }
        return now.timeIntervalSince(start) < JumpCharacterMotion.reaction
    }

    func beckon(reduceMotion: Bool) -> JumpBeckon { JumpBeckon.of(jumpAvailable: jumpAvailable, reduceMotion: reduceMotion) }

    /// The idle's clock (the bob's t = 0) and the beckon's (its hop's t = 0); each restarts only from rest.
    /// distantPast until the first wake (the view's appear), so that wake always starts the clocks.
    @ObservationIgnored private(set) var motionStart = Date.distantPast
    @ObservationIgnored private(set) var beckonStart = Date.distantPast
    @ObservationIgnored private var lastActivity = Date.distantPast
    @ObservationIgnored private var beckonArmed = false
    /// When everything has come to rest; the view sleeps until then and marks `resting`, which pauses its timeline.
    private(set) var restsAt = Date()
    private(set) var resting = false

    /// The first cycle boundary of a clock started at `start` at or after `restAfter` past the last activity: the bob's
    /// and the beckon's curves sit on their seat with no speed there, so stopping on it never snaps.
    private func restTime(from start: Date) -> Date {
        let due = lastActivity.addingTimeInterval(JumpCharacterMotion.restAfter).timeIntervalSince(start)
        return start.addingTimeInterval(max(0, (due / MascotMotion.period).rounded(.up)) * MascotMotion.period)
    }
    private var bobRestsAt: Date { restTime(from: motionStart) }
    private var beckonRestsAt: Date { restTime(from: beckonStart) }

    /// A touch, a scroll, a reply, or the jump becoming available: the rest moves out. A clock that had come to rest
    /// starts again from its seat; one still moving keeps its phase.
    func wake(now: Date) {
        if now >= bobRestsAt { motionStart = now }
        if jumpAvailable, !beckonArmed || now >= beckonRestsAt { beckonStart = now }
        beckonArmed = jumpAvailable
        lastActivity = now
        // Observable writes only when leaving rest: a scroll wakes on every frame and must not redraw the character.
        if resting {
            resting = false
            restsAt = currentRestTime
        }
    }

    private var currentRestTime: Date { max(bobRestsAt, jumpAvailable ? beckonRestsAt : bobRestsAt) }

    /// The composer's text changed: typing is activity, woken at most once a second (a keystroke is not a frame's work).
    func typed(now: Date) {
        guard now.timeIntervalSince(lastTypedWake) >= 1 else { return }
        lastTypedWake = now
        wake(now: now)
    }
    @ObservationIgnored private var lastTypedWake = Date.distantPast

    /// Called by the view at `restsAt`: at rest when nothing woke it since, else it asks again at the new time.
    func rest(now: Date) {
        let due = currentRestTime
        if now >= due {
            if !resting { resting = true }
        } else if due != restsAt {
            restsAt = due
        }
    }

    /// Whether anything on the character moves at `now`.
    func isMoving(at now: Date, reduceMotion: Bool) -> Bool {
        if isReacting(at: now) { return true }
        guard JumpCharacterMotion.idles(reduceMotion: reduceMotion) else { return false }
        return now < bobRestsAt || (beckon(reduceMotion: reduceMotion) == .moving && now < beckonRestsAt)
    }

    /// The bob on the model's clock; 0 once it has rested.
    func bob(at now: Date, reduceMotion: Bool) -> CGFloat {
        guard now < bobRestsAt else { return 0 }
        return bob(at: now, since: motionStart, reduceMotion: reduceMotion)
    }

    /// The pose on the model's clocks; a rested beckon holds its cycle's start.
    func pose(_ kind: JumpReaction, at now: Date, reduceMotion: Bool) -> JumpPose {
        pose(kind, at: now < beckonRestsAt || isReacting(at: now) ? now : beckonStart, since: beckonStart,
             reduceMotion: reduceMotion)
    }

    /// The pose drawn at `now`: the reaction's while it plays, else the still cue, the beckon's hop (its clock is `since`,
    /// the beckon's start) or rest.
    func pose(_ kind: JumpReaction, at now: Date, since: Date, reduceMotion: Bool) -> JumpPose {
        if let start = reactionStart, isReacting(at: now) {
            return JumpReactions.pose(kind, CGFloat(now.timeIntervalSince(start) / JumpCharacterMotion.reaction))
        }
        switch beckon(reduceMotion: reduceMotion) {
        case .still: return JumpReactions.cue(kind)
        case .moving: return JumpReactions.beckon(kind, JumpCharacterMotion.beckonPhase(at: now.timeIntervalSince(since)))
        case .none: return JumpReactions.rest(kind)
        }
    }

    /// The idle's bob at `now` (its clock is `since`); 0 under Reduce Motion and while a reaction plays.
    func bob(at now: Date, since: Date, reduceMotion: Bool) -> CGFloat {
        guard JumpCharacterMotion.idles(reduceMotion: reduceMotion), !isReacting(at: now) else { return 0 }
        return JumpCharacterMotion.bob(at: now.timeIntervalSince(since))
    }
}
