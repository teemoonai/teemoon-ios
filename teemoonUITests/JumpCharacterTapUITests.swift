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

    /// A screen and more up from the end, a tap on mochi brings the last reply back above the composer.
    @MainActor
    func testTapOnTheCharacterJumpsToTheLatestMessage() throws {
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

        let window = app.windows.firstMatch.frame
        let last = transcript.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "reply \(Self.turns - 1):")).firstMatch
        // On screen: inside the window and above the composer. A StaticText inside the reply's TextView is never
        // `isHittable`, so the frame is the check.
        func lastInView() -> Bool {
            last.exists && last.frame.maxY > window.minY + 60 && last.frame.minY < composer.frame.minY
        }
        XCTAssertTrue(last.waitForExistence(timeout: 10), "the thread did not open on its last reply")
        XCTAssertTrue(lastInView(), "the thread opened with its last reply off screen (\(last.frame))")

        // Up more than a screen: the last reply leaves the view and the character offers the jump.
        for _ in 0..<3 { transcript.swipeDown(velocity: .slow) }
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        XCTAssertFalse(lastInView(), "still at the end after scrolling up (\(last.exists ? "\(last.frame)" : "gone"))")

        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 5), "no chat.jumpCharacter on the mochi composer")
        let offered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "jump to latest"), object: character)
        XCTAssertEqual(XCTWaiter().wait(for: [offered], timeout: 5), .completed,
                       "the character does not offer the jump (label \"\(character.label)\")")
        XCTAssertTrue(character.isHittable, "the character is not hittable (\(character.frame))")

        character.tap()
        let arrived = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in lastInView() }, object: nil)
        let result = XCTWaiter().wait(for: [arrived], timeout: 5)
        if result != .completed {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.lifetime = .keepAlways
            add(tree)
        }
        XCTAssertEqual(result, .completed,
                       "the character's tap did not bring the last reply into view (\(last.exists ? "\(last.frame)" : "not in the tree"), composer \(composer.frame))")
    }
}
