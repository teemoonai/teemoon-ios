//
//  TitleBlurImageUITests.swift
//  teemoonUITests
//
//  A photo scrolled under the title pills, for a still of the band (pm 2026-12-08: android 08e7ae63 removed a thin bright
//  line there). Shiba dark and nap cat light. Writes title-blur-<theme>-<mode>.png to the runner's tmp and prints
//  TITLEBLUR <path>. A capture tool, not a gate. Fake server, fake data, simulator only.
//

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import XCTest

final class TitleBlurImageUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<14).map { "Line \($0) of a reply long enough to scroll the photo away." }.joined(separator: "\n\n")]
    }

    override func tearDown() { server?.stop() }

    /// Bright stripes and pale discs over a red-to-green ramp: a bright line or a hard edge in the band shows on it.
    private func pastePhoto(_ app: XCUIApplication) {
        let size = CGSize(width: 1200, height: 900)
        let png = UIGraphicsImageRenderer(size: size).pngData { ctx in
            for x in stride(from: 0, to: Int(size.width), by: 4) {
                let f = CGFloat(x) / size.width
                UIColor(red: 0.85 - 0.5 * f, green: 0.35 + 0.4 * f, blue: 0.25, alpha: 1).setFill()
                ctx.fill(CGRect(x: CGFloat(x), y: 0, width: 4, height: size.height))
            }
            UIColor(white: 0, alpha: 0.35).setFill()
            for x in stride(from: 0, to: Int(size.width), by: 28) { ctx.fill(CGRect(x: CGFloat(x), y: 0, width: 6, height: size.height)) }
            UIColor(white: 1, alpha: 0.75).setFill()
            for (cx, cy, r) in [(150.0, 120.0, 120.0), (330.0, 120.0, 120.0), (620.0, 300.0, 120.0), (1000.0, 480.0, 120.0)] {
                ctx.cgContext.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
            }
        }
        UIPasteboard.general.setItems([[UTType.png.identifier: png]])
        let field = ProductE2E.composer(app)
        field.tap(); field.press(forDuration: 1.2)
        let item = app.descendants(matching: .any)["Paste"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 6), "no Paste")
        item.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.pendingImages"].firstMatch.waitForExistence(timeout: 8))
    }

    private func capture(theme: String, mode: String) throws {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appTheme", theme, "-appColorScheme", mode],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama",
                                                  "UITEST_SEED_LOCAL_SEES_IMAGES": "1"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        pastePhoto(app)
        ProductE2E.typeIntoComposer(app, "look")
        ProductE2E.send(app)
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 30))
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let tile = app.descendants(matching: .any)["chat.messageImage"].firstMatch
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no title block")
        // the reply scrolled the photo away and the transcript let its cell go: back up until it is there
        for _ in 0..<10 where !tile.exists {
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 300)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "no photo tile")
        // the photo's top 20 pt under the pills' top: the band is over the photo, as on android's still
        for _ in 0..<4 {
            let dy = (title.frame.minY + 20) - tile.frame.minY
            if abs(dy) < 3 { break }
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.6)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("title-blur-\(theme)-\(mode).png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("TITLEBLUR \(shot.path) title \(title.frame) tile \(tile.frame)")
    }

    func testShibaDark() throws { try capture(theme: "shiba", mode: "dark") }

    func testNapCatLight() throws { try capture(theme: "napCat", mode: "light") }
}
#endif
