//
//  KeyPageMaskingUITests.swift
//  teemoonUITests
//
//  protects: a key someone tapped to see is masked again once the app is left (the home screen, control center over it) and
//  stays masked until its own tap, on each of the four screens that can show one: a screen that lost its wiring to
//  `KeyReveal`'s rule (KeyPageHardeningTests) fails here. A UI test because a hosted window's accessibility tree has no
//  SwiftUI elements. Never skip when the eye isn't found: that is the failure. A captured screen can't be driven from here;
//  KeyPageHardeningTests has its rule. The app switcher is a still, for a person to look at.
//  Fake keys and a loopback server only; no key is saved but the web-search one, which that screen saves as it is typed.
//

#if os(iOS)
import XCTest

final class KeyPageMaskingUITests: XCTestCase {
    private static let key = "sk-uitest-9f2b7d10aa42c81a"

    private var app: XCUIApplication!
    private var server: EmbeddedFakeSSEServer!
    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
    }

    override func tearDown() {
        app?.terminate()
        server?.stop()
    }

    // MARK: Driving

    private func launch(_ environment: [String: String] = [:]) {
        app = ProductE2E.launch(environment: environment.merging(["UITEST_RESET_LOCAL_MODELS": "1", "UITEST_BRAVE_ENDPOINT": server.braveEndpoint]) { a, _ in a })
        XCTAssertTrue(app.buttons["chat.whereChip"].firstMatch.waitForExistence(timeout: 20), "no where chip")
        pause(1)
    }

    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func tap(_ e: XCUIElement, _ what: String) {
        for _ in 0..<6 {
            if (e.exists || e.waitForExistence(timeout: 2)) && e.isHittable { break }
            app.swipeUp(velocity: .slow); pause(0.4)
        }
        XCTAssertTrue(e.exists, "no \(what)")
        e.tap()
    }

    private func type(_ key: String, into field: XCUIElement) {
        tap(field, "key field")
        pause(0.4)
        // The keyboard's first-run page about swiping.
        let go = app.buttons["Continue"].firstMatch
        if go.exists, go.isHittable { go.tap(); pause(0.5) }
        app.typeText(key)
        pause(0.4)
    }

    private func openProviderList() {
        tap(app.buttons["chat.whereChip"].firstMatch, "choose where")
        pause(1.2)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'use a cloud api'")).firstMatch, "use a cloud api")
        pause(0.9)
    }

    private func goHomeAndBack() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended, "the app is still in front")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        pause(1)
    }

    /// Never in the background: the scene is only inactive, as it is for the app switcher's picture.
    private func controlCenterAndBack() {
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { springboard.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        at(0.92, 0.01).press(forDuration: 0.1, thenDragTo: at(0.92, 0.55))
        // Its own root view: a simulator's control center has no controls in it.
        XCTAssertTrue(springboard.descendants(matching: .any)["cc-root-folder-view"].firstMatch.waitForExistence(timeout: 5), "control center did not open")
        at(0.5, 0.95).tap()
        pause(2)
    }

    private func appSwitcherAndBack(_ id: String) {
        func at(_ y: CGFloat) -> XCUICoordinate { springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)) }
        at(0.999).press(forDuration: 0.05, thenDragTo: at(0.55), withVelocity: .slow, thenHoldForDuration: 1)
        pause(1)
        let still = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        still.name = "app-switcher-\(id)"
        still.lifetime = .keepAlways
        add(still)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        pause(1)
    }

    // MARK: Checking

    private func assertMasked(_ id: String, _ when: String, file: StaticString, line: UInt) {
        let eye = any(id)
        XCTAssertTrue(eye.waitForExistence(timeout: 10), "no eye \(id) \(when)", file: file, line: line)
        XCTAssertTrue(eye.label.hasPrefix("show the"), "shown \(when): its eye reads \"\(eye.label)\"", file: file, line: line)
        // A secure field's value is bullets, so it is not among these.
        for drawn in [app.textFields, app.textViews, app.staticTexts] {
            let plain = drawn.allElementsBoundByIndex.filter { $0.label.contains(Self.key) || ($0.value as? String)?.contains(Self.key) == true }
            XCTAssertEqual(plain.count, 0, "the key itself is on screen \(when)", file: file, line: line)
        }
    }

    private func reveal(_ id: String, file: StaticString, line: UInt) {
        tap(any(id), "eye \(id)")
        // A shown key's eye reads "hide the …".
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'hide the'"), object: any(id))
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 5), .completed, "precondition: its tap shows it (\(id))", file: file, line: line)
    }

    private func check(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        assertMasked(id, "before a tap", file: file, line: line)
        let leaves: [(String, () -> Void)] = [
            ("after the home screen", goHomeAndBack),
            ("after control center", controlCenterAndBack),
            ("after the app switcher", { self.appSwitcherAndBack(id) }),
        ]
        for (when, leaveAndComeBack) in leaves {
            reveal(id, file: file, line: line)
            leaveAndComeBack()
            assertMasked(id, when, file: file, line: line)
        }
        reveal(id, file: file, line: line)
    }

    // MARK: The four screens

    func testTheAutodetectPage() {
        launch()
        openProviderList()
        UIPasteboard.general.string = "NEAR_AI_API_KEY=\(Self.key)"
        pause(0.6)
        tap(any("addKeys.paste"), "paste")
        pause(3)
        check("addKeys.reveal")
    }

    func testTheKeyFieldOfTheSetupForms() {
        launch()
        openProviderList()
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'near.ai'")).firstMatch, "near.ai")
        pause(1.6)
        type(Self.key, into: any("provider.keyField"))
        check("provider.showKey")
    }

    func testTheWebSearchKeyField() {
        launch()
        ProductE2E.openSettings(app)
        let search = any("settings.search")
        if search.waitForExistence(timeout: 3) { search.tap() } else { app.staticTexts["search"].firstMatch.tap() }
        XCTAssertTrue(any("search.showKey").waitForExistence(timeout: 10), "no key field in search settings")
        type(Self.key, into: app.secureTextFields.firstMatch)
        check("search.showKey")
    }

    /// The card over the composer when the place has no key: the one under a refused send is the same view.
    func testTheSendTimeKeyCard() {
        launch(["UITEST_SEED_PRESET": "brave", "UITEST_SEED_NO_KEY": "1"])
        ProductE2E.typeIntoComposer(app, "what is the capital of france?")
        ProductE2E.send(app)
        XCTAssertTrue(any("keyFix.field").waitForExistence(timeout: 10), "the key card did not appear")
        type(Self.key, into: any("keyFix.field"))
        check("keyFix.showKey")
    }
}
#endif
