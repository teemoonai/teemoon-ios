//
//  FirstRunCardTests.swift
//  teemoonTests
//
//   picks 1a and 4a: the empty chat says "nothing is set up yet" with phone / computer / cloud rows and their facts,
//  and while gemma downloads it shows the download with figures (no "time left": nothing measures a rate). The phone
//  row's one tap downloads on wi-fi only; on mobile data or in low data mode the card asks inline with the shipped
//  gate's sentence. Under the model's RAM floor the shipped policy holds: no guided start, the get row's caption in the
//  warning tone.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct FirstRunCardTests {
    private let e2b = LocalModelCatalog.all[0]
    private func gib(_ g: Double) -> UInt64 { UInt64(g * 1_073_741_824) }

    private func state(hasSetups: Bool = false, loadFailed: Bool = false, arriving: FirstRunCard.Arriving? = nil,
                       ram: Double = 7.5, installed: Bool = false, redesign: Bool = true) -> FirstRunCard.State {
        FirstRunCard.state(hasSetups: hasSetups, loadFailed: loadFailed, arriving: arriving,
                           catalog: LocalModelCatalog.all, physicalBytes: gib(ram), installed: { _ in installed }, redesign: redesign)
    }

    /// protects: A, the empty chat is 1.2.1's: no setup card and no download card.
    @Test func withTheRedesignOffTheEmptyChatShowsNoCard() {
        #expect(!FirstRunRedesign.isOn)
        #expect(state(redesign: false) == .hidden)
        #expect(state(hasSetups: true, arriving: .init(model: e2b, fraction: 0.4), redesign: false) == .hidden)
    }

    @Test func noSetupsShowsTheThreeRowsWithTheirFacts() throws {
        guard case .setUp(let phone) = state() else { Issue.record("expected the setup card"); return }
        #expect(phone.model == e2b)
        #expect(!phone.alreadyHere)
        #expect(!phone.mayNotFit)
        #expect(phone.facts == ["free", "2.4 gb download", "the model runs on this phone, even offline"])
        #expect(phone.captionTone == .muted)
        #expect(FirstRunCopy.title == "nothing is set up yet")
        #expect(FirstRunCopy.computerFacts == ["needs Ollama, LM Studio, or llama.cpp",
                                               "teemoon sends messages only to that computer"])
        #expect(FirstRunCopy.cloudFacts == ["needs a provider account and API key",
                                            "the provider bills you and can read your messages, except with near.ai's secure models, which are end-to-end encrypted"])
    }

    /// End-to-end encrypted is said of near.ai only.
    @Test func onlyNearAIIsCalledEndToEndEncrypted() {
        let all = [FirstRunCopy.title, FirstRunCopy.body] + FirstRunCopy.computerFacts + FirstRunCopy.cloudFacts
            + FirstRunCard.Phone.facts(sizeLabel: "2.4 gb")
        for line in all where line.contains("end-to-end") { #expect(line.contains("near.ai's secure models, which are end-to-end encrypted")) }
    }

    @Test func belowTheFloorTheRowKeepsTheShippedWarning() throws {
        #expect(WhereGetPolicy.recommendedPhoneModel(physicalBytes: gib(3.7)) == nil, "the shipped policy drops the guided start")
        guard case .setUp(let phone) = state(ram: 3.7) else { Issue.record("expected the setup card"); return }
        #expect(phone.mayNotFit)
        #expect(phone.caption == "best balance of speed and quality · may not fit in memory on this device")
        #expect(phone.captionTone == .attention)
    }

    @Test func weightsAlreadyOnThePhoneAreOfferedNotFetched() throws {
        guard case .setUp(let phone) = state(installed: true) else { Issue.record("expected the setup card"); return }
        #expect(phone.alreadyHere)
        #expect(FirstRunCard.tap(phone, pathIsExpensive: true, pathIsConstrained: true) == .use)
    }

    @Test func aSetupOrADecodeFailureShowsNoCard() {
        #expect(state(hasSetups: true) == .hidden)
        #expect(state(loadFailed: true) == .hidden, "a config that can't be read is not 'nothing is set up'")
    }

    /// Merge of keys + first run: the setup card wins an empty chat with nothing set up; F2's key panel is for a
    /// cloud setup chosen without a key, where the card is already hidden.
    @Test func theSetupCardWinsOverTheKeyPanelInAnEmptyChat() {
        #expect(!FirstRunCard.keyPanelShows(card: state(), inThread: false))
        #expect(FirstRunCard.keyPanelShows(card: state(hasSetups: true), inThread: false))
        #expect(FirstRunCard.keyPanelShows(card: state(), inThread: true), "in a thread the card is not drawn")
    }

    @Test func whileGemmaDownloadsTheCardShowsFiguresAndNoTimeLeft() throws {
        let s = state(hasSetups: true, arriving: .init(model: e2b, fraction: 0.37, waiting: nil))
        guard case .downloading(let d) = s else { Issue.record("expected the download card"); return }
        #expect(d.name == "gemma 4 e2b")
        #expect(d.figures == "37% · 0.9 of 2.4 gb")
        #expect(d.fraction == 0.37)
        #expect(!d.figures.contains("left") && !d.figures.contains("min"))
        #expect(FirstRunCopy.downloadingTitle(d.name) == "downloading gemma 4 e2b")
        #expect(FirstRunCopy.queueLine(d.name) == "gemma 4 e2b is still downloading. send now and teemoon sends your message once the download finishes.")
    }

    @Test func aParkedDownloadSaysWaitingForWiFi() throws {
        let s = state(hasSetups: true, arriving: .init(model: e2b, fraction: 0.37, waiting: "waiting for wi-fi"))
        guard case .downloading(let d) = s else { Issue.record("expected the download card"); return }
        #expect(d.figures == "waiting for wi-fi · 0.9 of 2.4 gb")
    }

    @Test func aStoppedDownloadOffersRestart() throws {
        let s = state(hasSetups: true, arriving: .init(model: e2b, fraction: nil, waiting: nil))
        guard case .downloading(let d) = s else { Issue.record("expected the download card"); return }
        #expect(d.fraction == nil)
        #expect(d.stopped)
    }

    @Test func oneTapDownloadsOnWiFiOnly() throws {
        guard case .setUp(let phone) = state() else { Issue.record("expected the setup card"); return }
        #expect(FirstRunCard.tap(phone, pathIsExpensive: false, pathIsConstrained: false) == .start(.wifiOnly))
        #expect(FirstRunCard.tap(phone, pathIsExpensive: true, pathIsConstrained: false) == .ask(.mobileData))
        #expect(FirstRunCard.tap(phone, pathIsExpensive: false, pathIsConstrained: true) == .ask(.lowDataMode))
    }

    /// The inline question reuses the shipped gate's sentence and "wait for wi-fi".
    @Test func onMobileDataTheCardAsksInline() {
        let ask = FirstRunCard.inlineAsk(.mobileData, model: e2b)
        #expect(ask.message == CellularDownloadGate.message(for: .mobileData, model: e2b))
        #expect(ask.downloadLabel == "download on mobile data (2.4 gb)")
        #expect(ask.waitLabel == CellularDownloadChoice.waitForWiFi.label)
        #expect(ask.waitLabel == "wait for wi-fi")
        #expect(ask.downloadNetwork == .any)
        #expect(ask.waitNetwork == .wifiOnly)
        let lowData = FirstRunCard.inlineAsk(.lowDataMode, model: e2b)
        #expect(lowData.message == CellularDownloadGate.message(for: .lowDataMode, model: e2b))
        #expect(lowData.downloadLabel == CellularDownloadChoice.downloadNow.label, "not 'mobile data' on a constrained wi-fi")
    }
}
