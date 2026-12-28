//
//  ChatFilterClipUITests.swift
//  teemoonUITests
//
//  Chat filter B's proof clip (workspace rule, 2026-11-27): the filter button, its menu, the pick narrowing the list
//  with the qualifier and "what happened" (state 1), then a relaunch with the same chats sent before the incident and
//  the empty state as the result (state 2), in the real app on the simulator. android's committed open-incident audits index (UITEST_AUDITS_INDEX),
//  `--uitesting`, fake data only. Prints a TAPLOG line per tap (epoch seconds, points).
//

import XCTest

final class ChatFilterClipUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func tap(_ e: XCUIElement, _ what: String) {
        let p = CGPoint(x: e.frame.midX, y: e.frame.midY)
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"tap\", \"what\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                     Date().timeIntervalSince1970, what, p.x, p.y))
        e.tap()
    }

    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    @MainActor
    func testFilterMenuTokenAndRemoval() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"]
        // android's clip input (ProofClipsTest.exposureShowRule): the published, closed 6–8 november record, chats inside it
        app.launchEnvironment["UITEST_AUDITS_INDEX"] = try AuditsFixture.closed39eed56()
        app.launchEnvironment["UITEST_INCIDENT_CHATS_AT"] = "2026-11-07"
        ProductE2E.start(app)

        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let button = app.buttons["threads.filterButton"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no threads.filterButton with the fixture's open incident")
        XCTAssertEqual(button.label, "filter chats")
        let unmarked = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "packing list for lisbon")).firstMatch
        XCTAssertTrue(unmarked.waitForExistence(timeout: 5))
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"start\"}", Date().timeIntervalSince1970))

        // state 0 (android's order): the list, filter off, each marked chat wearing its badge
        let badges = app.descendants(matching: .any).matching(identifier: "threads.exposedBadge")
        XCTAssertTrue(badges.firstMatch.waitForExistence(timeout: 5), "the unfiltered list shows no per-row badge")
        XCTAssertEqual(badges.count, 3, "the fixture marks 3 chats; the unfiltered list badges \(badges.count)")
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"still\", \"what\": \"list\"}", Date().timeIntervalSince1970))
        pause(1.8)

        // state 1: the filter matches three chats; the badges are hidden while it is on (ChatFilter)
        tap(button, "filter")
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "all")).firstMatch
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "may have been exposed")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu has no \"may have been exposed\" row")
        XCTAssertLessThan(all.frame.midY, item.frame.midY, "\"all\" is not the menu's first row")
        pause(1.4)
        tap(item, "pick")
        let qualifier = app.staticTexts["threads.filterQualifier"].firstMatch
        XCTAssertTrue(qualifier.waitForExistence(timeout: 5))
        XCTAssertTrue(unmarked.waitForNonExistence(timeout: 5))
        // the SwiftUI Link may surface as a link or a button; never tap it (it opens Safari)
        let link = app.descendants(matching: .any).matching(identifier: "threads.filterLink").firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "no \"what happened\" link (threads.filterLink) under the qualifier")
        XCTAssertFalse(badges.firstMatch.exists, "the badges stay up under the filter")
        print("TAPLOG-INFO qualifier=\(qualifier.label)")
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"still\", \"what\": \"matching\"}", Date().timeIntervalSince1970))
        pause(2.0)

        // state 2: the same index, the same chats sent before the incident began: a near.ai user with nothing marked,
        // the empty state and "what happened" are the result
        app.terminate()
        app.launchEnvironment["UITEST_INCIDENT_CHATS_AT"] = "2026-10-20"
        ProductE2E.start(app)
        XCTAssertTrue(chats.waitForExistence(timeout: 20))
        chats.tap()
        XCTAssertTrue(button.waitForExistence(timeout: 10), "a near.ai user with nothing marked is not offered the filter")
        pause(0.8)
        tap(button, "filter")
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        pause(0.8)
        tap(item, "pick")
        let empty = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "no encrypted near.ai messages")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 5), "no empty state with nothing marked")
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the empty result has no \"what happened\"")
        XCTAssertFalse(app.staticTexts["no results"].exists, "a plain \"no results\" under the empty state")
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"still\", \"what\": \"empty\"}", Date().timeIntervalSince1970))
        pause(2.0)
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"end\"}", Date().timeIntervalSince1970))
    }
}

/// The audits indexes android's device tests launch with (app/src/androidTest/assets/audits @ 11e7d36c), byte for byte.
enum AuditsFixture {
    /// teemoonai/audits 39eed56's near.ai record, open: no window.to, status "open".
    static let incidentOpen = "index_incident_open"
    /// No incident.
    static let clean = "index_clean"

    /// teemoonai/audits 39eed56 as published: the closed 6–8 november near.ai record, byte for byte android's
    /// assets/proofclips/audits_index_incidents_39eed56.json (sha256 df127e47…).
    static func closed39eed56(file: String = #filePath) throws -> String {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoonTests/Fixtures/audits_index_incidents_39eed56.json")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The fixture's text, read from the source tree (the simulator shares the Mac's file system).
    static func body(_ name: String, file: String = #filePath) throws -> String {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent("Fixtures/audits/\(name).json")
        return try String(contentsOf: url, encoding: .utf8)
    }
}
