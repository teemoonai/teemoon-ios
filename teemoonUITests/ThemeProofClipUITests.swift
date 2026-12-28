//
//  ThemeProofClipUITests.swift
//  teemoonUITests
//
//  The appearance grid's proof clip (the maintainer's pick "A", 2026-12-01; workspace rule: every visible change is shown).
//  Set up off the clip: nap cat, one turn sent. The clip: settings → appearance, whose first thing is the theme grid →
//  mochi (the page and the chat above the sheet turn) → teemoon (they turn again), both on the first screen. Fake server and fake data only
//  (`--uitesting` on the simulator, never a phone). Prints a TAPLOG line per tap (epoch seconds, points) and one at the
//  clip's start and end, for the maintainer's notes; the recording runs outside the test.
//

import XCTest

final class ThemeProofClipUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!
    private var logging = false

    override func setUpWithError() throws {
        continueAfterFailure = false
        try CaptureRig.skipUnlessAsked()
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.005)
        server.replies = ["the moon is a waxing crescent tonight."]
    }

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    private func log(_ phase: String) {
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"%@\"}", Date().timeIntervalSince1970, phase))
    }

    private func tap(_ e: XCUIElement, _ what: String) {
        if logging {
            print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"tap\", \"what\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                         Date().timeIntervalSince1970, what, e.frame.midX, e.frame.midY))
        }
        e.tap()
    }

    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func openAppearance(_ app: XCUIApplication) {
        tap(app.buttons["chat.settings"].firstMatch, "settings")
        XCTAssertTrue(app.navigationBars["settings"].waitForExistence(timeout: 5), "settings did not open")
        tap(app.staticTexts["appearance"].firstMatch, "appearance")
        XCTAssertTrue(app.descendants(matching: .any)["appearance.theme"].firstMatch.waitForExistence(timeout: 5), "no theme grid")
    }

    private func pick(_ app: XCUIApplication, _ id: String) {
        let cell = app.buttons["theme.grid.\(id)"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "no \(id) cell")
        // below the half-height sheet's fold: scrolled up first, so the logged tap is where the finger lands
        for _ in 0..<6 where !(cell.isHittable && cell.frame.maxY < app.frame.height - 40) {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            pause(0.3)
        }
        tap(cell, id)
        XCTAssertTrue(cell.isSelected, "\(id) is not selected after the tap")
    }

    private func close(_ app: XCUIApplication) {
        let gear = app.buttons["chat.settings"].firstMatch
        let closeButton = app.buttons["settings.close"]
        // appearance's own back (the chat's bar is on screen above the half-height sheet too)
        let page = app.navigationBars["appearance"]
        if page.exists {
            tap(page.buttons.firstMatch, "back")
            _ = closeButton.waitForExistence(timeout: 3)
            pause(0.6)
        }
        tap(closeButton, "close")
        let deadline = Date().addingTimeInterval(8)
        while !(gear.exists && gear.isHittable) && Date() < deadline { pause(0.2) }
        XCTAssertTrue(gear.exists && gear.isHittable, "the chat did not come back")
    }

    func testGridPicksMochiThenTeemoon() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"]
        app.launchEnvironment = ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model"]
        ProductE2E.start(app)
        XCTAssertTrue(app.buttons["chat.settings"].waitForExistence(timeout: 20), "the chat did not open")
        // set-up, off the clip: nap cat, and one turn sent (the send drops the keyboard)
        openAppearance(app)
        pick(app, "napCat")
        close(app)
        let composer = app.composer
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "no composer")
        composer.tap()
        composer.typeText("what's the moon doing tonight?")
        app.buttons["chat.send"].firstMatch.tap()
        _ = app.buttons["chat.stop"].waitForNonExistence(timeout: 20)
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        pause(1.5)
        // the clip
        logging = true
        log("start")
        pause(0.4)
        openAppearance(app)
        pause(0.8)
        pick(app, "mochi")
        pause(1.0)
        pick(app, "teemoon")
        pause(1.2)
        log("end")
        logging = false
        close(app)
    }

    /// Flings over the theme grid for the dev-only frame recorder (RowFrameLog, scrollframes.json, one session per visit;
    /// its first 2 s are the push). Build with OTHER_SWIFT_FLAGS='$(inherited) -DTEEMOON_FRAME_LOG', in Release for a
    /// number worth reporting; read with `python3 -I tools/row_frame_stats.py scrollframes.json`. Simulator only.
    func testSixFlingsOverTheThemeGrid() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        let started = Date()
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO"])
        let gear = app.buttons["chat.settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 20), "no settings button")
        gear.tap()
        XCTAssertTrue(app.navigationBars["settings"].waitForExistence(timeout: 5), "settings did not open")
        let row = app.staticTexts["appearance"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0..<8 where !row.isHittable { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["appearance.theme"].firstMatch.waitForExistence(timeout: 5), "no theme grid")
        Thread.sleep(forTimeInterval: 2)   // the push and the first render are not the scroll
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("grid-top.png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("GRIDSHOT \(shot.path)")
        let list = app.collectionViews.firstMatch
        for k in 0..<6 {
            if k % 2 == 0 { list.swipeUp(velocity: .fast) } else { list.swipeDown(velocity: .fast) }
            Thread.sleep(forTimeInterval: 2)   // the fling decelerates to rest
        }
        app.navigationBars.buttons.firstMatch.tap()   // leaving the page writes the session
        Thread.sleep(forTimeInterval: 1)
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let fm = FileManager.default
        let written = ((try? fm.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent("Documents/scrollframes.json") }
            .filter { ((try? fm.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date ?? .distantPast) > started }
        guard let file = written.first else { throw XCTSkip("no scrollframes.json: this build has no TEEMOON_FRAME_LOG recorder") }
        print("SCROLLFRAMES \(file.path)")
    }
}
