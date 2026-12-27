//
//  ChatListThemeStillsUITests.swift
//  teemoonUITests
//
//  Not a gate: the proof stills for the themed chats list (the maintainer via 2026-12-06, "the chat list looks half themed").
//  Per theme and mode, the chats list and settings on the simulator with the seeded fixture chats, plus mochi light at
//  the largest accessibility size. Stills go to CHATLIST_SHOT_DIR (set it with the TEST_RUNNER_ prefix); without it,
//  every test skips.
//

import XCTest

final class ChatListThemeStillsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func test1_mochi_light() throws { try stills("mochi", "light") }
    func test2_napCat_light() throws { try stills("napCat", "light") }
    func test3_teemoon_light() throws { try stills("teemoon", "light") }
    func test4_teemoon_dark() throws { try stills("teemoon", "dark") }
    func test5_mochi_light_axxxxl() throws { try stills("mochi", "light", size: "UICTContentSizeCategoryAccessibilityXXXL") }

    private func stills(_ theme: String, _ mode: String, size: String? = nil) throws {
        guard let dir = ProcessInfo.processInfo.environment["CHATLIST_SHOT_DIR"] else {
            throw XCTSkip("CHATLIST_SHOT_DIR not set")
        }
        let name = "\(theme)_\(mode)\(size == nil ? "" : "_axxxxl")"
        let app = XCUIApplication()
        var args = ["--uitesting", "-appTheme", theme, "-appColorScheme", mode]
        if let size { args += ["-UIPreferredContentSizeCategoryName", size] }
        app.launchArguments = args
        app.launchEnvironment = ["UITEST_SEED_THREADS": "1", "UITEST_SEED_INCIDENT": "1"]
        ProductE2E.start(app)
        XCTAssertTrue(app.buttons["chat.settings"].waitForExistence(timeout: 20), "the chat did not open")

        let chats = app.buttons.matching(
            NSPredicate(format: "identifier == 'list.bullet' OR label ==[c] 'list' OR label ==[c] 'chats'")).firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 5) && chats.isHittable, "the chats-list button is missing")
        chats.tap()
        XCTAssertTrue(app.navigationBars["chats"].waitForExistence(timeout: 5), "the chats list did not open")
        sleep(1)
        try shot("chatlist_\(name).png", dir)
        app.navigationBars["chats"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["chats"].waitForNonExistence(timeout: 5), "the chats list did not close")

        guard size == nil else { return }
        app.buttons["chat.settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["settings"].waitForExistence(timeout: 5), "settings did not open")
        sleep(1)
        try shot("settings_\(name).png", dir)
    }

    private func shot(_ file: String, _ dir: String) throws {
        let url = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: url.appendingPathComponent(file))
    }
}
