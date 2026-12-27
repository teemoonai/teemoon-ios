//
//  KeyFixTests.swift
//  teemoonTests
//
//   F1 + F2. A key the provider rejects at send (401/403) gets a fix-it card in the transcript under the unsent
//  message: key field, key page, "save and send". No key saved at all: the same card as a panel over the
//  composer (it replaces the "no api key" alert and the jump to the key form), plus "send with something else".
//  The message is kept; the card saves the key through the shipped save check and the view resends.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("F1/F2 — fix a key where the send failed", .serialized)   // its tests share fireworks' one keychain entry
struct KeyFixTests {

    static let fireworks: Provider = .fireworks

    private func error(_ status: Int?, source: LLMError.Source = .provider(name: "Fireworks")) -> LLMError {
        LLMError(source: source, userMessage: "x", httpStatus: status, url: nil, requestHeaders: nil,
                 requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: nil)
    }

    @Test(arguments: [401, 403])
    func aRejectedKeyAtSendAsksForANewOne(status: Int) {
        #expect(KeyFixModel.kind(for: error(status), provider: Self.fireworks, hasKey: true) == .rejected)
    }

    @Test func otherFailuresAreNotAKeyFix() {
        #expect(KeyFixModel.kind(for: error(402), provider: Self.fireworks, hasKey: true) == nil, "402 is credit")
        #expect(KeyFixModel.kind(for: error(500), provider: Self.fireworks, hasKey: true) == nil)
        #expect(KeyFixModel.kind(for: error(nil), provider: Self.fireworks, hasKey: true) == nil)
        #expect(KeyFixModel.kind(for: error(401, source: .braveGrounding), provider: Self.fireworks, hasKey: true) == nil,
                "the web-search key has its own screen")
        #expect(KeyFixModel.kind(for: nil, provider: Self.fireworks, hasKey: true) == nil)
        let home = Provider(name: "home", endpoint: "http://192.168.1.20:11434/v1", model: "gemma")
        #expect(KeyFixModel.kind(for: error(401), provider: home, hasKey: true) == nil, "a computer's key is not a cloud key")
    }

    /// protects: the key card counts as the way on only for the place and key that failed: after another pick or a new key the error card has the retry.
    @Test func theCardIsAboutThePlaceAndKeyThatFailed() async throws {
        let rig = try RetryKeepsImagesTests.Rig()
        var keyed = Provider(name: "keyed", endpoint: "https://keyed.invalid/v1", model: "m", requiresAPIKey: true)
        keyed.modelCapabilities = [.vision]
        rig.store.addProvider(keyed)
        rig.store.currentProviderID = keyed.id.uuidString
        defer { try? rig.store.setCredential("", forProviderID: keyed.id) }
        try rig.store.setCredential("fake-old-key", forProviderID: keyed.id)
        #expect(rig.vm.cardPlaceStands(in: rig.thread.id, providers: rig.store), "no card")
        rig.transport.fails.value = error(401)
        await rig.retry()
        try #require(rig.vm.lastError(in: rig.thread.id)?.httpStatus == 401)
        #expect(rig.vm.cardPlaceStands(in: rig.thread.id, providers: rig.store))
        try rig.store.setCredential("fake-new-key", forProviderID: keyed.id)
        #expect(!rig.vm.cardPlaceStands(in: rig.thread.id, providers: rig.store), "a new key, and the card still asks for one")
        try rig.store.setCredential("fake-old-key", forProviderID: keyed.id)
        #expect(rig.vm.cardPlaceStands(in: rig.thread.id, providers: rig.store))
        rig.store.addProvider(Self.fireworks)
        rig.store.currentProviderID = Self.fireworks.id.uuidString
        #expect(!rig.vm.cardPlaceStands(in: rig.thread.id, providers: rig.store), "another place, and the card asks for its key")
    }

    /// protects: the key a turn was asked with is kept only while its card needs it (2026-12-25).
    @Test func theAskedKeyGoesWithItsCard() async throws {
        let rig = try RetryKeepsImagesTests.Rig(), chat = rig.thread.id
        rig.transport.fails.value = error(500)
        await rig.retry()
        #expect(rig.vm.lastError(in: chat) != nil && rig.vm.keepsAskedPlace(in: chat), "the card is about a place")
        // The next tap takes the card down: the old key goes at once, not when the new turn reaches its place.
        var current: ChatThread? = rig.thread
        rig.transport.fails.value = nil
        rig.vm.retry(from: rig.question, currentThread: &current, modelContext: rig.context, settings: AppSettings(),
                     providers: rig.store, session: rig.session, llm: rig.llm)
        #expect(rig.vm.lastError(in: chat) == nil && !rig.vm.keepsAskedPlace(in: chat), "the key outlived its card")
        await rig.finish()
        #expect(rig.vm.lastError(in: chat) == nil && !rig.vm.keepsAskedPlace(in: chat), "a turn that ended well keeps the key")
    }

    @Test func aRefusedKeylessSendIsTheMissingCard() {
        let refused = ChatViewModel.missingKeyError(for: Self.fireworks)
        #expect(KeyFixModel.kind(for: refused, provider: Self.fireworks, hasKey: false) == .missing)
    }

    @Test func theCardsSayWhatHappened() {
        let rejected = KeyFixModel(kind: .rejected, provider: Self.fireworks)
        #expect(rejected.title == "fireworks rejected your saved key")
        #expect(rejected.body == "your message got no reply. paste a working key and teemoon sends it again.")
        #expect(!rejected.offersSomethingElse)
        let missing = KeyFixModel(kind: .missing, provider: Self.fireworks)
        #expect(missing.title == "no key saved for fireworks")
        #expect(missing.body == "your message is kept. add a key and teemoon sends it.")
        #expect(missing.offersSomethingElse)
        #expect(missing.keyPage == Self.fireworks.consoleURL)
        #expect(missing.trustLine == KeyTrustLine.text(host: "api.fireworks.ai"))
    }

    private func store() -> ProviderStore {
        let store = ProviderStore(inMemory: true)
        store.addProvider(Self.fireworks)
        store.currentProviderID = Self.fireworks.id.uuidString
        return store
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    @Test func aWorkingKeyIsSavedOnceCheckedWithThisProviderOnly() async {
        let store = store()
        defer { cleanUp(store) }
        let wire = KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        let model = KeyFixModel(kind: .rejected, provider: Self.fireworks, http: wire)
        model.key = "  fw_NEWtestTESTtest0123456789ab\n"
        #expect(await model.save(into: store) == true)
        #expect(store.credential(forEndpoint: Self.fireworks.endpoint) == "fw_NEWtestTESTtest0123456789ab")
        #expect(wire.requests.count == 1)
        #expect(wire.requests.first?.url?.absoluteString == "https://api.fireworks.ai/inference/v1/models")
        #expect(wire.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fw_NEWtestTESTtest0123456789ab")
    }

    // protects: the key card's "send again" does not go to a place picked while its key was checked.
    @Test func aSaveForAPlaceNoLongerSelectedSendsNothing() async {
        let store = store()
        defer { cleanUp(store) }
        let other = Provider(name: "home", endpoint: "http://192.168.1.20:11434/v1", model: "gemma", requiresAPIKey: false)
        store.addProvider(other)
        let model = KeyFixModel(kind: .missing, provider: Self.fireworks, http: KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#)))
        model.key = "fw_NEWtestTESTtest0123456789ab"
        #expect(await model.save(into: store) == true)
        #expect(model.resendStands, "the card's place is still selected: it sends")

        store.currentProviderID = other.id.uuidString
        model.key = "fw_NEXTtestTESTtest0123456789a"
        #expect(await model.save(into: store) == true, "the key is still saved")
        #expect(!model.resendStands, "the message went to a place the card was not for")
    }

    @Test func aRejectedKeyIsNotSavedAndTheCardSaysSo() async throws {
        let store = store()
        defer { cleanUp(store) }
        try store.setCredential("fw_OLDtestTESTtest0123456789ab", forProviderID: Self.fireworks.id)
        let model = KeyFixModel(kind: .rejected, provider: Self.fireworks, http: KeyCheckWire(.status(401, "{}")))
        model.key = "fw_BADtestTESTtest0123456789ab"
        #expect(await model.save(into: store) == false)
        #expect(model.rejected)
        #expect(model.rejectedLine == "fireworks rejected this key")
        #expect(store.credential(forEndpoint: Self.fireworks.endpoint) == "fw_OLDtestTESTtest0123456789ab")
        model.key = "fw_NEXTtestTESTtest0123456789a"
        #expect(!model.rejected, "typing is the fix")
    }

    @Test func offlineSavesAsTyped() async {
        let store = store()
        defer { cleanUp(store) }
        let model = KeyFixModel(kind: .missing, provider: Self.fireworks, http: KeyCheckWire(.offline))
        model.key = "fw_NEWtestTESTtest0123456789ab"
        #expect(await model.save(into: store) == true)
        #expect(store.credential(forEndpoint: Self.fireworks.endpoint) == "fw_NEWtestTESTtest0123456789ab")
    }

    @Test func anEmptyFieldSendsNothing() async {
        let store = store()
        defer { cleanUp(store) }
        let wire = KeyCheckWire(.status(200, "{}"))
        let model = KeyFixModel(kind: .missing, provider: Self.fireworks, http: wire)
        model.key = "   "
        #expect(!model.canSave)
        #expect(await model.save(into: store) == false)
        #expect(wire.requests.isEmpty)
    }

    @Test func braveAnswersIsSavedUncheckedAsItsFormSavesIt() async {
        let store = ProviderStore(inMemory: true)
        store.addProvider(.braveAnswers)
        defer { cleanUp(store) }
        let wire = KeyCheckWire(.status(401, "{}"))
        let model = KeyFixModel(kind: .missing, provider: .braveAnswers, http: wire)
        model.key = "BSATESTtestTESTtest0123456789a"
        #expect(await model.save(into: store) == true)
        #expect(wire.requests.isEmpty, "its only check is a paid search")
    }
}
