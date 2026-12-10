//
//  ComposerEdgeClipUITests.swift
//  teemoonUITests
//
//  The composer edge's proof clip (the maintainer 2026-12-04 via pm; workspace rule pm 2026-11-27): a seeded long chat in mochi,
//  dragged slowly so its text passes under the composer into the margin below it, light then dark. The CLIP lines mark
//  where each drag starts, so the edit keeps only the app in front. Seeded thread, `--uitesting`, fake
//  data only, the simulator only. Prints a TAPLOG line per finger point (epoch seconds, points) for feature_video.py.
//

import XCTest

final class ComposerEdgeClipUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func log(_ phase: String, _ p: CGPoint) {
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                     Date().timeIntervalSince1970, phase, p.x, p.y))
    }

    @MainActor
    func testTheChatPassesUnderTheComposerLightThenDark() throws {
        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--uitesting", "-appColorScheme", mode, "-appTheme", "mochi"]
            app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = "12"   // long: it opens at the end, text above the composer
            app.launch()
            let chats = app.buttons["list.bullet"].firstMatch
            XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
            chats.tap()
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
            row.tap()
            let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 10), "no chat.composer")
            RunLoop.current.run(until: Date().addingTimeInterval(1.2))
            print("CLIP mode \(mode) epoch \(Date().timeIntervalSince1970)")
            // a slow drag down: the text above the composer slides down past its edge and under it
            let window = app.windows.firstMatch.frame
            let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            let from = CGPoint(x: window.midX - 40, y: composer.frame.minY - 360)
            let to = CGPoint(x: from.x, y: composer.frame.minY - 60)
            log("down", from)
            origin.withOffset(CGVector(dx: from.x, dy: from.y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)),
                       withVelocity: XCUIGestureVelocity(rawValue: 90), thenHoldForDuration: 0.6)
            log("up", to)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            log("end", to)
            app.terminate()
        }
    }

    /// The top edge's clip and crops (the maintainer 2026-12-04 via pm on 5e9a5e76: "the top looks hazy"): the same seeded chat,
    /// a still of the open chat (written as top-<mode>.png to TOP_SHOT_DIR when set), then a slow drag down so text comes
    /// out from under the title bar and a still where it stops (top-<mode>-dragged.png), light then dark.
    @MainActor
    func testTheChatPassesUnderTheTitleBarLightThenDark() throws {
        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--uitesting", "-appColorScheme", mode, "-appTheme", "mochi"]
            app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = "12"
            app.launch()
            let chats = app.buttons["list.bullet"].firstMatch
            XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
            chats.tap()
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
            row.tap()
            let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 10), "no chat.composer")
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            if let dir = ProcessInfo.processInfo.environment["TOP_SHOT_DIR"] {
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("top-\(mode).png"))
            }
            print("CLIP mode \(mode) epoch \(Date().timeIntervalSince1970)")
            let window = app.windows.firstMatch.frame
            let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            let from = CGPoint(x: window.midX - 40, y: window.minY + 180)
            let to = CGPoint(x: from.x, y: from.y + 300)
            log("down", from)
            origin.withOffset(CGVector(dx: from.x, dy: from.y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)),
                       withVelocity: XCUIGestureVelocity(rawValue: 90), thenHoldForDuration: 0.6)
            log("up", to)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            log("end", to)
            if let dir = ProcessInfo.processInfo.environment["TOP_SHOT_DIR"] {
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("top-\(mode)-dragged.png"))
            }
            app.terminate()
        }
    }

    /// The title pill's clip (pm 2026-12-04): the same seeded chat in teemoon light, a slow drag down so the chat passes
    /// under the pill and the bar, then a tap on the pill opens the trust sheet. TAPLOG lines as above.
    @MainActor
    func testTheChatPassesUnderTheTitlePillThenThePillOpens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light", "-appTheme", "teemoon"]
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = "12"
        app.launch()
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
        row.tap()
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "no chat.titleBlock")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        print("CLIP pill epoch \(Date().timeIntervalSince1970)")
        let window = app.windows.firstMatch.frame
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let from = CGPoint(x: window.midX - 40, y: window.minY + 200)
        let to = CGPoint(x: from.x, y: from.y + 220)
        log("down", from)
        origin.withOffset(CGVector(dx: from.x, dy: from.y))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)),
                   withVelocity: XCUIGestureVelocity(rawValue: 70), thenHoldForDuration: 0.4)
        log("up", to)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let tap = CGPoint(x: title.frame.minX + title.frame.width * 0.12, y: title.frame.midY)
        log("tap", tap)
        origin.withOffset(CGVector(dx: tap.x, dy: tap.y)).tap()
        XCTAssertTrue(app.navigationBars["who can read this?"].waitForExistence(timeout: 5), "a tap on the title pill opened no trust sheet")
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        log("end", tap)
        app.terminate()
    }
}
