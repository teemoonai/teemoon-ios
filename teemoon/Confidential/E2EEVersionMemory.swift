//
//  E2EEVersionMemory.swift
//  teemoon
//
//  Which near.ai E2EE version a sealed send uses (docs/E2EE_V3.md, "v4 on the send path").
//

import Foundation

/// v4 for every sealed send. Never add a downgrade to v3 on a server answer: every error answer is unauthenticated.
final class E2EEVersionMemory: Sendable {
    static let shared = E2EEVersionMemory()

    private let pinnedToV3: Bool

    init() { pinnedToV3 = false }
    private init(pinnedToV3: Bool) { self.pinnedToV3 = pinnedToV3 }

    /// TEST SEAM: sends v3. For suites that pin v3's field-level wire.
    static func v3Only() -> E2EEVersionMemory { E2EEVersionMemory(pinnedToV3: true) }

    var version: String { pinnedToV3 ? E2EEV3.version : E2EEV4.version }
}
