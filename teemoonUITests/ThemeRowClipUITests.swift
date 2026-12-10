//
//  ThemeRowClipUITests.swift
//  teemoonUITests
//
//  The theme row's proof clip (workspace rule, pm 2026-11-27): a real long press on the jump character, a slide across
//  three slots and the lift, in the real app on the simulator. Seeded thread, `--uitesting`, fake data only. Prints a
//  TAPLOG line per finger point (epoch seconds, points) so the recording can be cut and the finger drawn.
//

import XCTest

final class ThemeRowClipUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func log(_ phase: String, _ p: CGPoint) {
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                     Date().timeIntervalSince1970, phase, p.x, p.y))
    }

    /// Hold the character, slide left across three slots to pond (slow sloth when pond is the start), lift; it is saved.
    /// No `-appTheme` argument: the argument domain would mask the saved theme the lift writes.
    @MainActor
    func testLongPressSlideAndLiftPicksATheme() throws { try holdSlideLift { c, _ in c.minY + c.height * 0.3 } }

    /// A thumb's hold lands low, just under the composer's edge, and slides sideways at that height (pm 2026-12-06).
    @MainActor
    func testLowHoldSlideAndLiftPicksATheme() throws { try holdSlideLift { _, composer in composer.minY + 6 } }

    /// The row-feel clip (pm 2026-12-06): a short hold, then one slide from the character's end of the row across all
    /// seven to teemoon, filmed from touch-down so a quarter-speed cut shows the row taking the finger at the hold.
    @MainActor
    func testShortHoldSlidesAcrossAllSeven() throws {
        try holdSlideLift(hold: 0.3, speed: 280, target: { _ in 0 }) { c, _ in c.minY + c.height * 0.3 }
    }

    @MainActor
    private func holdSlideLift(hold: TimeInterval = 1.4, speed: CGFloat = 60, target pick: ((String) -> Int)? = nil,
                               at height: (_ character: CGRect, _ composer: CGRect) -> CGFloat) throws {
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
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 10), "no chat.jumpCharacter on the mochi composer")
        let names = ["teemoon", "mochi", "nap cat", "pond", "slow sloth", "axolotl", "shiba"]
        let startName = character.label
        XCTAssertTrue(names.contains(startName), "unexpected start \"\(startName)\"")
        let target = pick?(startName) ?? (startName == "pond" ? 4 : 3)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        // The panel is 16 in from each side; seven equal slots across it (ThemeRowLayout).
        let window = app.windows.firstMatch.frame
        let slot = (window.width - 32) / 7
        let frame = character.frame
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "no chat.composer")
        let from = CGPoint(x: frame.midX, y: height(frame, composer.frame))
        let to = CGPoint(x: 16 + slot * (CGFloat(target) + 0.5), y: from.y)
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let press = origin.withOffset(CGVector(dx: from.x, dy: from.y))
        let lift = origin.withOffset(CGVector(dx: to.x, dy: to.y))
        log("down", from)
        // the finger's path as the clip draws it: held, then a point every 0.2 s along the slide
        let slide = (from.x - to.x) / speed
        DispatchQueue.global().async {
            let t0 = Date().timeIntervalSince1970
            Thread.sleep(forTimeInterval: hold)
            var k = 0.0
            while k <= slide + 0.001 {
                let x = from.x - CGFloat(k) * speed
                print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"move\", \"x\": %.1f, \"y\": %.1f}", t0 + hold + k, x, from.y))
                k += slide > 1.5 ? 0.2 : 0.05
            }
        }
        press.press(forDuration: hold, thenDragTo: lift, withVelocity: XCUIGestureVelocity(rawValue: speed), thenHoldForDuration: 0.6)
        log("up", to)

        // the close plays, then the character at home is pond's
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", names[target]), object: character)
        XCTAssertEqual(XCTWaiter().wait(for: [saved], timeout: 5), .completed,
                       "the lift did not save \(names[target]) (\"\(character.label)\")")
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        log("end", to)
    }
}
