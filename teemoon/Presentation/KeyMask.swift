//
//  KeyMask.swift
//  teemoon
//
//  How a key is drawn before anyone taps to show it: enough to recognise it by, never enough to use it.
//

import Foundation

enum KeyMask {
    static let shortest = 16

    /// "…c81a", to tell two keys apart in a sentence; nothing of a key too short to hide the middle of.
    static func ending(_ key: String) -> String { key.count >= shortest ? "…\(key.suffix(4))" : "•••" }

    /// "sk-9f2…c81a": the first six characters and the last four, for a key long enough that those ten are well under
    /// half of it. A shorter one shows its last four only; one too short to hide the middle of shows nothing.
    static func text(_ key: String) -> String {
        guard key.count >= shortest else { return String(repeating: "•", count: min(key.count, 12)) }
        guard key.count >= 24 else { return "••••••…\(key.suffix(4))" }
        return "\(key.prefix(6))…\(key.suffix(4))"
    }
}
