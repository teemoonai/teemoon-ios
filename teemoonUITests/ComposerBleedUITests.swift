//
//  ComposerBleedUITests.swift
//  teemoonUITests
//
//  Reply text scrolled under the composer, for a still of whether any of it reads through (pm 2026-12-09: android showed
//  chat text bleeding through the composer in sloth dark). Slow sloth dark and shiba dark. Writes
//  composer-bleed-<theme>-<mode>.png to the runner's tmp and prints BLEED <path>. A capture tool, not a gate. Fake server,
//  fake data, simulator only.
//

#if os(iOS)
import XCTest

final class ComposerBleedUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<24).map { "READABLE LINE \($0): the quick brown fox jumps over the lazy dog." }.joined(separator: "\n\n")]
    }

    override func tearDown() { server?.stop() }

    private func capture(theme: String, mode: String) throws {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO", "-appTheme", theme, "-appColorScheme", mode],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        ProductE2E.typeIntoComposer(app, "write a long reply")
        ProductE2E.send(app)
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 30))
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        // pull the transcript down a little from the bottom: lines that sat above the composer now run under it
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 90)), withVelocity: .slow, thenHoldForDuration: 0.6)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let field = ProductE2E.composer(app)
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("composer-bleed-\(theme)-\(mode).png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("BLEED \(shot.path) composer \(field.frame) window \(app.windows.firstMatch.frame)")
    }

    func testSlowSlothDark() throws { try capture(theme: "slowSloth", mode: "dark") }

    func testShibaDark() throws { try capture(theme: "shiba", mode: "dark") }

    /// The light still android asked for (2026-12-09), for the top edge: the same full-screen shot shows text under the title.
    /// The moon (a peeker) half behind the panel (android 2026-12-09: is its hidden part blurred through the glass or hidden?).
    func testTeemoonDark() throws { try capture(theme: "teemoon", mode: "dark") }

    func testTeemoonLight() throws { try capture(theme: "teemoon", mode: "light") }

    func testNapCatLight() throws { try capture(theme: "napCat", mode: "light") }
}
#endif
