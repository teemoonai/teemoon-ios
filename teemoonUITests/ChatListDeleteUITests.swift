//
//  ChatListDeleteUITests.swift
//  teemoonUITests
//
//  protects: a confirmed delete takes the row off the chats list at once (1.2.2; the maintainer saw the row stay
//  about 1 s on iPhone, 2026-12-17). The old path waited `asyncAfter(1.0)` before deleting from the store, and the
//  row is the store's @Query, so it stayed for that second plus the main-thread save of every message and image.
//
//  Measured: from the confirm tap's return (XCUITest waits out the alert's own dismissal inside `tap()`) to the
//  last look that still found the row. Budget 100 ms. Fixture: UITEST_SEED_HEAVY_DELETE (400 messages, 80 images).
//

import XCTest

final class ChatListDeleteUITests: XCTestCase {

    private static let heavyRow = "threads.row.0000DE1E-0000-4000-8000-000000000001"
    private static let bystanderRow = "threads.row.0000DE1E-0000-4000-8000-000000000002"
    private static let budget: TimeInterval = 0.100

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testConfirmedDeleteTakesTheRowOffAtOnce() {
        let app = ProductE2E.launch(environment: ["UITEST_SEED_HEAVY_DELETE": "1"])
        ProductE2E.openChats(app)
        let row = app.descendants(matching: .any)[Self.heavyRow].firstMatch
        let bystander = app.descendants(matching: .any)[Self.bystanderRow].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "seeded heavy chat missing")
        XCTAssertTrue(bystander.exists, "seeded bystander chat missing")

        let confirm = app.alerts.buttons["threads.confirmDelete"].firstMatch
        let swipeDelete = app.buttons["threads.rowDelete"].firstMatch
        row.swipeLeft()
        if !confirm.waitForExistence(timeout: 2) { // a full swipe goes straight to the alert
            if !swipeDelete.waitForExistence(timeout: 3) { row.swipeLeft() } // slow runners can drop the first swipe
            XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5), "swipe never revealed the delete action")
            swipeDelete.tap()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "delete confirmation alert missing")
        }

        let tapped = Date()
        confirm.tap()
        let tapReturned = Date()
        // Each `exists` is a fresh snapshot and takes 0.15 to 0.45 s by itself, so the look that finds the row gone is not
        // counted: the row stayed until the start of the last look that still found it, and 0 if the first one didn't.
        var afterTap: TimeInterval = 0
        var looks = 0
        while Date().timeIntervalSince(tapReturned) < 5 {
            let lookedAt = Date()
            looks += 1
            guard row.exists else { break }
            // A row the first look still finds was there after the tap: that look counts for its own length, never 0.
            afterTap = max(lookedAt.timeIntervalSince(tapReturned), Date().timeIntervalSince(lookedAt))
        }
        print(String(format: "[delete-timing] tap %.0f ms, row last seen %.0f ms after the tap returned, %d look(s)",
                     tapReturned.timeIntervalSince(tapped) * 1000, afterTap * 1000, looks))
        XCTAssertFalse(row.exists, "the deleted chat is still in the list 5 s after the confirm")
        XCTAssertLessThanOrEqual(afterTap, Self.budget,
                                 String(format: "the row stayed %.0f ms after the confirm tap", afterTap * 1000))
        XCTAssertTrue(bystander.exists, "deleting one chat took another off the list")
        // Past the iPhone settle, the store delete has run: no failure alert, and the row has not come back.
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3), "the delete reported a failure")
        XCTAssertFalse(row.exists, "the deleted chat came back once the store delete landed")
        XCTAssertTrue(bystander.exists, "the store delete took another chat with it")
    }

    /// protects: deleting the chat that is open leaves the list up, as deleting any other does (the maintainer, 2026-12-26: it
    /// closed the list, and the open chat is usually the first row).
    @MainActor
    func testDeletingTheOpenChatStaysOnTheList() {
        let app = ProductE2E.launch(environment: ["UITEST_SEED_HEAVY_DELETE": "1"])
        ProductE2E.openChats(app)
        let row = app.descendants(matching: .any)[Self.bystanderRow].firstMatch
        let other = app.descendants(matching: .any)[Self.heavyRow].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "seeded chat missing")
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "opening a chat did not close the list")
        ProductE2E.openChats(app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the list did not open again")

        let confirm = app.alerts.buttons["threads.confirmDelete"].firstMatch
        let swipeDelete = app.buttons["threads.rowDelete"].firstMatch
        row.swipeLeft()
        if !confirm.waitForExistence(timeout: 2) {
            if !swipeDelete.waitForExistence(timeout: 3) { row.swipeLeft() }
            XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5), "swipe never revealed the delete action")
            swipeDelete.tap()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "delete confirmation alert missing")
        }
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "the deleted chat is still in the list")
        sleep(2) // past the settle and the store delete
        XCTAssertTrue(other.exists && other.isHittable, "deleting the open chat closed the list")
    }
}
