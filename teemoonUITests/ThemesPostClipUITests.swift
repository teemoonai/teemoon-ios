//
//  ThemesPostClipUITests.swift
//  teemoonUITests
//
//  The themes post clip for marketing (2026-12-09): a chat that looks like a real use, a hold on the character above
//  the composer, a slow slide that rests ~0.8 s on nap cat, pond, axolotl and shiba so the whole screen restyles on each,
//  and the lift on shiba, held 1.5 s. Light mode, fake server, a neutral model name (no real model's name, so the reply
//  need not be one a real model gave). Prints "CLIP themes-post begin|end <epoch>" for the recording made outside the
//  test. A capture tool, not a gate. Simulator only, never a phone.
//
//  XCUITest's drag has one segment and no pauses, so the finger is a synthesized pointer path (XCPointerEventPath, the
//  event record XCUITest itself builds a drag from): down, a hold, then a move and a rest per theme, then the lift.
//

#if os(iOS)
import XCTest

@objc private protocol PointerPath {
    @objc(initForTouchAtPoint:offset:) func initForTouch(at point: CGPoint, offset: Double) -> PointerPath
    @objc(moveToPoint:atOffset:) func move(to point: CGPoint, atOffset offset: Double)
    @objc(liftUpAtOffset:) func liftUp(atOffset offset: Double)
}

@objc private protocol EventRecord {
    @objc(initWithName:interfaceOrientation:) func initWith(name: String, orientation: Int) -> EventRecord
    @objc(addPointerEventPath:) func add(_ path: PointerPath)
    @objc(synthesizeWithError:) func synthesize() throws
}

final class ThemesPostClipUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!
    private static let prompt = "which is less sweet, a honeycrisp or a granny smith?"
    private static let reply = """
    A granny smith is the less sweet of the two.

    It's tart and firm, with noticeably more acid and a little less sugar than a honeycrisp, \
    which is bred to taste sweet and juicy.

    For baking, the granny smith holds its shape and balances a sweet filling.
    """
    private static let title = "less sweet apple"
    /// An earlier short turn, so the question's bubble sits in the screen's lower two-thirds (the maintainer's framing C, 2026-12-09:
    /// marketing crops a 4:5 frame from the lower screen, and it must hold the question).
    private static let opener = "is a honeycrisp a sweet apple?"
    private static let openerReply = "Yes, very: it's one of the sweetest common apples, crisp and juicy."
    /// The row's slots, left to right (ThemeRowLayout); the rests, never two greens in a row.
    private static let row = ["teemoon", "mochi", "napCat", "pond", "slowSloth", "axolotl", "shiba"]
    private static let rests = ["napCat", "pond", "axolotl", "shiba"]

    override func setUpWithError() throws {
        continueAfterFailure = false
        try CaptureRig.skipUnlessAsked()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.006)
        server.replies = [Self.openerReply, Self.reply]
        server.titleReply = Self.title
        server.modelIDs = ["my model"]
    }

    override func tearDown() { server?.stop() }

    private func mark(_ phase: String) { print("CLIP themes-post \(phase) \(Date().timeIntervalSince1970)") }

    func testThemesPost() throws {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appColorScheme", "light"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "my model",
                                                  "UITEST_SEED_LOCAL_NAME": "home", "UITEST_SEED_LOCAL_KIND": "ollama"])
        let composer = ProductE2E.composer(app)
        XCTAssertTrue(composer.waitForExistence(timeout: 20))
        composer.tap()
        composer.typeText(Self.opener)
        app.buttons["chat.send"].firstMatch.tap()
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "crisp and juicy")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), "the first reply never rendered")
        _ = app.buttons["chat.stop"].waitForNonExistence(timeout: 20)
        composer.typeText(Self.prompt)
        app.buttons["chat.send"].firstMatch.tap()
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "balances a sweet filling")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "the reply never rendered")
        _ = app.buttons["chat.stop"].waitForNonExistence(timeout: 20)
        let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS[c] %@", Self.title),
                                               object: app.descendants(matching: .any)["chat.titleBlock"].firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [titled], timeout: 20), .completed, "the title never arrived")
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let bubble = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "honeycrisp or a granny")).firstMatch
        let screen = app.windows.firstMatch.frame.height
        print("FRAMING question bubble \(bubble.frame) screen \(screen)")
        XCTAssertGreaterThan(bubble.frame.minY, screen / 3, "the question's bubble is in the top third: the 4:5 crop would miss it")
        for word in ["fake-model", "question 0", "choose where"] {
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", word)).firstMatch.exists,
                           "\"\(word)\" is on screen")
        }

        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 10), "no chat.jumpCharacter")
        let window = app.windows.firstMatch.frame
        let slot = (window.width - 32) / 7
        let c = character.frame
        let y = c.minY + c.height * 0.3
        func x(_ id: String) -> CGFloat { 16 + slot * (CGFloat(Self.row.firstIndex(of: id)!) + 0.5) }

        RunLoop.current.run(until: Date().addingTimeInterval(2))   // the recorder's lead-in on the settled chat
        mark("begin")
        // down, held 0.6 s until the row opens; then per rest a slow move (~0.5 s) and a 0.8 s rest; the lift 0.1 s after
        // the last rest's end, and the 1.5 s hold on the result is the test's wait below
        let pathClass = NSClassFromString("XCPointerEventPath")!, recordClass = NSClassFromString("XCSynthesizedEventRecord")!
        let path = unsafeBitCast((pathClass as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue(),
                                 to: PointerPath.self).initForTouch(at: CGPoint(x: c.midX, y: y), offset: 0)
        var t = 0.6
        var last = c.midX
        for id in Self.rests {
            let target = x(id), steps = 10, move = 0.5
            for k in 1...steps {
                path.move(to: CGPoint(x: last + (target - last) * CGFloat(k) / CGFloat(steps), y: y), atOffset: t + move * Double(k) / Double(steps))
            }
            last = target
            t += move + 0.8
        }
        path.liftUp(atOffset: t + 0.1)
        let record = unsafeBitCast((recordClass as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue(),
                                   to: EventRecord.self).initWith(name: "themes post", orientation: UIInterfaceOrientation.portrait.rawValue)
        record.add(path)
        try record.synthesize()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        mark("end")
        XCTAssertEqual(character.label, "shiba", "the lift did not land on shiba (\"\(character.label)\")")
    }
}
#endif
