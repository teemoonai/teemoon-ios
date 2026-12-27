//
//  NoKeySendGateCaptureUITests.swift
//  teemoonUITests
//
//  A cloud setup saved without a key. Captures the send gate's key panel and the
//  places & keys row that says so — the two screens a tester saw as
//  "HTTP 422 Field required" and "cloud keys 1".
//
//  Extract the images after a run:
//    xcrun xcresulttool export attachments --path <run>.xcresult --output-path out
//

import XCTest

final class NoKeySendGateCaptureUITests: XCTestCase {
    override func setUpWithError() throws {
        try CaptureRig.skipUnlessAsked()
        continueAfterFailure = false
    }

    func testKeylessBraveAnswersIsGatedAndBadged() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        app.launchEnvironment = ["UITEST_SEED_PRESET": "brave", "UITEST_SEED_NO_KEY": "1"]
        ProductE2E.start(app)

        ProductE2E.typeIntoComposer(app, "What's the best boutique shop in Paris")
        ProductE2E.send(app)

        //  F2: the key panel over the composer replaced the "no api key" alert and its jump to the edit form.
        let panel = app.descendants(matching: .any)["keyFix.missing"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "the no-key panel did not appear")
        Thread.sleep(forTimeInterval: 0.5)
        ProductE2E.attachScreenshot(app, name: "SHOT-1-no-key-panel", to: self)
        // Nothing went out: the prompt is still in the composer, not in the transcript.
        XCTAssertFalse(app.buttons["chat.stop"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["keyFix.field"].firstMatch.exists, "the panel has the key field")
        XCTAssertFalse(app.buttons["keyFix.save"].firstMatch.isEnabled, "save and send waits for a key")
        XCTAssertTrue(app.buttons["keyFix.somethingElse"].firstMatch.exists)

        ProductE2E.openSettings(app)
        let places = app.buttons["settings.providers"].firstMatch
        XCTAssertTrue(places.waitForExistence(timeout: 5))
        places.tap()
        let row = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@ AND value CONTAINS %@", ", edit", "needs key")).firstMatch
        for _ in 0..<5 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 0.4) }
        XCTAssertTrue(row.exists, "places & keys does not say the key is missing")
        ProductE2E.attachScreenshot(app, name: "SHOT-2-places-keys-row", to: self)

        // Adding another cloud setup with the key blank: save stays grey until
        // there is a key. This is the tap that used to create the keyless setup.
        let pick = app.descendants(matching: .any)["places.pickProvider"].firstMatch
        for _ in 0..<5 where !(pick.exists && pick.isHittable) { app.swipeDown(velocity: .slow); Thread.sleep(forTimeInterval: 0.4) }
        pick.tap()
        // Step one: the provider list.
        XCTAssertTrue(app.navigationBars["add cloud key"].waitForExistence(timeout: 5),
                      "pick a provider instead should push the provider list")
        Thread.sleep(forTimeInterval: 0.5)
        ProductE2E.attachScreenshot(app, name: "SHOT-5b-add-cloud-key-provider-list", to: self)
        // The row's label is "name, description". The chat's Where chip and the
        // cloud-keys row behind both start with the same name, so match on the
        // description, which only this row carries.
        let tile = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'cited answers'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 8), "brave answers provider row missing")
        tile.tap()
        // The form asks one question, the key; its label and address are filled in under "advanced".
        XCTAssertTrue(app.navigationBars["add brave answers key"].waitForExistence(timeout: 5),
                      "the brave answers row did not open its key form")
        XCTAssertTrue(app.secureTextFields["provider.keyField"].firstMatch.waitForExistence(timeout: 5), "the form has no key field")
        let save = app.buttons["save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "save can be tapped with no key")
        Thread.sleep(forTimeInterval: 0.6)
        ProductE2E.attachScreenshot(app, name: "SHOT-6-add-brave-no-key", to: self)
    }
}
