//
//  ChatLeadingPillUITests.swift
//  teemoonUITests
//
//  : the empty chat's leading pill holds the chats button only, as in 1.2.1. A build from a dev commit drew where's
//  circled X (the regular-width inspector's close) beside it at compact width: the inspector's content sat in the
//  chat's NavigationStack and its `.barLeading` item reached the phone's bar while the inspector was down
//  (iPhone 16 Pro, iOS 27.3; near.ai glm 5.3 flash verifying, keyboard up). Stills are attached in both schemes.
//

#if os(iOS)
import XCTest

final class ChatLeadingPillUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "compact width: the phone's bar")
    }

    @MainActor func testEmptyChatLeadingPillHasNoCloseLight() throws { try checkPill(scheme: "light") }
    @MainActor func testEmptyChatLeadingPillHasNoCloseDark() throws { try checkPill(scheme: "dark") }

    @MainActor private func checkPill(scheme: String) throws {
        let app = ProductE2E.launch(arguments: ["--uitesting", "-appColorScheme", scheme],
                                    environment: ["UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.3-flash",
                                                  "UITEST_SEED_ATTESTATION": "verifyingPending"])
        let bar = app.navigationBars.firstMatch
        let chats = bar.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "no chats button in the chat's bar")
        let composer = app.composer
        XCTAssertTrue(composer.waitForExistence(timeout: 20), "no chat.composer")
        composer.tap()
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 6)
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))

        let still = XCTAttachment(screenshot: app.screenshot())
        still.name = "153-empty-chat-compact-\(scheme)"
        still.lifetime = .keepAlways
        add(still)

        let labels = bar.buttons.allElementsBoundByIndex.map { "\($0.identifier)|\($0.label)" }
        print("PILL \(scheme) bar buttons: \(labels)")
        XCTAssertFalse(bar.buttons["close"].exists, "a close button sits in the chat's bar: \(labels)")
        XCTAssertFalse(bar.buttons["attestation.close"].exists, "the trust view's close sits in the chat's bar: \(labels)")
        let xmarks = bar.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'xmark' OR identifier CONTAINS[c] 'xmark'"))
        XCTAssertEqual(xmarks.count, 0, "an xmark sits in the chat's bar: \(labels)")
        // The pill's left half holds the chats button alone.
        let leading = bar.buttons.allElementsBoundByIndex.filter {
            $0.exists && $0.frame.maxX <= bar.frame.midX - 60 && $0.frame.width > 0
        }
        XCTAssertEqual(leading.map(\.label), [chats.label], "leading pill: \(leading.map(\.label))")
    }
}
#endif
