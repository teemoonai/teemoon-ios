//
//  ComposerTypingUITests.swift
//  teemoonUITests
//
//  protects: on a fresh install with nothing chosen (the chip reads "choose where") the composer takes typing, and send
//  then asks the user to choose. The maintainer, iPhone Duo simulator, 2026-12-20, unfolded, shiba dark, sidebar shown:
//  "I cant type in the composer" — a caret with a selection grabber above and below it, and typed keys went nowhere.
//  The design: the field is never disabled for want of a place (ContentView: "the composer works, the Where chip says
//  'choose where'"); ChatViewModel.prepareSend answers .blockedNoProvider and the chat shows "pick where models run".
//
//  Runs on an iPad simulator (the Duo stand-in, regular width: the slim row) and on a phone (the card). Fake data only.
//  Written without Xcode: not compiled or run here.
//

import XCTest

final class ComposerTypingUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func freshLaunch(appearance: String, theme: String?) -> XCUIApplication {
        var arguments = ["--uitesting", "-appColorScheme", appearance]
        if let theme { arguments += ["-appTheme", theme] }
        // No UITEST_SEED_*: the provider store starts empty under --uitesting, as on a fresh install.
        return ProductE2E.launch(arguments: arguments)
    }

    /// The sidebar shown at regular width: the state the maintainer saw. Skips the step on a phone.
    private func showSidebarIfWide(_ app: XCUIApplication) {
        guard DuoDemo.isWide(app) else { return }
        let toggle = DuoDemo.sidebarButton(app)
        if toggle.waitForExistence(timeout: 3), toggle.label.lowercased().contains("show") { toggle.tap() }
        _ = app.textFields["threads.search"].firstMatch.waitForExistence(timeout: 3)
    }

    private func typeHello(appearance: String, theme: String?) {
        let app = freshLaunch(appearance: appearance, theme: theme)
        let look = "\(theme ?? "teemoon") \(appearance)"
        XCTAssertTrue(app.buttons["chat.whereChip"].firstMatch.waitForExistence(timeout: 20), "\(look): no where chip")
        showSidebarIfWide(app)
        let field = app.textViews["chat.composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(look): no composer field")
        XCTAssertTrue(field.isHittable, "\(look): the composer field is covered: \(field.frame)")
        if DuoDemo.isWide(app) {
            let send = app.buttons["chat.send"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout: 5), "\(look): no send")
            // The pill's 14 pt padding and the row's 4 pt gap lie between the text and send's 44 pt hit area (34 drawn).
            XCTAssertLessThanOrEqual(send.frame.minX - field.frame.maxX, 14 + 4 + 5 + 2,
                                     "\(look): the field \(field.frame) ends short of send \(send.frame)")
        }
        field.tap()
        let keyboardOrCaret = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"),
                                                        object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardOrCaret], timeout: 3), .completed,
                       "\(look): a tap on the field did not give it the keyboard")
        field.typeText("hello")
        XCTAssertEqual(field.value as? String, "hello", "\(look): the typed text did not appear in the field")
        // Send with nothing chosen asks the user to choose; the draft stays.
        app.buttons["chat.send"].firstMatch.tap()
        XCTAssertTrue(app.alerts["pick where models run"].waitForExistence(timeout: 5),
                      "\(look): send with no place chosen did not ask for one")
        app.alerts.buttons["cancel"].firstMatch.tap()
        XCTAssertEqual(field.value as? String, "hello", "\(look): the draft went when send asked for a place")
    }

    /// The maintainer's state.
    func testAFreshInstallTypesInTheComposerShibaDark() { typeHello(appearance: "dark", theme: "shiba") }

    func testAFreshInstallTypesInTheComposerDefaultLight() { typeHello(appearance: "light", theme: nil) }
}
