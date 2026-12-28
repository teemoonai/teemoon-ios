//
//  OneSheetSetupUITests.swift
//  teemoonUITests
//
//  protects: one sheet at a time (the maintainer's call, 2026-12-22: no earlier sheet showing behind the current one).
//  Every setup form opened from the where sheet, first run, settings or the trust screen is
//  a page inside the sheet that is up: a back button, no "cancel", the sheet at full height while it is up and back
//  after. Walks open, back, swipe away and save from each entry point. Loopback servers and fake keys only.
//  TEEMOON_SCHEME (light|dark), TEEMOON_THEME: how it looks. TEEMOON_STILLS: where stills go. Prints CLIP marks for the GIFs.
//

#if os(iOS)
import XCTest

final class OneSheetSetupUITests: XCTestCase {
    private var app: XCUIApplication!
    private var home: EmbeddedFakeSSEServer!
    private var second: EmbeddedFakeSSEServer!
    private let env = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(env["SIMULATOR_UDID"] != nil, "simulator only")
        home = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        home.modelIDs = ["home-model"]
        second = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        second.modelIDs = ["second-model"]
    }

    override func tearDown() {
        home?.stop()
        second?.stop()
    }

    // MARK: Driving

    private func launch(seeded: Bool = true, extra: [String: String] = [:]) {
        var args = ["--uitesting", "-developerModeEnabled", "NO"]
        if let scheme = env["TEEMOON_SCHEME"] { args += ["-appColorScheme", scheme] }
        if let theme = env["TEEMOON_THEME"] { args += ["-appTheme", theme] }
        var environment = ["UITEST_RESET_LOCAL_MODELS": "1"]
        if seeded {
            environment["UITEST_SEED_LOCAL_ENDPOINT"] = home.baseURL
            environment["UITEST_SEED_LOCAL_MODEL"] = "home-model"
            environment["UITEST_SEED_LOCAL_KIND"] = "ollama"
        }
        app = ProductE2E.launch(arguments: args, environment: environment.merging(extra) { _, b in b })
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "no where chip")
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        pause(1.0)
    }

    private var chip: XCUIElement { app.buttons["chat.whereChip"].firstMatch }
    private var back: XCUIElement { app.navigationBars.buttons["BackButton"].firstMatch }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func mark(_ what: String) { print("CLIP one-sheet \(name) \(what) \(Date().timeIntervalSince1970)") }
    private func button(startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", text)).firstMatch
    }

    private func reach(_ e: XCUIElement, _ what: String) {
        for _ in 0..<6 {
            if (e.exists || e.waitForExistence(timeout: 2)) && e.isHittable { break }
            app.swipeUp(velocity: .slow); pause(0.4)
        }
        XCTAssertTrue(e.exists, "no \(what)")
    }

    private func tap(_ e: XCUIElement, _ what: String) {
        reach(e, what)
        e.tap()
    }

    private func shot(_ name: String) {
        let tag = env["TEEMOON_TAG"].map { "-\($0)" } ?? ""
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name + tag
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = env["TEEMOON_STILLS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name)\(tag).png"))
    }

    /// The top of the sheet whose bar is titled `title`.
    private func top(of title: String) -> CGFloat { app.navigationBars[title].firstMatch.frame.minY }

    /// A page with the back button, no "cancel", the sheet at full height, and the screen it came from gone from
    /// view (a second sheet would leave that screen's bar standing behind it).
    private func assertIsAPage(_ what: String, from behind: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(back.waitForExistence(timeout: 5), "\(what): no back button, so not a page", file: file, line: line)
        XCTAssertFalse(app.navigationBars.buttons["cancel"].exists, "\(what): a sheet's cancel", file: file, line: line)
        pause(0.8)
        XCTAssertLessThan(back.frame.minY, 140, "\(what): the sheet did not grow to full height", file: file, line: line)
        XCTAssertFalse(app.navigationBars[behind].exists, "\(what): \(behind) still stands behind it", file: file, line: line)
    }

    private func swipeSheetAway() {
        for _ in 0..<3 where !chip.isHittable {
            // From the sheet's own bar, beside its back button: the top of the sheet that is up.
            let window = app.windows.firstMatch
            let y = back.exists ? back.frame.midY : window.frame.height * 0.5
            let start = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.width / 2, dy: y))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 900)), withVelocity: .fast,
                        thenHoldForDuration: 0)
            pause(1.0)
        }
    }

    private func connectSecondServer() {
        tap(any("setup.host"), "address")
        // Typed before the keyboard is up, the first characters are lost ("127.0.0.1" arrived as ":port/v1").
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "no keyboard for the address")
        pause(0.5)
        // Without the scheme (this form's default is http): typed with it, the form takes "http://" out of the field
        // mid-word, and on a slow run that write wiped the characters typed meanwhile ("127.0.054277/v1").
        app.typeText(String(second.baseURL.dropFirst("http://".count)))
        tap(any("setup.connect"), "connect")
        XCTAssertTrue(any("setup.connected").waitForExistence(timeout: 15), "the second server did not answer")
        pause(0.6)
    }

    // MARK: The where sheet

    func testWhereSheetAddKeyIsAPageWithBackAndSwipe() {
        launch()
        tap(chip, "where chip")
        pause(1.2)
        // Its opening height: the middle on most phones, full on a short one (ReasoningLevel.whereOpensLarge).
        let middle = top(of: "where")
        shot("where-01-sheet")
        mark("begin")
        tap(button(startingWith: "near.ai"), "near.ai · add key")
        assertIsAPage("near.ai key form", from: "where")
        shot("where-02-key-page")
        tap(back, "back")
        pause(1.0)
        XCTAssertTrue(app.navigationBars["where"].waitForExistence(timeout: 5), "back did not return to where")
        XCTAssertEqual(top(of: "where"), middle, accuracy: 4, "the sheet did not come back to its height")
        mark("back")
        shot("where-03-back")
        tap(button(startingWith: "near.ai"), "near.ai · add key")
        assertIsAPage("near.ai key form, again", from: "where")
        swipeSheetAway()
        XCTAssertTrue(chip.waitForExistence(timeout: 5) && chip.isHittable, "swiping did not close the sheet")
        mark("end")
        shot("where-04-swiped")
        tap(chip, "where chip")
        pause(1.0)
        XCTAssertTrue(button(startingWith: "near.ai").label.contains("add key"), "swiping away saved something")
    }

    func testWhereSheetComputerSavesIntoTheChat() {
        launch()
        tap(chip, "where chip")
        pause(1.2)
        mark("begin")
        tap(button(startingWith: "connect a computer"), "connect a computer")
        assertIsAPage("computer form", from: "where")
        shot("where-10-computer-page")
        connectSecondServer()
        shot("where-11-computer-connected")
        tap(app.buttons["save"].firstMatch, "save")
        XCTAssertTrue(chip.waitForExistence(timeout: 8), "no chat after the save")
        pause(1.6)
        XCTAssertTrue(chip.isHittable, "after a save from the where sheet, the chat")
        XCTAssertFalse(app.navigationBars["where"].exists, "the where sheet is still up after the save")
        mark("end")
        shot("where-12-saved-chat")
    }

    // MARK: First run

    func testFirstRunCloudKeyPagesBack() {
        launch(seeded: false)
        tap(chip, "where chip")
        pause(1.2)
        shot("first-01-start-here")
        mark("begin")
        tap(button(startingWith: "use a cloud api"), "use a cloud api")
        assertIsAPage("add cloud key", from: "where")
        shot("first-02-picker")
        tap(button(startingWith: "near.ai"), "near.ai")
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the key form has no back button")
        XCTAssertFalse(app.navigationBars.buttons["cancel"].exists)
        pause(0.8)
        shot("first-03-key-page")
        tap(back, "back")
        pause(0.8)
        tap(back, "back")
        pause(1.0)
        XCTAssertTrue(app.navigationBars["where"].waitForExistence(timeout: 5), "back did not return to start here")
        mark("end")
        shot("first-04-back")
    }

    // MARK: Settings

    func testSettingsComputerSavesIntoTheList() {
        launch()
        tap(app.buttons["chat.settings"].firstMatch, "settings")
        pause(1.0)
        tap(app.buttons["settings.providers"].firstMatch, "places & keys")
        pause(0.8)
        // Below the fold at half height: reaching it may grow the sheet, so its height is read after.
        reach(button(startingWith: "connect a computer"), "connect a computer")
        let before = top(of: "places & keys")
        shot("settings-01-machines")
        mark("begin")
        tap(button(startingWith: "connect a computer"), "connect a computer")
        assertIsAPage("settings computer form", from: "places & keys")
        shot("settings-02-computer-page")
        tap(back, "back")
        pause(1.0)
        XCTAssertTrue(app.navigationBars["places & keys"].waitForExistence(timeout: 5))
        XCTAssertEqual(top(of: "places & keys"), before, accuracy: 4, "the settings sheet did not come back to its height")
        tap(button(startingWith: "connect a computer"), "connect a computer")
        assertIsAPage("settings computer form, again", from: "places & keys")
        connectSecondServer()
        tap(app.buttons["save"].firstMatch, "save")
        XCTAssertTrue(app.navigationBars["places & keys"].waitForExistence(timeout: 8),
                      "after a save from settings, the list")
        pause(1.2)
        mark("end")
        shot("settings-03-saved-list")
    }

    func testSettingsAddCloudKeyIsAPage() {
        launch()
        tap(app.buttons["chat.settings"].firstMatch, "settings")
        pause(1.0)
        tap(app.buttons["settings.providers"].firstMatch, "places & keys")
        pause(0.8)
        let half = top(of: "places & keys")
        XCTAssertGreaterThan(half, 140, "settings did not open at half height")
        mark("begin")
        tap(any("places.pickProvider"), "pick a provider instead")
        assertIsAPage("add cloud key", from: "places & keys")
        XCTAssertFalse(any("addKeys.paste").exists, "the paste card twice")
        XCTAssertFalse(button(startingWith: "anthropic").exists, "anthropic is not a listed provider")
        shot("settings-10-picker")
        tap(any("addKey.custom"), "custom server")
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the custom server form has no back button")
        pause(0.8)
        shot("settings-11-custom-page")
        tap(back, "back")
        pause(0.6)
        tap(back, "back")
        pause(1.0)
        XCTAssertTrue(app.navigationBars["places & keys"].waitForExistence(timeout: 5))
        XCTAssertEqual(top(of: "places & keys"), half, accuracy: 4, "the settings sheet did not come back to its height")
        mark("end")
        shot("settings-12-back")
    }

    // MARK: The trust screen

    func testTrustScreenNearAIKeyIsAPage() {
        // A plain-TLS cloud setup and no near.ai: the trust screen offers a near.ai key. No live host is asked.
        launch(seeded: false, extra: ["UITEST_SEED_PRESET": "fireworks", "UITEST_SEED_PLACEHOLDER_KEY": "1"])
        let title = ProductE2E.titleBlock(app)
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        XCTAssertTrue(app.staticTexts["who can read this?"].waitForExistence(timeout: 5), "the trust screen did not open")
        let addKey = any("trust.addNearAIKey")
        XCTAssertTrue(addKey.waitForExistence(timeout: 10), "no near.ai key offer on the trust screen")
        for _ in 0..<6 where !addKey.isHittable { app.swipeUp(); pause(0.3) }
        shot("trust-01-screen")
        mark("begin")
        addKey.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the near.ai key form has no back button")
        XCTAssertFalse(app.navigationBars.buttons["cancel"].exists)
        pause(0.8)
        XCTAssertFalse(app.staticTexts["who can read this?"].isHittable, "the trust screen still stands behind the form")
        shot("trust-02-key-page")
        tap(back, "back")
        pause(1.0)
        XCTAssertTrue(addKey.waitForExistence(timeout: 5), "back did not return to the trust screen")
        mark("end")
        shot("trust-03-back")
    }
}
#endif
