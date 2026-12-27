//
//  KeyTrustLine.swift
//  teemoon
//
//  The key field's footer: where the secret is kept and where it goes. Checked against Keychain.swift; the
//  item is AfterFirstUnlock, nothing else writes it. Do not add "never leaves this device": a device backup can restore it.
//

import Foundation

enum KeyTrustLine {
    /// "stored in the iOS keychain. sent only to openrouter.ai."; no destination while no host can be named.
    static func text(host: String?) -> String {
        let stored = "stored in the iOS keychain."
        guard let host = host?.lowercased(), !host.isEmpty else { return stored }
        return "\(stored) sent only to \(host)."
    }
}
