//
//  KeySaveCheckTests.swift
//  teemoonTests
//
//  1.1.2 (the maintainer via 2026-11-26, "keys save unchecked"): a key the provider refuses is never stored; a key the
//  provider couldn't be asked about saves with a notice. One request to that provider only, through a fake transport.
//  Endpoints probed with a fake bearer 2026-11-26 (Android 07844350): near.ai /v1/models 200 to any key, its
//  /v1/attestation/report?model=… 401; NVIDIA /v1/models 200 to any key; Fireworks /models 401; OpenRouter /auth/key
//  401 (its /models 200); xAI /v1/models 400 "incorrect api key".
//

import Foundation
import Testing
@testable import teemoon

/// One planted answer for every request; records what was asked.
final class KeyCheckWire: HTTPClient, @unchecked Sendable {
    enum Answer { case status(Int, String), offline }
    let answer: Answer
    private let lock = NSLock()
    private var asked: [URLRequest] = []
    init(_ answer: Answer) { self.answer = answer }
    var requests: [URLRequest] { lock.withLock { asked } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { asked.append(request) }
        switch answer {
        case .offline: throw URLError(.notConnectedToInternet)
        case .status(let code, let body):
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }
}

@MainActor
@Suite("A key is checked once on save")
struct KeySaveCheckTests {

    /// An add form for `preset` with `key` typed, its probe offline so only the save check touches the (fake) wire.
    private func form(_ preset: Provider, key: String, wire: KeyCheckWire) -> (AddEditProviderModel, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.apply(preset: preset)
        if form.model.isEmpty { form.model = preset.model.isEmpty ? "some-model" : preset.model }
        if form.name.isEmpty { form.name = preset.name }
        form.apiKey = key
        return (form, store)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    @Test(arguments: [401, 403])
    func aRejectedKeyIsNotStored(status: Int) async {
        let wire = KeyCheckWire(.status(status, #"{"error":"unauthorized"}"#))
        let (form, store) = form(.fireworks, key: "fw-bad", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty, "a refused key must not create the setup")
        #expect(form.conn == .failed(.unauthorized))
        #expect(form.keyRejected)
        #expect(form.keySaveNotice == nil)
        #expect(wire.requests.count == 1)
        #expect(wire.requests.first?.url?.absoluteString == "https://api.fireworks.ai/inference/v1/models")
        #expect(wire.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fw-bad")
    }

    @Test func xAIsIncorrectKey400IsARejection() async {
        let wire = KeyCheckWire(.status(400, #"{"code":"invalid-argument","error":"Incorrect API key provided: xa***. You can obtain an API key from https://console.x.ai."}"#))
        let (form, store) = form(.grok, key: "xai-bad", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty)
        #expect(wire.requests.first?.url?.absoluteString == "https://api.x.ai/v1/models")
    }

    @Test func anAcceptedKeySavesWithNoNotice() async throws {
        let wire = KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        let (form, store) = form(.fireworks, key: "fw-good", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked())
        let saved = try #require(store.providers.first)
        #expect(store.credential(for: saved) == "fw-good")
        #expect(form.keySaveNotice == nil)
        #expect(wire.requests.count == 1)
    }

    /// : a real key on an account with no credit is a real key. It saves, and the no-credit alert says why sends
    /// will fail, on each provider's own check (Fireworks /models, OpenRouter /auth/key, near.ai's report).
    @Test(arguments: [Provider.fireworks.id, Provider.openRouter.id, Provider.nearAI.id])
    func noCredits402SavesAndSaysSo(presetID: UUID) async throws {
        let preset = try #require(Provider.presets.first { $0.id == presetID })
        let wire = KeyCheckWire(.status(402, "{}"))
        let (form, store) = form(preset, key: "key-broke", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked())
        let saved = try #require(store.providers.first)
        #expect(store.credential(for: saved) == "key-broke")
        #expect(form.keySaveNotice == .noCredit)
        #expect(form.keyFieldError == nil)
        #expect(wire.requests.count == 1)
    }

    @Test func the402VerdictIsNoCreditAnd401And403Reject() {
        #expect(SaveKeyProbe.verdict(status: 402, body: Data()) == .noCredit)
        #expect(SaveKeyProbe.verdict(status: 401, body: Data()) == .rejected)
        #expect(SaveKeyProbe.verdict(status: 403, body: Data()) == .rejected)
        #expect(SaveKeyProbe.verdict(status: 200, body: Data()) == .accepted)
    }

    /// protects: B6. 5xx, 429, a timeout or offline say nothing about the key: nothing is saved behind the user's
    /// back. The form says so, keeps the key, and "try again" asks once more.
    @Test(arguments: [KeyCheckWire.Answer.status(500, ""), .status(503, ""), .status(429, ""), .offline])
    func anUnansweredCheckSavesNothingUntilTheUserSays(answer: KeyCheckWire.Answer) async throws {
        let wire = KeyCheckWire(answer)
        let (form, store) = form(.fireworks, key: "fw-maybe", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty)
        #expect(form.keyUnchecked)
        #expect(form.apiKey == "fw-maybe")
        #expect(wire.requests.count == 1)
        form.skipsKeyCheck = true   // "save without checking"
        #expect(await form.saveChecked())
        #expect(store.credential(for: try #require(store.providers.first)) == "fw-maybe")
        #expect(wire.requests.count == 1, "saving without checking asks nobody")
    }

    /// protects: a 200 that is no answer of the provider's proves nothing: a web page (a café's sign-in), an empty list, an empty body.
    /// The form asks "try again" or "save without checking"; autodetect says it couldn't check.
    @Test(arguments: ["<!DOCTYPE html><html><body>welcome to the café wifi</body></html>", #"{"object":"list","data":[]}"#, "", "[]", "{}"])
    func aPageOrAnEmptyListIsNoProof(body: String) async throws {
        let (form, store) = form(.fireworks, key: "fw-maybe", wire: KeyCheckWire(.status(200, body)))
        defer { cleanUp(store) }
        #expect(await form.saveChecked() == false)
        #expect(form.keyUnchecked && store.providers.isEmpty)
        let m = AddKeysModel(http: KeyCheckWire(.status(200, body)))
        m.providerStore = store
        m.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        m.paste("FIREWORKS_API_KEY=\(AddKeysModelTests.fw)\nMISTRAL_API_KEY=TESTtest01abcdef0123456789\n")
        await m.checkAll()
        #expect(m.rows.map(\.check) == [.couldNotCheck, .couldNotCheck], "\(body)")
        // OpenRouter's check is its key's own page: a web page is no answer to it either.
        let base = try #require(URL(string: "https://openrouter.ai/api/v1"))
        let request = try #require(SaveKeyProbe.request(host: base.host, base: base, model: "m", key: "k", authHeaderName: nil))
        let said = await SaveKeyProbe.check(request, http: KeyCheckWire(.status(200, body)))
        #expect(said == (body.hasPrefix("{") ? .accepted : .unchecked), "\(body)")
    }

    /// near.ai's /models is 200 to any key: its check is the authenticated attestation report for the setup's model.
    @Test func nearAIIsCheckedOnItsAttestationReportNeverModels() async throws {
        let wire = KeyCheckWire(.status(401, #"{"error":{"message":"Invalid API key"}}"#))
        let (form, store) = form(.nearAI, key: "near-bad", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty)
        let url = try #require(wire.requests.first?.url)
        #expect(wire.requests.count == 1)
        #expect(url.host == "cloud-api.near.ai")
        #expect(url.path == "/v1/attestation/report")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "model" }?.value == form.model)
        #expect(items.first { $0.name == "signing_algo" }?.value == "ed25519")
        #expect(items.first { $0.name == "nonce" }?.value?.count == 64)
        #expect(wire.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer near-bad")
    }

    @Test func nearAIsReportAnsweringSavesTheKey() async {
        let wire = KeyCheckWire(.status(200, "{}"))
        let (form, store) = form(.nearAI, key: "near-good", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked())
        #expect(store.providers.count == 1)
        #expect(form.keySaveNotice == nil)
    }

    /// OpenRouter's /models is 200 to any bearer: its check is /auth/key.
    @Test func openRouterIsCheckedOnAuthKey() async {
        let wire = KeyCheckWire(.status(401, "{}"))
        let (form, store) = form(.openRouter, key: "or-bad", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty)
        #expect(wire.requests.map { $0.url?.absoluteString } == [ProviderKeyValidator.openRouterAuthKeyURL])
    }

    /// : NVIDIA's /models accepts any key, so no check can say one is wrong there: no request, and the save says
    /// the key was not checked.
    @Test func nvidiaMakesNoCallAndSaysTheKeyWasNotChecked() async {
        let wire = KeyCheckWire(.status(401, "{}"))
        let (form, store) = form(.nvidia, key: "nv-any", wire: wire)
        defer { cleanUp(store) }
        #expect(await form.saveChecked())
        #expect(wire.requests.isEmpty)
        #expect(store.providers.count == 1)
        #expect(form.notCheckedLine == SetupCopy.nvidiaNotChecked, "said on the form, before the save")
    }

    /// Brave Answers has no list; its only check is a paid search, so it saves unchecked and says so.
    /// A keyless self-hosted box has nothing to check and says nothing.
    @Test func noCheckForBraveOrAKeylessBox() async {
        let wire = KeyCheckWire(.status(401, "{}"))
        let (brave, braveStore) = form(.braveAnswers, key: "BSA-any", wire: wire)
        defer { cleanUp(braveStore) }
        #expect(await brave.saveChecked())
        #expect(brave.notCheckedLine == SetupCopy.braveNotChecked)
        let box = AddEditProviderModel(mode: .add)
        let boxStore = ProviderStore(inMemory: true)
        defer { cleanUp(boxStore) }
        box.providerStore = boxStore
        box.keyCheckHTTP = wire
        box.scheme = .http
        box.endpointHost = "box.local:11434/v1"
        box.model = "gemma4:e4b"
        box.name = "box"
        #expect(await box.saveChecked())
        #expect(box.keySaveNotice == nil)
        #expect(wire.requests.isEmpty)
    }

    /// Renaming a saved setup is not saving a key: being offline must not block it. A new key still says so.
    @Test func anUnchangedKeyNeverBlocksARenameOffline() async throws {
        let store = ProviderStore(inMemory: true)
        var fireworks = Provider.fireworks
        fireworks.id = UUID()
        store.addProvider(fireworks)
        defer { cleanUp(store) }
        try store.setCredential("fw-old", forProviderID: fireworks.id)
        let form = AddEditProviderModel(mode: .edit(fireworks))
        form.providerStore = store
        form.keyCheckHTTP = KeyCheckWire(.offline)
        form.loadInitialValues()
        form.name = "fireworks, renamed"
        #expect(await form.saveChecked())
        form.apiKey = "fw-new"
        #expect(await form.saveChecked() == false)
        #expect(form.keyUnchecked)
        #expect(store.credential(for: try #require(store.providers.first)) == "fw-old")
    }

    /// A custom endpoint is checked on the list the form already asks, with its own auth header.
    @Test func aCustomEndpointIsCheckedOnItsModelsWithItsHeader() async {
        let wire = KeyCheckWire(.status(401, "{}"))
        let form = AddEditProviderModel(mode: .add)
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        form.providerStore = store
        form.keyCheckHTTP = wire
        form.scheme = .https
        form.endpointHost = "llm.example.com/v1"
        form.model = "m"
        form.name = "example"
        form.authHeaderName = "x-api-key"
        form.apiKey = "custom-bad"
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty)
        #expect(wire.requests.first?.url?.absoluteString == "https://llm.example.com/v1/models")
        #expect(wire.requests.first?.value(forHTTPHeaderField: "x-api-key") == "custom-bad")
        #expect(wire.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// A key fixed in the editor re-attests with the NEW key: the active setup's refresh must not read the old one.
    @Test func aKeyFixedInTheEditorReattestsWithTheNewKey() throws {
        let store = ProviderStore(inMemory: true)
        var near = Provider.nearAI
        near.id = UUID()
        store.addProvider(near)
        defer { cleanUp(store) }
        try store.setCredential("near-old", forProviderID: near.id)
        store.currentProviderID = near.id.uuidString
        var seen: [String] = []
        store.onActiveProviderChanged = { [weak store] p in seen.append(p.flatMap { store?.credential(for: $0) } ?? "") }
        let form = AddEditProviderModel(mode: .edit(near))
        form.providerStore = store
        form.loadInitialValues()
        form.apiKey = "near-new"
        #expect(form.save())
        #expect(seen.last == "near-new", "the active setup re-attested with \(seen)")
    }
}

/// The maintainer's final wording, typed in ios 2026-11-26 ("Go to all").
@Suite("1.1.2 key wording")
struct KeyWording112Tests {
    @Test func theKeyCopyIsFinal() {
        #expect(KeyRejectedCopy.askTitle == "near.ai rejected this key")
        #expect(KeyRejectedCopy.reason == "near.ai rejected this key, so teemoon couldn't check its enclaves.")
        #expect(KeyRejectedCopy.askMessage == "near.ai rejected your saved API key. teemoon couldn't check near.ai's secure enclaves, so nothing was sent. update the key to check again.")
        #expect(KeyRejectedCopy.fixKey == "fix key")
    }

    ///, final wording (the maintainer 2026-12-16).
    @Test func theNoCreditCopyIsFinal() {
        #expect(AddEditProviderModel.KeySaveNotice.noCredit.title == "key saved, no credit")
        #expect(AddEditProviderModel.KeySaveNotice.noCredit.message
                == "this account is out of credit, so messages will fail until you add credit with the provider.")
    }
}

/// The UI journeys type `uitest-…` keys at near.ai and Fireworks, whose real save check refuses them. Under a DEBUG
/// `--uitesting` launch such a key is accepted with no request; any other key, or any other launch, is checked.
@Suite("Save key check UI-testing seam")
struct SaveKeyUITestSeamTests {
    private let uitesting = ["teemoon", "--uitesting"]

    @Test func uiTestingAnswersTheFakeKeysItself() {
        #expect(SaveKeyProbe.uiTestVerdict("uitest-near-key", arguments: uitesting) == .accepted)
        #expect(SaveKeyProbe.uiTestVerdict("sk-uitest-not-a-real-key", arguments: uitesting) == .accepted)
        #expect(SaveKeyProbe.uiTestVerdict("sk-uitest-bad", arguments: uitesting) == .rejected)
        #expect(SaveKeyProbe.uiTestVerdict("sk-uitest-offline", arguments: uitesting) == .unchecked)
    }

    @Test func aRealKeyOrARealLaunchIsAlwaysChecked() {
        #expect(SaveKeyProbe.uiTestVerdict("sk-real", arguments: uitesting) == nil)
        #expect(SaveKeyProbe.uiTestVerdict("uitest-near-key", arguments: ["teemoon"]) == nil)
    }
}
