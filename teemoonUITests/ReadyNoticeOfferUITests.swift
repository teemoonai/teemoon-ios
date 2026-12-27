//
//  ReadyNoticeOfferUITests.swift
//  teemoonUITests
//
//  A short reply that finishes while the app is home: on return, its chat offers the heads-up in one line; "not now"
//  takes it away without the system prompt. Needs the app's notification permission undecided: run it on a fresh
//  install (`xcrun simctl uninstall <device> ai.teemoon.app` first). This test never taps "allow", so it never decides
//  the permission itself. No app-side hook pins it. Fake server, fake key, simulator only.
//

#if os(iOS)
import XCTest

final class ReadyNoticeOfferUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        // About 8 s of streaming: it is still running when the app leaves, and done well inside the ~30 s grace task.
        server = try EmbeddedFakeSSEServer(lines: 3, delay: 0.1)
        server.modelIDs = ["fake-model"]
    }

    override func tearDown() { server?.stop() }

    private func launch() -> XCUIApplication {
        ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO",
                                      "-readyNoticeOfferAnswered", "NO", "-readyNoticeTurnedOff", "NO"],
                          environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                        "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                        "UITEST_SEED_LOCAL_KIND": "openai"])
    }

    /// Sends, goes home while the reply streams, comes back once it has finished; returns the offer element.
    private func replyFinishesWhileAway(_ app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        let offer = app.descendants(matching: .any)["chat.readyNoticeOffer"].firstMatch
        ProductE2E.typeIntoComposer(app, "write me a few lines")
        ProductE2E.send(app)
        XCTAssertTrue(app.buttons["chat.stop"].waitForExistence(timeout: 10), "the reply never started")
        XCTAssertFalse(offer.exists, "the offer showed before the user left")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(20))
        app.activate()
        return offer
    }

    func testAReplyThatFinishedWhileAwayOffersTheHeadsUpAndNotNowDismissesIt() throws {
        let app = launch()
        let offer = replyFinishesWhileAway(app)
        XCTAssertTrue(offer.waitForExistence(timeout: 10),
                      "no offer after a reply finished while away (or the simulator already decided notifications for "
                      + "the app: uninstall it and re-run)")
        XCTAssertTrue(app.buttons["chat.readyNoticeOffer.allow"].exists)
        app.buttons["chat.readyNoticeOffer.notNow"].tap()
        XCTAssertTrue(offer.waitForNonExistence(timeout: 5), "\"not now\" left the offer up")
        // "not now" raises nothing: no system alert sits over the app.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 2), "a system prompt appeared")
    }

    /// Proof stills, not a gate: the offer and Settings → chats at the sheet's default height, light and dark. Runs only
    /// with TEEMOON_CAPTURE=1; writes PNGs to TEEMOON_CAPTURE_OUT (else the temp dir) and attaches them to the result.
    func testCaptureOfferAndSettingsStills() throws {
        try CaptureRig.skipUnlessAsked()
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: env["TEEMOON_CAPTURE_OUT"] ?? env["TEST_RUNNER_TEEMOON_CAPTURE_OUT"]
                      ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func still(_ name: String) throws {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let shot = XCUIScreen.main.screenshot()
            try shot.pngRepresentation.write(to: out.appendingPathComponent("\(name).png"))
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        defer { XCUIDevice.shared.appearance = .light }
        for (appearance, suffix) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            let app = launch()
            let offer = replyFinishesWhileAway(app)
            XCTAssertTrue(offer.waitForExistence(timeout: 10), "no offer (is the app's notification permission undecided?)")
            try still("offer-\(suffix)")
            app.buttons["chat.readyNoticeOffer.notNow"].tap()
            app.buttons["chat.settings"].firstMatch.tap()
            // In the settings list, not the chat toolbar's "chats" button behind the sheet.
            let chats = app.collectionViews.buttons["chats"].firstMatch
            XCTAssertTrue(chats.waitForExistence(timeout: 5))
            chats.tap()
            XCTAssertTrue(app.switches["chats.readyNotice"].waitForExistence(timeout: 5))
            try still("settings-\(suffix)")
            app.terminate()
        }
    }
}
#endif
