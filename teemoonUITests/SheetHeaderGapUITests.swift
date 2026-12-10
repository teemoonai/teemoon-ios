//
//  SheetHeaderGapUITests.swift
//  teemoonUITests
//
//  Each sheet's header geometry, measured (android 2026-12-09, for the maintainer's "Android sheet does not have padding between
//  title and contents like ios does"): the navigation bar's top and height from the window top, and the gap from the bar's
//  bottom to the first content row. Prints "GAP <sheet> barTop <pt> barHeight <pt> firstRow <pt> gap <pt>" and attaches a
//  still per sheet. A measuring tool, not a gate. Fake server, fake data, simulator only.
//

#if os(iOS)
import XCTest

final class SheetHeaderGapUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.006)
        server.replies = ["gap reply alpha."]
        server.titleReply = "gap title"
        server.modelIDs = ["fake-model", "fake-model-2", "fake-model-3"]
    }

    override func tearDown() { server?.stop() }

    /// The first element under the bar: a list cell, else any static text, link or button.
    private func measure(_ app: XCUIApplication, _ sheet: String, bar: XCUIElement) {
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        let b = bar.frame
        let below: (XCUIElement) -> Bool = { $0.frame.minY >= b.maxY - 0.5 && $0.frame.height > 4 && $0.frame.minY < b.maxY + 300 }
        let cells = app.cells.allElementsBoundByIndex.filter(below)
        let others = (app.staticTexts.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex).filter(below)
        let first = (cells.isEmpty ? others : cells).map(\.frame.minY).min() ?? -1
        print("GAP \(sheet) barTop \(b.minY) barHeight \(b.height) firstRow \(first) gap \(first - b.maxY) window \(app.windows.firstMatch.frame.height) cells \(!cells.isEmpty)")
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "gap-\(sheet)"; a.lifetime = .keepAlways; add(a)
    }

    private func close(_ app: XCUIApplication, _ bar: XCUIElement) {
        let x = bar.buttons.firstMatch
        if x.exists, x.isHittable { x.tap() } else { app.swipeDown(velocity: .fast) }
        _ = bar.waitForNonExistence(timeout: 5)
    }

    func testSheetHeaderGaps() {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appColorScheme", "light"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama", "UITEST_SEED_INCIDENT": "1"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }

        let chip = app.descendants(matching: .any)["chat.whereChip"].firstMatch
        if chip.waitForExistence(timeout: 5) {
            chip.tap()
            let bar = app.navigationBars["where"]
            if bar.waitForExistence(timeout: 5) {
                measure(app, "where", bar: bar)
                // the model card, as on the phone: a long press on a model, "model info"
                let row = app.descendants(matching: .any)["where.row"].firstMatch
                if row.waitForExistence(timeout: 5) {
                    row.press(forDuration: 1.2)
                    let info = app.buttons["model info"].firstMatch
                    if info.waitForExistence(timeout: 5) {
                        info.tap()
                        let card = app.navigationBars["model"]
                        if card.waitForExistence(timeout: 5) { measure(app, "model-card", bar: card); close(app, card) }
                    }
                }
                if bar.exists { close(app, bar) }
            }
        }

        let gear = app.buttons["chat.settings"].firstMatch
        if gear.waitForExistence(timeout: 5) {
            gear.tap()
            let bar = app.navigationBars["settings"]
            if bar.waitForExistence(timeout: 5) { measure(app, "settings", bar: bar); close(app, bar) }
        }

        let list = app.buttons.matching(NSPredicate(format: "identifier == 'list.bullet' OR label ==[c] 'list' OR label ==[c] 'chats'")).firstMatch
        if list.waitForExistence(timeout: 5) {
            list.tap()
            let bar = app.navigationBars["chats"]
            if bar.waitForExistence(timeout: 5) { measure(app, "threads", bar: bar); close(app, bar) }
        }

        // the trust sheet: a send gives the chat its title pill, whose tap opens it
        let composer = ProductE2E.composer(app)
        composer.tap()
        composer.typeText("gap check")
        app.buttons["chat.send"].firstMatch.tap()
        _ = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'gap reply'")).firstMatch.waitForExistence(timeout: 20)
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        if title.waitForExistence(timeout: 10) {
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
            let bar = app.navigationBars["who can read this?"]
            if bar.waitForExistence(timeout: 5) { measure(app, "trust", bar: bar); close(app, bar) }
        }
    }
}
#endif
