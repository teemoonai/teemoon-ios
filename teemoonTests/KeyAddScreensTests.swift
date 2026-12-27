//
//  KeyAddScreensTests.swift
//  teemoonTests
//
//  The key field: a paste chip that reads only the string it is handed, a rejected key's one message, and the mask a key
//  is drawn behind. No request leaves the test: the save check runs on a fake wire.
//

import Foundation
import Testing
@testable import teemoon

/// Answers each request with the next status in line; records what was asked.
final class SequencedKeyWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [Int]
    private var asked: [URLRequest] = []
    init(_ statuses: [Int]) { self.statuses = statuses }
    var requests: [URLRequest] { lock.withLock { asked } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let status: Int = lock.withLock {
            asked.append(request)
            return statuses.count > 1 ? statuses.removeFirst() : (statuses.first ?? 200)
        }
        let body = status == 200 ? #"{"data":[{"id":"text-embedding-3-small"}]}"# : #"{"error":"unauthorized"}"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
@Suite("B1/B3 — the key field's paste chip and a rejected key's checklist")
struct KeyFieldPasteAndChecklistTests {

    private func form(_ preset: Provider, wire: any HTTPClient) -> (AddEditProviderModel, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        // The Keychain outlives the store: a UI test's saved fake key would be filled in here.
        try? store.setCredential("", forEndpoint: preset.endpoint, legacyID: preset.id)
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.apply(preset: preset)
        if form.model.isEmpty { form.model = preset.model.isEmpty ? "some-model" : preset.model }
        return (form, store)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    @Test func pasteTakesOnlyTheStringItIsHandedTrimmed() {
        let (form, store) = form(.fireworks, wire: SequencedKeyWire([200]))
        defer { cleanUp(store) }
        form.keyFieldError = "old"
        form.paste("  fw_TESTtestTESTtest0123456789ab\n")
        #expect(form.apiKey == "fw_TESTtestTESTtest0123456789ab")
        #expect(form.keyFieldError == nil)
    }

    @Test func anEmptyClipboardLeavesTheFieldAlone() {
        let (form, store) = form(.fireworks, wire: SequencedKeyWire([200]))
        defer { cleanUp(store) }
        form.apiKey = "typed"
        form.paste(nil)
        form.paste(" \n")
        #expect(form.apiKey == "typed")
    }

    @Test func aRejectedKeySaysSoOnceAndSaveAsksOnceMore() async {
        let wire = SequencedKeyWire([401, 200])
        let (form, store) = form(.fireworks, wire: wire)
        defer { cleanUp(store) }
        form.apiKey = "fw_TESTtestTESTtest0123456789ab"
        #expect(await form.saveChecked() == false)
        #expect(form.keyRejected)
        #expect(form.keyRejections == 1, "one shake")
        #expect(form.keyFieldError == nil, "one message, not two")
        // The account was topped up, not the key changed: save sends the same key to the same provider.
        #expect(await form.saveChecked() == true)
        #expect(!form.keyRejected)
        #expect(Set(wire.requests.compactMap(\.url?.host)) == ["api.fireworks.ai"])
    }

    @Test func typingAFixHidesTheChecklist() async {
        let (form, store) = form(.fireworks, wire: SequencedKeyWire([401]))
        defer { cleanUp(store) }
        form.apiKey = "fw_bad0000000000000000"
        _ = await form.saveChecked()
        #expect(form.keyRejected)
        form.apiKey = "fw_good000000000000000"
        #expect(!form.keyRejected)
    }

    /// protects: B2, an unrecognised row was titled with a dash.
    @Test func aRowTeemoonCantPlaceSaysSo() {
        let model = AddKeysModel(http: SequencedKeyWire([200]))
        model.paste("NEAR_AI_API_KEY=sk-ant-api03-TESTtestTEST_test-0123456789abcdefghij")
        #expect(model.rows.map(\.title) == [KeyAddCopy.notRecognised])
    }

    /// protects: a key is never drawn whole unasked.
    @Test func aKeyIsDrawnMasked() {
        #expect(KeyMask.text("sk-9f2TESTtestTESTtestTESTc81a") == "sk-9f2…c81a")
        #expect(KeyMask.text("fw_short1") == "•••••••••", "too short to hide its middle")
        #expect(KeyMask.text("") == "")
    }

    /// protects: B3, the host a key goes to stays on the form, also after its address is changed under "advanced".
    @Test func theFormNamesTheHostTheKeyGoesTo() {
        let (form, store) = form(.nearAI, wire: SequencedKeyWire([200]))
        defer { cleanUp(store) }
        #expect(KeyTrustLine.text(host: form.keyDestinationHost) == "stored in the iOS keychain. sent only to cloud-api.near.ai.")
        form.fullAddress = "https://proxy.example.com/v1"
        #expect(form.keyDestinationHost == "proxy.example.com")
        #expect(form.fullAddress == "https://proxy.example.com/v1")
        form.fullAddress = "https:/proxy.example.com/v1"
        #expect(form.keyDestinationHost == "proxy.example.com", "a half-deleted scheme changes nothing")
    }

    @Test func saveWaitsForAKeyButACustomServersIsOptional() {
        let (form, store) = form(.nearAI, wire: SequencedKeyWire([200]))
        defer { cleanUp(store) }
        #expect(!form.canSave)
        form.apiKey = "sk-TESTtestTESTtest0123456789ab"
        #expect(form.canSave)
        let custom = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        custom.endpointHost = "llm.example.com/v1"
        custom.name = "example"
        custom.model = "m"
        #expect(custom.canSave && !custom.requiresAPIKey)
        custom.authRequirement = .needed
        #expect(custom.requiresAPIKey, "its own 401 says it needs one")
    }
}
