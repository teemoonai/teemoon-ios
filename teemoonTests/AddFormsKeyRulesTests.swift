//
//  AddFormsKeyRulesTests.swift
//  teemoonTests
//
//  protects: G, where a key on an add form may go, when it may be saved, and what the footer says about it.
//  The security review's rules (2026-12-22); Android's AddFormsKeyReviewTest holds the same ones. Fake wires only.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Where an add form's key goes, and when it is saved")
struct AddFormsKeyRulesTests {
    /// The model list's planted answer; records the base asked and the key it carried.
    private final class List: @unchecked Sendable {
        var answer: EndpointModelCatalog.ProbeResult = .connected([KnownModel(id: "m1", displayName: "m1", vendor: "", price: "")])
        var asked: [String] = []
    }

    private func form(_ start: AddEditProviderModel.CustomStart, saved endpoint: String? = nil,
                      check: KeyCheckWire.Answer = .offline) throws -> (AddEditProviderModel, List, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        if let endpoint {
            let box = Provider(name: "box", endpoint: endpoint, model: "m", requiresAPIKey: true)
            store.addProvider(box)
            try store.setCredential("saved-box-key", forProviderID: box.id)
        }
        let list = List()
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: start)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, base, key, _ in list.asked.append("\(base.absoluteString) \(key)"); return list.answer },
            loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] }, validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = KeyCheckWire(check)
        form.loadInitialValues()
        return (form, list, store)
    }

    private func type(_ address: String, in form: AddEditProviderModel) {
        form.endpointHost = address
        form.endpointEdited(address)
    }

    private func pickSaved(_ form: AddEditProviderModel) throws {
        type("192.168", in: form)
        form.applySuggestion(try #require(form.endpointSuggestions.first))
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    private static let box = "http://192.168.1.5:8000/v1/chat/completions"

    // MARK: The first model

    /// protects: the custom server form guesses no model either (the maintainer, 2026-12-26): of several, save waits, and VoiceOver says why. A
    /// computer still starts on the first one it lists.
    @Test func aCustomServersFirstModelIsPicked() async throws {
        let several = ["a", "b"].map { KnownModel(id: $0, displayName: $0, vendor: "", price: "") }
        let (custom, list, store) = try form(.cloudKey)
        defer { cleanUp(store) }
        list.answer = .connected(several)
        type("llm.example.com/v1", in: custom)
        await custom.connect()
        #expect(custom.conn == .connected && custom.model.isEmpty && !custom.canSave)
        #expect(custom.whySaveIsGrey == nil && custom.saveHint == "choose a model for \(custom.name) before saving")
        custom.model = "b"
        #expect(custom.canSave && custom.saveHint == nil)
        let (computer, homeList, homeStore) = try form(.computer)
        defer { cleanUp(homeStore) }
        homeList.answer = .connected(several)
        type("192.168.1.9:8000/v1", in: computer)
        await computer.connect()
        #expect(computer.model == "a")
    }

    /// protects: a setup saved without a model can still have its key changed.
    @Test func aSetupWithNoModelCanBeEdited() {
        let bare = Provider(name: "mistral", endpoint: "https://api.mistral.ai/v1/chat/completions", model: "")
        let store = ProviderStore(inMemory: true)
        let form = AddEditProviderModel(mode: .edit(bare), scope: .serverAndKey, keyOverride: "a-new-key")
        form.providerStore = store
        form.loadInitialValues()
        #expect(form.isValid)
    }

    // MARK: A saved key a suggestion brought

    @Test(arguments: ["192.168.1.9:8000/v1", "192.168.1.5:9000/v1"])
    func aSavedKeyStaysBehindWhenTheAddressBecomesAnotherServer(address: String) async throws {
        let (form, list, store) = try form(.computer, saved: Self.box)
        defer { cleanUp(store) }
        try pickSaved(form)
        #expect(form.apiKey == "saved-box-key")
        type(address, in: form)
        #expect(form.apiKey == "")
        await form.connect()
        #expect(list.asked == ["http://\(address) "])
    }

    @Test func anotherSchemeIsAnotherServerToo() throws {
        let (form, _, store) = try form(.cloudKey, saved: Self.box)
        defer { cleanUp(store) }
        try pickSaved(form)
        #expect(form.apiKey == "saved-box-key")
        form.scheme = .https   // the edit form's chip sets it directly
        #expect(form.apiKey == "")
    }

    @Test func theBroughtKeyStaysOnItsServerAndATypedKeyAlways() async throws {
        let (form, list, store) = try form(.computer, saved: Self.box)
        defer { cleanUp(store) }
        try pickSaved(form)
        type("192.168.1.5:8000/v1", in: form)
        await form.connect()
        #expect(list.asked == ["http://192.168.1.5:8000/v1 saved-box-key"], "another path, the same server")
        form.apiKey = "typed-over"
        type("192.168.1.9:8000/v1", in: form)
        #expect(form.apiKey == "typed-over")
        try pickSaved(form)
        #expect(form.apiKey == "typed-over", "never overwritten")
    }

    /// A saved address with no port is port 80's: the engine's port would send its key to another server.
    @Test func aSavedAddressWithNoPortKeepsItsOwnPort() async throws {
        let (form, list, store) = try form(.computer, saved: "http://192.168.1.5/v1/chat/completions")
        defer { cleanUp(store) }
        try pickSaved(form)
        await form.connect()
        // As it was saved, with no port written: port 80 all the same, and still the one setup (AddFormsKeyReviewTests).
        #expect(list.asked == ["http://192.168.1.5/v1 saved-box-key"])
    }

    /// A known provider's saved key is filled in too: the same rule under "advanced".
    @Test func aProvidersSavedKeyDoesNotFollowAChangedAddress() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        var grok = Provider.grok
        grok.id = UUID()
        store.addProvider(grok)
        try store.setCredential("saved-grok-key", forProviderID: grok.id)
        let form = AddEditProviderModel(mode: .add, initialPreset: .grok)
        form.providerStore = store
        form.loadInitialValues()
        #expect(form.apiKey == "saved-grok-key")
        form.fullAddress = "https://proxy.example.com/v1"
        #expect(form.apiKey == "")
    }

    // MARK: Save without checking

    @Test func aKeyTheServerRefusedIsNeverSaved() async throws {
        let (form, list, store) = try form(.cloudKey)
        defer { cleanUp(store) }
        type("api.example.com/v1", in: form)
        form.apiKey = "token-0123456789"
        await form.connect()
        #expect(await form.saveChecked() == false)
        #expect(form.keyUnchecked)
        list.answer = .failed(.unauthorized)
        await form.connect()
        #expect(form.keyRejected && !form.keyUnchecked, "the offer to save it unchecked is gone")
        form.skipsKeyCheck = true
        #expect(await form.saveChecked() == false)
        #expect(form.keyRejected)
        #expect(store.providers.isEmpty)
        form.apiKey = "token-another"
        #expect(!form.keyRejected && form.connectionFailure == nil, "another key was not refused")
    }

    // MARK: The footer

    @Test func theFooterNeverSaysStoredWhenNothingWas() async throws {
        let (computer, list, store) = try form(.computer)
        defer { cleanUp(store) }
        list.answer = .failed(.unauthorized)
        type("192.168.1.20", in: computer)
        computer.apiKey = "wrong-token"
        await computer.connect()
        #expect(computer.keyFooter == "nothing was saved. this key was sent only to 192.168.1.20.")

        let (custom, _, customStore) = try form(.cloudKey)
        defer { cleanUp(customStore) }
        type("api.example.com/v1", in: custom)
        custom.apiKey = "token-0123456789"
        await custom.connect()
        #expect(await custom.saveChecked() == false)
        #expect(custom.keyFooter == "nothing was saved. this key was sent only to api.example.com.")
        custom.apiKey = "token-0123456789-fixed"
        #expect(custom.keyFooter == "stored in the iOS keychain. sent only to api.example.com.")
    }

    // MARK: name:password@host

    @Test func aColonBeforeTheHostIsNotAPort() throws {
        let (form, _, _) = try form(.computer)
        type("me:secret@192.168.1.20", in: form)
        #expect(form.impliedPort == 11434)
        #expect(form.fullEndpointURL?.host == "192.168.1.20" && form.fullEndpointURL?.port == 11434)
        form.pickEngine(.lmStudio)
        #expect(form.endpointHost == "me:secret@192.168.1.20" && form.fullEndpointURL?.port == 1234)
        type("me:secret@192.168.1.20:11434", in: form)
        form.pickEngine(.llamaCpp)
        #expect(form.fullEndpointURL?.host == "192.168.1.20" && form.fullEndpointURL?.port == 8080)
    }

    // MARK: A computer's unchecked key

    /// The form drops nothing it showed while the save asks (its buttons: SetupFormsCaptureUITests.test3bComputerKey).
    @Test func aComputersUncheckedKeyWaitsForTheUser() async throws {
        let (form, _, store) = try form(.computer)
        defer { cleanUp(store) }
        type("192.168.1.20", in: form)
        form.apiKey = "token-0123456789"
        await form.connect()
        #expect(await form.saveChecked() == false)
        #expect(form.keyUnchecked && form.conn == .connected && store.providers.isEmpty)
        form.skipsKeyCheck = true
        #expect(await form.saveChecked())
        #expect(store.providers.count == 1)
    }
}
