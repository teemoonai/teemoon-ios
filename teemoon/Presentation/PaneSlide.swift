//
//  PaneSlide.swift
//  teemoon
//
//  The moment the list or where slides in or out beside the chat. The chat's text wraps anew at another width, and SwiftUI
//  moved each line from its old place to its new one, so the lines ran through each other (filmed 2026-12-27). While a
//  pane slides the transcript is laid out at its width at once, without animation; the panes still slide. Wide layout only:
//  nothing on the phone begins one.
//

import SwiftUI

enum PaneSlide {
    /// The slide, the split view's own animation and the settle after them.
    static let length: TimeInterval = 0.9
    /// Read while SwiftUI draws, which need not be on the main thread: a plain number, never an actor's.
    nonisolated(unsafe) private static var until: TimeInterval = 0

    /// Call before the state that moves a pane changes.
    static func begin(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) { until = now + length }
    static func isOn(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool { now < until }
}

/// On what wraps with the chat's width: no animation of its own, or handed down, while a pane slides.
struct StillWhilePanesSlide: ViewModifier {
    func body(content: Content) -> some View {
        content.transaction { change in
            if PaneSlide.isOn() { change.animation = nil }
        }
    }
}
