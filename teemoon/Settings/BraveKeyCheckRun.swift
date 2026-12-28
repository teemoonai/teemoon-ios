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
    /// Why the field's text is no key for web search (KeyEntry), where the app has words for it: brave was never asked.
    private(set) var refusedLine: String?
    @ObservationIgnored private let checker: Checker
    /// Bumped by every check and edit: a check that is no longer the latest writes nothing.
    @ObservationIgnored private var run = 0

    init(checker: @escaping Checker = { await BraveWebSearchTool.checkKey($0) },
         result: BraveWebSearchTool.KeyCheck? = nil) {
        self.checker = checker
        self.result = result
    }

    /// The field changed: brave's answer, and any check still running, were about the old text.
    /// `text`: the field's, so that the app's own write of the held key into it is no edit.
    func keyEdited(_ text: String? = nil) {
        if let text, text == heldKey, checking || refusedLine != nil { return }
        refusedLine = nil
        run += 1
        checking = false
        result = nil
    }

    /// The text is no key for web search: nothing is asked or saved.
    func refuse(_ why: KeyEntry.Refusal) {
        run += 1
        checking = false
        result = nil
        refusedLine = KeyAddCopy.refused(why, for: .service(.braveSearch))
    }

    /// Brave's answer for `key`, or nil when an edit or a later check overtook it.
    /// `checker` replaces the init's for this call (Settings passes `ChatGeneration.searchKeyChecker`).
    func check(_ key: String, using checker: Checker? = nil) async -> BraveWebSearchTool.KeyCheck? {
        run += 1
        let mine = run
        checking = true
        refusedLine = nil
        let verdict = await (checker ?? self.checker)(key)
        guard mine == run else { return nil }
        checking = false
        result = verdict
        return verdict
    }

    /// The key the field's visit already holds. Only the visit's first call counts: rows re-appear on scroll.
    @ObservationIgnored private var heldKey: String?
    /// The user's last flip of the search switch was to off.
    @ObservationIgnored private var switchedOff = false

    func fieldOpened(storedKey: String) {
        guard heldKey == nil else { return }
        heldKey = storedKey.trimmingCharacters(in: .whitespaces)
        switchedOff = false
    }

    /// The user flipped the search switch (its binding's setter, never a write by the field's pass). The field's
    /// pass and the sheet's close both yield to a switch-off made in this visit.
    func userSwitched(_ on: Bool, llm: ChatGeneration?) {
        switchedOff = !on
        llm?.searchKeyVisit.searchSwitched(on: on)
    }

    /// The field gave up focus. True only when Brave accepted a key this release changed and the user has not
    /// switched search off since; the caller turns search on for nothing else. Never check a key equal to the held
    /// one, nor a blank one: Brave is only ever sent the trimmed key.
    func fieldReleased(_ text: String, using checker: Checker? = nil) async -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != heldKey else { return false }
        heldKey = key
        guard !key.isEmpty else { return false }
        return await check(key, using: checker) == .valid && !switchedOff
    }
}
