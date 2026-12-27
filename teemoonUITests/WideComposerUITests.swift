//
//  WideComposerUITests.swift
//  teemoonUITests
//
//  The wide message box (the maintainer, 2026-12-27): the phone's panel at the chat's width, the list shown or hidden, the
//  text over + · model · web · send. Only its width changes: the text and the keyboard stay, send works in both, the box
//  grows upward and at least 120 pt of the chat stay, but never fewer than three lines. A fake server in the runner answers;
//  nothing leaves the simulator. The Duo open, or a 13-inch iPad upright.
//

#if os(iOS)
import XCTest

@MainActor final class WideComposerUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUp() async throws {
        continueAfterFailure = false
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.03)
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
    }

    override func tearDown() async throws { server.stop() }

    private func launch() throws -> XCUIApplication {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-appColorScheme", "light"], environment: [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
            "UITEST_SEED_LOCAL_MODEL": "deepseek v4.1 flash 1214",
        ])
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "no window")
        try XCTSkipUnless(DuoDemo.isWide(app), "the wide layout only")
        XCTAssertTrue(app.composer.waitForExistence(timeout: 10), "no message box")
        sleep(1)
        return app
    }

    private func still(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func frame(_ app: XCUIApplication, _ id: String) -> CGRect { app.buttons[id].firstMatch.frame }

    private func assertPanel(_ app: XCUIApplication, _ when: String) {
        let field = app.composer.frame, card = app.descendants(matching: .any)["chat.composerCard"].firstMatch.frame
        let row = ["chat.attach", "chat.whereChip", "chat.webSearchChip", "chat.send"].map { frame(app, $0) }
        XCTAssertGreaterThanOrEqual(field.width, card.width - 40, "\(when): the field is not the panel's whole width")
        for item in row {
            XCTAssertGreaterThan(item.width, 0, "\(when): a button is missing")
            XCTAssertGreaterThanOrEqual(item.minY, field.maxY - 1, "\(when): \(item) is not under the text")
            XCTAssertEqual(item.midY, row[0].midY, accuracy: 1, "\(when): not one row")
        }
    }

    /// The middle of what is drawn, as a finger.
    private func send(_ app: XCUIApplication, _ when: String, holding text: String) {
        app.buttons["chat.send"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (app.composer.value as? String)?.contains(text) != true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "\(when): one tap on send left the message")
    }

    func testHidingTheListKeepsTheTextAndTheKeyboardAndSendWorksInBoth() throws {
        let app = try launch()
        app.composer.tap()
        app.composer.typeText("so what would I check")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no software keyboard: turn the hardware one off")
        assertPanel(app, "the list shown")
        still(app, "wide-composer-list-shown")
        let narrow = app.composer.frame.width

        DuoDemo.sidebarButton(app).tap()
        sleep(1)
        XCTAssertEqual(app.composer.value as? String, "so what would I check", "the text went with the list")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the keyboard went with the list")
        assertPanel(app, "the list hidden")
        XCTAssertGreaterThan(app.composer.frame.width, narrow + 100, "the box did not take the chat's width")
        app.typeText(" myself")   // no tap: the caret is still in the box
        XCTAssertEqual(app.composer.value as? String, "so what would I check myself", "the caret left the end of the text")
        still(app, "wide-composer-list-hidden")
        send(app, "the list hidden", holding: "myself")

        XCTAssertTrue(app.buttons["chat.send"].firstMatch.waitForExistence(timeout: 10), "the reply never ended")
        DuoDemo.sidebarButton(app).tap()
        sleep(1)
        app.composer.tap()
        app.composer.typeText("and then")
        assertPanel(app, "the list back")
        send(app, "the list shown", holding: "and then")
    }

    /// Line by line upward: the buttons stay, 120 pt of chat stay past the third line, and deleting shrinks it again.
    func testTheBoxGrowsUpwardAndLeavesTheChatItsRoom() throws {
        let app = try launch()
        app.composer.tap()
        app.composer.typeText("one")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no software keyboard: turn the hardware one off")
        sleep(1)
        let plus = frame(app, "chat.attach"), sendAt = frame(app, "chat.send"), first = app.composer.frame.height
        let band = app.descendants(matching: .any)["duo.band.chat"].firstMatch.frame
        var heights = [first], three = first
        for line in 2...8 {
            app.composer.typeText("\nline \(line)")
            assertPanel(app, "\(line) lines")
            XCTAssertEqual(frame(app, "chat.attach").midY, plus.midY, accuracy: 1, "\(line) lines: + moved")
            XCTAssertEqual(frame(app, "chat.send").midY, sendAt.midY, accuracy: 1, "\(line) lines: send moved")
            let card = app.descendants(matching: .any)["chat.composerCard"].firstMatch.frame
            print("DUO composer \(line) lines: field \(app.composer.frame.height) chat \(card.minY - band.maxY) keyboard \(app.keyboards.firstMatch.frame.minY)")
            if line == 3 { three = app.composer.frame.height }
            if line > 3, app.composer.frame.height > three + 1 {
                XCTAssertGreaterThanOrEqual(card.minY - band.maxY, 119, "\(line) lines: too little of the chat is left")
            }
            heights.append(app.composer.frame.height)
        }
        XCTAssertGreaterThan(three, first + 30, "three lines do not fit: \(heights)")
        XCTAssertEqual(heights, heights.sorted(), "the box shrank while text was added: \(heights)")
        still(app, "wide-composer-grown")
        app.composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7 * 7))
        sleep(1)
        XCTAssertEqual(app.composer.frame.height, first, accuracy: 1, "deleting did not shrink the box")
    }
}
#endif
