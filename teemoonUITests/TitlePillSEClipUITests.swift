//
//  TitlePillSEClipUITests.swift
//  teemoonUITests
//
//  The title pill (title + a caption wrapped to two lines) sits inside the navigation bar, below the status bar, at every
//  text size (2026-12-05). Run on the iPhone SE 3rd generation (teemoon-se3) and the 17 Pro (teemoon-ci27).
//  Seeded hard block, the longest caption, fake data only. Prints PILLCLIP frames; stills go to an attachment, the
//  runner's tmp folder, and PILL_SHOT_DIR (set it with the TEST_RUNNER_ prefix) when set.
//  The caption's line count against the lines it needs is TitleCaptionWrapTests (hosted, pixels).
//

import XCTest

final class TitlePillSEClipUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    private func f(_ r: CGRect) -> String {
        String(format: "x %.1f y %.1f w %.1f h %.1f (maxY %.1f)", r.minX, r.minY, r.width, r.height, r.maxY)
    }

    /// Launches a blocked empty chat at `category` and measures the pill against the window and the bar.
    @MainActor
    private func measure(_ category: String, strict: Bool) {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-UIPreferredContentSizeCategoryName", category],
                                    environment: ["UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.3-flash",
                                                  "UITEST_SEED_ATTESTATION": "hardFailure",
                                                  "UITEST_RESET_LOCAL_MODELS": "1"])
        defer { app.terminate() }
        let pill = ProductE2E.titleBlock(app)
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "\(category): title block missing")
        XCTAssertTrue(ProductE2E.titleLooksBlocked(app), "\(category): not the hard block: \(ProductE2E.titleLabel(app))")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars.firstMatch
        let status = app.statusBars.firstMatch
        let p = pill.frame
        print("PILLCLIP \(category) window \(f(window))")
        print("PILLCLIP \(category) navbar \(bar.exists ? f(bar.frame) : "absent")")
        print("PILLCLIP \(category) pill \(f(p))")
        guard strict else { return }

        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "title-pill-\(category)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let name = "pill-\(Int(window.width))x\(Int(window.height))-\(category).png"
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name))
        if let dir = ProcessInfo.processInfo.environment["PILL_SHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }

        XCTAssertTrue(window.contains(p), "\(category): the pill leaves the window: pill \(f(p)), window \(f(window))")
        XCTAssertTrue(bar.exists, "\(category): no navigation bar")
        let b = bar.frame
        XCTAssertGreaterThanOrEqual(p.minY, b.minY - 0.5, "\(category): the pill starts above the nav bar: pill \(f(p)), bar \(f(b))")
        XCTAssertLessThanOrEqual(p.maxY, b.maxY + 0.5, "\(category): the pill runs past the nav bar's bottom: pill \(f(p)), bar \(f(b))")
        if status.exists, !status.frame.isEmpty {
            XCTAssertGreaterThanOrEqual(p.minY, status.frame.maxY - 0.5,
                                        "\(category): the pill rides into the status bar: pill \(f(p)), status \(f(status.frame))")
        }
        for id in ["chat.jumpCharacter", "chat.exposureDivider", "chat.freshStartRule"] {
            let el = app.descendants(matching: .any)[id].firstMatch
            guard el.exists, !el.frame.isEmpty else { continue }
            XCTAssertFalse(el.frame.intersects(p), "\(category): the pill overlaps \(id): pill \(f(p)), \(id) \(f(el.frame))")
        }
    }

    @MainActor func testThePillSitsInTheBarAtTheDefaultSize() { measure("UICTContentSizeCategoryL", strict: true) }

    @MainActor func testThePillSitsInTheBarAtTheLargestText() { measure("UICTContentSizeCategoryAccessibilityXXXL", strict: true) }

    /// Measurement only (PILL_SWEEP=1 with the TEST_RUNNER_ prefix): the pill at each size, for choosing the cap.
    @MainActor func testSweepTheSizes() throws {
        guard ProcessInfo.processInfo.environment["PILL_SWEEP"] == "1" else { throw XCTSkip("PILL_SWEEP not set") }
        for c in ["XL", "XXL", "XXXL", "AccessibilityM"] { measure("UICTContentSizeCategory\(c)", strict: false) }
    }

    /// At an accessibility size the bar takes a long press on the title (no rename menu there, measured before the Large
    /// Content Viewer was added, 2026-12-05); rename stays in the chats list's row menu and VoiceOver's actions. The press
    /// must show the viewer, never open the trust sheet. A still is taken mid-press (LCV_SHOT_DIR, TEST_RUNNER_ prefix).
    @MainActor func testLongPressAtTheLargestTextShowsTheViewerNotTheSheet() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            + ProductE2E.noReviewAsk
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = "4"
        ProductE2E.start(app)
        defer { app.terminate() }
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded thread not in the chats list")
        row.tap()
        let pill = ProductE2E.titleBlock(app)
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "no chat.titleBlock")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        var midPress: XCUIScreenshot?
        let taken = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { midPress = XCUIScreen.main.screenshot(); taken.signal() }
        pill.press(forDuration: 2.0)
        _ = taken.wait(timeout: .now() + 5)
        if let midPress {
            let a = XCTAttachment(screenshot: midPress)
            a.name = "long-press-mid-ax-xxxl"
            a.lifetime = .keepAlways
            add(a)
            if let dir = ProcessInfo.processInfo.environment["LCV_SHOT_DIR"] {
                let w = Int(app.windows.firstMatch.frame.width)
                try? midPress.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("long-press-mid-\(w).png"))
            }
        }
        print("PILLCLIP long press at AX XXXL: rename menu \(app.buttons["rename"].firstMatch.exists ? "shown" : "not shown")")
        XCTAssertFalse(app.navigationBars["who can read this?"].waitForExistence(timeout: 2),
                       "a long press at AX XXXL opened the trust sheet")
    }
}
