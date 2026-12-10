//
//  TitleLongPressUITests.swift
//  teemoonUITests
//
//  A long press on the chat title right after the jump character's glide must open the title's menu (rename), never
//  the trust sheet. Seeded long thread, mochi light, `--uitesting`, simulator only.
//  Written for the smoke tour's one-off (11dbf588, test11_mochi_light: the press, 4 s after the jump tap, opened the trust
//  sheet). 2026-12-05 on teemoon-ci27: 0 of 34 presses failed (13 at the earliest XCUITest allows, about 1.1 s after the
//  tap; 13 with the end held 1 s; 8 at 3 s). The ride is about 0.43 s (JumpPlan.duration + JumpBuildAhead), so the
//  earliest press already falls after it.
//

import XCTest

final class TitleLongPressUITests: XCTestCase {
    private static let turns = 20
    private static let rounds = 5

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 600
    }

    /// The press starts the moment the character is tapped, while the glide runs.
    @MainActor func testLongPressDuringTheJumpOpensTheMenu() throws { try rounds(settle: nil) }

    /// The smoke tour's order: the press starts once the end is on screen and has held still for a second.
    @MainActor func testLongPressJustAfterTheJumpOpensTheMenu() throws { try rounds(settle: 1.0) }

    /// Control: the press starts 3 s after the end came on screen.
    @MainActor func testLongPressLongAfterTheJumpOpensTheMenu() throws { try rounds(settle: 3.0) }

    private func rounds(settle: TimeInterval?) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appTheme", "mochi", "-appColorScheme", "light"]
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = String(Self.turns)
        app.launch()

        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded long thread not in the chats list")
        row.tap()
        let transcript = app.transcript
        XCTAssertTrue(transcript.waitForExistence(timeout: 20), "never landed back in the thread")
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "no chat.composer")
        let titleBlock = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        XCTAssertTrue(titleBlock.waitForExistence(timeout: 10), "no chat.titleBlock")
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        let window = app.windows.firstMatch.frame
        let last = transcript.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "reply \(Self.turns - 1):")).firstMatch
        func atEnd() -> Bool { last.exists && last.frame.maxY > window.minY + 60 && last.frame.minY < composer.frame.minY }

        let rename = app.buttons["rename"].firstMatch
        let trust = app.navigationBars["who can read this?"]
        var outcomes: [String] = []
        for round in 1...Self.rounds {
            for _ in 0..<4 { transcript.swipeDown(velocity: .fast) }
            RunLoop.current.run(until: Date().addingTimeInterval(1.0))
            XCTAssertFalse(atEnd(), "round \(round): still at the end after scrolling up")
            let offered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "jump to latest"), object: character)
            XCTAssertEqual(XCTWaiter().wait(for: [offered], timeout: 5), .completed, "round \(round): the character offers no jump")

            character.tap()
            if let settle {
                let arrived = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in atEnd() }, object: nil)
                XCTAssertEqual(XCTWaiter().wait(for: [arrived], timeout: 5), .completed, "round \(round): the jump did not land")
                RunLoop.current.run(until: Date().addingTimeInterval(settle))
            }
            titleBlock.press(forDuration: 1.0)

            if rename.waitForExistence(timeout: 5) {
                outcomes.append("menu")
                rename.tap()
                let cancel = app.buttons["cancel"].firstMatch
                XCTAssertTrue(cancel.waitForExistence(timeout: 5), "round \(round): rename opened no sheet")
                cancel.tap()
                XCTAssertTrue(app.textFields["rename.field"].waitForNonExistence(timeout: 5), "round \(round): rename sheet stayed")
            } else if trust.exists {
                outcomes.append("SHEET")
                let close = app.buttons["attestation.close"].firstMatch
                XCTAssertTrue(close.waitForExistence(timeout: 3), "round \(round): the trust sheet has no close")
                close.tap()
                XCTAssertTrue(trust.waitForNonExistence(timeout: 5), "round \(round): the trust sheet stayed")
            } else {
                outcomes.append("nothing")
            }
            XCTAssertTrue(atEnd() || XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in atEnd() }, object: nil)], timeout: 5) == .completed,
                          "round \(round): the jump never landed")
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        print("TITLE LONGPRESS settle=\(settle.map { "\($0)" } ?? "none"): \(outcomes.joined(separator: " "))")
        XCTAssertEqual(outcomes.filter { $0 != "menu" }.count, 0,
                       "a long press on the title after the jump did not open the menu: \(outcomes)")
    }
}
