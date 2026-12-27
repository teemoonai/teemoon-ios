//
//  ThinkingChipUITests.swift
//  teemoonUITests
//
//  The waiting chip ("waiting for …" until the first token, chat.activityChip) in mochi dark at the default and
//  the largest text size, for android's ellipsis reference (2026-12-09: "the elipses in the thinking chip on android are
//  somehow not at period height"). Writes thinking-<phase>-<size>.png to the runner's tmp and prints THINK <path> <frame>.
//  A capture tool, not a gate. Fake server, fake data, simulator only.
//

#if os(iOS)
import XCTest

final class ThinkingChipUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        server = try EmbeddedFakeSSEServer(lines: 4, delay: 0.05, reasoningLines: 40)
        server.modelIDs = ["fake-model"]
        server.startDelay = 5   // the chip is up only until the first token
    }

    override func tearDown() { server?.stop() }

    private func save(_ app: XCUIApplication, _ name: String, _ element: XCUIElement) throws {
        let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("thinking-\(name).png")
        try app.screenshot().pngRepresentation.write(to: shot)
        print("THINK \(shot.path) \(element.exists ? element.frame : .zero) label \(element.exists ? element.label : "-")")
    }

    private func capture(_ size: String, category: String?) throws {
        var args = ["--uitesting", "-developerModeEnabled", "NO", "-appTheme", "mochi", "-appColorScheme", "dark"]
        if let category { args += ["-UIPreferredContentSizeCategoryName", category] }
        let app = ProductE2E.launch(arguments: args,
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        ProductE2E.typeIntoComposer(app, "think first")
        ProductE2E.send(app)
        if app.keyboards.firstMatch.exists { app.swipeDown(velocity: .slow) }
        let chip = app.descendants(matching: .any)["chat.activityChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "no thinking chip")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        try save(app, "chip-\(size)", chip)
        // later in the wait: the same chip with a longer count (the fake server's reasoning does not reach the reply's
        // own "thinking… Ns" header on 2026-12-09; the chip runs on until the stop)
        RunLoop.current.run(until: Date().addingTimeInterval(5.5))
        try save(app, "later-\(size)", chip)
    }

    func testMochiDarkDefault() throws { try capture("default", category: nil) }

    func testMochiDarkLargest() throws { try capture("largest", category: "UICTContentSizeCategoryAccessibilityXXXL") }
}
#endif
