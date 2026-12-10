//
//  ErrorCardCaptureUITests.swift
//  teemoonUITests
//
//  A capture rig for docs/LATE_CARD_FOLLOW.md's open question: what a failed turn's screen shows (the error card under
//  the prompt), before deciding whether "the reader on the end" is the right check for it. Run with
//  TEST_RUNNER_TEEMOON_CAPTURE=1 and TEST_RUNNER_SHOT_DIR=<dir>.
//

import XCTest

final class ErrorCardCaptureUITests: XCTestCase {

    func testAFailedTurnsScreen() throws {
        try CaptureRig.skipUnlessAsked()
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["SHOT_DIR"], "set TEST_RUNNER_SHOT_DIR")
        let server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        defer { server.stop() }
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<14).map { "Line \($0) of an answer that fills the screen." }.joined(separator: "\n\n")]
        let app = ProductE2E.launchLocal(server: server, extraEnv: ["UITEST_DEVELOPER_MODE": "1"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        ProductE2E.sendAndWait(app, "a long answer, please")
        Thread.sleep(forTimeInterval: 1.0)
        server.statusCode = 500
        ProductE2E.sendAndWait(app, "and this one fails")
        XCTAssertTrue(app.descendants(matching: .any)["chat.error"].firstMatch.waitForExistence(timeout: 10))
        for (i, wait) in [0.3, 1.2, 3.0].enumerated() {
            Thread.sleep(forTimeInterval: wait)
            try XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("failed-turn-\(i).png"))
        }
    }
}
