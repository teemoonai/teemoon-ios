//
//  BottomStripStillsUITests.swift
//  teemoonUITests
//
//  The strip under the composer's proof (2026-12-05, "Match" Claude's strip): stills of a chat with links scrolled
//  under the composer, teemoon dark and nap cat light, fake data only (UITEST_SEED_LINK_THREAD: replies with a link every line or two). Stills
//  go to STRIP_SHOT_DIR (set it with the TEST_RUNNER_ prefix); without it the test skips. BottomStripContrastTests
//  measures the strip; these are what a person looks at.
//

import XCTest

final class BottomStripStillsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func log(_ phase: String, _ p: CGPoint) {
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                     Date().timeIntervalSince1970, phase, p.x, p.y))
    }

    private func openLinkChat(theme: String, mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", mode, "-appTheme", theme]
        app.launchEnvironment["UITEST_SEED_LINK_THREAD"] = "1"
        ProductE2E.start(app)
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "links 0")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the link chat is not in the chats list")
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.titleBlock"].firstMatch.waitForExistence(timeout: 10), "no chat.titleBlock")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        return app
    }

    private func drag(_ app: XCUIApplication, from: CGPoint, by dy: CGFloat, velocity: CGFloat, hold: TimeInterval) {
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let to = CGPoint(x: from.x, y: from.y + dy)
        log("down", from)
        origin.withOffset(CGVector(dx: from.x, dy: from.y))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)),
                   withVelocity: XCUIGestureVelocity(rawValue: velocity), thenHoldForDuration: hold)
        log("up", to)
    }

    /// Written as strip-<theme>-<mode>-<n>.png: the chat pulled back from its end so text runs under the composer, then
    /// short held drags (no fling), so the stills step a line's height through the strip.
    private func stills(theme: String, mode: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["STRIP_SHOT_DIR"] else { throw XCTSkip("STRIP_SHOT_DIR not set") }
        executionTimeAllowance = 200
        let app = openLinkChat(theme: theme, mode: mode)
        let window = app.windows.firstMatch.frame
        drag(app, from: CGPoint(x: window.midX - 40, y: window.minY + 250), by: 160, velocity: 120, hold: 0.6)
        for n in 0..<6 {
            if n > 0 { drag(app, from: CGPoint(x: window.midX - 40, y: window.minY + 300), by: 24, velocity: 150, hold: 0.3) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            try XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("strip-\(theme)-\(mode)-\(n).png"))
        }
        app.terminate()
    }

    /// The proof clip (record the simulator while it runs): teemoon dark, one slow held drag down, so lines with links
    /// slide down past the composer into the strip, sharp above it and blurred, washed below. CLIP lines mark the
    /// drag's start and end (epoch seconds) for the edit.
    @MainActor func testTheStripClipTeemoonDark() throws {
        executionTimeAllowance = 200
        let app = openLinkChat(theme: "teemoon", mode: "dark")
        let window = app.windows.firstMatch.frame
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        print("CLIP start epoch \(Date().timeIntervalSince1970)")
        drag(app, from: CGPoint(x: window.midX - 40, y: window.minY + 200), by: 320, velocity: 60, hold: 1.0)
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        print("CLIP end epoch \(Date().timeIntervalSince1970)")
        app.terminate()
    }

    @MainActor func testTheStripStillsTeemoonDark() throws { try stills(theme: "teemoon", mode: "dark") }
    @MainActor func testTheStripStillsNapCatLight() throws { try stills(theme: "napCat", mode: "light") }
}
