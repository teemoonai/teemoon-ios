//
//  DuoBandAlignmentUITests.swift
//  teemoonUITests
//
//   Duo polish, read off the real frames at regular width (the iPhone Duo unfolded, 951 x 669 pt; an iPad-width
//  window works too). Skips below 900 pt: compact width is today's phone and has none of this.
//
//  Call 2: both columns' top bars are one 58 pt band, and every item in it is centred on one line (±0.5).
//  Call 6: settings is the chat bar's trailing item on that line (an earlier build dropped it to x 888, y 130 to 166, under
//  the time); folded, compose joins the chat bar. Calls 3–5: sidebar 375, selection inset 20 a side on the rows'
//  edges, search at the sidebar's bottom with the list ending above it. Calls 8–9: the composer on the transcript's
//  edges (the box itself: WideComposerUITests), the character standing on its top edge.
//

import XCTest

final class DuoBandAlignmentUITests: XCTestCase {
    private let tolerance: CGFloat = 0.5

    override func setUp() {
        continueAfterFailure = true
    }

    private func launchWide(theme: String = "light") throws -> XCUIApplication {
        let app = DuoDemo.launch(theme: theme)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "no window")
        let width = DuoDemo.window(app).width
        try XCTSkipUnless(DuoDemo.isWide(app), "needs the Duo unfolded or an iPad-width window; this one is \(width) pt")
        DuoDemo.openFirstChat(app)
        XCTAssertTrue(app.buttons["chat.settings"].waitForExistence(timeout: 10), "no settings button")
        sleep(1)
        return app
    }

    // MARK: the band

    /// The band's parts at the window's top: split draws its own (the system bar stays 54 whatever it holds).
    private func bandParts(_ app: XCUIApplication) -> [XCUIElement] {
        let window = DuoDemo.window(app)
        return DuoDemo.bandIDs.map { app.descendants(matching: .any)[$0].firstMatch }
            .filter { $0.exists && $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.minY < window.minY + 60 }
    }

    private func bars(_ app: XCUIApplication) -> [CGRect] { bandParts(app).map(\.frame) }

    /// Fails for every bar or bar item off the band; returns the band and its line.
    @discardableResult
    private func assertOneBand(_ app: XCUIApplication, _ context: String,
                               file: StaticString = #filePath, line: UInt = #line) -> (band: CGRect, line: CGFloat) {
        let window = DuoDemo.window(app)
        let tops = bars(app)
        XCTAssertFalse(tops.isEmpty, "\(context): no top bar", file: file, line: line)
        guard let first = tops.first else { return (.zero, 0) }
        for bar in tops {
            XCTAssertEqual(bar.height, 58, accuracy: tolerance, "\(context): a bar \(bar) is not 58 tall", file: file, line: line)
            XCTAssertEqual(bar.minY, first.minY, accuracy: tolerance, "\(context): bars not level: \(tops)", file: file, line: line)
        }
        let band = CGRect(x: window.minX, y: first.minY, width: window.width, height: first.height)

        var items: [(name: String, frame: CGRect)] = []
        // The band's id is on its background, not a container: its items are the buttons that lie in it.
        for button in app.buttons.allElementsBoundByIndex where button.frame.minY < band.maxY {
            let f = button.frame
            // Whole in the band: a transcript button scrolled under its edge is not a band item.
            guard f.width > 0, f.height > 0, band.insetBy(dx: 0, dy: -tolerance).contains(f) else { continue }
            items.append((button.label.isEmpty ? button.identifier : button.label, f))
        }
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        if title.exists { items.append(("title block", title.frame)) }
        let settings = app.buttons["chat.settings"].firstMatch
        if settings.exists { items.append(("settings", settings.frame)) }

        XCTAssertFalse(items.isEmpty, "\(context): nothing in the band", file: file, line: line)
        guard !items.isEmpty else { return (band, 0) }
        // The system's own sidebar button sets the line; the measured Duo puts it at y 48.
        let centres = items.map { $0.frame.midY }.sorted()
        let reference = items.first { $0.name.localizedCaseInsensitiveContains("sidebar") }?.frame.midY
            ?? centres[centres.count / 2]
        for item in items {
            XCTAssertTrue(band.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)),
                          "\(context): \(item.name) at \(item.frame) is outside the band \(band)", file: file, line: line)
            XCTAssertEqual(item.frame.midY, reference, accuracy: tolerance,
                           "\(context): \(item.name) at \(item.frame) is off the band's line y \(reference)", file: file, line: line)
        }
        return (band, reference)
    }

    private func sidebarBar(_ app: XCUIApplication) -> CGRect? {
        let part = app.descendants(matching: .any)["duo.band.sidebar"].firstMatch
        return part.exists ? part.frame : nil
    }

    func testOneBandWithTheSidebarUp() throws {
        let app = try launchWide()
        let (band, _) = assertOneBand(app, "sidebar up")
        let settings = app.buttons["chat.settings"].frame
        let sidebar = try XCTUnwrap(sidebarBar(app), "no sidebar bar")
        XCTAssertGreaterThanOrEqual(settings.minX, sidebar.maxX, "settings must sit in the chat column's bar")
        XCTAssertLessThanOrEqual(settings.maxY, band.maxY, "settings dropped under the band")
        XCTAssertFalse(app.buttons["chat.compose"].exists, "compose stays in the sidebar while it is up")
    }

    func testOneBandWithTheSidebarFolded() throws {
        let app = try launchWide()
        let toggle = DuoDemo.sidebarButton(app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no sidebar button")
        toggle.tap()
        sleep(1)
        let (band, line) = assertOneBand(app, "sidebar folded")
        let compose = app.buttons["chat.compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 3), "compose did not join the chat bar")
        XCTAssertEqual(compose.frame.midY, line, accuracy: tolerance, "compose off the line")
        XCTAssertLessThanOrEqual(app.buttons["chat.settings"].frame.maxY, band.maxY, "settings dropped under the band")
        // Back again: the sidebar's own compose returns and the chat bar's goes.
        DuoDemo.sidebarButton(app).tap()
        sleep(1)
        XCTAssertFalse(app.buttons["chat.compose"].exists, "compose stayed in the chat bar with the sidebar up")
    }

    // MARK: sidebar

    func testSidebarWidthSelectionAndSearch() throws {
        let app = try launchWide()
        let window = DuoDemo.window(app)
        let sidebar = try XCTUnwrap(sidebarBar(app), "no sidebar bar")
        XCTAssertEqual(sidebar.width, 375, accuracy: tolerance, "call 3: the sidebar is 375 from a 900 pt window")

        let selected = app.cells.matching(NSPredicate(format: "selected == true")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 3), "no selected row")
        let s = selected.frame
        XCTAssertEqual(s.minX, sidebar.minX + 20, accuracy: tolerance, "call 4: selection 20 in from the leading edge")
        XCTAssertEqual(sidebar.maxX - s.maxX, 20, accuracy: tolerance, "call 4: selection 20 in from the trailing edge")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'threads.row.'"))
        let other = app.cells.matching(NSPredicate(format: "selected == false")).allElementsBoundByIndex
            .first { $0.frame.minY > s.maxY && $0.frame.maxX <= sidebar.maxX && $0.frame.height > 50 }
        if let other {
            XCTAssertEqual(other.frame.minX, s.minX, accuracy: tolerance, "call 4: the selection on the rows' edge")
            XCTAssertEqual(other.frame.width, s.width, accuracy: tolerance)
        } else {
            XCTFail("no unselected row to compare (\(rows.count) rows)")
        }

        // The composer has the keyboard here (launch focus): the sidebar's field stays at the foot under it.
        let search = DuoDemo.sidebarSearch(app)
        XCTAssertTrue(search.exists, "no search field")
        XCTAssertLessThan(search.frame.maxX, sidebar.maxX, "call 5: search is in the sidebar")
        XCTAssertGreaterThan(search.frame.minY, window.maxY - 90, "call 5: search at the sidebar's bottom")
    }

    // MARK: composer

    /// The transcript's first reply (not the composer's own text view).
    private func replyText(_ app: XCUIApplication) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "identifier != 'chat.composer'")).firstMatch
    }

    private func assertComposerOnTheTranscriptsEdges(_ app: XCUIApplication, _ context: String) {
        let card = app.descendants(matching: .any)["chat.composerCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "\(context): no composer")
        let reply = replyText(app)
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "\(context): no reply in the transcript")
        // The box is the phone's panel at the chat's width (2026-12-27), so it has the phone's margins: a few points inside
        // the text view's own frame where the pane is narrower than the text's 720 pt measure.
        XCTAssertLessThanOrEqual(card.frame.minX, reply.frame.minX + 4, "\(context): the composer starts at the text or before")
        XCTAssertGreaterThanOrEqual(card.frame.width, reply.frame.width - 4, "\(context): the composer is as wide as the text")
        let mascot = app.buttons["chat.jumpCharacter"]
        if mascot.exists {
            XCTAssertLessThanOrEqual(mascot.frame.maxX, card.frame.maxX + tolerance, "\(context): the mascot overhangs")
        }
    }

    /// The character stands on the message box's top edge or rises from behind it, never across it.
    func testTheCharacterStandsOnTheComposersLine() throws {
        for theme in ["light", "dark"] {
            let app = try launchWide(theme: theme)
            let card = app.descendants(matching: .any)["chat.composerCard"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5), "\(theme): no composer")
            let mascot = app.buttons["chat.jumpCharacter"]
            guard mascot.waitForExistence(timeout: 3) else { XCTFail("\(theme): no character on the default theme"); continue }
            // The lower part of a peeker is hidden behind the box; its frame reaches down there.
            XCTAssertLessThan(mascot.frame.minY, card.frame.minY - 20, "\(theme): the character \(mascot.frame) sits under the edge")
            XCTAssertGreaterThanOrEqual(mascot.frame.maxY, card.frame.minY - 1, "\(theme): the character \(mascot.frame) floats over the edge")
            assertComposerOnTheTranscriptsEdges(app, theme)
            app.terminate()
        }
    }

    /// Call 5: scrolled to its end, the list's last row and header end above the search field at the sidebar's foot.
    func testTheSidebarListEndsAboveTheSearchField() throws {
        let app = try launchWide()
        let sidebar = try XCTUnwrap(sidebarBar(app), "no sidebar bar")
        let search = DuoDemo.sidebarSearch(app)
        XCTAssertTrue(search.exists, "no search field")
        let list = app.collectionViews.allElementsBoundByIndex.first { $0.frame.minX <= sidebar.minX + 0.5 }
            ?? app.collectionViews.firstMatch
        for _ in 0..<6 { list.swipeUp(velocity: .fast) }
        sleep(1)
        let foot = search.frame.minY
        var checked = 0
        for item in list.cells.allElementsBoundByIndex + list.staticTexts.allElementsBoundByIndex {
            let f = item.frame
            guard f.height > 0, f.minX < sidebar.maxX, f.minY < foot else { continue }
            checked += 1
            XCTAssertLessThanOrEqual(f.maxY, foot + tolerance,
                                     "\(item.identifier.isEmpty ? item.label : item.identifier) at \(f) runs under the search field at y \(foot)")
        }
        XCTAssertGreaterThan(checked, 0, "nothing in the list above the search field")
    }
}
