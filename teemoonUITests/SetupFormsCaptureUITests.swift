//
//  SetupFormsCaptureUITests.swift
//  teemoonUITests
//
//  Walks first open, the provider list, autodetect, the key form, the computer form, the custom form and the two send
//  alerts, and photographs every state. Fake keys (answered by SaveKeyProbe.uiTestVerdict) and loopback servers only.
//  TEEMOON_STILLS: the directory to write to. TEEMOON_TAG: a suffix. TEEMOON_SCHEME, TEEMOON_THEME, TEEMOON_SIZE (UICTContentSizeCategory…): how it looks.
//  TEEMOON_EMPTY: a loopback server with ollama's api and no models. The other stand-ins run in the test itself.
//  Prints a TAPLOG line per tap for the clips.
//

#if os(iOS)
import XCTest

final class SetupFormsCaptureUITests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        continueAfterFailure = false
        try CaptureRig.skipUnlessAsked()
    }

    // MARK: Driving

    private func start(_ environment: [String: String] = [:]) {
        app = XCUIApplication()
        app.launchArguments = ["--uitesting"] + ProductE2E.noReviewAsk
        if let scheme = env["TEEMOON_SCHEME"] { app.launchArguments += ["-appColorScheme", scheme] }
        if let theme = env["TEEMOON_THEME"] { app.launchArguments += ["-appTheme", theme] }
        if let size = env["TEEMOON_SIZE"] { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = environment.merging(["UITEST_RESET_LOCAL_MODELS": "1", "UITEST_NO_HOST_KEYS": "1"]) { a, _ in a }
        // A saved fake key starts near.ai's verification. It never leaves the app: `ProductE2E.start` installs the
        // live-host refusal, which answers every such ask inside the process and lists it in this log. Do not seed a
        // verdict here instead (UITEST_SEED_ATTESTATION): the title would say "end-to-end encrypted" in every still.
        if let log = ProductE2E.noLiveNetLog() { app.launchEnvironment[ProductE2E.noLiveNetLogKey] = log.path }
        ProductE2E.start(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "no where chip")
        pause(1.4)
    }

    private var chip: XCUIElement { app.buttons["chat.whereChip"].firstMatch }
    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func button(startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", text)).firstMatch
    }

    private func shot(_ name: String) {
        guard let dir = env["TEEMOON_STILLS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = "\(dir)/\(name)\(env["TEEMOON_TAG"].map { "-\($0)" } ?? "").png"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: file))
    }

    private func tap(_ e: XCUIElement, _ what: String) {
        // At the largest text a row can be below the fold, where the list has not made it yet.
        for _ in 0..<6 {
            if (e.exists || e.waitForExistence(timeout: 2)) && e.isHittable { break }
            app.swipeUp(velocity: .slow); pause(0.4)
        }
        XCTAssertTrue(e.exists, "no \(what)")
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"tap\", \"what\": \"%@\", \"x\": %.1f, \"y\": %.1f}",
                     Date().timeIntervalSince1970, what, e.frame.midX, e.frame.midY))
        e.tap()
    }

    private func mark(_ what: String) {
        print(String(format: "TAPLOG {\"epoch\": %.3f, \"phase\": \"%@\"}", Date().timeIntervalSince1970, what))
    }

    private func skipSwipeIntro() {
        let go = app.buttons["Continue"].firstMatch
        if go.exists, go.isHittable { go.tap(); pause(0.5) }
    }

    private func typeKey(_ key: String, replacing old: Int = 0) {
        tap(any("provider.keyField"), "key field")
        pause(0.4)
        skipSwipeIntro()
        if old > 0 { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old)) }
        app.typeText(key)
    }

    private func openProviderList() {
        tap(chip, "choose where")
        pause(1.2)
        tap(button(startingWith: "use a cloud api"), "use a cloud api")
        pause(0.9)
    }

    private func openComputerForm() {
        tap(chip, "choose where")
        pause(1.2)
        tap(button(startingWith: "connect a computer"), "connect a computer")
        pause(0.9)
    }

    private func typeHost(_ host: String, replacing old: Int = 0) {
        tap(any("setup.host"), "address")
        pause(0.4)
        skipSwipeIntro()
        if old > 0 { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old)) }
        app.typeText(host)
        XCTAssertEqual(any("setup.host").value as? String, host, "the field lost what was typed")
    }

    private func pickEngine(_ name: String) {
        tap(any("provider.engine"), "what's running on it")
        pause(0.5)
        tap(app.buttons[name].firstMatch, name)
        pause(0.6)
    }

    /// The text on the clipboard, then the paste card's button, the system's. No keyboard may show.
    private func paste(_ text: String) {
        UIPasteboard.general.string = text
        pause(0.6)
        mark("begin")
        tap(any("addKeys.paste"), "paste")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a keyboard after a paste")
    }

    // MARK: States

    private static let good = "sk-uitest-9f2b7d10aa42c81a"

    func test1KeyForm() {
        start()
        shot("01-first-open")
        tap(chip, "choose where")
        pause(1.2)
        shot("02-start-here")
        tap(button(startingWith: "use a cloud api"), "use a cloud api")
        pause(0.9)
        shot("03-provider-list")
        app.swipeUp(); pause(0.6)
        shot("03b-provider-list-end")
        app.swipeDown(); pause(0.6)
        tap(button(startingWith: "near.ai"), "near.ai")
        pause(1.6)
        shot("04-key-empty")
        tap(any("setup.advanced"), "advanced")
        pause(0.8)
        shot("05-key-advanced")
        tap(any("setup.advanced"), "advanced")
        pause(0.5)
        tap(any("setup.model"), "model")
        pause(1.6)
        shot("06-model-browser")
        // The list is titled "near.ai", as the form under it: the cancel in front is the list's.
        XCTAssertTrue(any("modelBrowser.count").exists || app.searchFields["search models"].exists, "no model list")
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", "cancel")).allElementsBoundByIndex.last { $0.isHittable }?.tap()
        pause(0.9)
        typeKey("sk-uitest-bad-7d10aa42c81a")
        shot("07-key-typing")
        tap(app.buttons["save"].firstMatch, "save")
        pause(0.35)
        shot("08-key-checking")
        XCTAssertTrue(any("provider.keyFieldError").waitForExistence(timeout: 5), "a refused key says nothing")
        pause(1.0)
        shot("09-key-rejected")
        // protects: G3 on screen. The text is what is tested: the footer never says "stored" under a refused key.
        XCTAssertTrue(any("provider.keyTrust").label.hasPrefix("nothing was saved"), "the footer under a refused key: \(any("provider.keyTrust").label)")
        typeKey("sk-uitest-offline-aa42c81a", replacing: 26)
        tap(app.buttons["save"].firstMatch, "save")
        XCTAssertTrue(any("provider.keyUnchecked").waitForExistence(timeout: 5), "an unchecked key says nothing")
        pause(1.0)
        shot("10-key-unchecked")
        XCTAssertTrue(any("provider.keyTrust").label.hasPrefix("nothing was saved"), "the footer under an unchecked key: \(any("provider.keyTrust").label)")
        typeKey(Self.good, replacing: 26)
        tap(app.buttons["save"].firstMatch, "save")
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        pause(1.4)
        shot("12-chat-after-save")
    }

    func test2Autodetect() {
        start()
        openProviderList()
        shot("20-paste-card")
        paste("see you at nine")
        XCTAssertTrue(any("addKeys.none").waitForExistence(timeout: 5), "text with no key says nothing")
        XCTAssertTrue(app.navigationBars["add cloud key"].exists, "a page opened with nothing found")
        pause(0.6)
        shot("21-no-keys-found")
        paste("OPENROUTER_API_KEY=sk-or-v1-uitest-0a1b2c3d4e5f60718293")
        XCTAssertTrue(app.navigationBars["autodetect keys"].waitForExistence(timeout: 5), "found keys opened no page")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists, "a key field on the found page")
        pause(2.6)
        shot("21b-one-key-found")
        tap(app.buttons["paste other keys"].firstMatch, "paste other keys")
        XCTAssertTrue(app.navigationBars["add cloud key"].waitForExistence(timeout: 5), "not back at the paste card")
        XCTAssertFalse(any("addKeys.none").exists, "the card still says what an earlier paste brought")
        pause(0.6)
        paste("""
            NEAR_AI_API_KEY=sk-uitest-9f2b7d10aa42c81a
            OPENROUTER_API_KEY=sk-or-v1-uitest-0a1b2c3d4e5f60718293
            XAI_API_KEY=xai-uitest-TESTxTESTxTEST0123456789
            FIREWORKS_API_KEY=fw_uitest-TESTtestTEST0123456789
            LANG=en
            zzTESTzzTESTzzTESTzzTESTzz01
            """)
        pause(0.3)
        shot("22-autodetect-sweep")
        pause(2.6)
        shot("23-autodetect-found")
        tap(any("addKeys.reveal"), "show the key")
        pause(0.7)
        shot("24-autodetect-revealed")
        app.swipeUp(); pause(0.6)
        shot("25-autodetect-found-end")
        tap(any("addKeys.save"), "save")
        pause(1.6)
        mark("end")
        shot("26-autodetect-saved")
    }

    /// : places & keys, one page. The card, the provider list with no second card, a paste saved into the list it began on, a
    /// paste dropped by "back", and the question a long press asks.
    func test2cPlacesAndKeys() {
        start(["UITEST_SEED_PRESET": "fireworks", "UITEST_SEED_NO_KEY": "1"])
        ProductE2E.openSettings(app)
        tap(any("settings.providers"), "places & keys")
        pause(0.9)
        shot("70-places-and-keys")
        tap(any("places.pickProvider"), "pick a provider instead")
        XCTAssertTrue(app.navigationBars["add cloud key"].waitForExistence(timeout: 5))
        XCTAssertFalse(any("addKeys.paste").exists, "the paste card twice")
        pause(0.6)
        shot("71-provider-list")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["places & keys"].waitForExistence(timeout: 5))
        pause(0.6)
        paste("XAI_API_KEY=xai-uitest-TESTxTESTxTEST0123456789")
        XCTAssertTrue(app.navigationBars["autodetect keys"].waitForExistence(timeout: 5), "found keys opened no page")
        pause(2.6)
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["places & keys"].waitForExistence(timeout: 5))
        XCTAssertFalse(button(startingWith: "grok, edit").exists, "going back saved something")
        pause(0.6)
        paste("XAI_API_KEY=xai-uitest-TESTxTESTxTEST0123456789\nOPENROUTER_API_KEY=sk-or-v1-uitest-0a1b2c3d4e5f60718293")
        pause(2.6)
        tap(any("addKeys.save"), "save")
        XCTAssertTrue(app.navigationBars["places & keys"].waitForExistence(timeout: 8), "a save did not return to the page the paste began on")
        pause(0.8)
        shot("72-saved-into-the-list")
        let grok = button(startingWith: "grok, edit")
        for _ in 0..<5 where !(grok.exists && grok.isHittable) { app.swipeUp(velocity: .slow); pause(0.4) }
        XCTAssertTrue(grok.exists, "the new key is not in the list")
        XCTAssertTrue((grok.value as? String ?? "").contains("key set"), "its row: \(String(describing: grok.value))")
        shot("73-lists")
        grok.press(forDuration: 1.2)
        tap(app.buttons["delete"].firstMatch, "delete")
        XCTAssertTrue(app.alerts["delete grok?"].waitForExistence(timeout: 5), "a long press deletes without asking")
        pause(0.6)
        shot("74-delete-question")
        app.alerts.buttons["keep"].firstMatch.tap()
        XCTAssertTrue(grok.waitForExistence(timeout: 5), "keep deleted it")
        mark("end")
    }

    /// protects: a save that makes no new setup, a web search key, ends "add cloud key" as any other does.
    func test2dAWebSearchKeyEndsTheProviderList() {
        start()
        openProviderList()
        paste("BRAVE_SEARCH_API_KEY=BSAuitestTESTtest0123456789ab")
        XCTAssertTrue(app.navigationBars["autodetect keys"].waitForExistence(timeout: 5), "found keys opened no page")
        pause(2.6)
        tap(any("addKeys.save"), "save")
        XCTAssertTrue(app.navigationBars["autodetect keys"].waitForNonExistence(timeout: 5), "the found page stayed after a save")
        XCTAssertTrue(app.navigationBars["add cloud key"].waitForNonExistence(timeout: 5), "the provider list stayed after a save")
    }

    /// protects: a key saved without a model (its list could not be read) asks for one at the first send, and the message stays.
    /// A uitest- key brings no list, and mistral itself is never reached: the id is typed.
    func test2eAKeyWithNoModelAsksAtTheFirstSend() {
        start()
        openProviderList()
        paste("MISTRAL_API_KEY=uitest-mistral-0123456789abcdef")
        XCTAssertTrue(app.navigationBars["autodetect keys"].waitForExistence(timeout: 5), "found keys opened no page")
        pause(2.6)
        tap(any("addKeys.save"), "save")
        XCTAssertTrue(app.navigationBars["autodetect keys"].waitForNonExistence(timeout: 6), "the key did not save")
        pause(1.2)
        app.composer.tap()
        skipSwipeIntro()
        app.composer.typeText("what is the capital of france?")
        app.buttons["chat.send"].firstMatch.tap()
        let search = app.searchFields["search models"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), "the send did not open the models")
        pause(1.0)
        shot("75-choose-a-model-at-send")
        search.tap()
        search.typeText("mistral-small")
        button(startingWith: "use “mistral-small”").tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5), "the list stayed after a pick")
        XCTAssertEqual(app.composer.value as? String, "what is the capital of france?", "the message went or was lost")
        shot("76-chosen")
    }

    /// : one paste of every kind of row the screen draws: found at a table provider, anthropic, a region question,
    /// a key whose line names a provider (suggested, not chosen), an address from the text, a key that can't chat, a
    /// mismatch, and one nobody can tell. Every key is a uitest- key or is never sent: nothing leaves the app.
    func test2bAutodetectEveryKind() {
        start()
        openProviderList()
        paste("""
            MISTRAL_API_KEY=uitest-mistral-0123456789abcdef
            ANTHROPIC_API_KEY=sk-ant-uitest-0123456789abcdef
            MOONSHOT_API_KEY=uitest-moonshot-0123456789ab
            deepseek key: sk-uitest-deepseek-0123456789ab
            ACME_API_KEY=uitest-acme-0123456789abcdef
            ACME_BASE_URL=https://llm.acme.example/v1
            GITHUB_TOKEN=ghp_TESTtest0123456789abcdefghijklmnopqrstuv
            NEAR_AI_API_KEY=xai-uitest-TESTxTESTxTEST0123456789
            QIANFAN_API_KEY=uitest-qianfan-0123456789abcdef
            """)
        pause(3.2)
        shot("27-autodetect-every-kind")
        app.swipeUp(); pause(0.6)
        shot("28-autodetect-every-kind-end")
    }

    func test3Computer() throws {
        start()
        openComputerForm()
        shot("30-computer-empty")
        typeHost("127.0.0.1")
        shot("31-computer-typed")
        pickEngine("lm studio")
        shot("32-computer-lm-studio")
        tap(any("setup.connect"), "connect")
        XCTAssertTrue(any("provider.nothingAnswered").waitForExistence(timeout: 15), "silence is not said")
        pause(1.0)
        shot("33-computer-nothing-answered")
        tap(any("setup.advanced"), "advanced")
        pause(0.8)
        shot("34-computer-advanced")
        tap(any("setup.advanced"), "advanced")
        pause(0.6)
        if let empty = env["TEEMOON_EMPTY"] {
            typeHost(empty, replacing: 9)
            tap(any("setup.connect"), "connect")
            XCTAssertTrue(any("provider.downloadToComputer").waitForExistence(timeout: 15), "no way to get a model")
            pause(1.0)
            shot("35-computer-no-models")
        }
    }

    /// protects: G5, a computer's key problem and its buttons show although "advanced" was closed again.
    func test3bComputerKey() throws {
        let server = try EmbeddedFakeSSEServer(lines: 1)
        server.onlyLists = true
        defer { server.stop() }
        let plain = server.baseURL.replacingOccurrences(of: "http://", with: "")
        start()
        openComputerForm()
        typeHost(plain)
        tap(any("setup.connect"), "connect")
        XCTAssertTrue(any("setup.connected").waitForExistence(timeout: 15), "the server did not answer")
        pause(0.8)
        tap(any("setup.advanced"), "advanced")
        pause(0.6)
        typeKey("sk-uitest-offline-aa42c81a")
        pause(0.4)
        // The key's own row is under "advanced": closing it hides the row, not what a save says about the key.
        app.swipeDown(); pause(0.5)
        tap(any("setup.advanced"), "advanced")
        pause(0.6)
        XCTAssertFalse(any("provider.paste").isHittable, "advanced did not close")
        tap(app.buttons["save"].firstMatch, "save")
        XCTAssertTrue(any("provider.saveUnchecked").waitForExistence(timeout: 5), "no way to save it unchecked")
        XCTAssertTrue(any("provider.saveUnchecked").isHittable && any("provider.checkAgain").isHittable, "its buttons are off screen")
        pause(1.0)
        shot("39-computer-key-unchecked")
        tap(any("setup.advanced"), "advanced")
        pause(0.6)
        typeKey("sk-uitest-bad-7d10aa42c81a", replacing: 26)
        tap(app.buttons["save"].firstMatch, "save")
        XCTAssertTrue(any("provider.keyFieldError").waitForExistence(timeout: 5), "a refused key says nothing")
        XCTAssertFalse(any("provider.saveUnchecked").exists, "a refused key is never saved")
        pause(1.0)
        shot("39c-computer-key-rejected")
    }

    /// A real ollama on this machine, with a model that can't think: connect, save, ask.
    func test4RealOllama() {
        start()
        openComputerForm()
        mark("begin")
        typeHost("127.0.0.1")
        tap(any("setup.connect"), "connect")
        XCTAssertTrue(any("setup.connected").waitForExistence(timeout: 15), "ollama did not answer")
        pause(1.2)
        shot("36-computer-connected")
        tap(app.buttons["save"].firstMatch, "save")
        pause(1.8)
        mark("end")
        shot("37-computer-saved")
        app.composer.tap()
        app.composer.typeText("say hello in three words")
        app.buttons["chat.send"].firstMatch.tap()
        pause(12)
        shot("38-ollama-answered")
        XCTAssertFalse(any("chat.error").exists, "the turn ended on the error card")
    }

    func test5Custom() {
        start()
        openProviderList()
        app.swipeUp(); pause(0.6)
        tap(any("addKey.custom"), "custom server")
        pause(1.0)
        shot("40-custom-empty")
        tap(any("setup.advanced"), "advanced")
        pause(0.7)
        shot("41-custom-advanced")
    }

    func test6SendWithNothingSetUp() {
        start()
        app.composer.tap()
        skipSwipeIntro()
        app.composer.typeText("what is the capital of france?")
        app.buttons["chat.send"].firstMatch.tap()
        pause(1.2)
        shot("50-send-nothing-set-up")
        app.alerts.buttons["choose where"].firstMatch.tap()
        pause(1.4)
        shot("51-choose-where-lands")
    }

    func test7Downloading() throws {
        let slow = try EmbeddedFakeHub()
        defer { slow.stop() }
        let hub = slow.baseURL
        start(["UITEST_HUB_BASE_URL": hub])
        chip.tap()
        pause(1.2)
        // A transfer an earlier run left with the system resumes on boot, and the tap adopts it from whatever host it
        // had. So the first tap is only to cancel: the second one is the loopback Hub's.
        any("where.firstRun.download").tap()
        pause(1.5)
        if !app.buttons["cancel download"].firstMatch.exists { chip.tap() }
        XCTAssertTrue(app.buttons["cancel download"].firstMatch.waitForExistence(timeout: 8), "nothing to cancel")
        app.buttons["cancel download"].firstMatch.tap()
        pause(1.5)
        app.terminate()
        start(["UITEST_HUB_BASE_URL": hub])
        chip.tap()
        pause(1.2)
        mark("begin")
        tap(any("where.firstRun.download"), "download")
        pause(6)
        let close = app.buttons["close"].firstMatch
        if close.exists { close.tap() }
        pause(3)
        shot("60-chip-downloading")
        app.composer.tap()
        skipSwipeIntro()
        app.composer.typeText("what is the capital of france?")
        app.buttons["chat.send"].firstMatch.tap()
        pause(1.2)
        shot("61-still-downloading")
        XCTAssertTrue(app.alerts["still downloading"].exists, "a send while downloading must say so")
        app.alerts.buttons["wait"].firstMatch.tap()
        pause(0.8)
        shot("62-typed-text-stays")
        XCTAssertEqual(app.composer.value as? String, "what is the capital of france?")
        mark("end")
    }
}
#endif
