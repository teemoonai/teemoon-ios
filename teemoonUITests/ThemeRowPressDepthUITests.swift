//
//  ThemeRowPressDepthUITests.swift
//  teemoonUITests
//
//  The theme row follows the finger's x only, at any height from the row down (pm 2026-12-06, the maintainer: "if i long press
//  i have to also shift up to see the selections bounce"). Each test holds the character at one height and slides
//  sideways at that same height, never up; the lift must save the theme under the finger. Seeded thread, `--uitesting`.
//

import XCTest

final class ThemeRowPressDepthUITests: XCTestCase {
    private let names = ["teemoon", "mochi", "nap cat", "pond", "slow sloth", "axolotl", "shiba"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Control: the upper third of the character, as the proof clip presses.
    @MainActor func testSlideFromTheCharactersUpperThird() throws { try slide { c, _ in c.minY + c.height * 0.3 } }

    /// The lowest drawn strip of the character, just above the composer's top edge.
    @MainActor func testSlideFromJustAboveTheComposerEdge() throws { try slide { _, composer in composer.minY - 3 } }

    /// A thumb's press lands low: just below the composer's top edge, under the character's feet.
    @MainActor func testSlideFromJustBelowTheComposerEdge() throws { try slide { _, composer in composer.minY + 6 } }

    /// The character's touch reaches below the panel's edge; a short tap there is still the composer's, and the send
    /// button stays clear of that touch.
    @MainActor func testATapJustBelowTheEdgeStillFocusesTheComposer() throws {
        let app = openSeededChat()
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        let startName = character.label
        let c = character.frame, edge = composer.frame.minY
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: c.midX, dy: edge + 6)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        app.typeText("x")   // fails when the tap did not focus the composer
        XCTAssertEqual(character.label, startName, "a tap below the edge changed the theme")
        let send = app.buttons["chat.send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), "no chat.send after typing")
        print("ROWDEPTH send \(send.frame), character \(character.frame), edge \(edge)")
        XCTAssertFalse(send.frame.intersects(character.frame), "chat.send \(send.frame) sits under the character's touch \(character.frame)")
        XCTAssertTrue(send.isHittable, "chat.send is not hittable")
    }

    @MainActor
    private func openSeededChat() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"]
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = "2"
        app.launch()
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch.waitForExistence(timeout: 10), "no chat.jumpCharacter")
        XCTAssertTrue(app.descendants(matching: .any)["chat.composer"].firstMatch.waitForExistence(timeout: 10), "no chat.composer")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        return app
    }

    @MainActor
    private func slide(at height: (_ character: CGRect, _ composer: CGRect) -> CGFloat) throws {
        let app = openSeededChat()
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        let startName = character.label
        XCTAssertTrue(names.contains(startName), "unexpected start \"\(startName)\"")
        let target = startName == "pond" ? 4 : 3

        // seven equal slots across the panel, 16 in from each side (ThemeRowLayout)
        let window = app.windows.firstMatch.frame
        let slot = (window.width - 32) / 7
        let c = character.frame
        let from = CGPoint(x: c.midX, y: height(c, composer.frame))
        let to = CGPoint(x: 16 + slot * (CGFloat(target) + 0.5), y: from.y)
        print("ROWDEPTH press at y \(from.y) (character \(c), composer top \(composer.frame.minY)) → x \(to.x)")
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: from.x, dy: from.y))
            .press(forDuration: 1.4, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)),
                   withVelocity: XCUIGestureVelocity(rawValue: 60), thenHoldForDuration: 0.6)

        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", names[target]), object: character)
        XCTAssertEqual(XCTWaiter().wait(for: [saved], timeout: 5), .completed,
                       "held at y \(from.y) and slid sideways to \(names[target]) at the same height; the lift saved \"\(character.label)\"")
    }
}
