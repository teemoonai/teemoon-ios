//
//  SheetDragUITests.swift
//  teemoonUITests
//
//  The where sheet dragged from its half detent to full in slow sloth dark, for a reference clip (2026-12-09: android's
//  half-detent sheets should carry their own ground and pattern like iOS's). Prints CLIP sheet-drag begin|end <epoch> for
//  the recording outside the test. A capture tool, not a gate. Fake server, fake data, simulator only.
//

#if os(iOS)
import XCTest

final class SheetDragUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        server.modelIDs = ["fake-model", "fake-model-2", "fake-model-3"]
    }

    override func tearDown() { server?.stop() }

    private func mark(_ phase: String) { print("CLIP sheet-drag \(phase) \(Date().timeIntervalSince1970)") }

    func testWhereSheetHalfToFullSlothDark() {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appTheme", "slowSloth", "-appColorScheme", "dark"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        let chip = app.descendants(matching: .any)["chat.whereChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(4))   // the recorder starts on boot: give it the chat first
        mark("begin")
        chip.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let window = app.windows.firstMatch.frame
        // the grabber sits a few points under the sheet's top: find the top as the first sheet element's minY
        let tables = app.collectionViews.allElementsBoundByIndex.filter { $0.frame.minY > window.height * 0.2 }
        let sheetTop = tables.map(\.frame.minY).min() ?? window.height * 0.45
        print("SHEETTOP \(sheetTop)")
        let grab = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width / 2, dy: sheetTop - 8))
        grab.press(forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: -(sheetTop - 40))), withVelocity: .slow, thenHoldForDuration: 0.5)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        mark("end")
        let full = app.collectionViews.allElementsBoundByIndex.map(\.frame.minY).min() ?? 0
        print("SHEETAFTER \(full)")
    }


    /// The model card at full height in slow sloth dark (review and android 2026-12-09: android's card corners, grabber and
    /// header). Opened as on the phone: the where sheet, a long press on a model, "model info"; then dragged to full.
    /// Writes model-card-slowSloth-dark.png to the runner's tmp and prints CARD <path>.
    func testModelCardFullHeightSlothDark() throws {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appTheme", "slowSloth", "-appColorScheme", "dark"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        let chip = app.descendants(matching: .any)["chat.whereChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        let row = app.descendants(matching: .any)["where.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no where.row")
        row.press(forDuration: 1.2)
        let info = app.buttons["model info"].firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: 5), "no model info item")
        info.tap()
        XCTAssertTrue(app.navigationBars["model"].waitForExistence(timeout: 5), "the model card did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars["model"].frame
        if bar.minY > 120 {   // still at the half detent: drag the grabber up to full
            let grab = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width / 2, dy: bar.minY - 6))
            grab.press(forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: -(bar.minY - 40))), withVelocity: .slow, thenHoldForDuration: 0.5)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        let back = app.navigationBars["model"].buttons.firstMatch
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("model-card-slowSloth-dark.png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("CARD \(shot.path) bar \(app.navigationBars["model"].frame) back \(back.frame) window \(window)")
    }
}
#endif
