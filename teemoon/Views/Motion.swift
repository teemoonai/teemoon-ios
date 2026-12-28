//
//  Motion.swift
//  teemoon
//
//  The unthemed size cues (the maintainer's feature notes §3). Fades, swaps, springs and arrivals are a theme's:
//  `\.themeMotion` (Settings/ThemeMotion.swift). Sheets, pushes, alerts and the keyboard stay the system's.
//

import SwiftUI

enum Motion {
    /// A size cue (point-here, settle, a chip arriving) that Reduce Motion holds at full size.
    static func scale(_ value: CGFloat, reduceMotion: Bool) -> CGFloat { reduceMotion ? 1 : value }

    /// A page scrolling itself to a row. Reduce Motion: it jumps.
    static func scroll(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .default }

    /// Point-here, settle, a deep-link flash: once; Reduce Motion: none (the colour change says it).
    static func attention(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeOut(duration: 0.35) }
}
