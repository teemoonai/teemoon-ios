//
//  BraveKeyCheckRun.swift
//  teemoon
//
//  The brave key check behind the search settings field: what brave said, and
//  whether a check is running.
//

import Foundation
import Observation

@MainActor
@Observable
final class BraveKeyCheckRun {
    typealias Checker = @Sendable (String) async -> BraveWebSearchTool.KeyCheck

    private(set) var result: BraveWebSearchTool.KeyCheck?
    private(set) var checking = false
    @ObservationIgnored private let checker: Checker
    /// Bumped by every check and edit: a check that is no longer the latest writes nothing.
    @ObservationIgnored private var run = 0

    init(checker: @escaping Checker = { await BraveWebSearchTool.checkKey($0) },
         result: BraveWebSearchTool.KeyCheck? = nil) {
        self.checker = checker
        self.result = result
    }

    /// The field changed: brave's answer, and any check still running, were about the old text.
    func keyEdited() {
        run += 1
        checking = false
        result = nil
    }

    /// Brave's answer for `key`, or nil when an edit or a later check overtook it.
    /// `checker` replaces the init's for this call (Settings passes `ChatGeneration.searchKeyChecker`).
    func check(_ key: String, using checker: Checker? = nil) async -> BraveWebSearchTool.KeyCheck? {
        run += 1
        let mine = run
        checking = true
        let verdict = await (checker ?? self.checker)(key)
        guard mine == run else { return nil }
        checking = false
        result = verdict
        return verdict
    }

    /// The key the field's visit already holds. Only the visit's first call counts: rows re-appear on scroll.
    @ObservationIgnored private var heldKey: String?

    func fieldOpened(storedKey: String) {
        guard heldKey == nil else { return }
        heldKey = storedKey.trimmingCharacters(in: .whitespaces)
    }

    /// The field gave up focus. True only when Brave accepted a key this release changed; the caller turns
    /// search on for nothing else. Never check a key equal to the held one: search switched off stays off.
    func fieldReleased(_ text: String, using checker: Checker? = nil) async -> Bool {
        let key = text.trimmingCharacters(in: .whitespaces)
        guard key != heldKey else { return false }
        heldKey = key
        guard !text.isEmpty else { return false }
        return await check(text, using: checker) == .valid
    }
}
