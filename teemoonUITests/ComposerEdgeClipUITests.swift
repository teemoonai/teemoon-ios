//
//  ComposerEdgeClipUITests.swift
//  teemoonUITests
//
//  The composer edge's proof clip (the maintainer 2026-12-04 via review; workspace rule 2026-11-27): a seeded long chat in mochi,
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
            ProductE2E.start(app)
            let chats = app.buttons["list.bullet"].firstMatch
            XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
            chats.tap()
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
            row.tap()
            let composer = app.composer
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
}
