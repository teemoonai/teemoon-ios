//
//  KeyDetectionTimeline.swift
//  teemoon
//
//  The key-detection moment's timing (docs/design/65-onboarding-ios/MOTION.md): redacted paste, one sweep, keys fly
//  to their rows, list. Never longer than 1.2 s, never blocking: the rows exist from the first frame.
//  Reduce Motion: the redacted paste crossfades straight into the list, with no sweep and no ticks.
//

import Foundation

struct KeyDetectionTimeline: Equatable {
    enum Phase: Equatable { case redacted, sweeping, flying, list }

    static let sweepDuration = 0.5
    static let flyDuration = 0.35
    static let maxStagger = 0.06
    static let maxTotal = 1.2
    /// Reduce Motion: how long the redacted paste holds before the crossfade.
    static let reducedHold = 0.25

    let found: Int
    let lines: Int

    static func phases(reduceMotion: Bool) -> [Phase] {
        reduceMotion ? [.redacted, .list] : [.redacted, .sweeping, .flying, .list]
    }

    /// Rows arrive in paste order, 60 ms apart, tighter when there are many so the whole stays under 1.2 s.
    var stagger: Double {
        guard found > 1 else { return Self.maxStagger }
        let room = Self.maxTotal - Self.sweepDuration - Self.flyDuration
        return min(Self.maxStagger, room / Double(found - 1))
    }

    /// When the sweep reaches pasted line `line`.
    func sweepDelay(_ line: Int) -> Double {
        guard lines > 1 else { return 0 }
        return Self.sweepDuration * Double(line) / Double(lines - 1)
    }

    /// When found row `row` starts its flight.
    func flyDelay(_ row: Int) -> Double { Self.sweepDuration + stagger * Double(max(0, row)) }

    var total: Double { flyDelay(max(0, found - 1)) + Self.flyDuration }

    /// One light tick per found key as the sweep passes it; none without the sweep.
    static func lightTicks(found: Int, reduceMotion: Bool) -> Int { reduceMotion ? 0 : found }
}
