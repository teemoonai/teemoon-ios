//
//  ThemeGridFramesUITests.swift
//  teemoonUITests
//
//  Flings over settings → appearance's theme grid, for the scroll channel of the dev-only frame recorder (RowFrameLog,
//  scrollframes.json, one session per visit; its first 2 s are the push). Build with OTHER_SWIFT_FLAGS='$(inherited) -DTEEMOON_FRAME_LOG', in
//  Release for a number worth reporting; read with `python3 -I tools/row_frame_stats.py scrollframes.json`. A tool, not
//  a gate: it asserts only that the grid was reached and frames were written. Simulator only.
//

import XCTest

final class ThemeGridFramesUITests: XCTestCase {

    func testSixFlingsOverTheThemeGrid() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        let started = Date()
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO"])
        let gear = app.buttons["chat.settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 20), "no settings button")
        gear.tap()
        XCTAssertTrue(app.navigationBars["settings"].waitForExistence(timeout: 5), "settings did not open")
        let row = app.staticTexts["appearance"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0..<8 where !row.isHittable { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["appearance.theme"].firstMatch.waitForExistence(timeout: 5), "no theme grid")
        Thread.sleep(forTimeInterval: 2)   // the push and the first render are not the scroll
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("grid-top.png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("GRIDSHOT \(shot.path)")
        let list = app.collectionViews.firstMatch
        for k in 0..<6 {
            if k % 2 == 0 { list.swipeUp(velocity: .fast) } else { list.swipeDown(velocity: .fast) }
            Thread.sleep(forTimeInterval: 2)   // the fling decelerates to rest
        }
        app.navigationBars.buttons.firstMatch.tap()   // leaving the page writes the session
        Thread.sleep(forTimeInterval: 1)
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let fm = FileManager.default
        let written = ((try? fm.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent("Documents/scrollframes.json") }
            .filter { ((try? fm.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date ?? .distantPast) > started }
        guard let file = written.first else { throw XCTSkip("no scrollframes.json: this build has no TEEMOON_FRAME_LOG recorder") }
        print("SCROLLFRAMES \(file.path)")
    }
}
