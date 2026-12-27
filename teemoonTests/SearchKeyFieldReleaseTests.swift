//
//  SearchKeyFieldReleaseTests.swift
//  teemoonTests
//
//  F-1, the settings key field (2026-12-16; Android 7f5a8a3). With search off and a
//  stored key, tapping into the Brave key field and out again sent the stored key to
//  Brave and switched search on, though the user changed nothing.
//
//  The rule: a release whose trimmed text equals the key the visit already holds does
//  nothing — no Brave check, search unchanged. The held key starts as the stored key
//  and follows each release. An edited key is checked as before.
//
//  For the record: a key Brave could not check earlier is not re-checked by an
//  unchanged release; the user edits the key or uses the switch.
//
//  No network: the checker is a recorder.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Search key field — an unchanged key is left alone")
struct SearchKeyFieldReleaseTests {

    private let stored = "BSAstoredkey1234567890"
    private let other = "BSAotherkey0987654321"

    /// What Brave was asked, in order.
    @MainActor private final class Asked {
        var keys: [String] = []
        var verdict: BraveWebSearchTool.KeyCheck = .valid
        var checker: BraveKeyCheckRun.Checker {
            { [self] key in await self.answer(key) }
        }
        private func answer(_ key: String) -> BraveWebSearchTool.KeyCheck {
            keys.append(key)
            return verdict
        }
    }

    /// The field as `SearchSetupSections` opens it: search off, `storedKey` in the keychain.
    private func field(storedKey: String) -> (run: BraveKeyCheckRun, asked: Asked) {
        let asked = Asked()
        let run = BraveKeyCheckRun(checker: asked.checker)
        run.fieldOpened(storedKey: storedKey)
        return (run, asked)
    }

    @Test func anUnchangedStoredKeyLeavesSearchOffAndAsksNothing() async {
        let (run, asked) = field(storedKey: stored)

        let turnsSearchOn = await run.fieldReleased(stored)

        #expect(asked.keys.isEmpty, "the stored key went to Brave though nobody edited it")
        #expect(!turnsSearchOn, "search the user switched off was switched on by a tap in and out")
        #expect(run.result == nil)
        #expect(!run.checking)
    }

    @Test func anUnchangedKeyWithSpacesAroundItIsUnchanged() async {
        let (run, asked) = field(storedKey: stored)

        let turnsSearchOn = await run.fieldReleased("  \(stored) ")

        #expect(asked.keys.isEmpty)
        #expect(!turnsSearchOn)
    }

    @Test func aKeyChangedDuringTheVisitReAsksOnce() async {
        let (run, asked) = field(storedKey: stored)

        #expect(await run.fieldReleased(other), "an edited key Brave accepts turns search on, as before")
        #expect(asked.keys == [other])

        // Then never: the visit now holds `other`.
        #expect(await run.fieldReleased(other) == false)
        #expect(await run.fieldReleased(" \(other) ") == false)
        #expect(asked.keys == [other], "an unchanged key is not checked again on later releases")
    }

    @Test func aNewlyAddedKeyIsChecked() async {
        let (run, asked) = field(storedKey: "")

        #expect(await run.fieldReleased(stored))
        #expect(asked.keys == [stored])
        #expect(run.result == .valid)
    }

    @Test func aNewlyAddedKeyBraveRejectsLeavesSearchOff() async {
        let (run, asked) = field(storedKey: "")
        asked.verdict = .rejected

        #expect(await run.fieldReleased(stored) == false)
        #expect(asked.keys == [stored])
        #expect(run.result == .rejected)
    }

    @Test func aRemovedKeyAsksNothingAndLeavesSearchAlone() async {
        let (run, asked) = field(storedKey: stored)

        #expect(await run.fieldReleased("") == false)
        #expect(asked.keys.isEmpty)

        // Putting the same key back is a change from "no key".
        #expect(await run.fieldReleased(stored))
        #expect(asked.keys == [stored])
    }

    /// Rows re-appear on scroll and each one runs the section's `onAppear`; by then every
    /// keystroke is already in the keychain, so a second baseline would swallow the edit.
    @Test func onlyTheVisitsFirstOpenSetsTheHeldKey() async {
        let (run, asked) = field(storedKey: stored)
        run.fieldOpened(storedKey: other)

        #expect(await run.fieldReleased(other))
        #expect(asked.keys == [other])
    }

    // MARK: - 1.2.1 delta audit

    /// Spaces alone are no key: nothing goes to Brave, and search is left as it was.
    @Test func aBlankFieldSendsNothing() async {
        let (run, asked) = field(storedKey: stored)

        #expect(await run.fieldReleased("   ") == false)
        #expect(asked.keys.isEmpty, "whitespace was sent to Brave as a key")
        #expect(run.result == nil)
    }

    /// The key Brave is asked about is the trimmed one, the one the keychain keeps.
    @Test func aKeyWithSpacesAroundItIsSentTrimmed() async {
        let (run, asked) = field(storedKey: "")

        #expect(await run.fieldReleased("  \(other) "))
        #expect(asked.keys == [other])
    }

    /// Switched off while Brave was still checking: the pass does not switch it back on.
    @Test func aSwitchOffDuringTheCheckWins() async {
        let run = BraveKeyCheckRun()
        run.fieldOpened(storedKey: "")
        let turnsSearchOn = await run.fieldReleased(other, using: { _ in
            await MainActor.run { run.userSwitched(false, llm: nil) }
            return .valid
        })

        #expect(!turnsSearchOn, "a pass overrode the switch the user turned off")
        #expect(run.result == .valid, "brave's answer is still shown")
    }

    /// A switch-off from before this visit's field opened does not hold back this visit's pass.
    @Test func aSwitchOffBeforeTheVisitOpenedDoesNotCount() async {
        let run = BraveKeyCheckRun(checker: { _ in .valid })
        run.userSwitched(false, llm: nil)
        run.fieldOpened(storedKey: "")

        #expect(await run.fieldReleased(other), "an earlier switch-off held back a pass in a new visit")
    }

    /// Paste, done: the pass lights the chip. The field's own write is not a user flip, so a close that follows
    /// still lights it too, and the visit records no switch-off.
    @Test func pasteThenDoneLightsTheChip() async {
        let llm = ChatGeneration()
        llm.searchKeyCheck = SearchKeyCheck(run: { _ in .valid })
        llm.searchKeyVisit.opened(savedKey: nil)
        let run = BraveKeyCheckRun()
        run.fieldOpened(storedKey: "")
        var enabled = false

        if await run.fieldReleased(other, using: llm.searchKeyChecker) { enabled = true }

        #expect(enabled, "a key Brave accepted did not light the chip")
        #expect(!llm.searchKeyVisit.switchedOff, "the field's write counted as the user switching search")
    }

    /// The user's flip reaches the sheet's visit, which the close reads.
    @Test func aUserFlipReachesTheSheetsVisit() {
        let llm = ChatGeneration()
        let run = BraveKeyCheckRun()
        run.userSwitched(false, llm: llm)
        #expect(llm.searchKeyVisit.switchedOff)
        run.userSwitched(true, llm: llm)
        #expect(!llm.searchKeyVisit.switchedOff)
    }
}
