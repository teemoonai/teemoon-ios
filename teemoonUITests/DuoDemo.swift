//
//  DuoDemo.swift
//  teemoonUITests
//
//  One launch for the Duo suites: the demo chats (UITEST_SEED_THREADS) on near.ai's current default model, with
//  an offline attestation seed, so the stills match Android's set. Nothing is sent or spent: the seed never reaches a
//  server, and no test here sends.
//

import XCTest

enum DuoDemo {
    /// near.ai's starting model (`Provider.nearAI.model`, the maintainer's pick of 2026-12-27; read off its live /v1/models
    /// on 2026-12-18). Not GLM-5.1, which near.ai no longer serves.
    static let model = "deepseek-ai/DeepSeek-V4.1-Flash-1214"
    /// What the model chip says for it, matched without case.
    static let modelLabel = "deepseek"

    /// The app's themes (ThemeID raw values), in the appearance page's order.
    static let appThemes = ["teemoon", "mochi", "napCat", "pond", "slowSloth", "axolotl", "shiba"]

    /// `theme`: light or dark. `appTheme`: a ThemeID raw value; nil keeps the default.
    /// `textSize`: a UIContentSizeCategory's raw value; nil keeps the simulator's.
    static func launch(theme: String = "light", appTheme: String? = nil, model: String = DuoDemo.model,
                       textSize: String? = nil) -> XCUIApplication {
        var arguments = ["--uitesting", "-appColorScheme", theme]
        if let appTheme { arguments += ["-appTheme", appTheme] }
        if let textSize { arguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        // The model's own host, as near.ai names it: DeepSeek-V4.1-Flash-1214 is deepseek-v4-1-flash-1214.
        ProductE2E.answerNearAIReportsBusy(from: [(model.split(separator: "/").last ?? "").lowercased().replacingOccurrences(of: ".", with: "-")])
        return ProductE2E.launch(arguments: arguments, environment: [
            "UITEST_SEED_THREADS": "1",
            "UITEST_SEED_NEARAI_MODEL": model,
            "UITEST_SEED_ATTESTATION": "ok",
        ])
    }

    /// The newest demo chat's row (cell 0 is a date header).
    static func firstChatRow(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'threads.row.'")).firstMatch
    }

    static func openFirstChat(_ app: XCUIApplication) {
        let row = firstChatRow(app)
        if row.waitForExistence(timeout: 5), row.isHittable {
            row.tap()
        } else {
            let cell = app.cells.element(boundBy: 1)
            if cell.waitForExistence(timeout: 3) { cell.tap() }
        }
    }

    /// The sidebar button: "Hide Sidebar" while it is up, "Show Sidebar" once folded. At regular width it is the app's
    /// own, in its band; elsewhere the system's.
    static func sidebarButton(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'duo.sidebarToggle' OR label CONTAINS[c] 'sidebar' OR identifier CONTAINS[c] 'ToggleSidebar'"))
            .firstMatch
    }

    /// The band's two parts at regular width (SplitBand): the sidebar's and the chat's.
    static let bandIDs = ["duo.band.sidebar", "duo.band.chat"]

    /// The sidebar's search: the app's own field at regular width, the system's in the phone's sheet.
    static func sidebarSearch(_ app: XCUIApplication) -> XCUIElement {
        let own = app.textFields["threads.search"].firstMatch
        return own.exists ? own : app.searchFields.firstMatch
    }

    /// Takes the software keyboard down: the app focuses the composer at launch in both layouts (android's launch focus
    /// could not be read from here, 2026-12-18), and on an iPad-width window the keyboard covers the composer row.
    /// The keyboard's own hide key first; else a slow drag down the transcript, which dismisses it interactively.
    static func dropKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        let hide = app.keyboards.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'hide keyboard' OR label CONTAINS[c] 'dismiss'")).firstMatch
        if hide.exists, hide.isHittable {
            hide.tap()
        } else {
            let w = app.windows.firstMatch
            let start = w.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3))
            let end = w.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.95))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 300, thenHoldForDuration: 0.3)
        }
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 0"), object: app.keyboards)
        _ = XCTWaiter.wait(for: [gone], timeout: 3)
    }

    /// Two columns, by the app's own rule (WindowLayout.splitFromShortSide), and wide enough for the 375 list: a large
    /// iPhone on its side is as wide as the Duo and stays one column.
    static func isWide(_ app: XCUIApplication) -> Bool {
        let frame = Self.window(app)
        return frame.width >= 900 && frame.height >= 600
    }

    /// The window the app draws in. On the Duo unfolded that is the inner display; XCUIScreen.main is the cover.
    static func window(_ app: XCUIApplication) -> CGRect { app.windows.firstMatch.frame }
}
