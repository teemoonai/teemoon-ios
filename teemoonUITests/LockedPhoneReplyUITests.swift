//
//  LockedPhoneReplyUITests.swift
//  teemoonUITests
//
//  A cloud reply that streams for ~75 s, the app sent home 5 s in, back after 60 s (pm 2026-12-09 for marketing's
//  "locked phone" line: does the reply finish, stop, or resume, and is the partial kept?). The simulator cannot lock, so
//  this is the home button; it exercises the same resign-active → BGContinuedProcessingTask path (ReplyBackgroundLease).
//  Prints CLIP locked-phone <phase> <epoch> and LOCKED <result>. Fake server, fake key, simulator only.
//

#if os(iOS)
import XCTest

final class LockedPhoneReplyUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        // 24 blocks of ~26 words at 0.12 s a word: about 75 s of streaming, so ~70 s of it after the app leaves, well past
        // the ~30 s grace task: only continued processing finishes it in the background. The last block is "block 23".
        server = try EmbeddedFakeSSEServer(lines: 24, delay: 0.12)
        server.modelIDs = ["fake-model"]
    }

    override func tearDown() { server?.stop() }

    private func mark(_ phase: String) { print("CLIP locked-phone \(phase) \(Date().timeIntervalSince1970)") }

    func testAReplyLeftForAMinuteFinishes() throws {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appTheme", "teemoon", "-appColorScheme", "light"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "openai"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        mark("begin")
        ProductE2E.typeIntoComposer(app, "write me something long")
        ProductE2E.send(app)
        XCTAssertTrue(app.buttons["chat.stop"].waitForExistence(timeout: 10), "the reply never started")
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        mark("home")
        XCUIDevice.shared.press(.home)
        let left = Date()
        RunLoop.current.run(until: Date().addingTimeInterval(60))
        app.activate()
        mark("back")
        print("LOCKED away \(Int(Date().timeIntervalSince(left)))s")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let stillStreaming = app.buttons["chat.stop"].exists
        let settled = ProductE2E.waitUntilSettled(app, timeout: 60)
        let partial = app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS 'Paragraph 0'")).firstMatch.exists
        let last = app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS 'block 23'")).firstMatch
        for _ in 0..<10 where !last.exists { app.swipeUp(velocity: .slow) }
        let finished = last.exists
        let error = app.descendants(matching: .any)["chat.error"].firstMatch.exists
        let retry = app.descendants(matching: .any)["chat.retry"].firstMatch.exists
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        mark("end")
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("locked-phone-after.png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("LOCKED result streamingOnReturn=\(stillStreaming) settled=\(settled) finished=\(finished) partialKept=\(partial) error=\(error) retry=\(retry) requests=\(server.requestLines.count) shot \(shot.path)")
        XCTAssertTrue(finished, "the reply did not finish after a minute in the background")
        XCTAssertFalse(error, "the reply ended with an error")
    }
}
#endif
