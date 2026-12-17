//
//  ThemeRowPicker.swift
//  teemoon
//
//  The theme row a long press on the jump character opens (the maintainer 2026-12-03, "row", via pm), or a tap at the end of the
//  chat, sticky (backlog #13, variant A, pm 2026-12-12). Every number is the picked
//  mock's (pm/evidence/1.2.0-ui/row-picker/row-picker-v3.html). Plain data and pure motion; ThemeRowView draws it.
//

import CoreGraphics
import Foundation

/// A CSS cubic-bezier easing; control points may overshoot (y outside 0...1).
struct CubicCurve: Equatable, Sendable {
    let x1: Double, y1: Double, x2: Double, y2: Double

    static let linear = CubicCurve(x1: 0, y1: 0, x2: 1, y2: 1)
    static let easeOut = CubicCurve(x1: 0, y1: 0, x2: 0.58, y2: 1)
    static let easeInOut = CubicCurve(x1: 0.42, y1: 0, x2: 0.58, y2: 1)

    func callAsFunction(_ p: Double) -> Double {
        guard p > 0 else { return 0 }
        guard p < 1 else { return 1 }
        var lo = 0.0, hi = 1.0, t = p
        for _ in 0..<40 {
            let x = Self.bezier(t, x1, x2)
            if abs(x - p) < 1e-7 { break }
            if x < p { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        return Self.bezier(t, y1, y2)
    }

    private static func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }
}

/// One value moving `from` → `to` over `duration` from `start` (seconds on the row's clock), plus `peak` at its middle.
/// Before `start` it holds `from`, after its end `to`.
struct Tween: Equatable, Sendable {
    var from: CGFloat
    var to: CGFloat
    var start: TimeInterval
    var duration: TimeInterval
    var curve: CubicCurve
    var peak: CGFloat = 0

    var end: TimeInterval { start + duration }

    func value(at t: TimeInterval) -> CGFloat {
        let p: Double = t <= start ? 0 : t >= end ? 1 : curve((t - start) / duration)
        return from + (to - from) * CGFloat(p) + peak * CGFloat(1 - abs(2 * p - 1))
    }
}

/// A value as tweens one after another; a new `go` starts from wherever the value is then.
struct Track: Equatable, Sendable {
    private(set) var tweens: [Tween]

    init(_ value: CGFloat) { tweens = [Tween(from: value, to: value, start: 0, duration: 0, curve: .linear)] }

    func value(at t: TimeInterval) -> CGFloat {
        (tweens.last { $0.start <= t } ?? tweens[0]).value(at: t)
    }

    var end: TimeInterval { tweens.map(\.end).max() ?? 0 }

    /// From the value at `at`, to `to`, after `delay`.
    mutating func go(to: CGFloat, at: TimeInterval, duration: TimeInterval, curve: CubicCurve, delay: TimeInterval = 0, peak: CGFloat = 0) {
        tweens = [Tween(from: value(at: at), to: to, start: at + delay, duration: duration, curve: curve, peak: peak)]
    }

    /// After the last tween ends.
    mutating func then(to: CGFloat, duration: TimeInterval, curve: CubicCurve, peak: CGFloat = 0) {
        let last = tweens[tweens.count - 1]
        tweens.append(Tween(from: last.to, to: to, start: last.end, duration: duration, curve: curve, peak: peak))
    }

    mutating func set(_ value: CGFloat, at: TimeInterval) {
        tweens = [Tween(from: value, to: value, start: at, duration: 0, curve: .linear)]
    }
}

/// The body's squash and stretch, about its foot: keyframes (offset, scaleX, scaleY, degrees), linear between them under
/// one easing over the whole play.
enum RowSquish: Equatable, Sendable {
    case pop, land, crouch, wiggle, duck

    var keyframes: [(at: Double, sx: CGFloat, sy: CGFloat, deg: CGFloat)] {
        switch self {
        case .pop: [(0, 1, 1, 0), (0.35, 0.82, 1.2, 0), (0.7, 1.18, 0.84, 0), (0.85, 0.96, 1.04, 0), (1, 1, 1, 0)]
        case .land: [(0, 1, 1, 0), (0.4, 1.16, 0.86, 0), (0.75, 0.97, 1.03, 0), (1, 1, 1, 0)]
        case .crouch: [(0, 1, 1, 0), (0.6, 1.14, 0.82, 0), (1, 1, 1, 0)]
        case .wiggle: [(0, 1.3, 1.3, 0), (0.25, 1.24, 1.36, -9), (0.5, 1.36, 1.24, 8), (0.75, 1.3, 1.3, -4), (1, 1.3, 1.3, 0)]
        case .duck: [(0, 1, 1, 0), (1, 1.12, 0.86, 0)]
        }
    }

    var duration: TimeInterval {
        switch self {
        case .wiggle: 0.42
        case .crouch: 0.2
        case .duck: 0.12
        case .pop, .land: 0.38
        }
    }

    var curve: CubicCurve { self == .duck ? .linear : .easeOut }
    /// The hover's wiggle keeps its 1.3 when it ends; the others snap back to 1.
    var holds: Bool { self == .wiggle }

    func pose(_ p: Double) -> (sx: CGFloat, sy: CGFloat, deg: CGFloat) {
        let k = keyframes, e = curve(min(max(p, 0), 1))
        guard let j = k.firstIndex(where: { $0.at >= e }), j > 0 else { return (k[0].sx, k[0].sy, k[0].deg) }
        let a = k[j - 1], b = k[j], f = CGFloat((e - a.at) / (b.at - a.at))
        return (a.sx + (b.sx - a.sx) * f, a.sy + (b.sy - a.sy) * f, a.deg + (b.deg - a.deg) * f)
    }
}

/// Where the row sits, in the composer panel's space: x across the panel, y down from its top edge (a character's foot).
struct ThemeRowLayout: Equatable, Sendable {
    /// The panel's width and its left edge on screen, and the screen's width (the label stays inside it).
    var width: CGFloat
    var panelMinX: CGFloat
    var screenWidth: CGFloat
    /// Each shown theme's character, and its size at home on the composer now (MascotPlacement.shown).
    var characters: [ThemeMascot]
    var homeSizes: [CGFloat]
    /// The panel's top edge on screen.
    var panelMinY: CGFloat = 0

    /// How far above the row's top the finger may go before it is away (pm 2026-12-06, iMessage's tapback row).
    static let awayAbove: CGFloat = 60
    /// A finger at `p` on screen is away: more than `awayAbove` over the row, or off the panel's sides. Any height below
    /// the row, down to the screen's bottom, follows x.
    func away(_ p: CGPoint) -> Bool {
        p.y < panelMinY - size - Self.awayAbove || p.x < panelMinX || p.x > panelMinX + width
    }

    /// How far under the panel's edge a touch still lands on the row (a finger aimed at a character's foot).
    static let slotBelow: CGFloat = 8
    /// The top of the row's touch band on screen: over a hovered character (hopped, scaled about its foot).
    private var slotTop: CGFloat { panelMinY - size * ThemeRowMotion.hoverScale - ThemeRowMotion.hop }

    /// Slot `i`'s touch band on screen; VoiceOver's frame for its theme.
    func slotFrame(_ i: Int) -> CGRect {
        CGRect(x: panelMinX + step * CGFloat(i), y: slotTop, width: step, height: panelMinY + Self.slotBelow - slotTop)
    }

    /// The slot a touch at `p` on screen lands on in the open row, or nil (outside the row).
    func slot(at p: CGPoint) -> Int? {
        guard p.x >= panelMinX, p.x <= panelMinX + width, p.y >= slotTop, p.y <= panelMinY + Self.slotBelow else { return nil }
        return nearest(p.x - panelMinX)
    }

    var count: Int { characters.count }
    var step: CGFloat { width / CGFloat(max(count, 1)) }
    /// Every character's size in the row: the mock's 44, smaller only when a slot is narrower.
    var size: CGFloat { min(Self.rowSize, step) }
    static let rowSize: CGFloat = 44

    /// Slot `i`'s centre: equal slots across the panel.
    func x(_ i: Int) -> CGFloat { step * (CGFloat(i) + 0.5) }

    func nearest(_ x: CGFloat) -> Int { min(max(Int((x / step).rounded(.down)), 0), count - 1) }

    /// The foot at rest in the row: its own seat depth (the share of its drawing it hides behind the panel).
    func rest(_ i: Int) -> CGFloat { JumpCharacterGeometry.sink(size, characters[i]) }
    /// Behind the panel, its top 6 pt under the edge.
    var hidden: CGFloat { size + 6 }
    /// At home, the jump character's centre and foot at `homeSizes[i]`.
    func homeX(_ i: Int) -> CGFloat { width - MascotPlacement.end - JumpCharacterGeometry.target(homeSizes[i]) / 2 }
    func homeFoot(_ i: Int) -> CGFloat { JumpCharacterGeometry.sink(homeSizes[i], characters[i]) }

    static let labelMargin: CGFloat = 6
    /// The label's left edge (panel space) over slot `i`: centred, kept `labelMargin` inside the screen.
    func labelX(_ i: Int, labelWidth: CGFloat) -> CGFloat {
        let centred = panelMinX + x(i) - labelWidth / 2
        return min(max(centred, Self.labelMargin), screenWidth - labelWidth - Self.labelMargin) - panelMinX
    }
    /// The label's bottom: 14 pt over the hovered character's top (hopped 16, scaled 1.3 about its foot).
    func labelBottom(_ i: Int) -> CGFloat { rest(i) - ThemeRowMotion.hop - size * ThemeRowMotion.hoverScale - 14 }
}

/// The row's haptic ticks: one per character crossed, never closer than `minGap`.
struct RowTicks {
    /// ~50 a second: closer ticks blur into a buzz on the Taptic Engine.
    static let minGap: TimeInterval = 0.02
    /// Crossings owed beyond this, or older than `owedFor`, are dropped: a tick must never trail the finger.
    static let backlog = 2
    static let owedFor: TimeInterval = 0.05
    private var seen = 0, pending = 0, last = -TimeInterval.infinity, crossedAt = -TimeInterval.infinity

    /// `crossed` is the row's running count; true when a tick plays now.
    mutating func due(crossed: Int, at t: TimeInterval) -> Bool {
        if crossed > seen { crossedAt = t } else if t - crossedAt > Self.owedFor { pending = 0 }
        pending = min(pending + max(0, crossed - seen), Self.backlog)
        seen = crossed
        guard pending > 0, t - last >= Self.minGap - 1e-9 else { return false }
        pending -= 1
        last = t
        return true
    }
}

/// The mock's timings (seconds) and distances (points).
enum ThemeRowMotion {
    static let hold: TimeInterval = 0.2
    /// the maintainer 2026-12-06 ("It takes a long time to see the row"): the whole row is up ~0.5 s after touch-down.
    static let openStagger: TimeInterval = 0.02
    static let closeStagger: TimeInterval = 0.035
    static let crouch: TimeInterval = 0.06
    static let rise: TimeInterval = 0.3
    static let riseCurve = CubicCurve(x1: 0.2, y1: 1.7, x2: 0.45, y2: 1)
    static let toSlot: TimeInterval = 0.38
    static let toSlotCurve = CubicCurve(x1: 0.3, y1: 1.4, x2: 0.5, y2: 1)
    /// The wave's length after the crouch: the start's hover hop waits for it. The finger is the row's from the hold.
    static let settle: TimeInterval = rise + openStagger * 6
    static let hop: CGFloat = 16
    static let hoverScale: CGFloat = 1.3
    static let hopUp: TimeInterval = 0.26
    static let settleBack: TimeInterval = 0.32
    static let hopCurve = CubicCurve(x1: 0.3, y1: 1.5, x2: 0.5, y2: 1)
    static let lean: TimeInterval = 0.22
    static let leanCurve = CubicCurve(x1: 0.3, y1: 1.6, x2: 0.5, y2: 1)
    static let leanLift: CGFloat = -3
    static let labelPop: TimeInterval = 0.26
    static let labelFade: TimeInterval = 0.15
    static let themeFade: TimeInterval = 0.2
    static let duckDelay: TimeInterval = 0.09
    static let duck: TimeInterval = 0.26
    static let duckCurve = CubicCurve(x1: 0.5, y1: 0, x2: 0.9, y2: 0.5)
    static let up = CubicCurve(x1: 0.2, y1: 0.8, x2: 0.4, y2: 1)
    static let down = CubicCurve(x1: 0.6, y1: 0, x2: 0.9, y2: 0.6)
    /// The pick's double hop: up 26 (200 ms), down (180), up 18 (170), down (160); then the hop home, 34 high (420).
    static let doubleHop: [(dy: CGFloat, duration: TimeInterval)] = [(-26, 0.2), (0, 0.18), (-18, 0.17), (0, 0.16)]
    static let homeHop: CGFloat = -34
    static let homeTrip: TimeInterval = 0.42
    static let fadeIn: TimeInterval = 0.2
    static let fadeOut: TimeInterval = 0.18
    static let bob: CGFloat = -3
    static func bobPeriod(_ i: Int) -> TimeInterval { 1.8 + Double(i) * 0.09 }
    static func bobPhase(_ i: Int) -> TimeInterval { Double(i) * 0.23 }
    static let sparkles = ["✦", "♥", "✦", "✧", "♥"]
    static let sparkle: TimeInterval = 0.62

    /// The open's wave spreads out from the current character; the close's from the pick.
    static func openDelay(_ i: Int, from start: Int) -> TimeInterval { Double(abs(i - start)) * openStagger }
    static func closeDelay(_ i: Int, from pick: Int) -> TimeInterval { Double(abs(i - pick)) * closeStagger }

    /// The neighbours lean in toward the hovered one: 10° next to it, 4° one further, the rest upright.
    static func lean(_ i: Int, hover: Int) -> CGFloat {
        let d = i - hover
        switch abs(d) {
        case 1: return d > 0 ? -10 : 10
        case 2: return d > 0 ? -4 : 4
        default: return 0
        }
    }

    /// The bob at `t` seconds into the open row: up 3 pt and back, each character out of step.
    static func bob(_ i: Int, at t: TimeInterval) -> CGFloat {
        let period = bobPeriod(i), local = (max(0, t) + bobPhase(i)).truncatingRemainder(dividingBy: period) / period
        return bob * CGFloat(1 - abs(2 * CubicCurve.easeInOut(local) - 1))
    }
}

/// A character in the row as drawn at an instant (panel space): its centre x, its foot, its size and the body's pose.
struct RowPose: Equatable, Sendable {
    var x: CGFloat
    var foot: CGFloat
    var size: CGFloat
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var rotation: CGFloat = 0
    var opacity: CGFloat = 1
}

/// One long press's row: opening, open (the finger picks), closing; the motion of each character on its own clock
/// (seconds since the long press). The release keeps the pick, or nothing when the finger is back on the start.
struct ThemeRowPicker: Sendable {
    enum Phase: Equatable, Sendable { case opening, open, closing(pick: Int) }

    let start: Int
    let layout: ThemeRowLayout
    let reduceMotion: Bool
    private(set) var phase: Phase = .opening
    private(set) var hover: Int
    /// Counts slot changes: the view's selection haptic fires on each.
    private(set) var slotChanges = 0
    /// Characters the hover has passed over, a skip counting each one.
    private(set) var crossed = 0
    private(set) var released = false
    /// The finger's x when the row took it; the start keeps the hover until the finger leaves it by `JumpPress.slop`.
    private var anchorX: CGFloat?
    var anchored: Bool { anchorX != nil }
    private var lastX: CGFloat?
    private(set) var openedAt: TimeInterval = 0
    private(set) var closedAt: TimeInterval?
    private(set) var labelShown: (index: Int, at: TimeInterval)?
    private(set) var sparklesAt: TimeInterval?

    private var x: [Track], foot: [Track], size: [Track], opacity: [Track], lean: [Track], lift: [Track]
    private var squish: [(kind: RowSquish, at: TimeInterval)?]

    /// Opens on `start` at t = 0, the finger at panel x `fingerX`: it crouches, then the others rise in a wave from it and
    /// it moves to its slot.
    init(start: Int, layout: ThemeRowLayout, reduceMotion: Bool, fingerX: CGFloat? = nil) {
        self.start = start
        lastX = fingerX
        self.layout = layout
        self.reduceMotion = reduceMotion
        hover = start
        anchorX = fingerX
        let n = layout.count
        x = (0..<n).map { Track($0 == start ? layout.homeX($0) : layout.x($0)) }
        foot = (0..<n).map { Track($0 == start ? layout.homeFoot($0) : layout.hidden) }
        size = (0..<n).map { Track($0 == start ? layout.homeSizes[$0] : layout.size) }
        opacity = (0..<n).map { Track($0 == start ? 1 : 0) }
        lean = Array(repeating: Track(0), count: n)
        lift = Array(repeating: Track(0), count: n)
        squish = Array(repeating: nil, count: n)
        if reduceMotion {
            for i in 0..<n {
                x[i].set(layout.x(i), at: 0); foot[i].set(layout.rest(i), at: 0); size[i].set(layout.size, at: 0)
                opacity[i].set(0, at: 0)
                opacity[i].go(to: 1, at: 0, duration: ThemeRowMotion.fadeIn, curve: .linear)
            }
            return
        }
        let t0 = ThemeRowMotion.crouch
        squish[start] = (.crouch, 0)
        for i in 0..<n {
            if i == start {
                x[i].go(to: layout.x(i), at: t0, duration: ThemeRowMotion.toSlot, curve: ThemeRowMotion.toSlotCurve)
                foot[i].go(to: layout.rest(i), at: t0, duration: ThemeRowMotion.toSlot, curve: ThemeRowMotion.toSlotCurve)
                size[i].go(to: layout.size, at: t0, duration: ThemeRowMotion.toSlot, curve: ThemeRowMotion.toSlotCurve)
            } else {
                let delay = ThemeRowMotion.openDelay(i, from: start)
                opacity[i].go(to: 1, at: 0, duration: 0, curve: .linear, delay: t0)
                foot[i].go(to: layout.rest(i), at: t0, duration: ThemeRowMotion.rise, curve: ThemeRowMotion.riseCurve, delay: delay)
                squish[i] = (.pop, t0 + delay)
            }
        }
    }

    /// When the wave has settled and the start hops as the hover (none under Reduce Motion). The finger picks before it.
    var opensAt: TimeInterval { (reduceMotion ? 0 : ThemeRowMotion.crouch) + ThemeRowMotion.settle }

    /// The wave settled: the start hops as the hover, unless the finger already left it.
    mutating func opened(at t: TimeInterval) {
        guard phase == .opening else { return }
        phase = .open
        openedAt = t
        if anchorX == nil { anchorX = lastX }
        if hover == start { setHover(start, at: t) }
    }

    private var closing: Bool { if case .closing = phase { return true } else { return false } }

    /// The finger at panel x `fingerX`; true when the slot under it changed (one haptic, one live theme).
    mutating func move(toX fingerX: CGFloat, away: Bool = false, at t: TimeInterval) -> Bool {
        lastX = fingerX
        // the finger is the row's from the hold: the crouch and the wave play while it picks (pm 2026-12-06)
        guard !closing else { return false }
        // away: the start shows, so the lift keeps the theme
        if away {
            guard hover != start else { return false }
            crossed += abs(hover - start)
            setHover(start, at: t)
            slotChanges += 1
            return true
        }
        guard let anchor = anchorX else { anchorX = fingerX; return false }
        if hover == start, abs(fingerX - anchor) <= JumpPress.slop { return false }
        let n = layout.nearest(fingerX)
        guard n != hover else { return false }
        crossed += abs(n - hover)
        setHover(n, at: t)
        slotChanges += 1
        return true
    }

    /// The finger lifts: the index to save, or nil when it is back on the start (nothing changes).
    mutating func release(at t: TimeInterval) -> Int? {
        guard !released else { return nil }
        released = true
        if !closing { close(at: t) }
        return hover == start ? nil : hover
    }

    /// A tap on slot `n` in a row a tap opened: it becomes the hover and the row closes on it, as a lift there would.
    /// The index to save, or nil when it is the start (or the row already took its pick).
    mutating func pick(_ n: Int, at t: TimeInterval) -> Int? {
        guard !released, !closing, (0..<layout.count).contains(n) else { return nil }
        if n != hover {
            crossed += abs(n - hover)
            setHover(n, at: t)
            slotChanges += 1
        }
        return release(at: t)
    }

    /// When the close has ended and the row can go.
    var closesAt: TimeInterval? {
        guard closedAt != nil else { return nil }
        let tracks = (0..<layout.count).map { max(x[$0].end, foot[$0].end, size[$0].end, opacity[$0].end) }.max() ?? 0
        return max(tracks, (landings.last ?? 0) + RowSquish.land.duration)
    }

    private mutating func setHover(_ n: Int, at t: TimeInterval) {
        let old = hover
        hover = n
        labelShown = (n, t)
        guard !reduceMotion else { return }
        for i in 0..<layout.count {
            if i == n {
                foot[i].go(to: layout.rest(i) - ThemeRowMotion.hop, at: t, duration: ThemeRowMotion.hopUp, curve: ThemeRowMotion.hopCurve)
                squish[i] = (.wiggle, t)
                continue
            }
            if i == old, old != n {
                foot[i].go(to: layout.rest(i), at: t, duration: ThemeRowMotion.settleBack, curve: ThemeRowMotion.hopCurve)
                squish[i] = (.land, t)
                lean[i].set(0, at: t); lift[i].set(0, at: t)
            }
            let angle = ThemeRowMotion.lean(i, hover: n)
            lean[i].go(to: angle, at: t, duration: ThemeRowMotion.lean, curve: ThemeRowMotion.leanCurve)
            lift[i].go(to: angle == 0 ? 0 : ThemeRowMotion.leanLift, at: t, duration: ThemeRowMotion.lean, curve: ThemeRowMotion.leanCurve)
        }
    }

    /// The others duck back in a wave out from the pick; the pick double-hops, sparkles, and hops home.
    private mutating func close(at t: TimeInterval) {
        let pick = hover
        phase = .closing(pick: pick)
        closedAt = t
        for i in 0..<layout.count { lean[i].set(0, at: t); lift[i].set(0, at: t); squish[i] = nil }
        for i in 0..<layout.count where i != pick {
            if reduceMotion {
                opacity[i].go(to: 0, at: t, duration: ThemeRowMotion.fadeOut, curve: .linear)
                continue
            }
            let delay = ThemeRowMotion.closeDelay(i, from: pick)
            squish[i] = (.duck, t + delay)
            foot[i].go(to: layout.hidden, at: t, duration: ThemeRowMotion.duck, curve: ThemeRowMotion.duckCurve,
                        delay: delay + ThemeRowMotion.duckDelay)
            opacity[i].set(1, at: t)
            opacity[i].go(to: 0, at: foot[i].end, duration: 0, curve: .linear)
        }
        if reduceMotion {
            x[pick].set(layout.homeX(pick), at: t); foot[pick].set(layout.homeFoot(pick), at: t)
            size[pick].set(layout.homeSizes[pick], at: t)
            return
        }
        let rest = layout.rest(pick)
        let hops = ThemeRowMotion.doubleHop
        foot[pick].go(to: rest + hops[0].dy, at: t, duration: hops[0].duration, curve: ThemeRowMotion.up)
        for (k, h) in hops.enumerated().dropFirst() {
            foot[pick].then(to: rest + h.dy, duration: h.duration, curve: k % 2 == 0 ? ThemeRowMotion.up : ThemeRowMotion.down)
        }
        let firstLand = t + hops[0].duration + hops[1].duration
        sparklesAt = firstLand
        landings = [firstLand, foot[pick].end]
        let home = layout.homeX(pick)
        if abs(home - layout.x(pick)) > 4 {
            let leave = foot[pick].end
            x[pick].go(to: home, at: leave, duration: ThemeRowMotion.homeTrip, curve: .easeInOut)
            foot[pick].then(to: layout.homeFoot(pick), duration: ThemeRowMotion.homeTrip, curve: .easeInOut, peak: ThemeRowMotion.homeHop)
            size[pick].go(to: layout.homeSizes[pick], at: leave, duration: ThemeRowMotion.homeTrip, curve: .easeInOut)
            landings.append(foot[pick].end)
        }
    }

    /// The pick's landings during the close (each plays `land`).
    private(set) var landings: [TimeInterval] = []

    /// Character `i` at `t`.
    func pose(_ i: Int, at t: TimeInterval) -> RowPose {
        var p = RowPose(x: x[i].value(at: t), foot: foot[i].value(at: t), size: size[i].value(at: t),
                        opacity: opacity[i].value(at: t))
        guard !reduceMotion else { return p }
        if phase == .open { p.foot += ThemeRowMotion.bob(i, at: t - openedAt) }
        p.rotation = lean[i].value(at: t)
        p.foot += lift[i].value(at: t)
        // the pick's earlier landings, then the last play the track holds
        if case .closing(let pick) = phase, i == pick,
           let landing = landings.last(where: { $0 <= t && t < $0 + RowSquish.land.duration }) {
            let s = RowSquish.land.pose((t - landing) / RowSquish.land.duration)
            p.scaleX = s.sx; p.scaleY = s.sy
            return p
        }
        if let s = squish[i], t >= s.at {
            let q = (t - s.at) / s.kind.duration
            if q < 1 || s.kind.holds {
                let b = s.kind.pose(q)
                p.scaleX = b.sx; p.scaleY = b.sy
                if s.kind == .wiggle { p.rotation = b.deg }
            }
        }
        return p
    }

    /// The label's opacity and scale at `t` (pops in over 260 ms, fades in 150 ms on the close).
    func label(at t: TimeInterval) -> (index: Int, opacity: CGFloat, scale: CGFloat)? {
        guard let shown = labelShown else { return nil }
        let p = (t - shown.at) / ThemeRowMotion.labelPop
        var opacity: CGFloat, scale: CGFloat
        if p < 0 { return nil }
        let e = CGFloat(CubicCurve.easeOut(min(p, 1)))
        if e < 0.6 { opacity = e / 0.6; scale = 0.6 + (1.08 - 0.6) * e / 0.6 } else { opacity = 1; scale = 1.08 - 0.08 * (e - 0.6) / 0.4 }
        if reduceMotion { scale = 1 }
        if let closed = closedAt, t >= closed { opacity *= max(0, 1 - CGFloat((t - closed) / ThemeRowMotion.labelFade)) }
        return opacity > 0 ? (shown.index, opacity, scale) : nil
    }

    /// The sparkles at `t`: each glyph's offset from the pick's top centre, scale and opacity.
    func sparkles(at t: TimeInterval) -> [(glyph: String, dx: CGFloat, dy: CGFloat, scale: CGFloat, opacity: CGFloat)] {
        guard let at = sparklesAt, t >= at, t < at + ThemeRowMotion.sparkle else { return [] }
        let e = CGFloat(CubicCurve.easeOut((t - at) / ThemeRowMotion.sparkle))
        return ThemeRowMotion.sparkles.enumerated().map { k, glyph in
            let a = (-150 + Double(k) * 75) * .pi / 180, r = 34 + Double(k % 2) * 10
            let dx = CGFloat(cos(a) * r), dy = CGFloat(sin(a) * r) - 10
            if e < 0.6 { let f = e / 0.6; return (glyph, dx * f, dy * f, 0.3 + 0.8 * f, 1) }
            let f = (e - 0.6) / 0.4
            return (glyph, dx, dy - 8 * f, 1.1 - 0.3 * f, 1 - f)
        }
    }
}
