//
//  FirstRunMotion.swift
//  teemoon
//
//  The first-run moments' timing, Reduce Motion paths, haptic triggers and VoiceOver lines ( polish). Views read
//  these; do not put durations or haptic choices in the views. MOTION-first-run.md lists each moment.
//

import Foundation

enum FirstRunMotion {
    /// The moon settles before the rows arrive.
    static let moonSettle = 0.30
    static let rowStagger = 0.05
    /// One spring's settle, as SwiftUI's .smooth / .snappy default.
    static let spring = 0.35
    /// Nothing runs longer, end to end.
    static let longest = 1.2

    static func rowDelay(index: Int, reduceMotion: Bool) -> Double {
        reduceMotion ? 0 : moonSettle + Double(index) * rowStagger
    }

    static func arrivalEnds(rows: Int) -> Double { rowDelay(index: max(0, rows - 1), reduceMotion: false) + spring }

    enum Insertion: Equatable { case riseAndFade, crossfade }
    static func insertion(reduceMotion: Bool) -> Insertion { reduceMotion ? .crossfade : .riseAndFade }

    static func moonStartScale(reduceMotion: Bool) -> Double { reduceMotion ? 1 : 0.6 }

    enum Haptic: Equatable { case selection, lightImpact, success, error }

    /// Only an answer to a question asked: testing → connected is .success, testing → failed is .error. Nothing else.
    /// `asked`: the user tapped for this probe; the form's own probe while typing settles is silent.
    static func probeHaptic(from old: AddEditProviderModel.ConnState,
                            to new: AddEditProviderModel.ConnState, asked: Bool = true) -> Haptic? {
        guard asked, old == .testing, old != new else { return nil }
        switch new {
        case .connected: return .success
        case .failed: return .error
        case .idle, .testing: return nil
        }
    }

    /// The weights were arriving and are now on the phone (not a cancel, not a switch away).
    static func landed(before: FirstRunCard.Arriving?, after: FirstRunCard.Arriving?, installed: Bool) -> Bool {
        before != nil && after == nil && installed
    }

    static func heldSymbol(sending: Bool) -> String { sending ? "checkmark.circle.fill" : "clock" }

    // VoiceOver: one sentence per result.
    static func announceConnected(address: String, kind: LocalServerKind) -> String {
        switch kind {
        case .ollama: return "connected to ollama at \(address)."
        case .lmStudio: return "connected to lm studio at \(address)."
        case .unknown: return "connected to \(address)."
        }
    }
    static func announceNothingAnswered(address: String) -> String {
        "no reply from \(address). a checklist follows."
    }
    static func announceLanded(name: String) -> String { "\(name) is ready." }
}
