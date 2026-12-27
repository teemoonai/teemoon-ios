//
//  AddFormsKeyReviewTests.swift
//  teemoonTests
//
//  protects: 's independent security review (2026-12-22). A key leaves a form only when the user asks or finishes
//  an address, never for a half-typed one; a saved address stays one setup; a saved key that moves with an edited
//  address is checked again; and nothing edited after a check is saved on that check's answer. Fake wires only.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("The add and edit forms: the security review's key rules")
struct AddFormsKeyReviewTests {
    /// Every request the form's probe makes that carries, or could carry, a key.
    private final class Wire: @unchecked Sendable {
        var answer: EndpointModelCatalog.ProbeResult = .connected([KnownModel(id: "m1", displayName: "m1", vendor: "", price: "")])
        var asked: [String] = []
        /// Run on the main actor while the list request is out: what the user does in the meantime.
        var meanwhile: (@MainActor () -> Void)?
    }

    private func wired(_ form: AddEditProviderModel, store: ProviderStore, check: KeyCheckWire.Answer = .offline) -> Wire {
        let wire = Wire()
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, base, key, _ in
                wire.asked.append("\(base.absoluteString) \(key)")
                if let meanwhile = wire.meanwhile { await MainActor.run { meanwhile() } }
                return wire.answer
            },
            loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { key, _ in wire.asked.append("validate \(key)"); return .otherFailure })
        form.keyCheckHTTP = KeyCheckWire(check)
        form.loadInitialValues()
        return wire
    }

    private func saved(_ endpoint: String, in store: ProviderStore) throws -> Provider {
        let box = Provider(name: "box", endpoint: endpoint, model: "m", requiresAPIKey: true)
        store.addProvider(box)
        try store.setCredential("saved-box-key", forProviderID: box.id)
        return box
    }

    /// What the field's onChange does for each keystroke.
    private func type(_ address: String, in form: AddEditProviderModel) {
        form.endpointHost = address
        form.endpointEdited(address)
    }

    private func cleanUp(_ store: ProviderStore, also endpoints: [String] = []) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
        for endpoint in endpoints { try? store.setCredential("", forEndpoint: endpoint, legacyID: nil) }
    }

    private static let box = "http://192.168.1.5:8000/v1/chat/completions"
    private static let moved = "http://192.168.1.9:8000/v1/chat/completions"

    // MARK: The key is written before the setup

    /// protects: a refused keychain write leaves no setup without a key (2026-12-27): nothing is saved, and the form stays with its
    /// text and the alert. The same tap saves it once the keychain works again.
    @Test func aRefusedKeyAddsNoSetup() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let real = store.storeKey
        store.storeKey = { _, _ in throw Keychain.KeychainError.saveFailed(-25308) }
        let form = AddEditProviderModel(mode: .add, initialPreset: .grok)
        _ = wired(form, store: store)
        form.apiKey = "typed-key-0123456789"
        #expect(form.save() == false && form.keySaveError)
        #expect(store.providers.isEmpty && store.currentProviderID == nil && form.apiKey == "typed-key-0123456789")
        store.storeKey = real
        #expect(form.save())
        let added = try #require(store.providers.first)
        #expect(store.providers.count == 1 && store.credential(for: added) == "typed-key-0123456789")
    }

    /// protects: the same for a saved setup whose address, name and key were edited: it stays whole as it was, with its old key.
    @Test func aRefusedKeyChangesNothingOfASavedSetup() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: [Self.moved]) }
        let box = try saved(Self.box, in: store)
        let form = AddEditProviderModel(mode: .edit(box))
        _ = wired(form, store: store)
        type("192.168.1.9:8000/v1", in: form)
        form.name = "renamed"
        form.apiKey = "a-key-for-the-new-one"
        let real = store.storeKey
        store.storeKey = { _, _ in throw Keychain.KeychainError.saveFailed(-25308) }
        #expect(form.save() == false && form.keySaveError)
        let kept = try #require(store.providers.first)
        #expect(store.providers.count == 1 && kept.endpoint == Self.box && kept.name == "box" && store.credential(for: kept) == "saved-box-key")
        #expect(form.name == "renamed" && form.apiKey == "a-key-for-the-new-one")

        // Then it works: the setup moves with its new key, and none is left under the old address.
        store.storeKey = real
        #expect(form.save())
        let now = try #require(store.providers.first)
        #expect(now.endpoint == Self.moved && now.name == "renamed" && store.credential(for: now) == "a-key-for-the-new-one")
        let old = try #require(ProviderStore.keyAccount(for: box))
        #expect((Keychain.load(for: old) ?? "").isEmpty && (Keychain.load(for: box.id.uuidString) ?? "").isEmpty, "an orphaned key")
    }

    /// protects: the old address's key stays while another setup is still on it.
    @Test func aKeyStaysForTheSetupThatStaysThere() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: [Self.moved, Self.box]) }
        let box = try saved(Self.box, in: store)
        store.providers.append(Provider(name: "second", endpoint: Self.box, model: "m2", requiresAPIKey: true))
        let form = AddEditProviderModel(mode: .edit(box))
        _ = wired(form, store: store)
        type("192.168.1.9:8000/v1", in: form)
        form.apiKey = "a-key-for-the-new-one"
        #expect(form.save())
        #expect(store.credential(forEndpoint: Self.box) == "saved-box-key")
    }

    // MARK: No key goes out while an address is being typed

    @Test func aSavedSetupsKeyWaitsForTheAddressToBeFinished() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: [Self.moved]) }
        let form = AddEditProviderModel(mode: .edit(try saved(Self.box, in: store)))
        let wire = wired(form, store: store)
        await form.probeWhenSettled()
        #expect(wire.asked == ["http://192.168.1.5:8000/v1 saved-box-key"], "the saved address is asked when the form opens")
        wire.asked = []

        for typed in ["192.168.1.9", "192.168.1.9:80", "192.168.1.9:8000/v"] {
            type(typed, in: form)
            await form.probeWhenSettled()   // typing stopped for a moment
            await form.probe()              // a model download on that computer ended
        }
        #expect(wire.asked == [], "a half-typed address was asked with the saved key")
        #expect(form.apiKey == "saved-box-key", "from one of the user's machines to another it goes along, on the save tap")

        type("192.168.1.9:8000/v1", in: form)
        form.addressEditFinished()   // the keyboard left the field
        await form.probeWhenSettled()
        #expect(wire.asked == ["http://192.168.1.9:8000/v1 "], "asked with no key before the save tap")
        await form.probe(userInitiated: true)
        #expect(wire.asked.count == 2 && !wire.asked.contains { $0.contains("saved-box-key") })
        // The address typed back: the key is asked with there as before.
        type("192.168.1.5:8000/v1", in: form)
        #expect(form.apiKey == "saved-box-key")
        type("192.168.1.9:8000/v1", in: form)
        form.apiKey = "a-key-for-the-new-one"
        type("192.168.1.5:8000/v1", in: form)
        #expect(form.apiKey == "a-key-for-the-new-one", "never overwritten")
    }

    @Test func returnFinishesAnAddress() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .edit(try saved(Self.box, in: store)))
        let wire = wired(form, store: store)
        type("192.168.1.9:8000/v1", in: form)
        await form.probeWhenSettled()
        #expect(wire.asked == [])
        await form.probe(userInitiated: true)   // return in the address field
        #expect(wire.asked == ["http://192.168.1.9:8000/v1 "])
        type("192.168.1.9:8000/v1/", in: form)
        await form.probeWhenSettled()
        #expect(wire.asked.count == 1, "typing again waits again")
    }

    @Test func theSchemeChipWaitsToo() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .edit(try saved("https://box.example.com/v1/chat/completions", in: store)))
        let wire = wired(form, store: store)
        form.scheme = .http   // the edit form's chip
        await form.probeWhenSettled()
        #expect(wire.asked == [], "the saved key went out over http without being asked")
        #expect(form.conn == .idle)
    }

    /// A provider's key form: the address under "advanced".
    @Test func aTypedKeyWaitsForTheAddressUnderAdvanced() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, initialPreset: .grok)
        let wire = wired(form, store: store)
        form.apiKey = "typed-key-0123456789"
        for typed in ["https://proxy.exam/v1", "https://proxy.example.co/v1"] {
            form.fullAddress = typed
            await form.probeWhenSettled()
        }
        #expect(wire.asked == [], "a half-typed address was asked with the typed key")
        form.fullAddress = "https://proxy.example.com/v1"
        form.addressEditFinished()
        await form.probeWhenSettled()
        #expect(wire.asked == ["https://proxy.example.com/v1 typed-key-0123456789"])
    }

    // MARK: A saved address without a port

    @Test func aSavedAddressWithNoPortStaysOneSetup() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: ["http://192.168.1.5:80/v1/chat/completions"]) }
        let old = try saved("http://192.168.1.5/v1/chat/completions", in: store)
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .computer)
        let wire = wired(form, store: store, check: .status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        type("192.168", in: form)
        form.applySuggestion(try #require(form.endpointSuggestions.first))
        await form.connect()
        #expect(wire.asked.count == 1 && wire.asked.first?.hasSuffix(" saved-box-key") == true)
        let first = try #require(wire.asked.first)
        let asked = try #require(URL(string: String(first.split(separator: " ")[0])))
        #expect(asked.host == "192.168.1.5" && (asked.port ?? 80) == 80, "the engine's port would be another server")
        #expect(await form.saveChecked())
        #expect(store.providers.map(\.id) == [old.id], "a second setup beside the old one")
        #expect(store.credential(for: try #require(store.providers.first)) == "saved-box-key")
    }

    // MARK: A saved setup whose address changes

    /// protects: a home server that got a new address keeps its key (2026-12-27: the field emptied, and the save deleted it). It is
    /// checked at the new address on the save tap, saved there, and leaves the old one.
    @Test func aHomeServersKeyFollowsItsAddressOnTheSaveTap() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: [Self.box, Self.moved]) }
        let box = try saved(Self.box, in: store)
        let form = AddEditProviderModel(mode: .edit(box))
        _ = wired(form, store: store)   // the check is offline
        type("192.168.1.9:8000/v1", in: form)
        form.addressEditFinished()
        #expect(form.showKeyField && form.keyFooter == "stored in the iOS keychain. sent only to 192.168.1.9.")

        #expect(await form.saveChecked() == false, "the key was saved for another server with nobody asked")
        #expect(form.keyUnchecked)
        #expect(form.keyFooter == "nothing was saved. this key was sent only to 192.168.1.9.")
        #expect(store.providers.first?.endpoint == Self.box)

        form.skipsKeyCheck = true
        #expect(await form.saveChecked())
        let now = try #require(store.providers.first)
        #expect(store.providers.count == 1 && now.endpoint == Self.moved)
        #expect(store.credential(for: now) == "saved-box-key")
        let oldAccount = try #require(ProviderStore.keyAccount(endpoint: Self.box))
        #expect(Keychain.load(for: oldAccount) == nil, "the key is still stored for the address the setup left")
    }

    /// protects: the same on every kind of own machine, and with no probe answering; a server that wants a key is not said to have
    /// refused one it was never shown.
    @Test(arguments: ["100.101.102.103:8000/v1", "studio.local:8000/v1", "box.example.ts.net/v1", "localhost:8000/v1", "10.0.0.7:8000/v1"])
    func theKeyFollowsToEveryOwnMachine(_ address: String) async throws {
        let store = ProviderStore(inMemory: true)
        let to = "http://\(address)/chat/completions"
        defer { cleanUp(store, also: [Self.box, to]) }
        let form = AddEditProviderModel(mode: .edit(try saved(Self.box, in: store)))
        let wire = wired(form, store: store)
        wire.answer = .failed(.unauthorized)
        type(address, in: form)
        await form.probe(userInitiated: true)
        #expect(!wire.asked.isEmpty && !wire.asked.contains { $0.contains("saved-box-key") })
        #expect(!form.keyRejected && form.conn == .idle)
        #expect(form.save())
        let now = try #require(store.providers.first)
        #expect(now.endpoint == to && now.requiresAPIKey && store.credential(for: now) == "saved-box-key")
    }

    /// protects: to a public host the key stays behind: the field is shown, empty, and the save asks for a key. Nothing is deleted or
    /// changed until one is stored.
    @Test func toAPublicHostTheKeyStaysBehind() async throws {
        let store = ProviderStore(inMemory: true)
        let publicHost = "http://llm.example.com/v1/chat/completions"
        defer { cleanUp(store, also: [Self.box, publicHost]) }
        let form = AddEditProviderModel(mode: .edit(try saved(Self.box, in: store)))
        let wire = wired(form, store: store)
        type("llm.example.com/v1", in: form)
        form.addressEditFinished()
        #expect(form.apiKey.isEmpty && form.showKeyField && form.missingRequiredKey)
        #expect(form.save() == false && form.keyFieldError != nil)
        #expect(!wire.asked.contains { $0.contains("saved-box-key") })
        let kept = try #require(store.providers.first)
        #expect(kept.endpoint == Self.box && store.credential(for: kept) == "saved-box-key")
        // Half typed on the way to another machine, it looked public for a moment: the key comes back.
        type("192.168.1.9:8000/v1", in: form)
        #expect(form.apiKey == "saved-box-key")
        type("llm.example.com/v1", in: form)
        form.apiKey = "a-key-for-the-new-one"
        #expect(form.save())
        let now = try #require(store.providers.first), old = try #require(ProviderStore.keyAccount(endpoint: Self.box))
        #expect(now.endpoint == publicHost && store.credential(for: now) == "a-key-for-the-new-one" && Keychain.load(for: old) == nil)
    }

    /// protects: a key is deleted by the user's hand only: "remove key" does it, a key the form never showed stays.
    @Test func onlyTheUserRemovesAKey() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: [Self.box]) }
        let box = try saved(Self.box, in: store)
        #expect(store.credential(for: box) == "saved-box-key")
        // Another form adds the same address with no key.
        let add = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .computer)
        _ = wired(add, store: store)
        type("192.168.1.5:8000/v1", in: add)
        add.name = "again"
        add.model = "m"
        #expect(add.save())
        let kept = try #require(store.providers.first)
        #expect(store.providers.count == 1 && kept.requiresAPIKey && store.credential(for: kept) == "saved-box-key")

        let edit = AddEditProviderModel(mode: .edit(kept))
        _ = wired(edit, store: store)
        edit.apiKey = ""   // "remove key"
        #expect(edit.save())
        let now = try #require(store.providers.first), account = try #require(ProviderStore.keyAccount(endpoint: Self.box))
        #expect(!now.requiresAPIKey && Keychain.load(for: account) == nil)
    }

    /// A rename is not a new place for the key: offline must not block it.
    @Test func aRenameOfflineStillSaves() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .edit(try saved(Self.box, in: store)))
        _ = wired(form, store: store)
        form.name = "the box"
        #expect(await form.saveChecked())
        #expect(store.providers.first?.name == "the box")
    }

    // MARK: Answers for an older key or address

    @Test func nothingEditedAfterTheCheckIsSavedOnItsAnswer() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, initialPreset: .anthropic)
        let wire = wired(form, store: store, check: .status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        form.apiKey = "checked-key-0123456789"
        // The check said yes; while the model list is fetched for the save, the key is typed over.
        wire.meanwhile = { form.apiKey = "another-key-9876543210" }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty, "a key nobody checked was saved")
        #expect(store.credential(forEndpoint: Provider.anthropic.endpoint) == nil)
    }

    @Test func anAnswerForAnOlderKeyIsDropped() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        let wire = wired(form, store: store)
        type("api.example.com/v1", in: form)
        form.apiKey = "first-key-0123456789"
        wire.meanwhile = { form.apiKey = "second-key-9876543210" }
        await form.connect()
        #expect(form.conn == .idle && form.fetchedModels.isEmpty, "the first key's answer stands under the second key")
    }

    // MARK: An answer counts only for the API it was asked with

    /// protects: the check, the saved setup and the first send use one API. "messages" picked under advanced while
    /// "connect" was out stood as connected on a chat-completions answer.
    @Test func anAnswerAskedBeforeAnotherAPIWasPickedIsDropped() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        let wire = wired(form, store: store)
        type("api.example.com/v1", in: form)
        form.apiKey = "first-key-0123456789"
        wire.meanwhile = { form.pickAPI(.messages) }
        await form.connect()
        #expect(form.conn == .idle && form.fetchedModels.isEmpty,
                "an answer asked as chat completions stands under \"messages\"")
    }

    /// protects: the same pick while the save's key check is out saved a Messages setup on a chat-completions check.
    @Test func aSaveCheckAskedBeforeAnotherAPIWasPickedSavesNothing() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        _ = wired(form, store: store)
        type("api.example.com/v1", in: form)
        form.apiKey = "checked-key-0123456789"
        await form.connect()
        form.name = "box"
        try #require(form.conn == .connected && form.canSave, "the form never got to a state it could save from")
        let check = PickingWire { form.pickAPI(.messages) }
        form.keyCheckHTTP = check
        let saved = await form.saveChecked()
        try #require(check.asked == 1, "the save sent no check")
        #expect(!saved && store.providers.isEmpty,
                "saved \(store.providers.map(\.endpoint)) on a check asked as chat completions")
    }

    /// A key check that answers 200 after the user did something on the main actor.
    private final class PickingWire: HTTPClient, @unchecked Sendable {
        let meanwhile: @MainActor () -> Void
        private(set) var asked = 0
        init(_ meanwhile: @escaping @MainActor () -> Void) { self.meanwhile = meanwhile }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            await MainActor.run { asked += 1; meanwhile() }
            return (Data(#"{"data":[{"id":"text-embedding-3-small"}]}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    /// "cancel" while the save's check is out: the answer saves nothing.
    @Test func aCancelledFormSavesNothing() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, initialPreset: .anthropic)
        let wire = wired(form, store: store, check: .status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        form.apiKey = "checked-key-0123456789"
        wire.meanwhile = { form.abandon() }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty, "saved after the user said cancel")
    }

    /// protects: a check dropped because the page started to go costs that check only. A form that is still on
    /// screen afterwards (the leave signal can come for a page that stays) saves on the next tap.
    @Test func aFormStillOnScreenAfterADroppedCheckSavesAgain() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, initialPreset: .anthropic)
        let wire = wired(form, store: store, check: .status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        form.apiKey = "checked-key-0123456789"
        wire.meanwhile = { form.abandon() }
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty, "saved after the page started to go")
        wire.meanwhile = nil
        #expect(await form.saveChecked(), "the form is still up and can no longer save")
        #expect(store.providers.count == 1)
    }

    // MARK: The edit form offers no saved address

    /// protects: 's review. Every address an edit form could suggest is another setup's: picking one left two
    /// setups on one address and wrote that setup's key over. The add form still offers them.
    @Test func theEditFormOffersNoSavedAddress() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store, also: [Self.moved]) }
        let box = try saved(Self.box, in: store)
        store.addProvider(Provider(name: "other", endpoint: Self.moved, model: "m", requiresAPIKey: true))

        let edit = AddEditProviderModel(mode: .edit(box))
        _ = wired(edit, store: store)
        type("192.168", in: edit)
        #expect(edit.endpointSuggestions.isEmpty, "offered: \(edit.endpointSuggestions.map(\.hostPath))")

        let add = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .computer)
        _ = wired(add, store: store)
        type("192.168", in: add)
        #expect(add.endpointSuggestions.count == 2, "the add form still offers both saved addresses")
    }

    // MARK: The mask

    @Test func aShortKeyShowsOnlyItsLastFour() {
        #expect(KeyMask.text("abcdefghijklmnop") == "••••••…mnop", "6 of 16 characters hidden is a mask of nothing")
        #expect(KeyMask.text("abcdefghijklmnopqrstuvw") == "••••••…tuvw")
        #expect(KeyMask.text("abcdefghijklmnopqrstuvwx") == "abcdef…uvwx")
    }
}
