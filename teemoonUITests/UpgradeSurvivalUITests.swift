//
//  UpgradeSurvivalUITests.swift
//  teemoonUITests
//
//  I8 (teemoon-android docs/USE_CASES.md): an update installed over the previous release keeps every chat, key and
//  place. Two phases with an install between them — the runner cannot outlive the app it replaces:
//
//    UPGRADE_PHASE=seed    the PREVIOUS release is the target app: a plain launch (no --uitesting, so the real store
//                          and Keychain), then the user's own steps — connect a computer, chat on it, add a cloud key
//    UPGRADE_PHASE=verify  THIS build installed over it (an upgrade install keeps the container, as the App Store's
//                          does): a plain launch reads it all back
//
//  Both skip unless the phase is set (TEST_RUNNER_UPGRADE_PHASE on xcodebuild). On a device, run against the
//  ai.teemoon.app.e2e install only — never "teemoon dev", which may hold real chats and keys.
//
//  How (iPhone 16 Pro, 2026-10-05 — green: 1.0.4 (38) seeded, build 39 installed over it read everything back):
//    1. the previous release as the e2e app: `xcodebuild build` in a worktree at its tag (v1.0.4) with
//       PRODUCT_BUNDLE_IDENTIFIER=ai.teemoon.app.e2e, its own -derivedDataPath
//    2. this tree: `xcodebuild build-for-testing` with the same id and CURRENT_PROJECT_VERSION one above the release's,
//       so the phone's installed version says which build is there (`devicectl device info apps`)
//    3. a copy of the .xctestrun with every `__TESTROOT__/Debug-iphoneos/teemoon.app` replaced by the OLD app's path;
//       `TEST_RUNNER_UPGRADE_PHASE=seed xcodebuild test-without-building -xctestrun <copy> -only-testing:…Seed…`
//    4. `TEST_RUNNER_UPGRADE_PHASE=verify xcodebuild test-without-building -xctestrun <original> -only-testing:…Survives…`
//       — xcodebuild installs this build over the old one, as an update does
//

#if os(iOS)
import UIKit
import XCTest

final class UpgradeSurvivalUITests: XCTestCase {

    private static let probe = "upgrade-survival-probe"
    private static let reply = "upgrade-survival-reply"
    private static let place = "upgrade box"
    private static let prompt = "upgrade-survival-prompt"
    private static let made61 = "upgrade-survival-made-in-61"
    // none of these is a 1.0.6 default (orange, medium, haptics on, developer mode off)
    private static let tint = "teal"
    private static let tintAsTheme = "teemoon"   // a ThemeID raw value: the grid cell is theme.grid.<id>
    private static let theme = "pond"            // seeded where the old build has theme cards: not the default
    private static let size = "small"

    /// Whose key the seed adds. 1.2.1 and before have no network guard: they ask the provider, and fireworks rejects a made-up
    /// key. There UPGRADE_KEY_AT=nvidia, which has no key check.
    private static let keyedAt = ProcessInfo.processInfo.environment["UPGRADE_KEY_AT"] ?? "fireworks"

    private var phase: String? { ProcessInfo.processInfo.environment["UPGRADE_PHASE"] }

    override func setUp() { continueAfterFailure = false }

    private func element(_ app: XCUIApplication, _ fragment: String) -> XCUIElement {
        ProductE2E.elementContaining(app, fragment)
    }

    /// The where sheet: from the chip, or already up on a first run.
    private func openWhere(_ app: XCUIApplication) {
        let chip = ProductE2E.whereChip(app)
        if chip.waitForExistence(timeout: 8) { chip.tap() }
        else if element(app, "choose where").exists { element(app, "choose where").tap() }   // an empty store's chip
        XCTAssertTrue(element(app, "connect a computer").waitForExistence(timeout: 10) || app.buttons["cloud"].firstMatch.waitForExistence(timeout: 5),
                      "the where sheet did not open")
    }

    private func cloudRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons["cloud"].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != %@", name, "chat.whereChip")).firstMatch
        for _ in 0..<8 where !row.exists { app.swipeUp(velocity: .slow); sleep(1) }
        return row
    }

    func testSeedTheOldBuild() throws {
        guard phase == "seed" else { throw XCTSkip("run by the I8 upgrade flow (UPGRADE_PHASE=seed)") }
        let server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.005)
        server.replies = [Self.reply]
        defer { server.stop() }
        let app = XCUIApplication()
        ProductE2E.start(app)   // plain: the store and Keychain an update must keep
        // an earlier seed already wrote it all (the chip names its computer): the old build's data is there to verify
        if ProductE2E.whereChip(app).waitForExistence(timeout: 8), ProductE2E.whereChip(app).label.contains("fake-model") {
            throw XCTSkip("already seeded by an earlier run — the old build's data is in place")
        }

        // a computer, by the user's own steps
        openWhere(app)
        element(app, "connect a computer").tap()
        let endpoint = app.textFields["setup.host"].firstMatch
        let address = server.baseURL.replacingOccurrences(of: "http://", with: "")
        if endpoint.waitForExistence(timeout: 5) {
            endpoint.tap(); endpoint.typeText(address)
            app.buttons["setup.connect"].firstMatch.tap()
            app.buttons["setup.advanced"].firstMatch.tap()
            let label = app.textFields["setup.label"].firstMatch
            XCTAssertTrue(label.waitForExistence(timeout: 5), "advanced has no label")
            label.tap()
            label.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (label.value as? String ?? "").count) + Self.place)
        } else {
            // 1.2.1 and before: one form with a label, an address and a model row that fetches the list.
            let label = app.textFields["label"].firstMatch
            if label.waitForExistence(timeout: 3) { label.tap(); label.typeText(Self.place) }
            let old = app.textFields["api.example.com/v1"].firstMatch
            XCTAssertTrue(old.waitForExistence(timeout: 5), "the address field is missing")
            old.tap(); old.typeText(address)
            app.staticTexts["model"].firstMatch.tap()
            let fetch = app.buttons["fetch models"].firstMatch
            if fetch.waitForExistence(timeout: 4) { fetch.tap() }
        }
        let model = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "fake-model")).firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 30), "the server's model never appeared")
        model.tap()
        app.buttons["save"].firstMatch.tap()
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 10), "save did not end in the chat")

        // a chat on it
        ProductE2E.sendAndWait(app, Self.probe)
        XCTAssertTrue(element(app, Self.reply).waitForExistence(timeout: 15), "the reply never landed")

        // a cloud key
        openWhere(app)
        let provider = cloudRow(app, Self.keyedAt)
        XCTAssertTrue(provider.waitForExistence(timeout: 10), "the cloud filter has no \(Self.keyedAt) row")
        provider.tap()
        let key = app.secureTextFields.firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 10), "\(Self.keyedAt)'s key form did not open")
        key.tap(); key.typeText("uitest-upgrade-key")
        app.buttons["save"].firstMatch.tap()
        // 1.2.0 and later ask the provider first; with no answer the key is saved only on this second tap.
        let unchecked = app.buttons["save without checking"].firstMatch
        // 1.2.1 saves it at once and says so in an alert.
        let said = app.alerts.buttons["ok"].firstMatch
        for _ in 0..<20 where !unchecked.exists && !said.exists && key.exists { sleep(1) }
        if said.exists { said.tap() } else if unchecked.exists { unchecked.tap() }
        XCTAssertTrue(key.waitForNonExistence(timeout: 10), "the key form stayed open: the key was not saved")
        // A key that never landed would read as lost in the verify phase.
        // The save ends in the chat in some builds and back on the where sheet in others.
        // A sheet on its way has a button with no place to tap, and asking about it then fails the test.
        sleep(2)
        if !app.buttons["cloud"].firstMatch.exists || !app.buttons["cloud"].firstMatch.isHittable { openWhere(app) }
        let saved = cloudRow(app, Self.keyedAt)
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "the cloud filter has no \(Self.keyedAt) row after the save")
        XCTAssertFalse(saved.label.contains("add key"), "the old build did not save the \(Self.keyedAt) key: \(saved.label)")
        sleep(2)
        app.terminate()   // let SwiftData write through before the install

        // settings a 1.0.6 user can change that 1.1.0 still has
        ProductE2E.start(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20), "the old build did not reopen")
        ProductE2E.openSettings(app)
        let developer = developerSwitch(app)
        if developer.value as? String != "1" { developer.switches.firstMatch.exists ? developer.switches.firstMatch.tap() : developer.tap() }
        XCTAssertEqual(developer.value as? String, "1", "developer mode did not turn on")
        openSection(app, "appearance")
        // 1.2.0 and later: theme cards in place of the colour row.
        if app.descendants(matching: .any)["appearance.theme"].firstMatch.waitForExistence(timeout: 3) {
            let cell = app.descendants(matching: .any)["theme.grid.\(Self.theme)"].firstMatch
            for _ in 0..<6 where !(cell.exists && cell.isHittable) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(cell.exists, "no theme card \(Self.theme)")
            cell.tap()
            XCTAssertTrue(cell.isSelected, "the theme card did not take the tap")
            try Self.theme.write(toFile: try Self.notePath() + ".theme", atomically: true, encoding: .utf8)
        } else {
            pick(app, "appearance.color", Self.tint)
        }
        pick(app, "appearance.size", Self.size)
        back(app, from: "appearance", to: "settings")
        openSection(app, "chats")
        // 1.1.0 edits the prompt inline on "chats"; 1.1.1 (65) and later open it from a row (UI audit ).
        let editor = Self.promptEditor(app)
        var onPromptScreen = false
        if !editor.waitForExistence(timeout: 3) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "system prompt")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "neither the system prompt editor nor its row is on chats")
            row.tap()
            XCTAssertTrue(app.navigationBars["system prompt"].waitForExistence(timeout: 5), "the system prompt row did not open its screen")
            onPromptScreen = true
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "the system prompt editor is missing")
        editor.tap(); editor.typeText(" \(Self.prompt)")
        XCTAssertTrue(Self.promptShown(editor).contains(Self.prompt), "the old build's editor lacks the typed marker: \(Self.around(Self.promptShown(editor)))")
        if onPromptScreen { back(app, from: "system prompt", to: "chats") }
        let haptics = app.switches["haptics"].firstMatch
        XCTAssertTrue(haptics.waitForExistence(timeout: 5), "the haptics switch is missing")
        if haptics.value as? String != "0" { haptics.switches.firstMatch.exists ? haptics.switches.firstMatch.tap() : haptics.tap() }
        XCTAssertEqual(haptics.value as? String, "0", "haptics did not turn off")
        back(app, from: "chats", to: "settings")
        ProductE2E.dismissSettings(app)
        // the setup the old build left selected, for the verify phase to compare
        let chip = ProductE2E.whereChip(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "no where chip")
        try Self.selectedModel(chip.label).write(toFile: try Self.notePath(), atomically: true, encoding: .utf8)
        sleep(2)
        app.terminate()
    }

    /// TEST_RUNNER_UPGRADE_NOTE: a host file the two phases share (the simulator runner can write it).
    private static func notePath() throws -> String {
        guard let path = ProcessInfo.processInfo.environment["UPGRADE_NOTE"] else { throw XCTSkip("UPGRADE_NOTE not set") }
        return path
    }

    /// 1.1.0's composer is a UITextView too, behind the settings sheet; the editor is the other one.
    private static func promptEditor(_ app: XCUIApplication) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "identifier != %@", "chat.composer")).firstMatch
    }

    private static func promptShown(_ editor: XCUIElement) -> String { editor.value as? String ?? "" }

    /// Where the marker should be, or the text's ends when it is missing.
    private static func around(_ text: String) -> String {
        if let r = text.range(of: "survival") {
            let start = text.index(r.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
            return String(text[start..<r.upperBound])
        }
        return "\(text.count) chars, starts \(text.prefix(40))… ends …\(text.suffix(60))"
    }

    /// The chip's first part is the model; later parts (place, status, level) differ between versions.
    private static func selectedModel(_ label: String) -> String {
        label.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? label
    }

    private func developerSwitch(_ app: XCUIApplication) -> XCUIElement {
        let toggle = app.switches["settings.developerMode"].firstMatch
        for _ in 0..<8 where !toggle.exists { app.swipeUp() }
        XCTAssertTrue(toggle.exists, "no developer mode switch")
        return toggle
    }

    private func openSection(_ app: XCUIApplication, _ name: String) {
        let row = app.staticTexts[name].firstMatch
        for _ in 0..<6 where !row.isHittable { app.swipeDown() }
        row.tap()
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5), "\(name) did not open")
    }

    /// The named bar's back button: the chat's own bar sits behind the settings sheet.
    private func back(_ app: XCUIApplication, from screen: String, to parent: String) {
        app.navigationBars[screen].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars[parent].waitForExistence(timeout: 5), "did not return to \(parent)")
    }

    /// A navigation-link picker: open its list, tap the option; the list pops itself.
    private func pick(_ app: XCUIApplication, _ id: String, _ option: String) {
        let opener = app.descendants(matching: .any)[id].firstMatch
        // the form is lazy: below the theme cards the row is not there until scrolled to
        for _ in 0..<8 where !(opener.exists && opener.isHittable) { app.swipeUp(velocity: .slow) }
        opener.tap()
        func row() -> XCUIElement { app.buttons[option].firstMatch.exists ? app.buttons[option].firstMatch : app.staticTexts[option].firstMatch }
        _ = app.staticTexts[option].firstMatch.waitForExistence(timeout: 3)
        for _ in 0..<6 where !(row().exists && row().isHittable) { app.swipeUp(velocity: .slow) }
        let row = row()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(id) offered no \(option)")
        row.tap()
        if !app.navigationBars["appearance"].waitForExistence(timeout: 3) { app.navigationBars.element(boundBy: app.navigationBars.count - 1).buttons.firstMatch.tap() }
        XCTAssertTrue(shows(app, id, option), "\(id) did not take \(option)")
    }

    /// The picker row reads its choice as a whole word ("small", never "xsmall").
    private func shows(_ app: XCUIApplication, _ id: String, _ option: String) -> Bool {
        let row = app.descendants(matching: .any)[id].firstMatch
        // the form is lazy: in 1.2.0 the size row sits below the theme grid, off screen until scrolled to
        for _ in 0..<6 where !row.waitForExistence(timeout: 1) { app.swipeUp(velocity: .slow) }
        guard row.exists else { return false }
        let text = "\(row.label) \(row.value as? String ?? "")"
        return text.range(of: "\\b\(option)\\b", options: .regularExpression) != nil
    }

    func testEverythingTheOldBuildWroteSurvivesTheUpdate() throws {
        guard phase == "verify" else { throw XCTSkip("run by the I8 upgrade flow (UPGRADE_PHASE=verify)") }
        let app = XCUIApplication()
        ProductE2E.start(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20), "the updated app did not reach the chat")

        // the saved setup the chat was on
        let chip = ProductE2E.whereChip(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "no where chip")
        let seeded = try String(contentsOfFile: try Self.notePath(), encoding: .utf8)
        XCTAssertEqual(Self.selectedModel(chip.label), seeded, "the selected setup did not survive the update: \(chip.label)")

        // the settings
        ProductE2E.openSettings(app)
        XCTAssertEqual(developerSwitch(app).value as? String, "1", "developer mode did not survive the update")
        openSection(app, "appearance")
        // 1.2.0: theme cards replace the colour picker; a saved 1.1.1 tint arrives as teemoon (ThemeEngine's tint map;
        // blue never shipped, pinned in HiddenThemesMigrationTests). A build before 1.2.0 still shows the colour row.
        if app.descendants(matching: .any)["appearance.theme"].firstMatch.waitForExistence(timeout: 3) {
            // An old build with theme cards left its pick in the note; an older one's tint arrives as a theme.
            let expected = (try? String(contentsOfFile: try Self.notePath() + ".theme", encoding: .utf8)) ?? Self.tintAsTheme
            let cell = app.descendants(matching: .any)["theme.grid.\(expected)"].firstMatch
            for _ in 0..<6 where !cell.exists { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(cell.waitForExistence(timeout: 5) && cell.isSelected,
                          "the saved look did not survive the update (\(expected) selected=\(cell.exists && cell.isSelected))")
        } else {
            XCTAssertTrue(shows(app, "appearance.color", Self.tint), "the color did not survive the update")
        }
        XCTAssertTrue(shows(app, "appearance.size", Self.size), "the text size did not survive the update")
        back(app, from: "appearance", to: "settings")
        openSection(app, "chats")
        let haptics = app.switches["haptics"].firstMatch
        XCTAssertTrue(haptics.waitForExistence(timeout: 5), "the haptics switch is missing")
        XCTAssertEqual(haptics.value as? String, "0", "haptics did not survive the update")
        XCTAssertTrue(element(app, "custom").waitForExistence(timeout: 5), "the system prompt row does not read custom")
        element(app, "custom").tap()
        let editor = Self.promptEditor(app)
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "the system prompt editor is missing")
        XCTAssertTrue(Self.promptShown(editor).contains(Self.prompt), "the system prompt did not survive the update: \(Self.around(Self.promptShown(editor)))")
        back(app, from: "system prompt", to: "chats")
        back(app, from: "chats", to: "settings")
        ProductE2E.dismissSettings(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 10), "settings did not close")

        // the chat
        ProductE2E.openChats(app)
        // Its title is the question's words or, when the server answered the title request, the reply's.
        let thread = element(app, "upgrade-survival-")
        XCTAssertTrue(thread.waitForExistence(timeout: 10), "the chat from the old build is gone")
        thread.tap()
        XCTAssertTrue(element(app, Self.reply).waitForExistence(timeout: 10), "the chat survived without its reply")
        XCTAssertTrue(element(app, Self.probe).exists, "the chat survived without its question")

        // the place and the key
        openWhere(app)
        XCTAssertTrue(element(app, Self.place).waitForExistence(timeout: 10) || element(app, "127.0.0.1").exists, "the computer from the old build is gone")
        let provider = cloudRow(app, Self.keyedAt)
        XCTAssertTrue(provider.waitForExistence(timeout: 10), "the cloud filter has no \(Self.keyedAt) row")
        XCTAssertFalse(provider.label.contains("add key"), "the \(Self.keyedAt) key did not survive the update: \(provider.label)")
    }

    // MARK: the store's location (docs/DATA_MODEL.md "Where the store lives")

    /// UPGRADE_PHASE=on61, against build 61 after its verify: a chat with an image arrives (a near.ai export with an inline
    /// PNG) and the old build's chat is deleted, so the 1.0.6 file beside 61's group store is stale.
    func testBuild61AddsAnImageChatAndDeletesTheOldOne() throws {
        guard phase == "on61" else { throw XCTSkip("run by the store-location upgrade flow (UPGRADE_PHASE=on61)") }
        let app = XCUIApplication()
        ProductE2E.start(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20), "build 61 did not reach the chat")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16)).pngData { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        }
        let item: [String: Any] = [
            "type": "message", "id": "msg_up61", "response_id": "resp_up61", "next_response_ids": [],
            "created_at": 1_763_200_000, "status": "completed", "model": "test-model",
            "previous_response_id": "resp_outside_up61", "role": "user",
            "content": [["type": "input_text", "text": Self.made61],
                        ["type": "input_image", "image_url": "data:image/png;base64," + png.base64EncodedString()]]]
        let file = FileManager.default.temporaryDirectory.appending(path: "up61-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: [item]).write(to: file)
        XCUIDevice.shared.system.open(file)
        let confirm = app.buttons["import.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "the export did not reach the confirm step")
        ProductE2E.tapUntilGone(confirm)
        let done = app.buttons["import.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 15), "the import did not finish")
        done.tap()
        let offer = app.alerts["delete the export file?"]
        if offer.waitForExistence(timeout: 3) { offer.buttons["not now"].tap() }
        Self.deleteChat(app, Self.probe)
        // deleteChat leaves the list open.
        XCTAssertTrue(element(app, Self.made61).waitForExistence(timeout: 10), "the imported chat is not in build 61's list")
    }

    /// UPGRADE_PHASE=delete, on this build over 1.0.6: the old build's chat is deleted here. The flow's script then reads
    /// every store file in both containers: no copy of it may remain.
    func testDeletingTheOldChatOnThisBuild() throws {
        guard phase == "delete" else { throw XCTSkip("run by the store-location upgrade flow (UPGRADE_PHASE=delete)") }
        let app = XCUIApplication()
        ProductE2E.start(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20), "the app did not reach the chat")
        Self.deleteChat(app, Self.probe)
    }

    /// UPGRADE_PHASE=verify61, on this build over 61: 61's live chats moved back, the image with them, and the chat 61
    /// deleted is still gone (the stale 1.0.6 copy still had it).
    func testBuild61sChatsSurviveTheMoveBack() throws {
        guard phase == "verify61" else { throw XCTSkip("run by the store-location upgrade flow (UPGRADE_PHASE=verify61)") }
        let app = XCUIApplication()
        ProductE2E.start(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20), "the updated app did not reach the chat")
        ProductE2E.openChats(app)
        let chat = element(app, Self.made61)
        XCTAssertTrue(chat.waitForExistence(timeout: 10), "the chat made on build 61 is gone")
        XCTAssertFalse(element(app, Self.probe).exists, "the chat deleted on build 61 came back from the 1.0.6 copy")
        chat.tap()
        XCTAssertTrue(app.buttons["chat.messageImage"].firstMatch.waitForExistence(timeout: 10),
                      "the chat made on build 61 lost its image")
    }

    /// The chats list's delete: swipe, the action, the confirmation (labels are lowercase).
    private static func deleteChat(_ app: XCUIApplication, _ title: String) {
        ProductE2E.openChats(app)
        let row = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no chat \(title) to delete")
        row.swipeLeft()
        let alert = app.alerts["delete this chat?"].firstMatch
        let swipeDelete = app.buttons["delete"].firstMatch
        if !alert.waitForExistence(timeout: 2) {
            if !swipeDelete.waitForExistence(timeout: 3) { row.swipeLeft() }
            XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5), "swipe never revealed the delete action")
            swipeDelete.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 5), "delete confirmation alert missing")
        }
        alert.buttons["delete"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "the deleted chat is still in the list")
    }
}

#endif
