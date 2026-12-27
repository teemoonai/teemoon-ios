//
//  ChatListSearchTypingUITests.swift
//  teemoonUITests
//
//  Typing in the chats list's search field must not crash (the maintainer 2026-12-08 on the dev app an earlier commit: "search on ios
//  crashes the app", any typing). Seeded chats and a closed near.ai incident (UITEST_SEED_INCIDENT), so the exposure
//  badges and the filter are offered as on his phone. Fake data only, simulator only.
//

import XCTest

final class ChatListSearchTypingUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func typeInSearch(theme: String?) {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"] + (theme.map { ["-appTheme", $0] } ?? [])
        app.launchEnvironment["UITEST_SEED_INCIDENT"] = "1"
        ProductE2E.start(app)
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "no chats button")
        chats.tap()
        XCTAssertTrue(app.navigationBars["chats"].waitForExistence(timeout: 5), "the chats list did not open")
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.swipeDown() }   // the field hides until the list is pulled
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field")
        field.tap()
        field.typeText("l")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))   // past the 150 ms debounce and the index query
        XCTAssertEqual(app.state, .runningForeground, "the app died after one typed character")
        field.typeText("ease")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(app.state, .runningForeground, "the app died while typing")
        XCTAssertEqual(field.value as? String, "lease", "the search field lost the typed text")   // a search hides the bar
    }

    func testTypingInTheChatsSearchDoesNotCrash() { typeInSearch(theme: nil) }

    /// A character theme's body font on the result rows (an earlier commit themed the list).
    func testTypingInTheChatsSearchDoesNotCrashOnACharacterTheme() { typeInSearch(theme: "napCat") }
}
