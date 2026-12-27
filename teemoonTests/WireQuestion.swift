//
//  WireQuestion.swift
//  teemoonTests
//
//  The app adds a send-time stamp to every user turn on the wire (DisclosurePolicy.sentAt: "\n\n[Sent at 9:41 AM]",
//  or "… UTC]"). A test that checks which question went out compares the question without it; the stamp itself is
//  pinned by the conformance vectors.
//

import Foundation

enum WireQuestion {
    /// A wire user turn's text without its trailing send-time stamp; unchanged when it has none.
    static func text(_ wire: String?) -> String? {
        guard let wire, wire.hasSuffix("]"), let stamp = wire.range(of: "\n\n[Sent at ", options: .backwards)
        else { return wire }
        return String(wire[..<stamp.lowerBound])
    }
}
