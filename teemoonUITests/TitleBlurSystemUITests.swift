//
//  TitleBlurSystemUITests.swift
//  teemoonUITests
//
//  The top edge's proof (2026-12-05, the maintainer: "Why cant the blur look like claude?"; workspace rule review
//  2026-11-27): the system's soft scroll-edge effect under the title pills, filmed and stilled on the simulator with
//  fake data only. Prints a TAPLOG line per finger point (epoch seconds, points) for feature_video.py and CLIP lines
//  where each take starts. Stills go to TOP_SHOT_DIR (set it with the TEST_RUNNER_ prefix); without it, they skip.
//

import XCTest

final class TitleBlurSystemUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func log(_ phase: String, _ p: CGPoint) {
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                     Date().timeIntervalSince1970, phase, p.x, p.y))
    }

    private func openSeededChat(theme: String, mode: String, endpoint: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", mode, "-appTheme", theme]
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = "12"
        if let endpoint {
            app.launchEnvironment["UITEST_SEED_LOCAL_ENDPOINT"] = endpoint
            app.launchEnvironment["UITEST_SEED_LOCAL_MODEL"] = "fake-model"
        }
        ProductE2E.start(app)
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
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

    private func shot(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["TOP_SHOT_DIR"] else { return }
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// The title pill's clip (2026-12-04): teemoon light, a slow drag down so the chat passes out from under the pill
    /// and the bar, then a tap on the pill opens the trust sheet.
    @MainActor
    func testTheChatPassesUnderTheTitlePillThenThePillOpens() throws {
        let app = openSeededChat(theme: "teemoon", mode: "light")
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        print("CLIP pill epoch \(Date().timeIntervalSince1970)")
        let window = app.windows.firstMatch.frame
        drag(app, from: CGPoint(x: window.midX - 40, y: window.minY + 200), by: 220, velocity: 70, hold: 0.4)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let tap = CGPoint(x: title.frame.minX + title.frame.width * 0.12, y: title.frame.midY)
        log("tap", tap)
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: tap.x, dy: tap.y)).tap()
        XCTAssertTrue(app.navigationBars["who can read this?"].waitForExistence(timeout: 5), "a tap on the title pill opened no trust sheet")
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        log("end", tap)
        app.terminate()
    }

    /// Stills of the top: nap cat light and teemoon dark, after each of a few short held drags (no fling), so one of them
    /// has a long line just under the pills. Written as top-<theme>-<mode>-<n>.png.
    @MainActor
    func testTheTopStills() throws {
        guard ProcessInfo.processInfo.environment["TOP_SHOT_DIR"] != nil else { throw XCTSkip("TOP_SHOT_DIR not set") }
        for (theme, mode) in [("napCat", "light"), ("teemoon", "dark")] {
            let app = openSeededChat(theme: theme, mode: mode)
            let window = app.windows.firstMatch.frame
            for n in 0..<8 {
                if n > 0 { drag(app, from: CGPoint(x: window.midX - 40, y: window.minY + 300), by: 19, velocity: 40, hold: 0.5) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                try shot("top-\(theme)-\(mode)-\(n).png")
            }
            app.terminate()
        }
    }

    /// A reply streaming under the pills (tools/fake_sse_server.py at TEEMOON_FAKE_SSE): nap cat light, stills while the
    /// follow holds the end and the reply's earlier lines pass under the bar. No query while it streams.
    @MainActor
    func testAStreamingReplyUnderThePills() throws {
        guard let endpoint = ProcessInfo.processInfo.environment["TEEMOON_FAKE_SSE"] else {
            throw XCTSkip("set TEEMOON_FAKE_SSE to the fake SSE server's base URL")
        }
        let app = openSeededChat(theme: "napCat", mode: "light", endpoint: endpoint)
        let composer = app.composer
        XCTAssertTrue(composer.waitForExistence(timeout: 20), "no composer")
        composer.tap()
        composer.typeText("go")
        app.buttons["chat.send"].tap()
        print("CLIP stream epoch \(Date().timeIntervalSince1970)")
        for n in 0..<4 {
            Thread.sleep(forTimeInterval: n == 0 ? 10 : 4)   // phase B: the reply outgrows the screen and passes under the bar
            try shot("stream-napCat-light-\(n).png")
        }
        XCTAssertTrue(app.buttons["chat.stop"].exists, "the reply had finished before the last still: slow the server down")
        app.terminate()
    }
}
