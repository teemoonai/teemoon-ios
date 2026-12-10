//
//  ImageViewerPanUITests.swift
//  teemoonUITests
//
//  A zoomed photo pans under a drag (the maintainer 2026-12-08 on the dev app: "if i click an image and zoom in i cant pan around
//  and performance is sluggish and choppy"). The viewer zoomed with a scaleEffect and had no drag at all. Fake server,
//  fake data, simulator only.
//

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import XCTest

final class ImageViewerPanUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        server.modelIDs = ["fake-model"]
    }

    override func tearDown() { server?.stop() }

    /// The proof clip's cut points (epoch seconds), read by the recording outside the test.
    private func mark(_ phase: String) { print("CLIP viewer-pan \(phase) \(Date().timeIntervalSince1970)") }

    private func still(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// A photo with detail in every corner, so a pan has something to show.
    private func pasteChecker(_ app: XCUIApplication) {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).pngData { ctx in
            for x in 0..<12 { for y in 0..<9 {
                ((x + y) % 2 == 0 ? UIColor.systemOrange : UIColor.systemTeal).setFill()
                ctx.fill(CGRect(x: x * 100, y: y * 100, width: 100, height: 100))
            } }
        }
        UIPasteboard.general.setItems([[UTType.png.identifier: png]])
        let field = ProductE2E.composer(app)
        field.tap(); field.press(forDuration: 1.2)
        let item = app.descendants(matching: .any)["Paste"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 6), "no Paste")
        item.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.pendingImages"].firstMatch.waitForExistence(timeout: 8))
    }

    /// The screen's middle 240×240 pt as RGBA bytes (the checkerboard's squares are about 100 pt at 1×).
    private func centre(_ app: XCUIApplication) -> [UInt8] {
        let shot = app.screenshot().image
        guard let cg = shot.cgImage else { return [] }
        let scale = CGFloat(cg.width) / shot.size.width
        let side = Int(240 * scale)
        let rect = CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)
        guard let crop = cg.cropping(to: rect) else { return [] }
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let ctx = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
        return bytes
    }

    /// The share of pixels that changed between two crops.
    private func changed(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var n = 0
        for i in stride(from: 0, to: a.count, by: 4) where abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1]))
            + abs(Int(a[i + 2]) - Int(b[i + 2])) > 40 { n += 1 }
        return Double(n) / Double(a.count / 4)
    }

    func testAZoomedPhotoPansUnderADrag() {
        let app = ProductE2E.launch(arguments: ["--uitesting"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama",
                                                  "UITEST_SEED_LOCAL_SEES_IMAGES": "1"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        pasteChecker(app)
        ProductE2E.typeIntoComposer(app, "look")
        ProductE2E.send(app)
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 30))
        let tile = app.descendants(matching: .any)["chat.messageImage"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        let window = app.windows.firstMatch.frame
        for _ in 0..<6 where tile.frame.minY < 110 || tile.frame.maxY > window.maxY - 160 {
            if tile.frame.minY < 110 { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
        }
        still(1)
        mark("begin")
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let image = app.descendants(matching: .any)["chat.viewerImage"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 5), "the viewer did not open")
        still(1)

        // zoom in (double tap), then drag the photo right and down: the screen's middle must change each time
        let shown = centre(app)
        image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        still(1.2)
        let zoomed = centre(app)
        XCTAssertGreaterThan(changed(shown, zoomed), 0.2, "the double tap did not zoom in")
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 130, dy: 90)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        still(1.2)
        let panned = centre(app)
        XCTAssertGreaterThan(changed(zoomed, panned), 0.2, "the zoomed photo did not pan under the drag")
        XCTAssertTrue(image.exists, "the drag closed the viewer")
        still(0.8)
        mark("end")
    }
}
#endif
