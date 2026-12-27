//
//  TranscriptSignposts.swift
//  teemoon
//
//  Points of Interest for the transcript: an Instruments trace on the phone shows which step moved the content.
//  Local only: os_signpost never leaves the device. Numbers only, never message text.
//

import CoreGraphics
import os

enum TranscriptSignposts {
    static let poster = OSSignposter(subsystem: "ai.teemoon.app", category: .pointsOfInterest)

    static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        poster.beginInterval(name, id: poster.makeSignpostID())
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState, _ a: CGFloat = 0, _ b: CGFloat = 0) {
        guard poster.isEnabled else { return poster.endInterval(name, state) }
        let line = "\(number(a)) \(number(b))"
        poster.endInterval(name, state, "\(line, privacy: .public)")
    }

    /// Four numbers: the layout pass's offset and content height, in and out. A pass whose offset and height move
    /// together is UIKit keeping the content still (a row above re-measured); the offset moving alone is a jump.
    static func end(_ name: StaticString, _ state: OSSignpostIntervalState,
                    offset: (CGFloat, CGFloat), height: (CGFloat, CGFloat)) {
        guard poster.isEnabled else { return poster.endInterval(name, state) }
        let line = "offset \(number(offset.0)) \(number(offset.1)) height \(number(height.0)) \(number(height.1))"
        poster.endInterval(name, state, "\(line, privacy: .public)")
    }

    static func event(_ name: StaticString, _ a: CGFloat = 0, _ b: CGFloat = 0) {
        guard poster.isEnabled else { return }
        let line = "\(number(a)) \(number(b))"
        poster.emitEvent(name, "\(line, privacy: .public)")
    }

    /// The following reader's hand-off anchor, every pass it is live: the reply's top less the fold, what that moved
    /// since the last pass, what UIKit moved the offset by meanwhile, and the offset and end going into the write.
    static func anchor(top: CGFloat, moved: CGFloat, uikit: CGFloat, offset: CGFloat, end: CGFloat) {
        guard poster.isEnabled else { return }
        let line = "top \(number(top)) moved \(number(moved)) uikit \(number(uikit)) offset \(number(offset)) end \(number(end))"
        poster.emitEvent("handoff anchor", "\(line, privacy: .public)")
    }

    /// Whole points as signed text. Never an integer argument: Instruments exported -87 as 18446744073709551529.
    static func number(_ value: CGFloat) -> String {
        value.isFinite ? String(Int(value)) : "nan"
    }
}
