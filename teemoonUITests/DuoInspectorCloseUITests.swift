//
//  DuoInspectorCloseUITests.swift
//  teemoonUITests
//
//   V2 polish: the where and trust inspectors close from a circled X in their own content, at the column's leading
//  edge, as android's where column does. V2 shipped them with no visible close: their toolbar X sat in the chat's
//  NavigationStack, whose bar split hides, and the same toolbar item had leaked into the phone's bar (
//  ChatLeadingPillUITests). Skips below 900 pt: compact width has no inspector.
//

import XCTest

final class DuoInspectorCloseUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launchWide(textSize: String? = nil) throws -> XCUIApplication {
        let app = DuoDemo.launch(theme: "light", textSize: textSize)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "no window")
        let width = DuoDemo.window(app).width
        try XCTSkipUnless(DuoDemo.isWide(app), "needs the Duo unfolded or an iPad-width window; this one is \(width) pt")
        DuoDemo.openFirstChat(app)
        XCTAssertTrue(app.composer.waitForExistence(timeout: 10), "no chat.composer")
        DuoDemo.dropKeyboard(app)
        sleep(1)
        return app
    }

    private func still(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The inspector's own close: one "close" button, inside the inspector's column, at its leading edge and top.
    private func assertCloseInColumn(_ app: XCUIApplication, _ context: String) -> XCUIElement {
        let close = app.buttons["inspector.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "\(context): no close in the inspector")
        XCTAssertEqual(close.label, "close", "\(context): the close's spoken label")
        let window = DuoDemo.window(app)
        let column = window.maxX - 390
        XCTAssertGreaterThanOrEqual(close.frame.minX, column - 1, "\(context): close at \(close.frame), not in the column")
        XCTAssertLessThan(close.frame.minX, column + 60, "\(context): close at \(close.frame), not at the leading edge")
        XCTAssertLessThan(close.frame.minY, window.minY + 120, "\(context): close at \(close.frame), not at the top")
        XCTAssertTrue(close.isHittable, "\(context): close not hittable")
        return close
    }

    /// The chat ends where the inspector starts, its row is all reachable and the model's name is readable.
    private func assertChatBeside(_ app: XCUIApplication, _ context: String) {
        let edge = DuoDemo.window(app).maxX - 390
        let send = app.buttons["chat.send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 3), "\(context): no send")
        XCTAssertLessThanOrEqual(send.frame.maxX, edge + 1, "\(context): the inspector lies over the chat")
        XCTAssertGreaterThanOrEqual(ProductE2E.whereChip(app).frame.width, 120, "\(context): the model's name is cut short")
    }

    private func listShown(_ app: XCUIApplication) -> Bool {
        let list = app.descendants(matching: .any)["duo.band.sidebar"].firstMatch
        return list.exists && list.frame.width > 0 && list.frame.maxX > DuoDemo.window(app).minX + 1
    }

    #if os(iOS)
    /// A window that narrows with the picker up, as an unfold does: the list folds and the picker lies beside the chat.
    @MainActor func testATurnToPortraitWithThePickerOpenKeepsItBesideTheChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "turns a 13-inch iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try launchWide()
        try XCTSkipUnless(DuoDemo.window(app).width >= 1165, "the list, the chat and the picker need 1165 pt")
        ProductE2E.whereChip(app).tap()
        sleep(1)
        XCTAssertTrue(listShown(app), "wide: the list folded though all three fit")
        assertChatBeside(app, "landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        try XCTSkipUnless(DuoDemo.isWide(app), "portrait is under 900 pt")
        XCTAssertFalse(listShown(app), "portrait: the list stayed")
        _ = assertCloseInColumn(app, "portrait")
        assertChatBeside(app, "portrait")
        still(app, "duo-v2-where-inspector-turned")
    }
    #endif

    func testWhereInspectorHasATitleAndClosesFromItsCircledX() throws {
        let app = try launchWide()
        let field = app.composer.frame.width
        ProductE2E.whereChip(app).tap()
        sleep(1)
        let close = assertCloseInColumn(app, "where")
        let title = app.staticTexts["inspector.title"].firstMatch
        XCTAssertTrue(title.exists, "where's inspector has no title")
        XCTAssertEqual(title.label.lowercased(), "where")
        still(app, "duo-v2-where-inspector-open")
        assertChatBeside(app, "where")
        XCTAssertEqual(listShown(app), DuoDemo.window(app).width >= 1165, "the list folds only when the three don't fit")
        XCTAssertLessThan(app.composer.frame.width, field, "the chat did not narrow for the inspector")

        close.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["inspector.close"].exists, "the inspector stayed open")
        XCTAssertEqual(app.composer.frame.width, field, accuracy: 1, "the chat did not widen back")
        XCTAssertTrue(listShown(app), "the list did not come back")
        still(app, "duo-v2-where-inspector-closed")
    }

    /// A page pushed in the picker has one header: back, its title and its own action; the X is the first page's.
    /// 2026-12-27: the system's bar is hidden at this width, so a key form had no way back and no save.
    func testAKeyFormInThePickerHasBackItsTitleAndSave() throws {
        let app = try launchWide()
        ProductE2E.whereChip(app).tap()
        sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'grok'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no grok row")
        for _ in 0..<4 where !row.isHittable { app.swipeUpInColumn() }
        row.tap()
        let back = app.buttons["inspector.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the key form has no way back")
        sleep(1)
        XCTAssertGreaterThanOrEqual(back.frame.minX, DuoDemo.window(app).maxX - 391, "the form left the picker's column")
        let titles = app.staticTexts.matching(identifier: "inspector.title")
        XCTAssertEqual(titles.count, 1, "one header, not two")
        XCTAssertNotEqual(titles.firstMatch.label.lowercased(), "where", "the first page's title stayed")
        XCTAssertFalse(app.buttons["inspector.close"].exists, "the X is the first page's")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label ==[c] 'save'")).count, 1, "one save")
        still(app, "duo-v2-key-form")
        back.tap()
        sleep(1)
        _ = assertCloseInColumn(app, "back on where")
        XCTAssertEqual(app.staticTexts["inspector.title"].firstMatch.label.lowercased(), "where")
    }

    /// One header in the picker's column, whatever page is up.
    private func assertPageInColumn(_ app: XCUIApplication, _ context: String) -> XCUIElement {
        let back = app.buttons["inspector.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "\(context): no way back in the panel")
        sleep(1)
        XCTAssertGreaterThanOrEqual(back.frame.minX, DuoDemo.window(app).maxX - 391, "\(context): the page left the column")
        XCTAssertEqual(app.staticTexts.matching(identifier: "inspector.title").count, 1, "\(context): one header, not two")
        XCTAssertTrue(app.composer.exists, "\(context): the page covers the chat")
        still(app, "duo-v2-page-\(context)")
        return back
    }

    private func tapRow(_ app: XCUIApplication, _ label: String) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no \(label) row")
        for _ in 0..<4 where !row.isHittable { app.swipeUpInColumn() }
        row.tap()
    }

    /// The other pages of the picker, one of them two deep: each stays in the column and goes back one step.
    func testEveryPageOfThePickerStaysInItsColumn() throws {
        let app = try launchWide()
        ProductE2E.whereChip(app).tap()
        sleep(1)
        tapRow(app, "connect a computer")
        assertPageInColumn(app, "computer").tap()
        sleep(1)
        tapRow(app, "near.ai")
        let models = assertPageInColumn(app, "models")
        XCTAssertTrue(app.textFields["inspector.search"].exists, "the model list lost its search")
        models.tap()
        sleep(1)
        tapRow(app, "add a cloud key")
        _ = assertPageInColumn(app, "add-cloud-key")
        tapRow(app, "fireworks")
        assertPageInColumn(app, "two-deep").tap()
        sleep(1)
        XCTAssertEqual(app.staticTexts["inspector.title"].firstMatch.label.lowercased(), "add cloud key", "back went too far")
        app.buttons["inspector.back"].firstMatch.tap()
        sleep(1)
        _ = assertCloseInColumn(app, "back on where")
    }

    // MARK: one line across list, chat and panel

    /// The list's button and "chats", then every item of the panel's header and the chat's buttons beside it.
    private func assertHeaderOnLine(_ app: XCUIApplication, _ context: String, button id: String, action: String? = nil,
                                    line: CGFloat, titleGap: CGFloat, inset: CGFloat) {
        let button = app.buttons[id].firstMatch, title = app.staticTexts["inspector.title"].firstMatch
        guard button.waitForExistence(timeout: 5), title.exists else { return XCTFail("\(context): no \(id) or no title") }
        sleep(1)
        var items = [(id, button.frame), ("title", title.frame), ("chat settings", app.buttons["chat.settings"].firstMatch.frame)]
        let toggle = DuoDemo.sidebarButton(app)
        if toggle.exists { items.append(("list button", toggle.frame)) }
        if let action {
            let save = app.buttons.matching(NSPredicate(format: "label ==[c] %@", action)).firstMatch
            if save.exists { items.append((action, save.frame)) } else { XCTFail("\(context): no \(action)") }
        }
        print("DUO header \(context): line \(line) " + items.map { "\($0.0) \($0.1.midY)" }.joined(separator: ", "))
        for (name, frame) in items { XCTAssertEqual(frame.midY, line, accuracy: 1, "\(context): \(name) at \(frame) is off the line") }
        XCTAssertEqual(title.frame.minX - button.frame.maxX, titleGap, accuracy: 1, "\(context): the title's gap is not \"chats\"'s")
        XCTAssertEqual(button.frame.minX - (DuoDemo.window(app).maxX - 390), inset, accuracy: 1, "\(context): not as far in as the list's button")
        still(app, "duo-v2-line-\(context)")
    }

    /// 2026-12-27, seen on android: the panel's X and title stood off the line of the list's and the chat's headers.
    func testThePanelsHeaderStandsOnTheListsAndTheChatsLine() throws {
        continueAfterFailure = true
        for (name, size) in [("default", nil), ("xxxl", "UICTContentSizeCategoryXXXL"),
                             ("ax3", "UICTContentSizeCategoryAccessibilityXL")] as [(String, String?)] {
            let app = try launchWide(textSize: size)
            let toggle = DuoDemo.sidebarButton(app), chats = app.staticTexts["chats"].firstMatch
            guard toggle.waitForExistence(timeout: 5), chats.exists else { XCTFail("\(name): no list header"); continue }
            let line = toggle.frame.midY, gap = chats.frame.minX - toggle.frame.maxX
            let inset = toggle.frame.minX - DuoDemo.window(app).minX
            XCTAssertEqual(chats.frame.midY, line, accuracy: 1, "\(name): \"chats\" is off its button's line")
            func check(_ page: String, _ button: String, _ action: String? = nil) {
                assertHeaderOnLine(app, "\(name)-\(page)", button: button, action: action, line: line, titleGap: gap, inset: inset)
            }
            ProductE2E.whereChip(app).tap()
            check("where", "inspector.close")
            for (row, page, action) in [("near.ai", "models", nil), ("grok", "key-form", "save")] as [(String, String, String?)] {
                let target = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", row)).firstMatch
                for _ in 0..<10 where !(target.exists && target.isHittable) { app.swipeUpInColumn() }
                guard target.exists, target.isHittable else { XCTFail("\(name): no \(row) row"); continue }
                target.tap()
                check(page, "inspector.back", action)
                app.buttons["inspector.back"].firstMatch.tap()
                sleep(1)
            }
            app.buttons["inspector.close"].firstMatch.tap()
            sleep(1)
            app.descendants(matching: .any)["chat.titleBlock"].firstMatch.tap()
            check("trust", "inspector.close")
            app.terminate()
        }
    }

    func testTrustInspectorHasATitleAndClosesFromItsCircledX() throws {
        let app = try launchWide()
        let field = app.composer.frame.width
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no title block")
        title.tap()
        sleep(1)
        let close = assertCloseInColumn(app, "trust")
        XCTAssertEqual(app.staticTexts["inspector.title"].firstMatch.label.lowercased(), "who can read this?")
        assertChatBeside(app, "trust")
        still(app, "duo-v2-trust-inspector-open")

        close.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["inspector.close"].exists, "the inspector stayed open")
        XCTAssertEqual(app.composer.frame.width, field, accuracy: 1, "the chat did not widen back")
    }
}

private extension XCUIApplication {
    /// Scrolls the inspector's 390 pt column, never the chat beside it.
    func swipeUpInColumn() {
        let frame = windows.firstMatch.frame
        let origin = windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let x = frame.width - 195
        origin.withOffset(CGVector(dx: x, dy: frame.height * 0.7))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: frame.height * 0.4)))
    }
}
