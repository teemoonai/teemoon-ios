//
//  ProductE2ETests.swift
//  teemoonUITests
//
//  Tier A: offline product E2E. Embedded fake SSE, no API keys, no live near.ai.
//  This is the suite CI runs — not the whole teemoonUITests target.
//

#if os(iOS)
import UIKit
import XCTest

final class ProductE2ETests: XCTestCase {

    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.005)
        server.replies = ["first-reply-alpha"]
    }

    override func tearDown() {
        server?.stop()
        server = nil
    }

    // MARK: - Launch / composer

    func testLaunchShowsComposerAndDisabledSend() {
        let app = ProductE2E.launchLocal(server: server)
        let composer = ProductE2E.composer(app)
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "composer missing")
        let send = app.buttons["chat.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "send missing")
        XCTAssertFalse(send.isEnabled, "send should be disabled when the composer is empty")
    }

    /// A tap on the paperclip opens the menu. It used to open the photo picker straight away, leaving
    /// "take photo" behind a long-press nobody found (the maintainer, 2026-10-30). The simulator has no camera,
    /// so "take photo" itself is only listed on a device.
    func testPaperclipTapOpensTheAttachMenu() {
        let app = ProductE2E.launchLocal(server: server, extraEnv: ["UITEST_SEED_LOCAL_SEES_IMAGES": "1"])
        let clip = app.buttons["chat.attach"].firstMatch
        XCTAssertTrue(clip.waitForExistence(timeout: 15), "paperclip missing")
        clip.tap()
        XCTAssertTrue(app.buttons["choose photos"].firstMatch.waitForExistence(timeout: 5),
                      "a tap on the paperclip did not open the attach menu")
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            XCTAssertTrue(app.buttons["take photo"].firstMatch.exists, "the menu has no take photo")
        }
    }

    // MARK: - Chat

    // MARK: - Switching providers mid-session

    /// NVIDIA on the dev build, 2026-09-12: after a near.ai session whose
    /// verifier was still running, every send on a plain-TLS provider was
    /// refused with "verification is still running, so nothing was sent".
    /// The provider smokes never see this — they bypass the gate. This is
    /// the sequence a user does constantly: verify on near.ai, switch, send.
    func testSwitchingFromAVerifyingAttestedSessionToALocalProviderSends() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "zai-org/GLM-5.1-FP8",
            "UITEST_SEED_ATTESTATION": "verifyingPending",
            "UITEST_RESET_LOCAL_MODELS": "1",
            "UITEST_SEED_ALSO_LOCAL_ENDPOINT": server.baseURL,
            "UITEST_SEED_LOCAL_MODEL": "fake-model",
        ])
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 15), "title block missing")
        XCTAssertTrue(ProductE2E.folded(ProductE2E.titleLabel(app)).contains("verifying"),
                      "precondition: the near.ai session is verifying — \(ProductE2E.titleLabel(app))")

        // Switch to the local setup through the Where sheet.
        let chip = ProductE2E.whereChip(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "where chip missing")
        chip.tap()
        let localRow = app.descendants(matching: .any)
            .matching(identifier: "where.row")
            .matching(NSPredicate(format: "label CONTAINS[c] 'fake-model'")).firstMatch
        XCTAssertTrue(localRow.waitForExistence(timeout: 10), "local row missing in the where sheet")
        localRow.tap()
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 10), "composer missing after the switch")

        ProductE2E.sendAndWait(app, "after-switch")
        XCTAssertTrue(ProductE2E.elementContaining(app, "first-reply-alpha").waitForExistence(timeout: 10),
                      "the reply never arrived after switching providers")
        let dialog = ProductE2E.sendGateDialog(app)
        XCTAssertFalse(dialog.exists, "no send-gate question on a plain-TLS send: \(dialog.label)")
        XCTAssertFalse(app.descendants(matching: .any)["chat.error"].firstMatch.exists,
                       "a plain-TLS send after an attested session must not raise the error surface")
    }

    func testSendThenSettleShowsAReply() {
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.sendAndWait(app, "ping-one")
        XCTAssertTrue(ProductE2E.elementContaining(app, "first-reply-alpha").waitForExistence(timeout: 10),
                      "assistant reply never appeared")
        XCTAssertFalse(app.buttons["chat.stop"].exists, "stop still up after settle")
        // Guard for the fail-closed E2EE work (findings 4.1/4.5): a normal
        // send on a NON-attested provider must stay entirely unaffected — a
        // reply, and no error surface. If a fail-closed guard ever misfires
        // on the ordinary path, this is the assertion that catches it.
        XCTAssertFalse(app.descendants(matching: .any)["chat.error"].firstMatch.exists,
                       "a legitimate send must not raise the error surface")
    }

    func testSecondSendGetsASecondReply() {
        server.replies = ["first-reply-alpha", "second-reply-beta"]
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.sendAndWait(app, "turn-one")
        XCTAssertTrue(ProductE2E.elementContaining(app, "first-reply-alpha").waitForExistence(timeout: 10))

        ProductE2E.sendAndWait(app, "turn-two")
        XCTAssertTrue(ProductE2E.elementContaining(app, "second-reply-beta").waitForExistence(timeout: 10),
                      "second reply never appeared")
        XCTAssertFalse(ProductE2E.titleLooksMismatched(app),
                       "local two-turn invented a mismatch: \(ProductE2E.titleLabel(app))")
    }

    /// the maintainer 2026-12-06 (pm/evidence/1.2.0-ui/maintainer/2026-12-06-second-send-debug-card.png, developer mode on): after
    /// the second send, turn 1's debug card sat half under the composer and the new prompt never reached the top.
    func testTheSecondSendAnchorsItsPromptWithTheDebugCardOn() {
        server.replies = [(1...30).map { "first-turn line \($0) of an answer long enough to fill the screen." }
                            .joined(separator: "\n\n"),
                          "second-reply-beta"]
        let app = ProductE2E.launchLocal(server: server, extraEnv: ["UITEST_DEVELOPER_MODE": "1"])
        ProductE2E.sendAndWait(app, "turn-one")
        XCTAssertTrue(ProductE2E.waitForDebugCardOnScreen(app), "developer mode is on but turn 1's card never showed")
        Thread.sleep(forTimeInterval: 1.0)

        ProductE2E.sendAndWait(app, "turn-two")
        XCTAssertTrue(ProductE2E.elementContaining(app, "second-reply-beta").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2.0)
        ProductE2E.attachScreenshot(app, name: "second-send-debug-card", to: self)
        let band = app.transcript.frame
        let prompt = app.transcript.staticTexts.matching(NSPredicate(format: "label == %@", "turn-two")).firstMatch
        XCTAssertTrue(prompt.exists, "turn 2's prompt is not on screen after the send")
        print("[second-send] prompt at \(prompt.frame.minY) in \(band.minY)...\(band.maxY)")
        XCTAssertLessThan(prompt.frame.minY, band.minY + band.height * 0.4,
                          "turn 2's prompt sits at \(prompt.frame.minY) in \(band.minY)...\(band.maxY): the send stopped short")
    }

    /// The first send titles the chat with its message, in place (the cut itself is checked on a recording:
    /// MotionClipsUITests.test00TitleOnFirstSend, the maintainer 2026-11-14); after the first reply the chat's own model
    /// names it (docs/CHAT_TITLES.md, shipped 1.2.0). The 1.2.1 public runner read the title after the reply and
    /// saw the model's title: the fake server had answered the title request with the turn's reply.
    func testTheFirstSendTitlesTheChatWithItsMessage() {
        let message = "what makes liquid glass look right"
        server.titleReply = "liquid glass basics"
        // Held, so the message title is read while the turn is out and no title request can exist yet.
        server.startDelay = 10
        let app = ProductE2E.launchLocal(server: server)
        XCTAssertTrue(ProductE2E.folded(ProductE2E.titleLabel(app)).contains("chat"), ProductE2E.titleLabel(app))
        ProductE2E.typeIntoComposer(app, message)
        ProductE2E.send(app)
        XCTAssertTrue(ProductE2E.waitForTitle(app, containing: message, timeout: 8),
                      "the sent message did not title the chat in place: \(ProductE2E.titleLabel(app))")
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 40), "generation did not settle")
        XCTAssertTrue(ProductE2E.waitForTitle(app, containing: "liquid glass basics", timeout: 30),
                      "the chat's model did not title it after the first reply: \(ProductE2E.titleLabel(app))")
        XCTAssertFalse(ProductE2E.folded(ProductE2E.titleLabel(app)).contains("firstreplyalpha"),
                       "the title is the reply: \(ProductE2E.titleLabel(app))")
    }

    func testRetryAfterErrorResends() {
        server.statusCode = 500
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.sendAndWait(app, "retry-me")

        let error = app.descendants(matching: .any)["chat.error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 10) ||
                      ProductE2E.elementContaining(app, "http 500").waitForExistence(timeout: 5),
                      "error surface never appeared after a 500")

        server.statusCode = 200
        server.replies = ["retry-ok-zeta"]

        let retry = app.buttons["chat.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5), "retry control missing on the failed turn")
        retry.tap()
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 20), "retry did not settle")
        XCTAssertTrue(ProductE2E.elementContaining(app, "retry-ok-zeta").waitForExistence(timeout: 10),
                      "retry never produced a reply")
    }

    /// "this model can't search the web — turn off & retry": the retry must go
    /// out WITHOUT the search tool, or a model that refuses tools refuses it
    /// again. Keyless, makeGroundingTools still attaches web_search (the offer's
    /// trigger), so switching search off alone re-sent the same schema — found
    /// by Android's B4 journey (2026-10-04).
    ///
    /// Search is switched on through the ARGUMENT domain, not the grounding seed:
    /// the seed needs a host Brave key and writes the sim's own defaults, so a run
    /// that tapped "turn off" left the next one with no button to find.
    func testTurnOffSearchAndRetryAnswersWithoutTheTool() {
        server.rejectToolsWith400 = true
        server.replies = ["search-off-ok-zeta"]
        let app = ProductE2E.launch(
            arguments: ["--uitesting", "-braveGroundingEnabled", "YES"],
            environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model"])
        ProductE2E.sendAndWait(app, "weather-please")
        XCTAssertTrue(ProductE2E.elementContaining(app, "http 400").waitForExistence(timeout: 10),
                      "a tool-refusing model did not produce the 400 card")
        let turnOff = ProductE2E.elementContaining(app, "turn off & retry")
        XCTAssertTrue(turnOff.waitForExistence(timeout: 5), "a 400 with search on offered no 'turn off & retry'")
        turnOff.tap()
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 20), "the search-off retry did not settle")
        XCTAssertTrue(ProductE2E.elementContaining(app, "search-off-ok-zeta").waitForExistence(timeout: 10),
                      "the retry went out with the search tool still attached and was refused again")
    }

    /// Native `tool_calls` from the wire, engine executes `web_search`
    /// (keyless — offer card), follow-up reply lands, markup stays off screen.
    func testScriptedToolRoundFollowsUpWithoutLeakingMarkup() {
        server.emitToolRound = true
        server.toolFollowUpReply = "tool-round-ok-zeta"
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.sendAndWait(app, "tool-round-please-search", timeout: 40)
        XCTAssertTrue(ProductE2E.elementContaining(app, "tool-round-ok-zeta").waitForExistence(timeout: 10),
                      "follow-up after the tool round never appeared")
        ProductE2E.assertNoToolMarkup(app)
        XCTAssertTrue(ProductE2E.webSearchOffer(app).waitForExistence(timeout: 8),
                      "keyless web_search should raise the offer card")
    }

    /// The offer card and the developer-mode card as neighbours: a keyless
    /// tool round raises the offer, the panel lands under it. Captured
    /// because the band between them was reported as a gap (2026-09-17).
    func testOfferAndDebugCardAreNeighbours() {
        server.emitToolRound = true
        // LONG ENOUGH TO CROSS THE SEED RULE. `TranscriptHandoffSizing.floor`
        // keeps the streamed seed over the fitted height only when the seed
        // is over 2,000pt and the fit under 1,000 — so a 40-line reply
        // (~1,050pt) never showed the bands the phone showed on a 2,656pt
        // nemotron answer with the offer as the last item. Ninety lines
        // put the seed past the threshold; the offer card fits at ~310.
        server.toolFollowUpReply = (1...90).map { "tool-round-ok-zeta line \($0) of a long answer that wraps." }
            .joined(separator: "\n")
        let app = ProductE2E.launchLocal(
            server: server,
            extraEnv: ["UITEST_DEVELOPER_MODE": "1", "TEEMOON_SCROLL_TRACE": "1"]
        )
        ProductE2E.sendAndWait(app, "tool-round-please-search", timeout: 40)
        XCTAssertTrue(ProductE2E.webSearchOffer(app).waitForExistence(timeout: 8),
                      "keyless web_search should raise the offer card")
        XCTAssertTrue(ProductE2E.waitForDebugCardOnScreen(app),
                      "developer mode is on but the debug card never landed on screen")
        Thread.sleep(forTimeInterval: 1.5)
        ProductE2E.attachScreenshot(app, name: "offer-and-debug-card", to: self)

        // THE BANDS, MEASURED. Text elements resolve to real frames where the
        // cards themselves resolve to inner elements a few points tall: the
        // reply's last line, the offer's first and last lines, the card's
        // first label. Each gap is padding — a band is hundreds of points.
        func frame(_ text: String) -> CGRect {
            let element = app.staticTexts
                .matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 5), "missing text: \(text)")
            return element.frame
        }
        let replyEnd = frame("line 90 of a long answer").maxY
        let offerTop = frame("to answer this").minY
        let offerEnd = frame("privacy: brave sees").maxY
        // The card's header is not a label to XCUI; its url row is. That
        // row sits ~100pt under the card's top edge, hence the allowance.
        let cardURL = frame("/v1/chat/completions").minY
        XCTAssertLessThan(offerTop - replyEnd, 80,
                          "band between the reply and the offer card: \(Int(offerTop - replyEnd))pt")
        XCTAssertLessThan(cardURL - offerEnd, 200,
                          "band between the offer card and the debug card: \(Int(cardURL - offerEnd))pt")
    }

    /// Expanding a section of the developer-mode card: the cell must move
    /// with its content. Recorded from the host with `simctl io recordVideo`
    /// — a still cannot show a jump.
    func testDebugCardSectionExpands() {
        let app = ProductE2E.launchLocal(
            server: server,
            // The scroll trace names every offset write; the recording only
            // shows their sum. Read from Documents/scrolltrace.log.
            extraEnv: ["UITEST_DEVELOPER_MODE": "1", "TEEMOON_SCROLL_TRACE": "1"]
        )
        ProductE2E.sendAndWait(app, "expand-please", timeout: 40)
        XCTAssertTrue(ProductE2E.waitForDebugCardOnScreen(app),
                      "developer mode is on but the debug card never landed on screen")
        Thread.sleep(forTimeInterval: 1.5)
        let headers = app.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH[c] %@", "headers"))
            .firstMatch
        XCTAssertTrue(headers.waitForExistence(timeout: 5), "no headers row on the card")
        headers.tap()
        Thread.sleep(forTimeInterval: 1.0)
        let body = app.staticTexts
            .matching(NSPredicate(format: "label ==[c] %@", "request body"))
            .firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5), "no request body row on the card")
        body.tap()
        Thread.sleep(forTimeInterval: 1.0)
        headers.tap()
        Thread.sleep(forTimeInterval: 1.0)
        ProductE2E.attachScreenshot(app, name: "debug-card-expanded", to: self)
    }

    // MARK: - Where

    func testWhereChipOpensAndPickingARowChangesThePlace() {
        server.modelIDs = ["alpha-model", "beta-model"]
        let app = ProductE2E.launchLocal(
            server: server,
            model: "alpha-model",
            extraEnv: ["UITEST_SEED_LOCAL_MODEL_B": "beta-model"]
        )
        let chip = ProductE2E.whereChip(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 15), "Where chip missing")
        let before = ProductE2E.folded(chip.label)
        XCTAssertTrue(before.contains("alpha"), "chip should name the seeded model, got: \(chip.label)")

        chip.tap()
        // The home probe copies /v1/models into the equipped set; wait for it.
        let beta = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "beta-model"))
            .firstMatch
        if !beta.waitForExistence(timeout: 12) {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "WHERE-TREE"
            tree.lifetime = .keepAlways
            add(tree)
            XCTFail("beta-model row missing in Where. labels=\(app.staticTexts.allElementsBoundByIndex.map(\.label))")
            return
        }
        beta.tap()

        XCTAssertTrue(chip.waitForExistence(timeout: 8), "Where chip missing after pick")
        let after = ProductE2E.folded(chip.label)
        XCTAssertTrue(after.contains("beta"),
                      "picking the other row should change the chip, got: \(chip.label)")
        XCTAssertFalse(after.contains("alpha"),
                       "chip still names the old model: \(chip.label)")
    }

    // MARK: - Settings

    func testSettingsRoundTrip() {
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.openSettings(app)
        XCTAssertTrue(app.staticTexts["appearance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["chats"].exists)
        XCTAssertTrue(app.staticTexts["search"].exists)
        XCTAssertTrue(app.staticTexts["places & keys"].waitForExistence(timeout: 3)
                      || app.buttons["settings.providers"].exists,
                      "places & keys missing")
        ProductE2E.dismissSettings(app)
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 8),
                      "composer gone after dismissing settings")
    }

    /// 2026-10-31, the maintainer's phone at default size: the places & keys row lost its label and stood ~5× tall while
    /// a ViewThatFits picked its layout. It must read like 1.0.6's row: label shown, as tall as its neighbours.
    func testThePlacesAndKeysRowKeepsItsLabelAndHeight() {
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.openSettings(app)
        let row = app.buttons["settings.providers"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no places & keys row")
        let label = row.staticTexts["places & keys"].firstMatch
        XCTAssertTrue(label.exists && label.frame.width > 40, "the row's label is missing: \(row.debugDescription)")
        let chats = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "chats")).firstMatch
        XCTAssertTrue(chats.exists, "no chats row to compare with")
        XCTAssertLessThan(row.frame.height, chats.frame.height * 1.5,
                          "places & keys is \(row.frame.height) pt tall against chats' \(chats.frame.height)")
    }

    func testAppearanceChangeSticksInSession() {
        // Font size, not tint: `-appTintColor` as a launch argument overlays
        // UserDefaults for the whole process and silently drops writes.
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.openSettings(app)
        let appearance = app.staticTexts["appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        appearance.tap()
        XCTAssertTrue(app.navigationBars["appearance"].waitForExistence(timeout: 5))

        // The size row is the page's last, under the theme grid: on a shorter iPhone it is below the fold, and the
        // Form leaves an off-screen row out of the tree, so it must be scrolled to before it can be found.
        func openSizeList() {
            let size = app.descendants(matching: .any)["appearance.size"].firstMatch
            scrollToHittable(size, in: app, swipes: 8)
            XCTAssertTrue(size.waitForExistence(timeout: 5), "no size row on the appearance page")
            size.tap()
        }
        func option(_ name: String) -> XCUIElement {
            app.buttons[name].firstMatch.exists ? app.buttons[name].firstMatch : app.staticTexts[name].firstMatch
        }

        openSizeList()
        XCTAssertTrue(option("xlarge").waitForExistence(timeout: 5), "size list did not open")
        let pick = option("xlarge").isSelected ? "xsmall" : "xlarge"
        option(pick).tap()

        if app.navigationBars["appearance"].buttons.firstMatch.exists {
            app.navigationBars["appearance"].buttons.firstMatch.tap()
        }
        ProductE2E.dismissSettings(app)

        ProductE2E.openSettings(app)
        app.staticTexts["appearance"].tap()
        XCTAssertTrue(app.navigationBars["appearance"].waitForExistence(timeout: 5))
        openSizeList()
        let chosen = option(pick)
        XCTAssertTrue(chosen.waitForExistence(timeout: 5), "\(pick) missing after reopen")
        if !chosen.isSelected {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "APPEARANCE-TREE"
            tree.lifetime = .keepAlways
            add(tree)
        }
        XCTAssertTrue(chosen.isSelected,
                      "\(pick) should still be selected after dismiss (selected=\(chosen.isSelected) label=\(chosen.label))")
    }

    // MARK: - Threads

    func testNewChatClearsTheComposer() {
        let app = ProductE2E.launchLocal(server: server)
        ProductE2E.typeIntoComposer(app, "draft-keep-out")
        ProductE2E.openChats(app)
        let plus = app.buttons["plus"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 5), "new-chat plus missing")
        plus.tap()
        let composer = ProductE2E.composer(app)
        XCTAssertTrue(composer.waitForExistence(timeout: 8), "composer missing after new chat")
        let value = (composer.value as? String) ?? ""
        XCTAssertFalse(value.contains("draft-keep-out"),
                       "new chat carried the draft: \(value)")
    }

    func testDeleteThreadFromList() {
        let app = ProductE2E.launch(
            arguments: ["--uitesting"],
            environment: [
                "UITEST_SEED_THREADS": "1",
                "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                "UITEST_SEED_LOCAL_MODEL": "fake-model",
            ]
        )
        ProductE2E.openChats(app)
        let target = "does this run offline?"
        let row = app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS %@", target))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "seeded thread missing")
        // Every delete path routes through the confirmation alert — the swipe
        // action and a full swipe both stage threadPendingDeletion
        // (ChatsListView). Labels are lowercase; "Delete" matches nothing.
        // No step here may skip silently: this test once looked for the
        // pre-confirmation system "Delete" button, tapped nothing, and blamed
        // the list.
        row.swipeLeft()
        let alert = app.alerts["delete this chat?"].firstMatch
        let swipeDelete = app.buttons["delete"].firstMatch
        if !alert.waitForExistence(timeout: 2) { // a full swipe goes straight to the alert
            if !swipeDelete.waitForExistence(timeout: 3) {
                row.swipeLeft() // slow runners can drop the first swipe
                XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5),
                              "swipe never revealed the delete action")
            }
            swipeDelete.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 5),
                          "delete confirmation alert missing")
        }
        alert.buttons["delete"].firstMatch.tap()
        // iPhone delete is delayed 1s inside ChatsListView.
        XCTAssertTrue(row.waitForNonExistence(timeout: 10),
                      "deleted thread is still in the list")
    }

    // MARK: - Offline trust seeds (iOS)

    /// 2026-10-31: on a fresh install (no saved near.ai tier list) a degraded near.ai send went out as plain TLS
    /// without the question; near.ai answered 401. With no list it must ask, and nothing may reach near.ai.
    func testAFreshInstallsNearAISendAsksBeforeAnythingLeaves() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "degraded",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 15), "title block missing")
        ProductE2E.typeIntoComposer(app, "fresh-install-unseen")
        app.buttons["chat.send"].tap()
        let dialog = ProductE2E.sendGateDialog(app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 10), "a fresh install sent to near.ai without asking")
        app.buttons["don't send"].firstMatch.tap()
        XCTAssertFalse(app.descendants(matching: .any)["chat.error"].firstMatch.waitForExistence(timeout: 3),
                       "an error card: the request reached near.ai")
        XCTAssertTrue((ProductE2E.composer(app).value as? String ?? "").contains("fresh-install-unseen"), "the draft was lost")
    }

    func testHardFailureBlocksSend() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "hardFailure",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 15), "title block missing")
        XCTAssertTrue(ProductE2E.titleLooksBlocked(app),
                      "hardFailure seed should say sending blocked, got: \(ProductE2E.titleLabel(app))")

        ProductE2E.typeIntoComposer(app, "should-not-leave")
        app.buttons["chat.send"].tap()
        let alert = ProductE2E.sendGateDialog(app)
        XCTAssertTrue(alert.waitForExistence(timeout: 5),
                      "hard-failure send should raise the blocked alert")
        XCTAssertTrue(ProductE2E.folded(alert.label + alert.staticTexts.allElementsBoundByIndex.map(\.label).joined())
                        .contains("sending blocked")
                      || ProductE2E.folded(alert.label).contains("verification failed"),
                      "alert is not the hard-block: \(alert.label)")
        XCTAssertFalse(app.buttons["chat.stop"].exists, "send went out under a hard block")
        let dontSend = app.buttons["don't send"].firstMatch
        XCTAssertTrue(dontSend.waitForExistence(timeout: 5) && dontSend.isHittable,
                      "the hard block has no visible way out: \(alert.buttons.allElementsBoundByIndex.map(\.label))")
        dontSend.tap()
        XCTAssertTrue((ProductE2E.composer(app).value as? String ?? "").contains("should-not-leave"), "don't send lost the draft")
    }

    /// The no-plaintext-fallback guarantee, end-to-end: an ATTESTED provider whose verdict allows the
    /// send (`sendPolicy == .allow`) but whose E2EE key never arrived must
    /// REFUSE the turn — nothing on the wire — and surface it through the
    /// same error channel as any generation failure, with the one-tap retry
    /// affordance on the failed turn. The `e2eeUnavailable` seed pins the
    /// forcing state offline: seeded `.ok` verdict + live attestation fetch
    /// suppressed, so `currentTEEContext()?.e2eePeer == nil` at send time.
    func testE2EEUnavailableRefusalShowsRetryAffordance() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "e2eeUnavailable",
        ])
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 15), "title block missing")
        XCTAssertFalse(ProductE2E.titleLooksBlocked(app),
                       "the seeded verdict must ALLOW the send — a blocked title means the gate, not the 4.1 guard, is being tested: \(ProductE2E.titleLabel(app))")

        ProductE2E.typeIntoComposer(app, "seal-me-or-refuse")
        app.buttons["chat.send"].tap()

        // The send gate allows, so no confirm/block alert may appear …
        XCTAssertFalse(ProductE2E.sendGateDialog(app).waitForExistence(timeout: 2),
                       "no send-gate question expected — the refusal surfaces as an error, not the send gate")
        // … and the refusal lands on the generation-error surface, naming
        // the fail-closed outcome.
        let error = app.descendants(matching: .any)["chat.error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 15),
                      "E2EE-unavailable send never raised the chat.error surface")
        XCTAssertTrue(ProductE2E.elementContaining(app, "nothing was sent").waitForExistence(timeout: 5),
                      "the error should say nothing was sent")
        XCTAssertFalse(app.buttons["chat.stop"].exists, "a refused turn must never start generating")

        // CORE: the one-tap retry affordance on the failed turn.
        let retry = app.buttons["chat.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5),
                      "retry affordance missing on the refused turn")

        // Retry re-checks the guard: E2EE is still unavailable, so the tap
        // must NOT bypass into a send — the error + retry return, no
        // generation starts, and no assistant reply appears.
        retry.tap()
        XCTAssertTrue(error.waitForExistence(timeout: 15),
                      "retry should re-refuse while E2EE is still unavailable")
        XCTAssertTrue(retry.waitForExistence(timeout: 5),
                      "retry affordance should return after the re-refusal")
        XCTAssertFalse(app.buttons["chat.stop"].exists, "retry bypassed the guard and started generating")
    }

    func testMismatchCaptionDoesNotBlockSend() {
        server.replies = ["mismatch-still-sendable"]
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
            "UITEST_SEED_LOCAL_MODEL": "fake-model",
            "UITEST_SEED_ATTESTATION": "mismatch",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 15))
        XCTAssertTrue(ProductE2E.titleLooksMismatched(app),
                      "mismatch seed should caption the title, got: \(ProductE2E.titleLabel(app))")
        ProductE2E.sendAndWait(app, "still-send")
        XCTAssertTrue(ProductE2E.elementContaining(app, "mismatch-still-sendable").waitForExistence(timeout: 10),
                      "mismatch session should still be sendable")
    }

    /// The phone bug, offline. Seeds the reply-signature failure so the
    /// everyday ladder actually shows "one reply didn't check out" — the
    /// surface a live two-turn run only hits when near.ai disagrees.
    func testReplyDidntCheckOutOpensEverydaySheet() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "mismatch",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        let title = ProductE2E.titleBlock(app)
        XCTAssertTrue(title.waitForExistence(timeout: 15), "title block missing")
        XCTAssertTrue(ProductE2E.titleLooksMismatched(app),
                      "title should say a reply didn't check out, got: \(ProductE2E.titleLabel(app))")
        XCTAssertFalse(ProductE2E.titleLooksBlocked(app),
                       "a reply mismatch must not hard-block sending: \(ProductE2E.titleLabel(app))")
        ProductE2E.attachScreenshot(app, name: "mismatch-title", to: self)

        title.tap()
        XCTAssertTrue(app.staticTexts["who can read this?"].waitForExistence(timeout: 5),
                      "everyday sheet did not open from the mismatch title")
        let hero = ProductE2E.elementContaining(app, "one reply didn't check out")
        XCTAssertTrue(hero.waitForExistence(timeout: 5),
                      "everyday hero never named the failed reply")
        XCTAssertTrue(ProductE2E.elementContaining(app, "still sealed").waitForExistence(timeout: 3)
                      || ProductE2E.elementContaining(app, "couldn't be verified").waitForExistence(timeout: 1),
                      "sheet should say the session is still sealed but a reply failed its check")
        ProductE2E.attachScreenshot(app, name: "mismatch-everyday-sheet", to: self)

        let close = app.buttons["attestation.close"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() }

        // Send stays offered — do not tap it: this seed is near.ai, and a
        // completion would spend. The local test above is the one that sends.
        ProductE2E.typeIntoComposer(app, "still-open")
        XCTAssertTrue(app.buttons["chat.send"].isEnabled,
                      "mismatch must leave send enabled")
    }

    // MARK: - Debug panel (developer mode)

    /// The thinking chip used to centre in the full-width streaming host,
    /// and the debug card used to pop in at full height and yank the
    /// answer up. Both are exercised here with the panel armed.
    func testThinkingChipStaysLeadingAndDebugCardAppears() {
        server.startDelay = 4.0
        let app = ProductE2E.launchLocal(
            server: server,
            extraEnv: ["UITEST_DEVELOPER_MODE": "1"]
        )
        ProductE2E.typeIntoComposer(app, "chip-and-panel")
        ProductE2E.send(app)
        XCTAssertTrue(app.buttons["chat.stop"].waitForExistence(timeout: 10),
                      "generation never started against the fake SSE server")
        ProductE2E.assertChipIsLeading(app)
        XCTAssertTrue(ProductE2E.waitUntilSettled(app, timeout: 25),
                      "generation did not settle")
        XCTAssertTrue(ProductE2E.waitForDebugCardOnScreen(app),
                      "developer mode is on but the debug card never landed on screen")
    }

    func testHardFailureBlocksSendWithDebugPanelOn() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "hardFailure",
            "UITEST_DEVELOPER_MODE": "1",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 15), "title block missing")
        XCTAssertTrue(ProductE2E.titleLooksBlocked(app),
                      "hardFailure + debug panel should still say sending blocked, got: \(ProductE2E.titleLabel(app))")

        ProductE2E.typeIntoComposer(app, "should-not-leave")
        app.buttons["chat.send"].tap()
        let alert = ProductE2E.sendGateDialog(app)
        XCTAssertTrue(alert.waitForExistence(timeout: 5),
                      "hard-failure send should raise the blocked alert with the debug panel on")
        XCTAssertFalse(app.buttons["chat.stop"].exists, "send went out under a hard block")
    }

    func testMismatchDoesNotBlockSendWithDebugPanelOn() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "mismatch",
            "UITEST_RESET_LOCAL_MODELS": "1",
            "UITEST_DEVELOPER_MODE": "1",
        ])
        let title = ProductE2E.titleBlock(app)
        XCTAssertTrue(title.waitForExistence(timeout: 15), "title block missing")
        XCTAssertTrue(ProductE2E.titleLooksMismatched(app),
                      "title should say a reply didn't check out, got: \(ProductE2E.titleLabel(app))")
        XCTAssertFalse(ProductE2E.titleLooksBlocked(app),
                       "a reply mismatch must not hard-block sending: \(ProductE2E.titleLabel(app))")
        title.tap()
        XCTAssertTrue(app.staticTexts["who can read this?"].waitForExistence(timeout: 5),
                      "everyday sheet did not open with the debug panel on")
        let close = app.buttons["attestation.close"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() }
        ProductE2E.typeIntoComposer(app, "still-open")
        XCTAssertTrue(app.buttons["chat.send"].isEnabled,
                      "mismatch must leave send enabled with the debug panel on")
    }

    /// The not-encrypted sheet's last button offers a near.ai key when there
    /// isn't one, and the switch when there is. It presents the key form
    /// ITSELF, so the sheet is still mounted underneath while the key is
    /// saved — and the answer it was drawn from was read once, on appearance
    /// (build 36-38: the button still said "add a near.ai key" until the
    /// ladder was closed and reopened).
    func testAddingAKeyFlipsTheEncryptedModelCTAWithoutReopeningTheSheet() throws {
        // First near.ai launch of the job: on the public runner the incident sheet covered the title, and the tap's hit
        // point was {-1, -1}.
        let seen = try ProductE2E.incidentSheetsSeen()
        let app = ProductE2E.launch(arguments: ["--uitesting"] + seen, environment: [
            "UITEST_SEED_PRESET": "nearai",
            // A keyed setup with nothing stored — the CTA's "add a key" state.
            "UITEST_SEED_NO_KEY": "1",
            // Nothing to attest, so the ladder draws its none branch, which is
            // the only screen that carries this button.
            "UITEST_SEED_ATTESTATION": "none",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        let title = ProductE2E.titleBlock(app)
        XCTAssertTrue(title.waitForExistence(timeout: 15), "title block missing")
        // The provider store is empty at a --uitesting launch and the seed lands in a task after the first frame, so a
        // tap on the bare title can come before it. The seeded place names itself in the label: wait for that.
        XCTAssertTrue(ProductE2E.waitForTitle(app, containing: "near.ai", timeout: 15),
                      "the near.ai seed never reached the title: \(ProductE2E.titleLabel(app))")
        let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: title)
        XCTAssertEqual(XCTWaiter().wait(for: [reachable], timeout: 15), .completed,
                       "the title is covered; incident sheet up: \(app.descendants(matching: .any)["incidentSheet"].exists)")
        title.tap()
        XCTAssertTrue(app.staticTexts["who can read this?"].waitForExistence(timeout: 10),
                      "the not-encrypted sheet did not open")

        let addKey = app.descendants(matching: .any)["trust.addNearAIKey"].firstMatch
        XCTAssertTrue(addKey.waitForExistence(timeout: 10),
                      "a keyless near.ai setup should be offered the key form, not the picker")
        scrollToHittable(addKey, in: app)
        addKey.tap()

        // The field's label is the SwiftUI prompt, which lands as the
        // placeholder ("api key — required"), not as an accessibility label.
        let field = app.secureTextFields
            .matching(NSPredicate(format: "placeholderValue BEGINSWITH %@", "api key"))
            .firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the key form did not open")
        field.tap()
        field.typeText("uitest-not-a-real-key")
        let save = app.buttons["save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5), "save missing")
        save.tap()

        // The regression: the sheet behind the form keeps its own snapshot of
        // "is there a key", so the button has to be told the form closed.
        let switchCTA = app.descendants(matching: .any)["trust.switchToNearAI"].firstMatch
        XCTAssertTrue(switchCTA.waitForExistence(timeout: 10),
                      "the button should offer the switch once the key is saved, without reopening the sheet")
        XCTAssertFalse(app.descendants(matching: .any)["trust.addNearAIKey"].firstMatch.exists,
                       "the key form should not still be offered after a key was saved")
        ProductE2E.attachScreenshot(app, name: "cta-after-key-saved", to: self)
    }

    /// XCUI does not scroll to reach an element; the CTA is the last row of a
    /// long sheet.
    private func scrollToHittable(_ element: XCUIElement, in app: XCUIApplication, swipes: Int = 6) {
        var left = swipes
        while !(element.exists && element.isHittable) && left > 0 {
            app.swipeUp()
            left -= 1
        }
    }

    func testEverydaySheetOpensFromTitleBlock() {
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.2",
            "UITEST_SEED_ATTESTATION": "verifying",
            "UITEST_RESET_LOCAL_MODELS": "1",
        ])
        let title = ProductE2E.titleBlock(app)
        XCTAssertTrue(title.waitForExistence(timeout: 15), "title block missing")
        title.tap()
        XCTAssertTrue(app.staticTexts["who can read this?"].waitForExistence(timeout: 5),
                      "tapping chat.titleBlock did not open the everyday sheet")
        let close = app.buttons["attestation.close"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() }
    }
}

#endif
