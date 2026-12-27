//
//  JumpCharacterTapUITests.swift
//  teemoonUITests
//
//  The jump character's tap through a real touch in the real app: unit tests call the model's tap and passed while a
//  simulated touch on the character left the transcript where it was. Seeded thread, `--uitesting`, simulator only.
//

import XCTest

final class JumpCharacterTapUITests: XCTestCase {
    private static let turns = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// The seeded thread open on its last reply, with the composer and that reply.
    @MainActor
    private func openSeededThread() -> (app: XCUIApplication, transcript: XCUIElement, composer: XCUIElement, lastInView: () -> Bool, last: XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appTheme", "mochi", "-appColorScheme", "light"]
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = String(Self.turns)
        ProductE2E.start(app)

        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded long thread not in the chats list")
        row.tap()
        let transcript = app.transcript
        XCTAssertTrue(transcript.waitForExistence(timeout: 20), "never landed back in the thread")
        let composer = app.composer
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "no chat.composer")

        let window = app.windows.firstMatch.frame
        let last = transcript.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "reply \(Self.turns - 1):")).firstMatch
        // On screen: inside the window and above the composer. A StaticText inside the reply's TextView is never
        // `isHittable`, so the frame is the check.
        let lastInView = { last.exists && last.frame.maxY > window.minY + 60 && last.frame.minY < composer.frame.minY }
        XCTAssertTrue(last.waitForExistence(timeout: 10), "the thread did not open on its last reply")
        XCTAssertTrue(lastInView(), "the thread opened with its last reply off screen (\(last.frame))")
        return (app, transcript, composer, lastInView, last)
    }

    /// Up more than a screen, then a tap on the character: the last reply comes back above the composer.
    @MainActor
    private func scrollUpAndTapJumps(_ s: (app: XCUIApplication, transcript: XCUIElement, composer: XCUIElement, lastInView: () -> Bool, last: XCUIElement)) {
        for _ in 0..<3 { s.transcript.swipeDown(velocity: .slow) }
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        XCTAssertFalse(s.lastInView(), "still at the end after scrolling up (\(s.last.exists ? "\(s.last.frame)" : "gone"))")

        let character = s.app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 5), "no chat.jumpCharacter on the composer")
        let offered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "jump to latest"), object: character)
        XCTAssertEqual(XCTWaiter().wait(for: [offered], timeout: 5), .completed,
                       "the character does not offer the jump (label \"\(character.label)\")")
        XCTAssertTrue(character.isHittable, "the character is not hittable (\(character.frame))")

        tapAndExpectTheLastReply(s, character: character)
    }

    /// A tap on the character: the last reply comes into view and the tap's touch opens no theme row.
    @MainActor
    private func tapAndExpectTheLastReply(_ s: (app: XCUIApplication, transcript: XCUIElement, composer: XCUIElement, lastInView: () -> Bool, last: XCUIElement),
                                          character: XCUIElement) {
        let probe = s.app.descendants(matching: .any)["debug.jumpTouchTrace"].firstMatch
        let before = probe.exists ? probe.label.components(separatedBy: "\n") : []
        character.tap()
        let arrived = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in s.lastInView() }, object: nil)
        let result = XCTWaiter().wait(for: [arrived], timeout: 5)
        if result != .completed { attachFailureState(s.app) }
        XCTAssertEqual(result, .completed,
                       "the character's tap did not bring the last reply into view (\(s.last.exists ? "\(s.last.frame)" : "not in the tree"), composer \(s.composer.frame))")

        // The maintainer, 2026-12-20: a tap opened the theme row and the jump was gone. The row draws no accessibility
        // element, so the app's trace says whether this tap's touch opened it (lines after the tap only).
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        XCTAssertTrue(probe.exists, "no debug.jumpTouchTrace (the UI tests run a Debug build)")
        let after = probe.label.components(separatedBy: "\n")
        let tapLines = before.last.flatMap { last in after.lastIndex(of: last).map { Array(after[($0 + 1)...]) } } ?? after
        let opened = tapLines.contains { $0.contains("openRow → row open") }
        if opened { attachFailureState(s.app) }
        XCTAssertFalse(opened, "the character's tap opened the theme row; see the jump-touch trace attachment")
    }

    /// The element tree and the app's jump-touch trace (DEBUG `--uitesting`: JumpTouchTrace, the recognizer's and the
    /// drag's states, moves, and the hold and orphan timers), kept with the run.
    @MainActor
    private func attachFailureState(_ app: XCUIApplication) {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "element tree"
        tree.lifetime = .keepAlways
        add(tree)
        let probe = app.descendants(matching: .any)["debug.jumpTouchTrace"].firstMatch
        let trace = XCTAttachment(string: probe.exists ? probe.label : "no debug.jumpTouchTrace element (not a DEBUG build?)")
        trace.name = "jump-touch trace"
        trace.lifetime = .keepAlways
        add(trace)
    }

    /// A screen and more up from the end, a tap on mochi brings the last reply back above the composer and opens no row.
    @MainActor
    func testTapOnTheCharacterJumpsToTheLatestMessage() throws {
        scrollUpAndTapJumps(openSeededThread())
    }

    /// 2026-12-20 (matching Android): a little way up, short of the jump's threshold (the character still reads
    /// its theme, not "jump to latest"), a tap brings the last reply back and opens no row. Up to an earlier commit it opened the row.
    @MainActor
    func testTapALittleWayUpBelowTheThresholdJumpsBack() throws {
        let s = openSeededThread()
        let character = s.app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 5), "no chat.jumpCharacter on the composer")
        let endMaxY = s.last.frame.maxY
        // a slow drag of a third of a screen, held at its end so nothing coasts on
        let from = s.transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let window = s.app.windows.firstMatch.frame
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: window.height / 3)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        XCTAssertGreaterThan(s.last.frame.maxY, endMaxY + 100, "the drag did not scroll up (\(s.last.frame))")
        XCTAssertEqual(character.label, "mochi", "the drag went past the jump's threshold; the test needs a shorter one")
        XCTAssertTrue(character.isHittable, "the character is not hittable (\(character.frame))")
        tapAndExpectTheLastReply(s, character: character)
        // back where the thread opened, not only somewhere the reply shows (a long reply shows a third of a screen up)
        let back = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in abs(s.last.frame.maxY - endMaxY) < 4 }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 3), .completed,
                       "the tap did not land the end (last reply's bottom \(s.last.frame.maxY), at the end \(endMaxY))")
    }

    /// The maintainer on a release/1.2.1 build: "Long press doesnt open char row". A hold on mochi opens the row (read from the
    /// app's DEBUG jump-touch trace: the row draws no accessibility element, and a long press's row closes on the lift);
    /// then a tap still jumps. The slide to the first slot is unit-tested through JumpTouchSession
    /// (JumpTouchTests.aHoldThenASlide…): on the iOS 27 simulator XCUITest's press-then-drag did not pick even on
    /// 1.2.1, where the phone's slide works, so the pick here is reported, not gated.
    @MainActor
    func testHoldOnTheCharacterOpensTheRowAndATapStillJumps() throws {
        let s = openSeededThread()
        let character = s.app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 5), "no chat.jumpCharacter on the mochi composer")
        XCTAssertEqual(character.label, "mochi", "at the end the character reads its theme")

        // the hold (0.2 s) well past, then to the text field's left edge at the character's height: inside the panel and
        // in its first seventh (the field sits ~17 pt in from the panel's edge; a slot is ~55 pt)
        let from = character.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = from.withOffset(CGVector(dx: s.composer.frame.minX + 4 - character.frame.midX, dy: 0))
        from.press(forDuration: 0.8, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.5)

        let probe = s.app.descendants(matching: .any)["debug.jumpTouchTrace"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no debug.jumpTouchTrace (the UI tests run a Debug build)")
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "openRow → row open"), object: probe)
        let openResult = XCTWaiter().wait(for: [opened], timeout: 3)
        // kept on a pass too: the next run shows whether the slide's moves reached the app
        attachFailureState(s.app)
        XCTAssertEqual(openResult, .completed, "a 0.8 s hold on mochi did not open the theme row; see the jump-touch trace attachment")

        // Reported, not asserted: XCUITest's press-then-drag does not deliver the slide on the simulator. The pick is
        // gated in JumpTouchTests.aHoldThenASlideThroughTheSessionPicksTheSlot / …CarriedByTheDragPicksTheSlot.
        let themed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "teemoon"), object: character)
        let picked = XCTWaiter().wait(for: [themed], timeout: 3)
        let report = XCTAttachment(string: "slide to the first slot: \(picked == .completed ? "picked teemoon" : "no pick (label \"\(character.label)\")")")
        report.name = "slide pick (not gated)"
        report.lifetime = .keepAlways
        add(report)

        scrollUpAndTapJumps(s)
    }
}
