//
//  FailedTurnRetryUITests.swift
//  teemoonUITests
//
//  protects: a failed turn's one retry works in the real app (the maintainer, 2026-12-25: "If we ask to retry then we need to have a way
//  for user to retry"): a photo without text that got "busy" goes again with its photo, leaves one question, and two taps send once.
//  A stand-in server on this machine answers; nothing leaves it.
//

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import XCTest

final class FailedTurnRetryUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard #available(iOS 27.0, *) else { throw XCTSkip("image paste needs iOS 27") }
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.02)
        server.replies = ["A small harbour in the evening: three boats, calm water and a warm orange sky."]
        server.titleReply = "harbour photo"
    }

    override func tearDown() {
        server?.stop()
        server = nil
    }

    /// A drawn picture, never a real photo.
    private static let picture: Data = {
        let size = CGSize(width: 1200, height: 900), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { ctx in
            let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [UIColor.systemIndigo.cgColor, UIColor.systemOrange.cgColor] as CFArray, locations: nil)!
            ctx.cgContext.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 560), options: [])
            UIColor.systemYellow.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 820, y: 380, width: 150, height: 150))
            UIColor(red: 0.1, green: 0.25, blue: 0.4, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 540, width: 1200, height: 360))
            for (x, y) in [(180.0, 600.0), (520, 660), (860, 620)] {
                let boat = UIBezierPath()
                boat.move(to: CGPoint(x: x, y: y)); boat.addLine(to: CGPoint(x: x + 200, y: y))
                boat.addLine(to: CGPoint(x: x + 160, y: y + 55)); boat.addLine(to: CGPoint(x: x + 40, y: y + 55)); boat.close()
                UIColor.white.setFill(); boat.fill()
                ctx.fill(CGRect(x: x + 95, y: y - 150, width: 8, height: 150))
            }
        }
    }()

    private func launch(_ arguments: [String] = [], name: String = "near.ai", environment: [String: String] = [:]) -> XCUIApplication {
        ProductE2E.launch(arguments: ["--uitesting"] + arguments, environment: [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model", "UITEST_SEED_LOCAL_NAME": name,
            "UITEST_SEED_LOCAL_SEES_IMAGES": "1", "UITEST_RESET_LOCAL_MODELS": "1",
        ].merging(environment) { $1 })
    }

    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func paste(_ app: XCUIApplication) {
        UIPasteboard.general.setItems([[UTType.jpeg.identifier: Self.picture]])
        let field = ProductE2E.composer(app)
        XCTAssertTrue(field.waitForExistence(timeout: 20), "no composer")
        field.tap(); field.press(forDuration: 1.2)
        let item = any(app, "Paste")
        XCTAssertTrue(item.waitForExistence(timeout: 6), "no Paste")
        item.tap()
        XCTAssertTrue(any(app, "chat.pendingImage").waitForExistence(timeout: 10), "the picture was not attached")
    }

    /// Requests that carry a question; a title request is not one.
    private var asked: [String] { server.requestBodies.filter { !$0.contains("Write a title for this chat") && $0.contains("image_url") } }

    private static func pictures(_ body: String) -> [String] {
        body.components(separatedBy: "base64,").dropFirst().map { String($0.prefix { $0 != "\"" }) }
    }

    func testAPhotoWithoutTextThatGotBusyGoesAgainOnceWithItsPhoto() {
        server.statusCode = 503
        let app = launch()
        paste(app)
        ProductE2E.send(app)
        XCTAssertTrue(any(app, "chat.error").waitForExistence(timeout: 15), "no error card")
        let retries = app.buttons.matching(identifier: "chat.retry")
        XCTAssertTrue(retries.firstMatch.waitForExistence(timeout: 5), "a photo without text has no retry")
        XCTAssertEqual(retries.count, 1)
        XCTAssertFalse(app.buttons["chat.replyRetry"].exists, "a second retry beside the card's")
        XCTAssertGreaterThanOrEqual(retries.firstMatch.frame.height, 44)
        let before = asked.count
        server.statusCode = 200
        server.headerDelay = 1.5   // the second tap lands while the first is under way
        retries.firstMatch.doubleTap()
        XCTAssertTrue(ProductE2E.elementContaining(app, "three boats").waitForExistence(timeout: 20), "the retry got no answer")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(asked.count, before + 1, "two taps sent more than once")
        XCTAssertEqual(Self.pictures(asked[before]), Self.pictures(asked[0]), "the retry left the photo out or changed it")
        XCTAssertEqual(Self.pictures(asked[before]).count, 1, "more than one question")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "chat.messageImage").count, 1, "the question is there twice")
        XCTAssertFalse(any(app, "chat.error").exists, "the card outlived the answer")
    }

    /// protects: a photo without text wears the ring itself (2026-12-25): a tap on the ring asks again, a tap beside it opens the photo.
    func testTheRingOnAPhotoAsksAgainAndThePhotoStillOpens() {
        let app = launch(environment: ["UITEST_SEED_UNSENT_PHOTO": "1"])
        ProductE2E.openChats(app)
        let row = any(app, "threads.row.0000DE1E-0000-4000-8000-000000000003")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no seeded chat")
        row.tap()
        let ring = app.buttons["chat.retry"].firstMatch, photo = any(app, "chat.messageImage"), viewer = any(app, "chat.viewerImage")
        XCTAssertTrue(ring.waitForExistence(timeout: 20), "no ring on the photo")
        XCTAssertFalse(any(app, "chat.error").exists)
        XCTAssertTrue(photo.frame.insetBy(dx: -12, dy: -12).intersects(ring.frame), "the ring is not on the photo")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        XCTAssertTrue(viewer.waitForExistence(timeout: 5), "a tap on the photo did not open it")
        XCTAssertEqual(asked.count, 0, "a tap on the photo asked again")
        app.buttons["done"].firstMatch.tap()
        XCTAssertTrue(viewer.waitForNonExistence(timeout: 5))
        // The ring's edge, where a near miss lands on the picture.
        ring.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(ProductE2E.elementContaining(app, "three boats").waitForExistence(timeout: 20), "the ring asked nothing")
        XCTAssertFalse(viewer.exists, "the ring's tap opened the photo")
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first.map { Self.pictures($0).count }, 1, "the retry left the photo out")
    }

    // MARK: stills and the clip: a capture rig (TEST_RUNNER_TEEMOON_CAPTURE=1, TEST_RUNNER_TEEMOON_SHOT_DIR=<dir>)

    private func dir() throws -> URL {
        try CaptureRig.skipUnlessAsked()
        return URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["TEEMOON_SHOT_DIR"], "set TEST_RUNNER_TEEMOON_SHOT_DIR"))
    }

    private func shot(_ dir: URL, _ name: String) throws {
        Thread.sleep(forTimeInterval: 0.8)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }

    private func stills(theme: String, mode: String) throws {
        let dir = try dir()
        server.statusCode = 503
        for photoOnly in [true, false] {
            let app = launch(["-appColorScheme", mode, "-appTheme", theme]), name = "\(photoOnly ? "photo" : "text")-\(theme)-\(mode)"
            if photoOnly { paste(app) } else { ProductE2E.typeIntoComposer(app, "what should I look at in Lisbon in one day?") }
            ProductE2E.send(app)
            XCTAssertTrue(any(app, "chat.error").waitForExistence(timeout: 15), "no error card")
            try shot(dir, name + "-closed")
            let details = any(app, "chat.error.details")
            if details.exists {
                details.tap()
                try shot(dir, name + "-open")
            }
            app.terminate()
        }
    }

    func testStillsTeemoonLight() throws { try stills(theme: "teemoon", mode: "light") }
    func testStillsTeemoonDark() throws { try stills(theme: "teemoon", mode: "dark") }
    func testStillsMochiLight() throws { try stills(theme: "mochi", mode: "light") }
    func testStillsMochiDark() throws { try stills(theme: "mochi", mode: "dark") }

    /// Busy, a tap on retry, the answer: frames for the clip.
    func testClipBusyRetryAnswer() throws {
        let dir = try dir()
        server.statusCode = 503
        let app = launch(["-appColorScheme", "light"])
        paste(app)
        ProductE2E.send(app)
        XCTAssertTrue(any(app, "chat.error").waitForExistence(timeout: 15), "no error card")
        try shot(dir, "clip-00")
        server.statusCode = 200
        server.headerDelay = 1
        app.buttons["chat.retry"].firstMatch.tap()
        let start = Date()
        for i in 1...14 {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(String(format: "clip-%02d.png", i)))
            print("CLIP \(i) \(Date().timeIntervalSince(start))")
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(ProductE2E.elementContaining(app, "three boats").waitForExistence(timeout: 10))
        try shot(dir, "clip-15")
    }
}
#endif
