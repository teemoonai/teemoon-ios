//
//  ChatIdleUITests.swift
//  teemoonUITests
//
//  An idle chat goes idle: after the jump and a turn to landscape and back with the keyboard up, the app stops
//  animating, so XCUITest's wait for idle on the next turn returns in seconds. The 71 gate's test14_napCat_dark waited
//  the full 60 s on each turn ("App animations complete notification not received") until the 6-min allowance killed it;
//  a character, glide or display link that never rests keeps an open app drawing frames (Android's twin: ChatIdleRestTest).
//

#if os(iOS)
import XCTest

final class ChatIdleUITests: XCTestCase {
    private static let turns = 12
    private static let rounds = 4

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    @MainActor func testTheChatGoesIdleAfterTheJumpAndATurn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appTheme", "napCat", "-appColorScheme", "dark"]
        app.launchEnvironment["UITEST_SEED_LONG_THREAD"] = String(Self.turns)
        app.launch()
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 20), "chats-list button never appeared")
        chats.tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "question 0:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded long thread not in the chats list")
        row.tap()
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 20), "no chat.composer")
        let character = app.descendants(matching: .any)["chat.jumpCharacter"].firstMatch
        XCTAssertTrue(character.waitForExistence(timeout: 10), "no chat.jumpCharacter")

        for round in 1...Self.rounds {
            if app.keyboards.firstMatch.exists { app.collectionViews.firstMatch.swipeDown(velocity: .slow) }
            for _ in 0..<4 { app.collectionViews.firstMatch.swipeDown(velocity: .fast) }
            let offered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "jump to latest"), object: character)
            XCTAssertEqual(XCTWaiter().wait(for: [offered], timeout: 5), .completed, "round \(round): no jump offered at the top")
            character.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            composer.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "round \(round): no keyboard")
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            for (name, turn) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
                let t0 = Date()
                XCUIDevice.shared.orientation = turn
                let waited = Date().timeIntervalSince(t0)
                print(String(format: "IDLE round %d turn to %@: %.2f s", round, name, waited))
                XCTAssertLessThan(waited, 20, "round \(round): the app never went idle after the turn to \(name)")
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
        }
    }
}
#endif
