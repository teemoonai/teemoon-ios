//
//  SmokeTourUITests.swift
//  teemoonUITests
//
//  The simulator smoke tour, required before every dev install to a test phone (2026-11-30, after the coconut can's
//  keyboard/controls/status-bar bugs passed every hosted test). Two tours (teemoon light + mochi AX3, napCat dark): launch
//  with the theme, a real software keyboard, a typed send, the reply and its generated title, the title bar against the
//  status bar, rename, then chats → settings → appearance → every other theme and back to a chat that still sends. Run
//  by tools/smoke_tour.sh, which turns the hardware keyboard off and makes the contact sheets from the screenshots
//  ("<theme>|<mode>|<step>").
//  A seeded closed near.ai incident (UITEST_SEED_INCIDENT) gives the chats list its filter.
//  Fake server and fake data only (`--uitesting` on the simulator, never a phone).
//

#if os(iOS)
import UniformTypeIdentifiers
import XCTest

final class SmokeTourUITests: XCTestCase {
    /// What the app ships (review themes-1.1.md:504; the hidden themes were deleted, item 11).
    private static let themes = ["teemoon", "mochi", "napCat", "pond", "slowSloth", "axolotl", "shiba"]
    private static let prompt = "two days in lisbon?"
    private static let reply = "smoke reply alpha bravo charlie delta echo."
    private static let title = "lisbon weekend plan"
    /// The photo turn's reply: long enough that from the photo the end is more than a screen away (the jump shows).
    private static func photoReply(paragraphs: Int) -> String { (1...paragraphs).map {
        "smoke photo reply \($0): the teal square sits on a plain ground, with nothing else in the frame to describe at all."
    }.joined(separator: "\n\n") }

    private var server: EmbeddedFakeSSEServer!
    private var ctx = ""
    private var mode = ""
    private var theme = ""
    private var step = 0
    /// The theme this simulator had before the tour picked its own.
    private var themeBefore: String?

    /// The screens a change touches (workspace rule 2026-12-07: a change's smoke runs only its screens; 2026-12-09: a dev
    /// install waits only on those plus the core check, the full tour runs in the background before the gates).
    /// SMOKE_SCREENS, comma-separated, from tools/smoke_tour.sh --screens: trust, rename, chats, where, appearance;
    /// --core adds "core", which is no screen. The chat (launch, keyboard, send, reply, title, photo turn) always runs: every other step stands on it.
    /// Unset: every screen.
    static let screens: Set<String>? = ProcessInfo.processInfo.environment["SMOKE_SCREENS"]
        .map { Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
    private func on(_ screen: String) -> Bool { Self.screens?.contains(screen) ?? true }

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.006)
        server.replies = [Self.reply, Self.photoReply(paragraphs: 14)]
        server.titleReply = Self.title
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        restoreTheme()
        server?.stop()
        server = nil
        super.tearDown()
    }

    // MARK: - the two tours (2026-12-12: one light, one dark, every guard the 12 per-theme tours had)

    /// teemoon light, then mochi at AX3 (rename through the chats row, AX layout). `--core` skips the AX3 leg.
    func test01_teemoon_light() {
        executionTimeAllowance = 540
        tour("teemoon", "light")
        guard !(Self.screens?.contains("core") ?? false) else { return }
        tour("mochi", "ax3")
    }

    /// napCat dark: the theme whose turn to landscape never went idle (71 gate); keep the dark tour on it.
    func test02_napCat_dark() {
        tour("napCat", "dark")
    }

    // MARK: - the tour

    /// The chats search on a store shaped like a real one (UITEST_ORPHANED_STORE: on disk, through the migration plan, a
    /// message whose thread row is gone). the maintainer's dev app crashed on the first keystroke there (2026-12-08); the tours
    /// above run on clean in-memory fixtures and never could.
    func test90_orphanedStoreSearch() throws {
        guard on("chats") else { throw XCTSkip("chats not in SMOKE_SCREENS") }
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appColorScheme", "light"]
        app.launchEnvironment["UITEST_ORPHANED_STORE"] = "1"
        ProductE2E.start(app)
        let chats = app.buttons["list.bullet"].firstMatch
        must(chats.waitForExistence(timeout: 20), "no chats button on the orphaned store", app)
        chats.tap()
        must(app.navigationBars["chats"].waitForExistence(timeout: 5), "the chats list did not open", app)
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { app.swipeDown() }
        must(field.waitForExistence(timeout: 5), "no search field", app)
        field.tap()
        for (n, ch) in "lease".enumerated() {
            field.typeText(String(ch))
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            must(app.state == .runningForeground, "the app died after \(n + 1) typed character(s) on the orphaned store", app)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        must(app.state == .runningForeground, "the app died after the search settled", app)
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "lease renewal")).firstMatch
        must(row.waitForExistence(timeout: 5), "the live chat matching \"lease\" is not listed", app)
        shot(app, "orphaned-store-search")
    }

    private func tour(_ theme: String, _ mode: String) {
        self.theme = theme; self.mode = mode; ctx = "[\(theme)/\(mode)]"
        let app = launch()
        setTheme(app, theme)
        app.terminate()
        ProductE2E.start(app)
        let composer = app.composer
        must(composer.waitForExistence(timeout: 20), "the chat did not open: no chat.composer", app)
        shot(app, "launch")

        // 2. the software keyboard; the empty chat's character keeps its size and seat (2026-12-03). A new chat opens
        // with the keyboard up: it goes down first, so the rest frame is a keyboard-down one.
        lowerKeyboard(app)
        let emptyAtRest = characterSeat(app, composer)
        shot(app, "empty-rest")
        let keyboard = raiseKeyboard(app, composer)
        shot(app, "keyboard")
        sameSeat(emptyAtRest, characterSeat(app, composer), "the empty chat", app)

        // 3. typed, send reachable above the keyboard
        composer.typeText(Self.prompt)
        let send = app.buttons["chat.send"].firstMatch
        must(send.waitForExistence(timeout: 5), "no chat.send after typing", app)
        shot(app, "typed")
        must(send.isHittable, "chat.send is not hittable with the keyboard up (frame \(send.frame), keyboard \(keyboard.frame))", app)
        must(send.frame.maxY <= keyboard.frame.minY + 0.5,
             "chat.send (maxY \(send.frame.maxY)) is under the keyboard (minY \(keyboard.frame.minY))", app)
        must(composer.frame.maxY <= keyboard.frame.minY + 0.5,
             "the composer (maxY \(composer.frame.maxY)) is under the keyboard (minY \(keyboard.frame.minY))", app)

        // 4. send → reply → generated title
        send.tap()
        let reply = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "smoke reply alpha")).firstMatch
        must(reply.waitForExistence(timeout: 20), "the reply text never rendered (\"\(Self.reply)\")", app)
        _ = app.buttons["chat.stop"].waitForNonExistence(timeout: 20)
        let titleBlock = app.descendants(matching: .any)["chat.titleBlock"].firstMatch
        let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS[c] %@", Self.title), object: titleBlock)
        let gotTitle = XCTWaiter().wait(for: [titled], timeout: 20) == .completed
        shot(app, "reply")
        must(gotTitle, "the generated title \"\(Self.title)\" never reached the title bar (label: \"\(titleBlock.exists ? titleBlock.label : "no chat.titleBlock")\"; requests: \(server.requestLines.count), title asked: \(server.requestBodies.contains { $0.contains("Write a title for this chat") }))", app)

        // 4b. a chat with turns: the keyboard keeps the character's size and seat too
        lowerKeyboard(app)
        let chatAtRest = characterSeat(app, composer)
        _ = raiseKeyboard(app, composer)
        sameSeat(chatAtRest, characterSeat(app, composer), "the chat", app)
        // one size (2026-12-05): the empty chat's character is the chat's, so the first send never resizes it
        sameSeat(emptyAtRest, chatAtRest, "the empty chat against the chat", app, "on the empty chat", "in the chat")
        lowerKeyboard(app)

        // 5. the title bar against the status bar; the composer on screen
        checkTitleBar(app, titleBlock: titleBlock, composer: composer)
        shot(app, "titlebar")

        // 5a. the title pill is the tap target: a tap near its leading end, off the lettering, opens the trust sheet
        let trust = app.navigationBars["who can read this?"]
        let closeTrust = app.buttons["attestation.close"].firstMatch
        if on("trust") {
            titleBlock.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
            must(trust.waitForExistence(timeout: 5), "a tap on the title pill (frame \(titleBlock.frame)) opened no trust sheet", app)
            shot(app, "title-sheet")
            must(closeTrust.waitForExistence(timeout: 3) && closeTrust.isHittable, "the trust sheet has no hittable close", app)
            closeTrust.tap()
            must(trust.waitForNonExistence(timeout: 5), "the trust sheet did not close", app)
        }

        // 5b. a photo turn (a committed flat test image, never a real photo): its turn gap, and the jump character.
        // Not at AX3: no swipe search reliably lands on the photo above a 430 pt-per-paragraph reply; the gap and the
        // band are size-independent and the light and dark runs check them.
        if mode != "ax3" { photoTurn(app, composer) }

        // 6. rename: the long-press sheet. VoiceOver's "rename" custom action is not checked here: XCUITest cannot list an
        // element's custom actions, and iOS 27's XCUIVoiceOverService returns the title's speech cut off before its hints
        // ("…lisbon weekend plan. do"), so "actions available" is never heard (2026-11-30, Xcode 27.0, iOS 27 sim).
        // At accessibility sizes iOS gives a long-press on a navigation-bar item to its large content viewer, so the plain
        // title's menu never opens (probe 2026-12-01: XXXL passes, AX1 and AX3 fail). Rename there is the chats list row's
        // menu, so that is the route this step checks.
        let barTitleLongPressBlocked = mode == "ax3"
        if on("rename") {
            let item = app.buttons["rename"].firstMatch
            if barTitleLongPressBlocked {
                openChats(app)
                let row = app.cells.containing(NSPredicate(format: "label CONTAINS[c] %@", Self.title)).firstMatch
                scrollChatsList(app, to: row)
                must(row.exists, "the chats list has no row for \"\(Self.title)\"", app)
                row.press(forDuration: 1.0)
                must(item.waitForExistence(timeout: 5), "the chats row's long-press menu has no \"rename\"", app)
            } else {
                titleBlock.press(forDuration: 1.0)
                // A simulator long press now and then lands as a tap (the trust sheet opens): once at a dev commit, 0 of 34 in
                // TitleLongPressUITests, the press 4 s after the jump. A second press must open the menu; the first is logged.
                if !item.waitForExistence(timeout: 5), trust.exists {
                    print("SMOKE \(ctx) the title's long press opened the trust sheet; pressing once more")
                    shot(app, "longpress-as-tap")
                    closeTrust.tap()
                    must(trust.waitForNonExistence(timeout: 5), "the trust sheet did not close", app)
                    titleBlock.press(forDuration: 1.0)
                }
                must(item.waitForExistence(timeout: 5), "the title's long-press menu has no \"rename\"", app)
            }
            shot(app, "menu")
            item.tap()
            must(app.textFields["rename.field"].waitForExistence(timeout: 5), "\"rename\" opened no sheet (no rename.field)", app)
            shot(app, "rename")
            let cancel = app.buttons["cancel"].firstMatch
            must(cancel.waitForExistence(timeout: 3), "the rename sheet has no cancel", app)
            cancel.tap()
            must(app.textFields["rename.field"].waitForNonExistence(timeout: 5), "the rename sheet did not close", app)
        }

        // 7. chats → settings → appearance → every other theme → a chat that still sends
        // the AX rename route leaves the list open
        if on("chats") {
            if !app.navigationBars["chats"].exists { openChats(app) }
            must(app.navigationBars["chats"].waitForExistence(timeout: 5), "the chats list is not open", app)
            shot(app, "chats")
            // 7a. chat filter B on the seeded incident: the button, its menu, the token in search, and its removal
            filterStep(app)
        }
        if app.navigationBars["chats"].exists {
            let closeChats = app.navigationBars["chats"].buttons.firstMatch
            must(closeChats.exists && closeChats.isHittable, "the chats list has no hittable close button", app)
            closeChats.tap()
            must(app.navigationBars["chats"].waitForNonExistence(timeout: 5), "the chats list did not close", app)
        }
        // 7b. the themed pages (the maintainer 2026-11-30: every view takes the theme, trust surfaces stay plain): where, settings and
        // appearance. The model browser needs a cloud key, which the tour's fake local server does not have.
        if on("where") {
            let chip = app.descendants(matching: .any)["chat.whereChip"].firstMatch
            must(chip.waitForExistence(timeout: 5) && chip.isHittable, "chat.whereChip is missing or not hittable", app)
            chip.tap()
            must(app.navigationBars["where"].waitForExistence(timeout: 5), "the where chip opened no where sheet", app)
            shot(app, "where")
            let closeWhere = app.navigationBars["where"].buttons.firstMatch
            must(closeWhere.exists && closeWhere.isHittable, "the where sheet has no hittable close button", app)
            closeWhere.tap()
            must(app.navigationBars["where"].waitForNonExistence(timeout: 5), "the where sheet did not close", app)
        }
        guard on("appearance") else { return }
        // Every other theme in turn (each was some per-theme tour's step-7 target); AX3 picks only the next one.
        let i = Self.themes.firstIndex(of: theme)!
        let others = (1..<Self.themes.count).map { Self.themes[(i + $0) % Self.themes.count] }
        let picks = mode == "ax3" ? [others[0]] : others
        let next = picks.last!
        openThemePage(app, shots: true)
        checkGrid(app)
        for id in picks {
            pick(app, id)
            shot(app, "theme-\(id)")
        }
        closeSettings(app)
        must(composer.waitForExistence(timeout: 5), "no composer after switching to \(next)", app)
        must(composer.isHittable, "the composer is not hittable after switching to \(next)", app)
        let keyboard2 = raiseKeyboard(app, composer)
        composer.typeText("and a third?")
        must(send.waitForExistence(timeout: 5) && send.isHittable,
             "chat.send is not hittable after switching to \(next) (frame \(send.frame), keyboard \(keyboard2.frame))", app)
        must(send.frame.maxY <= keyboard2.frame.minY + 0.5,
             "after switching to \(next), chat.send (maxY \(send.frame.maxY)) is under the keyboard (minY \(keyboard2.frame.minY))", app)
        shot(app, "after-\(next)")
    }

    // MARK: - steps

    private func launch(log: URL? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["--uitesting", "-appColorScheme", mode == "dark" ? "dark" : "light"]
        if mode == "ax3" { args += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] }
        app.launchArguments = args
        app.launchEnvironment = ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                 "UITEST_SEED_LOCAL_SEES_IMAGES": "1", "UITEST_SEED_INCIDENT": "1"]
        if let log { app.launchEnvironment[ProductE2E.noLiveNetLogKey] = log.path }
        ProductE2E.start(app)
        must(app.buttons["chat.settings"].waitForExistence(timeout: 20), "the chat did not open: no chat.settings", app)
        return app
    }

    /// Picked through settings, as a user does (a `-appTheme` launch argument would shadow the switch in step 7); the
    /// tour then relaunches, so it starts from a launch in that theme.
    private func setTheme(_ app: XCUIApplication, _ id: String) {
        openThemePage(app)
        if themeBefore == nil {
            themeBefore = gridCells(app).first(where: \.isSelected).map { String($0.identifier.dropFirst("theme.grid.".count)) } ?? Self.themes[0]
        }
        pick(app, id)
        closeSettings(app)
    }

    /// The tour's picks are saved on the simulator, and every later UI test ran in the last one (napCat). Its own launch, so
    /// a tour that failed anywhere puts the theme back too.
    private func restoreTheme() {
        guard let themeBefore else { return }
        self.themeBefore = nil
        mode = "light"
        // Runs in tearDown, where XCTest takes no more teardown blocks: this launch brings its own refusal log and checks it here.
        let log = ProductE2E.noLiveNetLog()
        let app = launch(log: log)
        openThemePage(app)
        pick(app, themeBefore)
        app.terminate()
        if let log { XCTAssertEqual(ProductE2E.refusedLiveRequests(log) ?? [], [], "putting the theme back asked live hosts") }
    }

    private func raiseKeyboard(_ app: XCUIApplication, _ composer: XCUIElement) -> XCUIElement {
        must(composer.isHittable, "the composer is not hittable", app)
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        if !keyboard.waitForExistence(timeout: 4) { composer.tap() }
        must(keyboard.waitForExistence(timeout: 6),
             "no software keyboard after tapping the composer (is the simulator's hardware keyboard connected? tools/smoke_tour.sh turns it off)", app)
        // the keyboard's rise is animated; frames are read once it has stopped
        var last = CGRect.null
        for _ in 0..<15 {
            let f = keyboard.frame
            if f == last { break }
            last = f
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return keyboard
    }

    private func checkTitleBar(_ app: XCUIApplication, titleBlock: XCUIElement, composer: XCUIElement) {
        let top = statusBarBottom(app)
        let window = app.windows.firstMatch.frame
        let chats = chatsButton(app)
        let settings = app.buttons["chat.settings"].firstMatch
        must(chats.exists, "the chats-list button is missing", app)
        must(chats.isHittable, "the chats-list button is not hittable (frame \(chats.frame))", app)
        must(settings.exists, "chat.settings is missing", app)
        must(settings.isHittable, "chat.settings is not hittable (frame \(settings.frame))", app)
        must(titleBlock.exists, "chat.titleBlock is missing", app)
        let named: [(String, XCUIElement)] = [("chat.titleBlock", titleBlock), ("chats button", chats), ("chat.settings", settings)]
        for (name, e) in named where e.exists && e.frame.minY < top - 0.5 {
            fail("\(name) (frame \(e.frame)) reaches into the status bar (top safe area ends at \(top))", app)
        }
        // with one short turn nothing on screen belongs under the status bar
        let visible = app.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d OR elementType == %d",
                                  XCUIElement.ElementType.staticText.rawValue, XCUIElement.ElementType.button.rawValue,
                                  XCUIElement.ElementType.image.rawValue))
            .allElementsBoundByIndex
        let under = visible.compactMap { e -> String? in
            let f = e.frame
            guard f.width > 1, f.height > 1, f.maxY > 0.5, f.minY < top - 0.5 else { return nil }
            return "\"\(e.identifier.isEmpty ? e.label : e.identifier)\" \(f)"
        }
        must(under.isEmpty, "\(under.count) element(s) under the status bar (top safe area ends at \(top)): \(under.joined(separator: "; "))", app)
        let c = composer.frame
        must(c.minY >= window.minY && c.maxY <= window.maxY && c.minX >= window.minX && c.maxX <= window.maxX,
             "the composer (frame \(c)) is not fully on screen (window \(window))", app)
        if app.keyboards.firstMatch.exists {
            must(c.maxY <= app.keyboards.firstMatch.frame.minY + 0.5, "the composer (frame \(c)) is under the keyboard", app)
        }
    }

    private func photoTurn(_ app: XCUIApplication, _ composer: XCUIElement) {
        UIPasteboard.general.setItems([[UTType.png.identifier: Self.testPhoto()]])
        if !app.keyboards.firstMatch.exists { composer.tap() }
        composer.press(forDuration: 1.2)
        let paste = app.descendants(matching: .any)["Paste"].firstMatch
        must(paste.waitForExistence(timeout: 6), "the composer's edit menu offers no Paste", app)
        paste.tap()
        must(app.descendants(matching: .any)["chat.pendingImages"].firstMatch.waitForExistence(timeout: 8),
             "the pasted test photo was not attached", app)
        // The edit menu Paste came from closes before send is judged: it is the system's, and it sits over the row.
        if app.menus.firstMatch.exists { _ = app.menus.firstMatch.waitForNonExistence(timeout: 3) }
        let send = app.buttons["chat.send"].firstMatch
        // The strip's arrival springs the panel taller and send rides it, so one isHittable sampled at once can land
        // mid-motion. Wait for it to settle; a send that stays covered still fails, naming what sits over it.
        let sendSettled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in send.exists && send.isHittable }, object: nil)
        if XCTWaiter().wait(for: [sendSettled], timeout: 5) != .completed {
            let c = CGPoint(x: send.frame.midX, y: send.frame.midY)
            let kb = app.keyboards.firstMatch
            let menu = app.menus.firstMatch
            let card = app.descendants(matching: .any)["chat.composerCard"].firstMatch
            // Names the cover in one pass: every element whose frame holds send's centre, smallest last (the
            // nearest candidate), and whether a real tap there still sends (an accessibility-only cover).
            let over = app.descendants(matching: .any).allElementsBoundByIndex
                .filter { $0.exists && $0.frame.contains(c) }
                .sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
                .map { "\($0.elementType.rawValue) \($0.identifier.isEmpty ? "\"\($0.label)\"" : $0.identifier) \($0.frame)" }
            let covers = XCTAttachment(string: over.joined(separator: "\n"))
            covers.name = "\(theme)|\(mode)|elements over send"
            covers.lifetime = .keepAlways
            add(covers)
            let repliesBefore = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "smoke photo reply 1")).count
            shot(app, "send-covered")   // before the probe tap changes the screen
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: c.x, dy: c.y)).tap()
            let sentByTap = app.buttons["chat.stop"].waitForExistence(timeout: 2)
                || app.descendants(matching: .any)["chat.pendingImages"].firstMatch.waitForNonExistence(timeout: 1)
            // Filtered here: a query's predicate can't read inside a frame, and failed with its own error in place of this one.
            let rowItems = app.buttons.allElementsBoundByIndex.filter { $0.exists && $0.frame.minY > c.y - 32 }
                .map { "\($0.identifier.isEmpty ? $0.label : $0.identifier) \($0.frame)" }
            fail("no hittable chat.send with the photo attached: send \(send.exists ? "\(send.frame)" : "missing"), "
                 + "card \(card.exists ? "\(card.frame)" : "missing"), window \(app.windows.firstMatch.frame), "
                 + "keyboard \(kb.exists ? "\(kb.frame) covers send: \(kb.frame.contains(c))" : "down"), "
                 + "edit menu \(menu.exists ? "\(menu.frame) covers send: \(menu.frame.contains(c))" : "gone"), "
                 + "enabled \(send.exists && send.isEnabled), "
                 + "character \(app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch.frame), "
                 + "a tap at send's centre \(sentByTap ? "SENT (the cover is accessibility-only)" : "did not send") "
                 + "(replies before \(repliesBefore)), elements over send: \(over.suffix(3).joined(separator: " | ")), "
                 + "row items \(rowItems)", app)
        }
        send.tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "smoke photo reply 1")).firstMatch
        must(reply.waitForExistence(timeout: 20), "the photo turn's reply never rendered", app)
        must(app.buttons["chat.stop"].waitForNonExistence(timeout: 60), "the photo turn's reply never finished", app)
        if app.keyboards.firstMatch.exists { app.collectionViews.firstMatch.swipeDown(velocity: .slow) }
        // up to the photo
        let photo = app.descendants(matching: .any)["chat.messageImage"].firstMatch
        let window = app.windows.firstMatch.frame
        // Up toward the photo; past it (the first reply on screen and no photo: an AX3 swipe overshoots) back down.
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "smoke reply alpha")).firstMatch
        for _ in 0..<40 where !(photo.exists && photo.frame.minY > window.minY + 200 && photo.frame.maxY < window.maxY - 200) {
            if !photo.exists && first.exists && first.isHittable || photo.exists && photo.frame.minY > window.maxY / 2 {
                app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            } else {
                app.collectionViews.firstMatch.swipeDown(velocity: .slow)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        must(photo.exists && photo.frame.minY > window.minY + 200,
             "the photo turn never came on screen (\(photo.exists ? "frame \(photo.frame)" : "no chat.messageImage"))", app)
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        shot(app, "photo")
        let px = Pixels(app)
        let f = photo.frame
        let ground = px.rgb(CGPoint(x: f.minX - 6, y: f.midY))
        // A neighbour that touches fills a whole row (a reply, a line of text); a theme's ground pattern crosses only part
        // of one.
        for (edge, ys) in [("above", stride(from: f.minY - 6, to: f.minY - 1, by: 1)), ("below", stride(from: f.maxY + 2, to: f.maxY + 7, by: 1))] {
            let xs = Array(stride(from: f.minX + 4, to: f.maxX - 4, by: 6))
            let worst = ys.map { y in xs.filter { !px.near(CGPoint(x: $0, y: y), ground, 24) }.count }.max() ?? 0
            must(worst * 10 < xs.count * 6,
                 "the photo turn touches its neighbour \(edge) (\(worst) of \(xs.count) samples off the ground \(ground) in a row within 6 pt; photo \(f))", app)
        }
        // the jump: a screen up, the theme's character offers it, with no chevron beside it; its tap reaches the end
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        must(character.exists && character.isHittable, "no jump character on the composer a screen up from the end", app)
        must(!app.buttons["chat.jumpToLatest"].exists, "a chevron shows beside the theme's character", app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        shot(app, "jump")
        // On screen above the composer, by frame: a StaticText inside the reply's text view never reports isHittable.
        let end = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "smoke photo reply 14")).firstMatch
        func atEnd() -> Bool { end.exists && end.frame.maxY > window.minY + 60 && end.frame.minY < composer.frame.minY }
        must(!atEnd(), "the end of the reply was already on screen before the character's tap (\(end.frame))", app)
        character.tap()
        let arrived = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in atEnd() }, object: nil)
        must(XCTWaiter().wait(for: [arrived], timeout: 5) == .completed,
             "the character's tap did not bring the end of the reply into view (\(end.exists ? "\(end.frame)" : "not in the tree"), composer \(composer.frame))", app)
        // the real end (the reply is longer than the screen): the last line ends the character's drawing over the composer
        // plus 12 pt above it (2026-12-03, the maintainer: "Is there too much vertical padding at the end?"). XCUITest sees the
        // character's tap area, which reaches above its drawing: the gap lies between 16 and that reach (it was the reach
        // plus about 20 pt before).
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        let gap = composer.frame.minY - end.frame.maxY
        let reach = -characterSeat(app, composer).minY
        print("TOUR ENDGAP \(ctx): last line to composer \(gap) pt, the character's tap area reaches \(reach) pt over the edge")
        must(gap >= 16 && gap <= reach,
             "at the end, \(gap) pt from the last line to the composer, want 16…\(reach) (the character's tap area over the edge)", app)
        // the composer edge (the maintainer 2026-12-03, pick B: "non blurry until its very close to the composer"): at the end, the
        // last line (16 pt or more above the panel) is as sharp as the reply's first line, left of the character
        shot(app, "edge")
        let edgePx = Pixels(app)
        let xs = (end.frame.minX + 4)..<min(end.frame.maxX - 4, window.maxX - 150)
        let lastLine = edgePx.sharpness(xs: xs, ys: (end.frame.maxY - 14)..<(end.frame.maxY - 1))
        let firstLine = edgePx.sharpness(xs: xs, ys: (end.frame.minY + 1)..<(end.frame.minY + 14))
        print(String(format: "TOUR EDGE %@: last line sharpness %.3f, first line %.3f, ratio %.2f, %.0f pt above the composer",
                     ctx, lastLine, firstLine, lastLine / max(firstLine, 1e-6), gap))
        must(lastLine >= 0.7 * firstLine,
             String(format: "the last line, %.0f pt above the composer, is blurred: sharpness %.3f against the first line's %.3f", gap, lastLine, firstLine), app)

        // the jump from the top (the maintainer, 2026-12-03: "Tapping character when chat is at top shows rough scrolling"): up
        // to the chat's first message, then the character's tap lands the end above the composer and stays there.
        // Hitches are not read here: the trace (JumpPlan's signpost "jump") measures them. (A tap on the status bar does
        // not scroll this chat to the top in the iOS 27 simulator, 2026-12-03, so the tour swipes.)
        let top = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", Self.prompt)).firstMatch
        func atTop() -> Bool { top.exists && top.frame.minY > window.minY + 60 && top.frame.maxY < composer.frame.minY }
        for _ in 0..<15 where !atTop() {
            app.collectionViews.firstMatch.swipeDown(velocity: .fast)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        must(atTop() && !atEnd(), "the chat's first message never came on screen (\(top.exists ? "\(top.frame)" : "not in the tree"))", app)
        let offered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", JumpCopy.label), object: character)
        must(XCTWaiter().wait(for: [offered], timeout: 5) == .completed, "at the top the character does not offer the jump (\"\(character.label)\")", app)
        let tapped = Date()
        character.tap()
        let fromTop = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in atEnd() }, object: nil)
        must(XCTWaiter().wait(for: [fromTop], timeout: 5) == .completed,
             "from the top, the character's tap did not land the end above the composer (\(end.exists ? "\(end.frame)" : "not in the tree"), composer \(composer.frame))", app)
        let landed = Date().timeIntervalSince(tapped)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let settled = end.frame
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        must(atEnd() && abs(end.frame.minY - settled.minY) < 1,
             "after the jump from the top the chat kept moving (\(settled.minY) → \(end.frame.minY))", app)
        // the jump is over when the character stops offering it
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", JumpCopy.label), object: character)
        must(XCTWaiter().wait(for: [done], timeout: 5) == .completed, "at the end the character still offers the jump", app)
        print("SMOKE jump-from-top \(ctx) landed in \(Int(landed * 1000)) ms (XCUITest poll, tap included)")
        shot(app, "jump-from-top")

        // a turn to landscape and back with the keyboard up keeps the last line where it was, above the composer (Android
        // found its last line ~242 px lower, behind the composer, 2026-12-06)
        _ = raiseKeyboard(app, composer)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        must(atEnd(), "with the keyboard up the end of the reply is not above the composer (\(end.frame), composer \(composer.frame))", app)
        let gapBefore = composer.frame.minY - end.frame.maxY
        // A turn waits for the app to go idle; 60 s means an animation never ended, and each later step would wait 60 s
        // more until the 6-min allowance kills the run (71 gate, test14_napCat_dark). Fail here and name it.
        let turned = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        must(Date().timeIntervalSince(turned) < 20, "the app never went idle after the turn to landscape (an animation that never ends?)", app)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        shot(app, "rotate-landscape")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        shot(app, "rotate-back")
        must(app.keyboards.firstMatch.exists, "the keyboard went down on the turn to landscape and back", app)
        let gapAfter = composer.frame.minY - end.frame.maxY
        print("TOUR ROTATE \(ctx): last line to composer \(gapBefore) pt before, \(gapAfter) pt after landscape and back")
        must(end.exists && gapAfter >= -0.5 && abs(gapAfter - gapBefore) <= 4,
             "after landscape and back with the keyboard up, the last line is \(gapAfter) pt above the composer (was \(gapBefore)); end \(end.frame), composer \(composer.frame)", app)
        lowerKeyboard(app)
    }

    /// The keyboard down: a drag down the chat, else the where sheet (it drops the keyboard) opened and closed.
    private func lowerKeyboard(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        if !keyboard.waitForNonExistence(timeout: 2) {
            let chip = app.descendants(matching: .any)["chat.whereChip"].firstMatch
            must(chip.waitForExistence(timeout: 5) && chip.isHittable, "chat.whereChip is missing or not hittable", app)
            chip.tap()
            must(app.navigationBars["where"].waitForExistence(timeout: 5), "the where chip opened no where sheet", app)
            app.navigationBars["where"].buttons.firstMatch.tap()
            must(app.navigationBars["where"].waitForNonExistence(timeout: 5), "the where sheet did not close", app)
        }
        must(keyboard.waitForNonExistence(timeout: 4), "the keyboard did not go down", app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    }

    /// The jump character's frame against the composer's top edge (XCUITest's frame of `chat.jumpCharacter`).
    private func characterSeat(_ app: XCUIApplication, _ composer: XCUIElement) -> CGRect {
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        must(character.waitForExistence(timeout: 5), "no chat.jumpCharacter on the composer", app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let f = character.frame, edge = composer.frame.minY
        return CGRect(x: f.minX, y: f.minY - edge, width: f.width, height: f.height)
    }

    /// 2026-12-03 (the maintainer: "Character shrinks when keyboard showing") and 2026-12-05 (one size): the same frame against
    /// the composer, keyboard down and up, and on the empty chat and in a chat.
    private func sameSeat(_ a: CGRect, _ b: CGRect, _ chat: String, _ app: XCUIApplication,
                          _ aIs: String = "at rest", _ bIs: String = "with the keyboard") {
        print("TOUR SIZE \(ctx) \(chat): \(a) \(aIs), \(b) \(bIs)")
        let same = abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
            && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
        must(same, "\(chat): the character is \(a.size) at \(a.origin) from the composer \(aIs), \(b.size) at \(b.origin) \(bIs)", app)
    }

    private enum JumpCopy { static let label = "jump to latest" }

    /// A flat teal PNG, made here: a fixture, never a photo from anywhere.
    private static func testPhoto() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).pngData { ctx in
            UIColor(red: 0.2, green: 0.55, blue: 0.6, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
    }

    private func chatsButton(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'list.bullet' OR label ==[c] 'list' OR label ==[c] 'chats'")).firstMatch
    }

    private func openChats(_ app: XCUIApplication) {
        let chats = chatsButton(app)
        must(chats.exists && chats.isHittable, "the chats-list button is missing or covered", app)
        chats.tap()
        must(app.navigationBars["chats"].waitForExistence(timeout: 5), "the chats list did not open", app)
    }

    /// At AX3 the half-height sheet shows one row and the list makes the others only as they come near: scrolled until `row` can
    /// be pressed, or is only there (`hittable` false). The first swipe may only grow the sheet.
    private func scrollChatsList(_ app: XCUIApplication, to row: XCUIElement, hittable: Bool = true) {
        _ = row.waitForExistence(timeout: 5)
        let list = app.collectionViews.matching(NSPredicate(format: "identifier != 'chat.transcript'")).firstMatch
        for _ in 0..<8 where !(row.exists && (!hittable || row.isHittable)) {
            guard list.exists else { return }
            list.swipeUp(velocity: .slow)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
    }

    /// Chat filter B (the maintainer's pick, "i like B", 2026-12-01 in review) on the seeded incident: the button opens the menu, a pick
    /// puts the token in the search field and narrows the list to the marked chats, and removing the token brings them back.
    private func filterStep(_ app: XCUIApplication) {
        let button = app.buttons["threads.filterButton"].firstMatch
        must(button.waitForExistence(timeout: 5) && button.isHittable, "no hittable threads.filterButton with the seeded incident", app)
        must(button.label == "filter chats", "the filter button reads \"\(button.label)\", not \"filter chats\"", app)
        let unmarked = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "packing list for lisbon")).firstMatch
        scrollChatsList(app, to: unmarked, hittable: false)
        must(unmarked.exists, "the seeded unmarked chat is not on the unfiltered list", app)
        button.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "may have been exposed")).firstMatch
        must(item.waitForExistence(timeout: 5), "the filter menu has no \"may have been exposed\" row", app)
        must(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "all")).firstMatch.exists, "the filter menu has no \"all\" row", app)
        shot(app, "filter-menu")
        item.tap()
        let qualifier = app.staticTexts["threads.filterQualifier"].firstMatch
        must(qualifier.waitForExistence(timeout: 5), "picking the filter drew no qualifier at the top of the list", app)
        must(unmarked.waitForNonExistence(timeout: 5), "the filtered list still shows the unmarked chat", app)
        let field = app.searchFields.firstMatch
        must(field.waitForExistence(timeout: 5), "the chats list has no search field", app)
        let token = field.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "may have been exposed")).firstMatch
        must(token.exists || (field.value as? String ?? "").contains("may have been exposed"),
             "the search field shows no \"may have been exposed\" token (value \"\(field.value ?? "")\")", app)
        shot(app, "filter-token")
        // the token goes as iOS's search tokens do: the field's delete key selects it, a second press removes it
        field.tap()
        must(app.keyboards.firstMatch.waitForExistence(timeout: 6), "no software keyboard in the search field", app)
        field.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        must(qualifier.waitForNonExistence(timeout: 5), "removing the token left the filter on", app)
        scrollChatsList(app, to: unmarked, hittable: false)
        must(unmarked.exists, "removing the token did not bring the unmarked chat back", app)
        shot(app, "filter-removed")
        let cancel = app.buttons.matching(NSPredicate(format: "label ==[c] 'cancel' OR label ==[c] 'close'")).firstMatch
        if app.keyboards.firstMatch.exists, cancel.exists, cancel.isHittable { cancel.tap() }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
    }

    private func openThemePage(_ app: XCUIApplication, shots: Bool = false) {
        let gear = app.buttons["chat.settings"].firstMatch
        must(gear.waitForExistence(timeout: 5) && gear.isHittable, "chat.settings is missing or not hittable", app)
        gear.tap()
        must(app.navigationBars["settings"].waitForExistence(timeout: 5), "settings did not open", app)
        if shots { shot(app, "settings") }
        reveal(app, app.staticTexts["appearance"].firstMatch, "settings' appearance row").tap()
        must(app.navigationBars["appearance"].waitForExistence(timeout: 5), "appearance did not open", app)
        // the theme grid is the page's first thing (the maintainer's pick "A", 2026-12-01): no row to push
        must(app.descendants(matching: .any)["appearance.theme"].firstMatch.waitForExistence(timeout: 5), "no theme grid on appearance", app)
        if shots { shot(app, "appearance") }
    }

    /// Taps the grid's cell for `id`: it alone is selected after, and the page itself turns (its ground at the left margin).
    private func pick(_ app: XCUIApplication, _ id: String) {
        let cell = reveal(app, app.buttons["theme.grid.\(id)"].firstMatch, "theme.grid.\(id)")
        let changes = !cell.isSelected
        let before = Pixels(app)
        cell.tap()
        must(cell.isSelected, "theme.grid.\(id) is not selected after the tap", app)
        let selected = gridCells(app).filter(\.isSelected).map(\.identifier)
        must(selected == ["theme.grid.\(id)"], "after the tap on \(id) the selected cells are \(selected)", app)
        guard changes else { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let after = Pixels(app)
        // the margin left of the grid, from under the bar to the bottom: the page's own ground and pattern, not a miniature
        let top = app.navigationBars["appearance"].frame.maxY + 8
        let ys = stride(from: top, to: app.frame.height - 60, by: 7).map { CGPoint(x: 5, y: $0) }
        let turned = ys.filter { p in let a = before.rgb(p), b = after.rgb(p); return max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) >= 2 }
        must(Double(turned.count) >= 0.5 * Double(ys.count),
             "the page did not turn when \(id) was picked: \(turned.count) of \(ys.count) margin samples changed", app)
    }

    /// The grid's cells, in reading order (rows top to bottom, then left to right).
    private func gridCells(_ app: XCUIApplication) -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'theme.grid.'")).allElementsBoundByIndex
            .sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
    }

    /// The grid lists exactly the shown themes, in order, each read "<name> theme" (android a19aa443), above the mode row.
    private func checkGrid(_ app: XCUIApplication) {
        let cells = gridCells(app)
        let ids = cells.map { String($0.identifier.dropFirst("theme.grid.".count)) }
        must(ids == Self.themes, "the appearance grid lists \(ids), expected \(Self.themes)", app)
        let names = ["teemoon", "mochi", "nap cat", "pond", "slow sloth", "axolotl", "shiba"]
        let labels = cells.map(\.label)
        must(labels == names.map { "\($0) theme" }, "the appearance grid reads \(labels)", app)
        must(cells.filter(\.isSelected).count == 1, "the appearance grid has \(cells.filter(\.isSelected).count) selected cells", app)
        // first on the page: the top row right under the bar; the mode row (loaded once scrolled near) under every cell
        let bar = app.navigationBars["appearance"].frame.maxY
        must(cells[0].frame.minY < bar + 80, "the grid's first cell (minY \(cells[0].frame.minY)) is not first under the bar (\(bar))", app)
        let mode = app.descendants(matching: .any)["appearance.mode"].firstMatch
        if mode.exists { must(cells.allSatisfy { $0.frame.maxY <= mode.frame.minY }, "a theme cell sits below the mode row", app) }
    }

    /// Scrolls the list that holds `e` toward it until it is hittable (AX3 pushes rows off the screen; a page left
    /// scrolled to the bottom has its first rows above the top). At most 8 drags, each toward where `e` is now.
    private func reveal(_ app: XCUIApplication, _ e: XCUIElement, _ name: String) -> XCUIElement {
        must(e.waitForExistence(timeout: 5), "no \(name)", app)
        for _ in 0..<8 where !e.isHittable {
            let list = container(of: e, app)
            must(list.exists, "no scroll container holds \(name)", app)
            // only the part on screen: a half-height sheet's list can run past the bottom edge
            let visible = list.frame.intersection(app.frame)
            must(!visible.isEmpty, "the list holding \(name) is off screen (frame \(list.frame))", app)
            // Above the middle of the visible list (or above it entirely): pull the content down.
            let down = e.frame.midY < visible.midY
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let from = CGVector(dx: visible.midX, dy: down ? visible.minY + visible.height * 0.25 : visible.maxY - visible.height * 0.25)
            let to = CGVector(dx: from.dx, dy: from.dy + (down ? 1 : -1) * visible.height * 0.5)
            origin.withOffset(from).press(forDuration: 0.05, thenDragTo: origin.withOffset(to),
                                          withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        must(e.isHittable, "\(name) is never hittable (frame \(e.frame))", app)
        return e
    }

    /// The scroll container that holds `e`. Never `collectionViews.firstMatch`: with turns in the chat that is
    /// `chat.transcript` behind the settings sheet, and a swipe down from its middle never scrolls the sheet's page.
    private func container(of e: XCUIElement, _ app: XCUIApplication) -> XCUIElement {
        let key = e.identifier.isEmpty ? NSPredicate(format: "label == %@", e.label) : NSPredicate(format: "identifier == %@", e.identifier)
        let notTranscript = NSPredicate(format: "identifier != 'chat.transcript'")
        let lists = app.collectionViews.matching(notTranscript).containing(key)
        return lists.firstMatch.exists ? lists.firstMatch : app.scrollViews.matching(notTranscript).containing(key).firstMatch
    }

    /// Back to settings' root, then its close; the chat's gear hittable again is "closed".
    private func closeSettings(_ app: XCUIApplication) {
        let gear = app.buttons["chat.settings"].firstMatch
        let close = app.buttons["settings.close"]
        for _ in 0..<4 where !(close.exists && close.isHittable) {
            // only settings' own pages: the chat's bar is also on screen above the half-height sheet
            let page = app.navigationBars.matching(NSPredicate(format: "identifier ==[c] 'theme' OR identifier ==[c] 'appearance'")).firstMatch
            guard page.exists else { break }
            page.buttons.firstMatch.tap()
            _ = close.waitForExistence(timeout: 2)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        must(close.exists && close.isHittable, "settings has no hittable settings.close", app)
        close.tap()
        let deadline = Date().addingTimeInterval(8)
        while !(gear.exists && gear.isHittable) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        must(gear.exists && gear.isHittable, "the chat did not come back after closing settings", app)
    }

    /// The top safe area: the status bar's frame (SpringBoard draws it), else the app's own.
    private func statusBarBottom(_ app: XCUIApplication) -> CGFloat {
        for bar in [XCUIApplication(bundleIdentifier: "com.apple.springboard").statusBars.firstMatch, app.statusBars.firstMatch]
        where bar.exists && bar.frame.height > 1 {
            return bar.frame.maxY
        }
        fail("no status bar element to measure the top safe area against", app)
        return 0
    }

    // MARK: - evidence

    private func shot(_ app: XCUIApplication, _ name: String) {
        step += 1
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = String(format: "%@|%@|%02d-%@", theme, mode, step, name)
        a.lifetime = .keepAlways
        add(a)
    }

    private func must(_ ok: Bool, _ what: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        if !ok { fail(what, app, file: file, line: line) }
    }

    private func fail(_ what: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "\(theme)|\(mode)|99-FAILED"
        a.lifetime = .keepAlways
        add(a)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "\(theme)|\(mode)|tree"
        tree.lifetime = .keepAlways
        add(tree)
        XCTFail("\(ctx) \(what)", file: file, line: line)
    }
}

/// The screen's pixels, read in points.
private struct Pixels {
    let data: [UInt8], w: Int, h: Int, scale: CGFloat

    init(_ app: XCUIApplication) {
        let image = XCUIScreen.main.screenshot().image
        let cg = image.cgImage!
        w = cg.width; h = cg.height; scale = CGFloat(cg.width) / image.size.width
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        data = buf
    }

    func rgb(_ p: CGPoint) -> (r: Int, g: Int, b: Int) {
        let x = min(max(Int(p.x * scale), 0), w - 1), y = min(max(Int(p.y * scale), 0), h - 1)
        let i = (y * w + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    /// The Laplacian's variance over the luminance's in `xs` × `ys` (points): the share of a strip's contrast in its finest
    /// detail, the same for any amount of text in one font; a blur takes it down.
    func sharpness(xs: Range<CGFloat>, ys: Range<CGFloat>) -> Double {
        let x0 = max(Int(xs.lowerBound * scale), 1), x1 = min(Int(xs.upperBound * scale), w - 1)
        let y0 = max(Int(ys.lowerBound * scale), 1), y1 = min(Int(ys.upperBound * scale), h - 1)
        guard x1 > x0, y1 > y0 else { return 0 }
        func l(_ x: Int, _ y: Int) -> Double {
            let i = (y * w + x) * 4
            return 0.299 * Double(data[i]) + 0.587 * Double(data[i + 1]) + 0.114 * Double(data[i + 2])
        }
        var ls = 0.0, ls2 = 0.0, vs = 0.0, vs2 = 0.0, n = 0.0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let v = l(x, y), lap = 4 * v - l(x - 1, y) - l(x + 1, y) - l(x, y - 1) - l(x, y + 1)
                ls += lap; ls2 += lap * lap; vs += v; vs2 += v * v; n += 1
            }
        }
        let lapVar = ls2 / n - (ls / n) * (ls / n), lumVar = vs2 / n - (vs / n) * (vs / n)
        return lumVar > 1 ? lapVar / lumVar : 0
    }

    func near(_ p: CGPoint, _ c: (r: Int, g: Int, b: Int), _ tol: Int) -> Bool {
        let q = rgb(p)
        return abs(q.r - c.r) <= tol && abs(q.g - c.g) <= tol && abs(q.b - c.b) <= tol
    }
}

#endif
