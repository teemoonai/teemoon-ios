//
//  SendQuestionUITests.swift
//  teemoonUITests
//
//  protects: the send's question says what is asked now, on screen (2026-12-24). iOS never redraws an alert that is up: with NVIDIA silent, or its
//  answer outside this phone's clock, the question went on saying "still checking" and offering "send anyway", while every unit test read the right
//  words in memory. The check's end is made up (`-DesignTour question-…`, Debug builds only); nothing goes to near.ai.
//

#if os(iOS)
import XCTest

final class SendQuestionUITests: XCTestCase {
    private static let stillChecking = "still checking near.ai's hardware"

    override func setUpWithError() throws { continueAfterFailure = false }

    /// Sends "hello", reads the first question, and gives the app back with it up.
    private func asked(_ tour: String, title: String = SendQuestionUITests.stillChecking, _ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-DesignTour", tour] + more
        ProductE2E.start(app)
        ProductE2E.typeIntoComposer(app, "hello")
        ProductE2E.send(app)
        XCTAssertTrue(app.alerts[title].waitForExistence(timeout: 20), "no still-checking question")
        XCTAssertEqual(buttons(app), ["send anyway", "wait"])
        return app
    }

    private func buttons(_ app: XCUIApplication) -> [String] { app.alerts.firstMatch.buttons.allElementsBoundByIndex.map(\.label).sorted() }

    /// "don't send": nothing went, and the message is back in the composer.
    private func declines(_ app: XCUIApplication) {
        app.alerts.buttons["don't send"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5), "another question came up")
        isBackInTheComposer(app)
    }

    private func isBackInTheComposer(_ app: XCUIApplication) {
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'hello'"), object: ProductE2E.composer(app))
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 5), .completed, "the message is not in the composer")
    }

    func testNVIDIASilentIsSaidOnTheQuestionThatIsUp() {
        let app = asked("question-nvidia-silent")
        let ended = app.alerts["couldn't check near.ai's hardware"]
        XCTAssertTrue(ended.waitForExistence(timeout: 15), "the question kept its old words")
        XCTAssertFalse(app.alerts[Self.stillChecking].exists)
        XCTAssertTrue(ended.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "teemoon couldn't finish NVIDIA")).firstMatch.exists)
        XCTAssertEqual(buttons(app), ["don't send", "send anyway"])
        ProductE2E.attachScreenshot(app, name: "question-nvidia-silent", to: self)
        declines(app)
    }

    func testTheClocksBlockOffersNoSendOnTheQuestionThatIsUp() {
        let app = asked("question-clock")
        let blocked = app.alerts["couldn't finish the check"]
        XCTAssertTrue(blocked.waitForExistence(timeout: 15), "the question kept its old words")
        XCTAssertFalse(app.alerts[Self.stillChecking].exists)
        XCTAssertEqual(buttons(app), ["don't send", "retry check"])
        ProductE2E.attachScreenshot(app, name: "question-clock", to: self)
        declines(app)
    }

    /// At the largest text the alert cut "near.ai's ha…" and "retry verifica-": the picture shows whether the short words fit.
    func testTheLargestTextHasShortWords() {
        let app = asked("question-clock", title: "still checking", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        ProductE2E.attachScreenshot(app, name: "question-largest-checking", to: self)
        XCTAssertTrue(app.alerts["sending blocked"].waitForExistence(timeout: 15), "the question kept its old words")
        XCTAssertEqual(buttons(app), ["don't send", "retry"])
        ProductE2E.attachScreenshot(app, name: "question-largest-blocked", to: self)
    }

    func testAGreenEndTakesTheQuestionDown() {
        let app = asked("question-green")
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 15), "the question stood over a green chat")
        isBackInTheComposer(app)
        // And none comes up again.
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
    }
}
#endif
