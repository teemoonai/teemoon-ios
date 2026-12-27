//
//  DuoReferenceCaptureUITests.swift
//  teemoonUITests
//
//  Reference capture for the iPhone Duo polish round: Apple's own two-column apps and teemoon, unfolded, the same
//  states, screenshots plus the accessibility frames of every bar, button, field, cell and text. Simulator only, no
//  network, no account. Opt-in: runs only when DUO_OUT names an output folder (TEST_RUNNER_DUO_OUT).
//
//  Host side: tools/duo_capture.sh answers each `<name>.req` with the inner display's screenshot and runs the test;
//  tools/duo_measure.py turns the JSON frames into MEASUREMENTS.md's tables. teemoon runs on the demo chats on
//  near.ai's default model (DuoDemo) as `teemoon-<size>` (DUO_SIZE: fold or ipad, Android's set): list shown with a
//  chat open, sidebar hidden, searching, the composer's + menu and the keyboard (test3Teemoon); and per app theme as
//  `teemoon-<size>-theme-<id>`, list shown and sidebar hidden (test4ThemeSelection); V2's surfaces as
//  `teemoon-<size>-v2` (test5V2Surfaces); the wide look in two themes as `teemoon-<size>-wide-<theme>` (test6WideLook);
//  the list and the panel beside the chat in every theme, and one sheet of them all (test7PaneTones).
//

#if canImport(UIKit)
import UIKit
#endif
import XCTest

final class DuoReferenceCaptureUITests: XCTestCase {
    private var out: URL!
    private var theme = "light"
    /// fold (the Duo unfolded) or ipad: the stills' size, in their names.
    private var size = "fold"

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["DUO_OUT"], !dir.isEmpty else { throw XCTSkip("DUO_OUT not set") }
        out = URL(fileURLWithPath: dir)
        theme = env["DUO_THEME"] ?? "light"
        size = env["DUO_SIZE"].flatMap { $0.isEmpty ? nil : $0 } ?? "fold"
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        continueAfterFailure = true
    }

    // MARK: - capture

    private func save(_ app: XCUIApplication, _ name: String, _ state: String) {
        sleep(1)
        let base = "\(name)_\(state)_\(theme)"
        // The inner display is not XCUIScreen.main (that is the cover, off when unfolded): ask the host watcher for
        // `simctl io --display=primary-1` and wait for it.
        let req = out.appending(path: base + ".req"), png = out.appending(path: base + ".png")
        try? Data().write(to: req)
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: png.path) { usleep(250_000) }
        var rows: [[String: Any]] = []
        if let snap = try? app.snapshot() { walk(snap, depth: 0, into: &rows) }
        let doc: [String: Any] = ["app": name, "state": state, "theme": theme,
                                  "window": rect(app.windows.firstMatch.frame), "elements": rows]
        if let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appending(path: base + ".json"))
        }
        try? app.debugDescription.write(to: out.appending(path: base + ".tree.txt"), atomically: true, encoding: .utf8)
    }

    private static let kept: Set<XCUIElement.ElementType> = [
        .button, .navigationBar, .toolbar, .searchField, .textField, .textView, .cell, .staticText, .collectionView,
        .table, .scrollView, .window, .segmentedControl, .image, .other, .tabBar, .sheet, .keyboard, .popover,
    ]

    private func walk(_ s: XCUIElementSnapshot, depth: Int, into rows: inout [[String: Any]]) {
        let f = s.frame
        if Self.kept.contains(s.elementType), f.width > 0, f.height > 0,
           !(s.elementType == .other && s.identifier.isEmpty && s.label.isEmpty) {
            rows.append(["type": typeName(s.elementType), "id": s.identifier, "label": s.label,
                         "depth": depth, "frame": rect(f), "selected": s.isSelected])
        }
        for c in s.children { walk(c, depth: depth + 1, into: &rows) }
    }

    private func rect(_ f: CGRect) -> [Double] {
        [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)].map { ($0 * 10).rounded() / 10 }
    }

    private func typeName(_ t: XCUIElement.ElementType) -> String {
        switch t {
        case .button: "button"; case .navigationBar: "navigationBar"; case .toolbar: "toolbar"
        case .searchField: "searchField"; case .textField: "textField"; case .textView: "textView"
        case .cell: "cell"; case .staticText: "staticText"; case .collectionView: "collectionView"
        case .table: "table"; case .scrollView: "scrollView"; case .window: "window"
        case .segmentedControl: "segmentedControl"; case .image: "image"; case .other: "other"
        case .tabBar: "tabBar"; case .sheet: "sheet"; case .keyboard: "keyboard"; case .popover: "popover"
        default: "t\(t.rawValue)"
        }
    }

    // MARK: - helpers

    private func sidebarButton(_ app: XCUIApplication) -> XCUIElement? {
        let p = NSPredicate(format: "label CONTAINS[c] 'sidebar' OR identifier CONTAINS[c] 'sidebar' OR identifier CONTAINS[c] 'ToggleSidebar'")
        let b = app.buttons.matching(p).firstMatch
        return b.waitForExistence(timeout: 2) ? b : nil
    }

    private func tapFirstCell(_ app: XCUIApplication) {
        let cell = app.cells.firstMatch
        if cell.waitForExistence(timeout: 3), cell.isHittable { cell.tap() }
    }

    private func dismissKeyboardAndSheets(_ app: XCUIApplication) {
        for label in ["Cancel", "Close", "Done"] {
            let b = app.buttons[label]
            if b.exists, b.isHittable { b.tap(); sleep(1); return }
        }
    }

    /// Sidebar open with an item selected, sidebar hidden, search active; then app-specific extras.
    private func standard(_ app: XCUIApplication, _ name: String, select: ((XCUIApplication) -> Void)? = nil) {
        sleep(3)
        save(app, name, "0-launch")
        (select ?? tapFirstCell)(app)
        DuoDemo.dropKeyboard(app)
        save(app, name, "a-sidebar-open-selected")
        if let b = sidebarButton(app) {
            b.tap(); sleep(1)
            save(app, name, "b-sidebar-hidden")
            if let b2 = sidebarButton(app) { b2.tap(); sleep(1) }
        } else {
            print("DUO \(name): no sidebar toggle found; swiping the column divider")
            let w = app.windows.firstMatch
            let from = w.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.5))
            from.press(forDuration: 0.1, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)))
            sleep(1)
            save(app, name, "b-sidebar-hidden-swipe")
            let edge = w.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.5))
            edge.press(forDuration: 0.1, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)))
            sleep(1)
        }
        _ = app.textFields["threads.search"].waitForExistence(timeout: 2)
        let search = DuoDemo.sidebarSearch(app)
        if search.waitForExistence(timeout: 2) {
            if search.isHittable { search.tap() } else { app.swipeDown(); sleep(1); if search.isHittable { search.tap() } }
            save(app, name, "c-search-active")
            dismissKeyboardAndSheets(app)
        } else {
            print("DUO \(name): no search field")
        }
    }

    /// First-run sheets (What's New, Apple Account, the contacts-sharing prompt) cover the layout: clear them.
    private func dismissFirstRun(_ app: XCUIApplication, _ name: String) {
        for _ in 0..<4 {
            sleep(2)
            var tapped = false
            for label in ["Continue", "Not Now", "Don't Allow", "Close", "Cancel", "Share All 6 Contacts"] {
                let b = app.buttons[label]
                if b.exists, b.isHittable { b.tap(); tapped = true; print("DUO dismissed \(label)"); break }
            }
            let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for label in ["Don't Allow", "Not Now"] where !tapped {
                let b = sb.buttons[label]
                if b.exists { b.tap(); tapped = true; print("DUO dismissed springboard \(label)") }
            }
            if !tapped { break }
        }
        // Remote-view sheets the app's tree can't see, measured on this run's stills (points in the 951x669 window).
        let taps: [String: CGPoint] = ["settings": CGPoint(x: 188, y: 47), "reminders": CGPoint(x: 431, y: 607)]
        if let pt = taps[name] {
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: pt.x, dy: pt.y)).tap()
            print("DUO tapped sheet at \(pt) for \(name)"); sleep(2)
        }
    }

    private func appleApp(_ id: String, _ name: String) {
        let app = XCUIApplication(bundleIdentifier: id)
        ProductE2E.start(app)  // : every UI-test launch goes through the one helper; an Apple app ignores the guard flag
        guard app.wait(for: .runningForeground, timeout: 10) else { print("DUO \(name): did not launch"); return }
        dismissFirstRun(app, name)
        standard(app, name)
        app.terminate()
    }

    // MARK: - tests

    func test1Messages() {
        let app = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        ProductE2E.start(app)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(3)
        save(app, "messages", "0-launch")
        // No account: typed messages stay local ("not delivered"), enough for a long thread to look at.
        tapFirstCell(app)
        let entry = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        if entry.waitForExistence(timeout: 3) {
            entry.tap()
            let lines = ["Are we still on for Saturday?",
                         "I can bring the long folding table and the extra chairs from the garage if that helps with the seating plan.",
                         "Also, what time should people arrive?", "Let me know about parking too.",
                         "One more thing: the bakery said the cake will be ready by eleven, so someone needs to pick it up before lunch."]
            for l in lines {
                entry.typeText(l)
                let send = app.buttons["sendButton"]
                if send.waitForExistence(timeout: 2) { send.tap() }
                sleep(1)
            }
            save(app, "messages", "e-keyboard-up")
        } else {
            print("DUO messages: no entry field")
        }
        let compose = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'compose' OR identifier CONTAINS[c] 'compose'")).firstMatch
        if compose.waitForExistence(timeout: 2) {
            compose.tap(); sleep(2)
            save(app, "messages", "d-compose-sheet")
            dismissKeyboardAndSheets(app)
        } else {
            print("DUO messages: no compose button in the AX tree")
        }
        standard(app, "messages")
        app.terminate()
    }

    func test2OtherApple() {
        let apps: [(String, String)] = [
            ("com.apple.reminders", "reminders"), ("com.apple.DocumentsApp", "files"), ("com.apple.Preferences", "settings"),
            ("com.apple.mobilecal", "calendar"), ("com.apple.mobileslideshow", "photos"), ("com.apple.MobileAddressBook", "contacts"),
            // Notes and Mail are not installed on this simulator runtime (launch fails), so they are not listed.
        ]
        let only = ProcessInfo.processInfo.environment["DUO_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        for (id, name) in apps where only?.contains(name) ?? true { appleApp(id, name) }
    }

    /// Android's set for one size and mode: list shown, sidebar hidden, searching, the composer, its + menu, the keyboard.
    func test3Teemoon() {
        let name = "teemoon-\(size)"
        let app = DuoDemo.launch(theme: theme)
        standard(app, name, select: DuoDemo.openFirstChat)
        DuoDemo.openFirstChat(app)
        DuoDemo.dropKeyboard(app)
        save(app, name, "d-composer")
        let plus = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["chat.plusMenu", "chat.attach"])).firstMatch
        if plus.waitForExistence(timeout: 2) {
            plus.tap(); sleep(1)
            save(app, name, "f-plus-menu")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.3)).tap(); sleep(1)
        } else {
            print("DUO \(name): no + menu (compact width?)")
        }
        let field = app.textViews["chat.composer"]
        if field.waitForExistence(timeout: 3) {
            field.tap(); sleep(2)
            save(app, name, "e-keyboard-up")
        }
        app.terminate()
    }

    /// The selected row and the composer in every theme (the maintainer's call, 2026-12-18): per theme, for this run's light or dark, the
    /// sidebar up with the newest demo chat open, then the sidebar hidden. DUO_APP_THEMES narrows ("mochi,pond").
    func test4ThemeSelection() {
        let only = ProcessInfo.processInfo.environment["DUO_APP_THEMES"].flatMap { $0.isEmpty ? nil : $0 }
            .map { Set($0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }) }
        for appTheme in DuoDemo.appThemes where only?.contains(appTheme) ?? true {
            let name = "teemoon-\(size)-theme-\(appTheme)"
            let app = DuoDemo.launch(theme: theme, appTheme: appTheme)
            sleep(3)
            DuoDemo.openFirstChat(app)
            DuoDemo.dropKeyboard(app)
            save(app, name, "a-sidebar-open-selected")
            let toggle = DuoDemo.sidebarButton(app)
            if toggle.waitForExistence(timeout: 2) {
                toggle.tap(); sleep(1)
                save(app, name, "b-sidebar-hidden")
            } else {
                print("DUO \(name): no sidebar toggle")
            }
            app.terminate()
        }
    }

    /// V2's surfaces at this run's size: the chat with the sidebar and hidden, where in the inspector, model info
    /// off the chip, settings in two columns, attach above +. On a compact run (the Duo folded, an iPhone) the same
    /// taps show today's sheets; `v2-g-where` is then the compact where.
    func test5V2Surfaces() {
        let name = "teemoon-\(size)-v2"
        let app = DuoDemo.launch(theme: theme)
        sleep(3)
        DuoDemo.openFirstChat(app)
        DuoDemo.dropKeyboard(app)
        save(app, name, "a-chat-sidebar")
        let toggle = DuoDemo.sidebarButton(app)
        if toggle.waitForExistence(timeout: 2) {
            toggle.tap(); sleep(1)
            save(app, name, "b-chat-hidden")
            let field = app.textViews["chat.composer"]
            if field.isHittable {
                field.tap(); sleep(2)
                save(app, name, "b-chat-hidden-keyboard")
                DuoDemo.dropKeyboard(app)
            }
            if DuoDemo.sidebarButton(app).waitForExistence(timeout: 2) { DuoDemo.sidebarButton(app).tap(); sleep(1) }
        }
        let chip = app.descendants(matching: .any)["chat.whereChip"].firstMatch
        if chip.waitForExistence(timeout: 3) {
            chip.tap(); sleep(1)
            save(app, name, "g-where")
            let field = app.textViews["chat.composer"]
            if app.buttons["inspector.close"].exists, field.isHittable {
                field.tap(); sleep(2)
                save(app, name, "g-where-keyboard")
                DuoDemo.dropKeyboard(app)
            }
            let close = app.buttons["close"].firstMatch
            if close.waitForExistence(timeout: 2) { close.tap(); sleep(1) }
            chip.press(forDuration: 1.0); sleep(1)
            let info = app.buttons["model info"].firstMatch
            if info.waitForExistence(timeout: 2) {
                info.tap(); sleep(2)
                save(app, name, "h-model-info")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)).tap(); sleep(1)
                dismissKeyboardAndSheets(app)
            }
        } else {
            print("DUO \(name): no where chip")
        }
        let title = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        if title.waitForExistence(timeout: 2) {
            title.tap(); sleep(2)
            save(app, name, "k-trust")
            // The sheet's toolbar X when compact; the inspector's own header X at regular width.
            let close = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["attestation.close", "inspector.close"]))
                .firstMatch
            if close.waitForExistence(timeout: 2) { close.tap(); sleep(1) }
        }
        let gear = app.buttons["chat.settings"].firstMatch
        if gear.waitForExistence(timeout: 2) {
            gear.tap(); sleep(2)
            save(app, name, "i-settings")
            let close = app.buttons["settings.close"].firstMatch
            if close.waitForExistence(timeout: 2) { close.tap(); sleep(1) }
        }
        let plus = app.descendants(matching: .any)["chat.plusMenu"].firstMatch
        let attach = app.buttons["chat.attach"].firstMatch
        if plus.waitForExistence(timeout: 2) {
            plus.tap(); sleep(1)
            let item = app.buttons["attach images"].firstMatch
            if item.waitForExistence(timeout: 2) { item.tap(); sleep(2) }
            save(app, name, "j-attach")
        } else if attach.waitForExistence(timeout: 2) {
            attach.tap(); sleep(2)
            save(app, name, "j-attach")
        }
        app.terminate()
    }

    /// The wide look for a before and after: the list shown, hidden, the picker beside the chat, and a draft of several
    /// lines: the default's light, mochi's dark and nap cat; then a name too long for the list shown, and the largest
    /// standard text. Stills `teemoon-<size>-wide-<look>_<state>`.
    func test6WideLook() {
        let long = "deepseek-ai/DeepSeek-V4.1-Flash-1214-abliterated"
        wideLook("teemoon", appTheme: "teemoon", scheme: "light")
        wideLook("mochi", appTheme: "mochi", scheme: "dark")
        wideLook("napCat", appTheme: "napCat", scheme: "light")
        wideLook("teemoon-long-name", appTheme: "teemoon", scheme: "light", model: long)
        wideLook("teemoon-large-text", appTheme: "teemoon", scheme: "light", textSize: "UICTContentSizeCategoryXXXL")
    }

    private func wideLook(_ look: String, appTheme: String, scheme: String, model: String = DuoDemo.model,
                          textSize: String? = nil) {
        theme = scheme
        let name = "teemoon-\(size)-wide-\(look)"
        let app = DuoDemo.launch(theme: scheme, appTheme: appTheme, model: model, textSize: textSize)
        sleep(3)
        DuoDemo.openFirstChat(app)
        DuoDemo.dropKeyboard(app)
        save(app, name, "1-list-shown")
        let toggle = DuoDemo.sidebarButton(app)
        if toggle.waitForExistence(timeout: 2) {
            toggle.tap(); sleep(1)
            save(app, name, "2-list-hidden")
            DuoDemo.sidebarButton(app).tap(); sleep(1)
        } else {
            print("DUO \(name): no sidebar toggle")
        }
        let field = app.textViews["chat.composer"], chip = ProductE2E.whereChip(app)
        if field.waitForExistence(timeout: 3), chip.exists {
            let before = chip.frame.width
            field.tap()
            field.typeText("so what would I check myself, and in which order would you do it")
            save(app, name, "3-draft")
            XCTAssertEqual(ProductE2E.whereChip(app).frame.width, before, accuracy: 1, "\(name): the chip moved while typing")
            DuoDemo.dropKeyboard(app)
        }
        if chip.waitForExistence(timeout: 3) {
            chip.tap(); sleep(2)
            save(app, name, "4-picker-open")
        } else {
            print("DUO \(name): no where chip")
        }
        app.terminate()
    }

    /// Both panes beside the chat in every theme, for this run's light or dark: the list and the chat, then the chat and
    /// the panel (where). Stills `teemoon-<size>-panes-<theme>_<state>`, and all of them on one sheet, a theme a row:
    /// `teemoon-<size>-panes-<light|dark>.png`. DUO_APP_THEMES narrows, as in test4ThemeSelection.
    func test7PaneTones() {
        let only = ProcessInfo.processInfo.environment["DUO_APP_THEMES"].flatMap { $0.isEmpty ? nil : $0 }
            .map { Set($0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }) }
        let themes = DuoDemo.appThemes.filter { only?.contains($0) ?? true }
        let states = ["1-list-chat", "2-chat-panel"]
        for appTheme in themes {
            let name = "teemoon-\(size)-panes-\(appTheme)"
            let app = DuoDemo.launch(theme: theme, appTheme: appTheme)
            sleep(3)
            DuoDemo.openFirstChat(app)
            DuoDemo.dropKeyboard(app)
            save(app, name, states[0])
            let window = DuoDemo.window(app)
            let list = app.descendants(matching: .any)["duo.band.sidebar"].firstMatch.frame
            #if canImport(UIKit)
            assertCleanEdge(name, states[0], at: list.maxX - window.minX, of: window.width)
            #endif
            let chip = ProductE2E.whereChip(app)
            if chip.waitForExistence(timeout: 3) { chip.tap(); sleep(2) }
            XCTAssertTrue(app.buttons["inspector.close"].exists, "\(name): no panel beside the chat")
            save(app, name, states[1])
            #if canImport(UIKit)
            assertCleanEdge(name, states[1], at: window.width - 390, of: window.width)
            #endif
            app.terminate()
        }
        #if canImport(UIKit)
        sheet(themes, states)
        #endif
    }

    #if canImport(UIKit)
    /// The two tones meet with nothing between them: no divider of the system's at the list's edge or the panel's. Read on
    /// one line near the still's top, over the band, where both sides are plain ground. One blended pixel is a scaled still's.
    private func assertCleanEdge(_ name: String, _ state: String, at edge: CGFloat, of width: CGFloat) {
        let path = out.appending(path: "\(name)_\(state)_\(theme).png").path
        guard let image = UIImage(contentsOfFile: path)?.cgImage else { return XCTFail("\(name) \(state): no still") }
        let w = image.width, scale = CGFloat(w) / width
        var line = [UInt8](repeating: 0, count: w * 4)
        line.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: w, height: 1, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            // The context is one pixel high: slide the image so its row at 4 pt lands there.
            let row = Int(4 * scale)
            context?.draw(image, in: CGRect(x: 0, y: -(image.height - 1 - row), width: w, height: image.height))
        }
        func colour(_ x: Int) -> [Int] { (0..<3).map { Int(line[min(max(x, 0), w - 1) * 4 + $0]) } }
        func same(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 1 } }
        let at = Int((edge * scale).rounded()), reach = Int(6 * scale)
        let left = colour(at - reach), right = colour(at + reach)
        let odd = (at - reach...at + reach).map(colour).filter { !same($0, left) && !same($0, right) }
        print("DUO edge \(name) \(state): \(left) | \(right), between them \(odd)")
        XCTAssertFalse(same(left, right), "\(name) \(state): the pane has the chat's own tone")
        XCTAssertLessThanOrEqual(odd.count, 1, "\(name) \(state): a line of \(odd) between the panes")
    }

    private func sheet(_ themes: [String], _ states: [String]) {
        let width: CGFloat = 951, label: CGFloat = 36, gap: CGFloat = 16
        let rows: [[UIImage?]] = themes.map { appTheme in
            states.map { UIImage(contentsOfFile: out.appending(path: "teemoon-\(size)-panes-\(appTheme)_\($0)_\(theme).png").path) }
        }
        guard let first = rows.joined().compactMap({ $0 }).first else { return XCTFail("no stills to put on the sheet") }
        let height = width * first.size.height / first.size.width
        let whole = CGSize(width: CGFloat(states.count) * (width + gap) + gap, height: CGFloat(themes.count) * (height + label + gap) + gap)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: whole, format: format).pngData { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: whole))
            for (r, row) in rows.enumerated() {
                let y = gap + CGFloat(r) * (height + label + gap)
                ("\(themes[r]) \(theme)" as NSString).draw(at: CGPoint(x: gap, y: y), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: UIColor.white,
                ])
                for (c, still) in row.enumerated() {
                    guard let still else { XCTFail("\(themes[r]): no \(states[c]) still"); continue }
                    still.draw(in: CGRect(x: gap + CGFloat(c) * (width + gap), y: y + label, width: width, height: height))
                }
            }
        }
        // No `_<theme>.png` ending: duo_capture.sh shrinks the stills that have one.
        do { try data.write(to: out.appending(path: "teemoon-\(size)-panes-\(theme).png")) } catch { XCTFail("the sheet: \(error)") }
    }
    #endif
}
