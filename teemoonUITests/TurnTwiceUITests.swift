//
//  TurnTwiceUITests.swift
//  teemoonUITests
//
//  protects: an ordinary iPhone, Plus and Pro Max included, is one column on its side as in 1.2.1 (the maintainer,
//  2026-12-27). Two columns there built the chat and its sheets anew at each turn: an open key form lost its text. Before
//  that ( 3e) the second turn came back with the list folded away. Run it on a Pro Max: only the large phones report
//  regular width on their side. Stills and the element tree of every step are attached. Nothing is sent: the demo chats
//  and an offline attestation seed.
//

#if os(iOS)
import XCTest

final class TurnTwiceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    /// A still and the element tree: landscape stills of this simulator come out clipped, the tree does not.
    private func still(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    private func turn(_ app: XCUIApplication, _ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    private func band(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// One column: no band of the wide layout, the chats button in the bar, the message box in reach.
    private func oneColumn(_ app: XCUIApplication, _ step: String) {
        XCTAssertFalse(band(app, "duo.band.sidebar").exists, "\(step): a list beside the chat")
        XCTAssertFalse(band(app, "duo.band.chat").exists, "\(step): the wide layout's band")
        XCTAssertTrue(app.buttons["list.bullet"].firstMatch.exists, "\(step): no chats button")
        XCTAssertTrue(ProductE2E.composer(app).exists, "\(step): no message box")
    }

    @MainActor func testAChatStaysOneColumnThroughTwoTurns() throws {
        let app = DuoDemo.launch(theme: "light")
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        DuoDemo.openFirstChat(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 10), "the chat never opened")
        still(app, "1-portrait-chat")
        for (n, way) in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeLeft].enumerated() {
            turn(app, way)
            still(app, "\(n + 2)-\(way == .portrait ? "portrait" : "landscape")")
            oneColumn(app, "turn \(n + 1)")
        }
    }

    /// A key form opened from the picker keeps its text through a turn and back.
    @MainActor func testAKeyFormKeepsItsTextThroughATurn() throws {
        let app = DuoDemo.launch(theme: "light")
        let chip = ProductE2E.whereChip(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "no model chip")
        DuoDemo.dropKeyboard(app)
        chip.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'grok'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no grok row")
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars.buttons["save"].firstMatch.waitForExistence(timeout: 5), "no key form")
        let field = app.secureTextFields.firstMatch.exists ? app.secureTextFields.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no key field")
        field.tap()
        field.typeText("xai-uitest-half")
        let typed = field.value as? String
        still(app, "form-1-portrait")
        turn(app, .landscapeLeft)
        still(app, "form-2-landscape")
        turn(app, .portrait)
        still(app, "form-3-portrait-again")
        XCTAssertTrue(app.navigationBars.buttons["save"].firstMatch.exists, "the turn closed the key form")
        XCTAssertEqual(field.value as? String, typed, "the turn took the typed text")
    }
}
#endif
