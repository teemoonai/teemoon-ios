//
//  WideSendUITests.swift
//  teemoonUITests
//
//  protects: one tap on send in the wide message box sends, with the keyboard up. 2026-12-27: the character's touch lay
//  over send there and only focused the text (4 taps in 2 runs, the button lit, the message stayed). A fake server in
//  the runner answers; nothing leaves the simulator. Skips below 900 pt: the phone's box is a card.
//

#if os(iOS)
import XCTest

@MainActor final class WideSendUITests: XCTestCase {
    func testOneTapOnSendWithTheKeyboardUpSends() throws {
        continueAfterFailure = false
        let server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.03)
        defer { server.stop() }
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = ProductE2E.launch(arguments: ["--uitesting", "-appColorScheme", "light"], environment: [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
            "UITEST_SEED_LOCAL_MODEL": "my model",
        ])
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "no window")
        try XCTSkipUnless(DuoDemo.isWide(app), "the wide message box only")
        let field = app.composer
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no message box")
        field.tap()
        field.typeText("so what would I check myself")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no software keyboard: turn the hardware one off")
        sleep(1)
        let send = app.buttons["chat.send"].firstMatch
        XCTAssertTrue(send.isEnabled, "send is off with a message in the box")
        // The middle of what is drawn, as a finger: an element tap may be sent past what covers it.
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let empty = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (field.value as? String)?.contains("check myself") != true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [empty], timeout: 5), .completed, "one tap on send left the message in the box")
        XCTAssertFalse(app.alerts.firstMatch.exists, "send asked something instead of sending")
    }
}
#endif
