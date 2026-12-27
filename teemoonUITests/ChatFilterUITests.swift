//
//  ChatFilterUITests.swift
//  teemoonUITests
//
//  Chat filter B's other ways out of the filter, in the real app: the search field's clear ✕ and the menu's "all" each
//  take the token away and bring the unmarked chat back. (VoiceOver's "remove filter" is ChatFilterListHostedTests.)
//  A seeded closed near.ai incident (UITEST_SEED_INCIDENT), `--uitesting`, fake data only, simulator only.
//

import XCTest

final class ChatFilterUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func openFiltered(_ app: XCUIApplication) -> (unmarked: XCUIElement, qualifier: XCUIElement) {
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let button = app.buttons["threads.filterButton"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no threads.filterButton with the seeded incident")
        let unmarked = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "packing list for lisbon")).firstMatch
        XCTAssertTrue(unmarked.waitForExistence(timeout: 5), "the unmarked chat is not on the unfiltered list")
        button.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "may have been exposed")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu has no \"may have been exposed\" row")
        item.tap()
        let qualifier = app.staticTexts["threads.filterQualifier"].firstMatch
        XCTAssertTrue(qualifier.waitForExistence(timeout: 5), "picking the filter drew no qualifier")
        XCTAssertTrue(unmarked.waitForNonExistence(timeout: 5), "the filtered list still shows the unmarked chat")
        return (unmarked, qualifier)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"]
        app.launchEnvironment["UITEST_SEED_INCIDENT"] = "1"
        ProductE2E.start(app)
        return app
    }

    /// Parity with android 11e7d36c (2026-12-07): the menu reads "all" first, then "may have been exposed" with its
    /// count beside it (iOS draws the count as the row's subtitle, an accepted deviation). The list sheet sits low, so an
    /// automatic menu order put the filter above "all".
    @MainActor
    func testMenuListsAllFirstThenTheFilterWithItsCount() throws {
        let app = launch()
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let button = app.buttons["threads.filterButton"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no threads.filterButton with the seeded incident")
        button.tap()
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "all")).firstMatch
        let exposed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "may have been exposed")).firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "the menu has no \"all\" row")
        XCTAssertTrue(exposed.waitForExistence(timeout: 5), "the menu has no \"may have been exposed\" row")
        print("MENU all=\(all.frame) label=\(all.label) | exposed=\(exposed.frame) label=\(exposed.label)")
        XCTAssertLessThan(all.frame.midY, exposed.frame.midY, "\"all\" is drawn below \"may have been exposed\"")
        // the seeded incident marks three chats: the count is on the filter's row
        let count = exposed.descendants(matching: .staticText).matching(NSPredicate(format: "label == %@", "3")).firstMatch
        XCTAssertTrue(exposed.label.contains("3") || count.exists, "the filter's row shows no count: \(exposed.label)")
    }

    /// android's clean audits index (no incident): sealed near.ai chats alone offer no filter.
    @MainActor
    func testCleanAuditsIndexOffersNoFilter() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"]
        app.launchEnvironment["UITEST_AUDITS_INDEX"] = try AuditsFixture.body(AuditsFixture.clean)
        ProductE2E.start(app)
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let sealed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "symptoms of iron deficiency")).firstMatch
        XCTAssertTrue(sealed.waitForExistence(timeout: 5), "the seeded chats are not on the list")
        XCTAssertFalse(app.buttons["threads.filterButton"].firstMatch.waitForExistence(timeout: 3), "a clean index offered the filter")
    }

    @MainActor
    func testClearButtonRemovesTheFilter() throws {
        let app = launch()
        let (unmarked, qualifier) = openFiltered(app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let clear = field.buttons.firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "the search field shows no clear ✕ with the token in it")
        clear.tap()
        XCTAssertTrue(qualifier.waitForNonExistence(timeout: 5), "the clear ✕ left the filter on")
        XCTAssertTrue(unmarked.waitForExistence(timeout: 5), "the clear ✕ did not bring the unmarked chat back")
    }

    @MainActor
    func testMenuAllRemovesTheFilter() throws {
        let app = launch()
        let (unmarked, qualifier) = openFiltered(app)
        app.buttons["threads.filterButton"].firstMatch.tap()
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "all")).firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "the menu has no \"all\" row")
        all.tap()
        XCTAssertTrue(qualifier.waitForNonExistence(timeout: 5), "\"all\" left the filter on")
        XCTAssertTrue(unmarked.waitForExistence(timeout: 5), "\"all\" did not bring the unmarked chat back")
        XCTAssertEqual(app.searchFields.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "may have been exposed")).count, 0,
                       "\"all\" left the token in the search field")
    }
}
