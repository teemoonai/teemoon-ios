//
//  AutodetectModelChoiceTests.swift
//  teemoonTests
//
//  "autodetect keys" asks which model each key starts with (the maintainer, 2026-12-26), as the key form does. The row
//  names it before the save, from the list the key's own provider gave; the save writes it with the setup. No request
//  leaves the process.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Autodetect keys — the model each key starts with", .serialized)
struct AutodetectModelChoiceTests {

    static let key = "TESTtest01abcdef0123456789"
    static let grok = "xai-TESTxTESTxTESTxTEST0123456789abcdefABCDEF0123456789abcdefABCDEF0123456789"
    static let mistralList = #"{"object":"list","data":[{"id":"mistral-large","object":"model"},{"id":"mistral-small","object":"model"}]}"#

    private static func grokModel(_ id: String, _ name: String) -> KnownModel {
        KnownModel(id: id, displayName: name, vendor: "xAI", price: "")
    }
    private static let grokModels = [grokModel("grok-9", "Grok 9"), grokModel("grok-9-mini", "Grok 9 Mini")]

    /// `lists` counts what the catalogue asked, as "host key".
    private func model(_ body: String = mistralList, grokLists: [KnownModel]? = grokModels,
                       keepsKeys: Duration = .seconds(60)) -> (m: AddKeysModel, store: ProviderStore, wire: RequestWire, lists: LockedBox<[String]>) {
        // `body` is mistral's list. Grok's key check reads a list too, and an empty one would leave that key unchecked.
        let wire = RequestWire { r in
            KeyedListWire.keyed(r) ? (200, r.url?.host == "api.x.ai" ? Self.mistralList : body) : (401, "{}")
        }
        let store = ProviderStore(inMemory: true), asked = LockedBox<[String]>([])
        let m = AddKeysModel(http: wire, keepsKeysAfterLeaving: keepsKeys)
        m.providerStore = store
        m.catalogStore = LiveCatalogStore(directory: nil, list: { source, base, key, _ in
            asked.value.append("\(base.host ?? "") \(key)")
            guard source == .xAI, let grokLists else { return .failed(.offline) }
            return .connected(grokLists)
        })
        return (m, store, wire, asked)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    private func untilRead(_ m: AddKeysModel) async throws {
        for _ in 0..<500 where m.rows.contains(where: { $0.list == .asking }) { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// protects: the model the user picks is the one saved, in the save itself.
    @Test func thePickedModelIsSavedWithTheSetup() async throws {
        let (m, store, _, _) = model()
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\nXAI_API_KEY=\(Self.grok)\n")
        #expect(m.rows.allSatisfy { m.startingModel($0) == nil }, "no line before the check")
        await m.checkAll()
        try await untilRead(m)
        #expect(m.rows.map { m.startingModel($0)?.id } == ["", "grok-9"], "grok's rule, and no guess at mistral")
        #expect(m.startingModel(m.rows[1])?.name == "grok 9")
        #expect(m.rows.map { m.modelListTitle($0) } == ["mistral", "grok"], "each list is titled with its provider")
        m.startWith(m.rows[0].models[1], for: 0)
        m.startWith(m.rows[1].models[1], for: 1)
        #expect(m.startingModel(m.rows[1])?.name == "grok 9 mini")
        #expect(try m.save() == 2)
        #expect(store.providers.map(\.model) == ["mistral-small", "grok-9-mini"], "not by the save itself")
        await m.listing?.value
        #expect(store.providers.map(\.model) == ["mistral-small", "grok-9-mini"], "the late rule wrote over the pick")
        #expect(store.providers.map(\.equipped) == [["mistral-small"], ["grok-9-mini"]])
    }

    /// protects: a provider with no rule never starts on a guess (the maintainer, 2026-12-26). Only its row asks, save is off and
    /// says why until a model is picked, and a tap that comes anyway saves nothing.
    @Test func aProviderWithNoRuleWaitsForAPick() async throws {
        let (m, store, _, _) = model()
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\nXAI_API_KEY=\(Self.grok)\n")
        #expect(m.chooseModelLine == nil, "nothing is asked before the check")
        await m.checkAll()
        try await untilRead(m)
        #expect(m.rows.map { m.startingModel($0)?.name } == ["choose a model", "grok 9"])
        #expect(m.rows.map { m.startingModel($0)?.needsPick } == [true, false])
        #expect(m.saveCount == 2 && !m.canSave && m.withoutAModel == ["mistral"])
        #expect(m.chooseModelLine == "choose a model for mistral before saving")
        #expect(try m.save() == 0)
        #expect(await m.checkPasted() == false)
        #expect(store.providers.isEmpty)
        m.startWith(m.rows[0].models[0], for: 0)
        #expect(m.canSave && m.chooseModelLine == nil && m.startingModel(m.rows[0])?.needsPick == false)
        #expect(try m.save() == 2)
        #expect(store.providers.map(\.model) == ["mistral-large", "grok-9"])
    }

    /// protects: nothing to choose, nothing asked: a list of one is taken.
    @Test func aListOfOneIsTaken() async throws {
        let (m, store, _, _) = model(#"{"object":"list","data":[{"id":"mistral-large","object":"model"}]}"#)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.canSave && m.startingModel(m.rows[0])?.id == "mistral-large")
        #expect(try m.save() == 1)
        #expect(store.providers.first?.model == "mistral-large")
    }

    /// protects: a setup with a model keeps it with no question, a provider with no rule too.
    @Test func aSetupWithNoRuleKeepsItsModelUnasked() async throws {
        let (m, store, _, _) = model()
        defer { cleanUp(store) }
        // Spelled as no other test spells it: the Keychain is one for all of them.
        try store.connectProvider(Provider(name: "work", endpoint: "https://api.mistral.ai/v1", model: "mistral-small"),
                                  apiKey: "old-key-of-this-server-0001")
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        m.decideReplace(0, replace: true)
        #expect(m.canSave && m.startingModel(m.rows[0])?.id == "mistral-small")
        #expect(try m.save() == 1)
        #expect(store.providers.map(\.model) == ["mistral-small"])
    }

    /// protects: no dead end. A list that can't be read asks nothing on the page: the key saves, with no model and none guessed.
    @Test func aListThatCannotBeReadStillSavesWithNoGuess() async throws {
        let (m, store, _, _) = model(#"{"object":"list","data":[]}"#)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.startingModel(m.rows[0]) == nil && m.chooseModelLine == nil && m.canSave)
        #expect(try m.save() == 1)
        await m.listing?.value
        #expect(store.providers.map(\.model) == [""])
    }

    /// protects: several keys saved at once select one that can answer: the first with a model. One without is selected only when
    /// it is all there is, and never gets an empty name equipped.
    @Test func theFirstSetupWithAModelIsSelected() async throws {
        let (m, store, _, _) = model(#"{"object":"list","data":[]}"#)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\nXAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        try await untilRead(m)
        #expect(try m.save() == 2)
        #expect(store.providers.map(\.model) == ["", "grok-9"])
        #expect(store.activeProvider?.model == "grok-9", "from settings too, where nothing else picks one")

        let other = ProviderStore(inMemory: true)
        let old = Provider(name: "old", endpoint: "https://old.example/v1/chat/completions", model: "o", requiresAPIKey: false)
        let bare = Provider(name: "bare", endpoint: "https://bare.example/v1/chat/completions", model: "", requiresAPIKey: false)
        let full = Provider(name: "full", endpoint: "https://full.example/v1/chat/completions", model: "f", requiresAPIKey: false)
        other.addProvider(old)
        other.currentProviderID = old.id.uuidString
        #expect(other.selectAdded(since: [old.id]) == nil && other.activeProvider?.id == old.id, "a cancel")
        other.addProvider(bare)
        #expect(other.selectAdded(since: [old.id])?.id == bare.id && other.activeProvider?.id == bare.id, "all there is")
        #expect(other.activeProvider?.equipped == [])
        other.addProvider(full)
        #expect(other.selectAdded(since: [old.id])?.id == full.id && other.activeProvider?.id == full.id)
        #expect(bare.equipping("") == bare)
    }

    /// protects: a provider's list that can't be read is no dead end and does not blame the key: any id typed there is offered. A
    /// provider teemoon has a catalogue for keeps its words.
    @Test func aListThatFailsStillTakesATypedID() {
        let mistral = Provider(name: "mistral", endpoint: "https://api.mistral.ai/v1/chat/completions", model: "")
        let door = ModelBrowserDoor.browsing(mistral, apiKey: "k", homeKind: nil)
        #expect(door.allowsCustomID && door.mayHaveNoList && door.liveLoader != nil)
        #expect(!ModelBrowserDoor.browsing(.openRouter, apiKey: "k", homeKind: nil).mayHaveNoList)
        var query = ModelBrowserQuery()
        query.text = "mistral-small"
        #expect(ModelBrowserListing(models: [], query: query, tiered: false, allowsCustomID: door.allowsCustomID).customID == "mistral-small")
    }

    /// protects: a model picked at send goes on the setup as it is saved then, not on the copy the list was opened with.
    @Test func aPickKeepsWhatChangedWhileTheListWasOpen() {
        let store = ProviderStore(inMemory: true)
        let opened = Provider(name: "openai", endpoint: "https://api.openai.com/v1/chat/completions", model: "", requiresAPIKey: false)
        store.addProvider(opened)
        var renamed = opened
        renamed.name = "work"
        store.updateProvider(renamed.equipping("gpt-old"))
        #expect(store.pick(KnownModel(id: "gpt", displayName: "gpt", vendor: "", price: ""), on: opened))
        #expect(store.activeProvider?.name == "work" && store.activeProvider?.model == "gpt")
        #expect(store.activeProvider?.equipped == ["gpt-old", "gpt"])
        store.removeProvider(opened)
        #expect(!store.pick(KnownModel(id: "gpt", displayName: "gpt", vendor: "", price: ""), on: opened))
        #expect(store.providers.isEmpty, "a deleted setup came back")
    }

    @Test func theLineNamesEveryKeyThatWaits() {
        #expect(KeyAddCopy.chooseModelFirst(["openai"]) == "choose a model for openai before saving")
        #expect(KeyAddCopy.chooseModelFirst(["openai", "deepseek", "groq"]) == "choose a model for openai, deepseek and groq before saving")
    }

    /// protects: no key goes out again for a list already read, and a list is asked for only after its row's check, at the
    /// provider's own address.
    @Test func noKeyIsSentTwiceForItsList() async throws {
        let (m, store, wire, lists) = model()
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\nXAI_API_KEY=\(Self.grok)\n")
        #expect(lists.value.isEmpty)
        await m.checkAll()
        try await untilRead(m)
        m.startWith(m.rows[0].models[0], for: 0)
        #expect(try m.save() == 2)
        await m.listing?.value
        #expect(wire.asked.filter(KeyedListWire.keyed).compactMap { $0.url?.host }.sorted() == ["api.mistral.ai", "api.x.ai"])
        #expect(lists.value == ["api.x.ai \(Self.grok)"], "mistral's came with its check; grok's catalogue is asked once")
        let setup = try #require(store.providers.last)
        #expect(m.catalogStore.models(for: setup, apiKey: Self.grok) == Self.grokModels, "kept once the key is saved")
    }

    /// protects: a save that does not wait for the list still asks once, keeps what comes, and gets the rule's model from it
    /// instead of the shipped one for good.
    @Test func aSaveBeforeTheListArrivesAsksOnce() async throws {
        let (m, store, _, lists) = model(keepsKeys: .zero)
        defer { cleanUp(store) }
        m.paste("XAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        #expect(try m.save() == 1)
        m.leave()
        await m.listing?.value
        #expect(lists.value == ["api.x.ai \(Self.grok)"])
        let setup = try #require(store.providers.first)
        #expect(setup.model == "grok-9" && setup.equipped == ["grok-9"])
        #expect(m.catalogStore.models(for: setup, apiKey: Self.grok) == Self.grokModels)
    }

    /// protects: a model the user put on the setup while its list was coming stays.
    @Test func aModelChosenWhileTheListComesStays() async throws {
        let (m, store, _, _) = model()
        defer { cleanUp(store) }
        m.paste("XAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        #expect(try m.save() == 1)
        store.updateProvider(try #require(store.providers.first).equipping("grok-9-mini"))
        await m.listing?.value
        #expect(store.providers.first?.model == "grok-9-mini")
    }

    /// protects: in a push the found list may go before the model list comes: that is not leaving.
    @Test func aPushWhoseOldPageGoesFirstIsNotLeaving() async throws {
        let (m, store, _, lists) = model(keepsKeys: .milliseconds(20))
        defer { cleanUp(store) }
        m.shown(.found)
        m.paste("XAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        m.hidden(.found); m.shown(.models)
        try await untilRead(m)
        try await Task.sleep(for: .milliseconds(80))
        #expect(m.rows.count == 1 && m.startingModel(m.rows[0])?.id == "grok-9")
        #expect(lists.value.count == 1, "the list was cut off and its key sent again")
        m.hidden(.models)
        for _ in 0..<500 where !m.rows.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(m.rows.isEmpty)
    }

    /// protects: a list recorded for a key that is not saved would replace the saved account's.
    @Test func aKeyNotSavedLeavesNoList() async throws {
        let (m, store, _, _) = model()
        defer { cleanUp(store) }
        m.paste("XAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        try await untilRead(m)
        #expect(m.startingModel(m.rows[0]) != nil)
        #expect(m.catalogStore.allModels(forEndpoint: Provider.grok.endpoint).isEmpty)
    }

    /// protects: no line, and today's save, where there is no list: web search, brave answers, a refused key, a list that
    /// can't be read.
    @Test func noLineWithoutAList() async throws {
        let (m, store, _, _) = model(grokLists: nil)
        defer { cleanUp(store) }
        m.paste("BRAVE_SEARCH_API_KEY=BSATESTtestTESTtest0123456789a\nXAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        try await untilRead(m)
        #expect(m.rows.allSatisfy { m.startingModel($0) == nil })
        let refused = AddKeysModel(http: RequestWire { _ in (401, "{}") })
        refused.providerStore = store
        refused.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await refused.checkAll()
        #expect(refused.rows[0].check == .rejected && refused.startingModel(refused.rows[0]) == nil)
    }

    /// protects: a key at a pasted address is asked nothing before the save tap, so it has no line there.
    @Test func aPastedAddressHasNoLineBeforeTheSaveTap() async throws {
        let (m, store, wire, lists) = model()
        defer { cleanUp(store) }
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        await m.checkAll()
        #expect(m.startingModel(m.rows[0]) == nil && wire.asked.isEmpty && lists.value.isEmpty)
        #expect(m.canSave)
        #expect(await m.checkPasted() == false, "the tap's own check brought a list to pick from")
        #expect(m.startingModel(m.rows[0])?.needsPick == true && !m.canSave)
        #expect(m.chooseModelLine == "choose a model for llm.acme.example before saving")
        m.startWith(m.rows[0].models[1], for: 0)
        let asked = wire.asked.count
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
        #expect(wire.asked.count == asked, "its key is not sent there again")
        #expect(store.providers.first?.model == "mistral-small")
    }

    /// protects: a provider that already has a setup keeps its model and label; the row shows that one, a pick changes it.
    @Test func aSetupKeepsItsModelUntilAPick() async throws {
        let (m, store, _, _) = model()
        defer { cleanUp(store) }
        var mine = Provider.grok
        // Spelled as no other test spells it: the Keychain is one for all of them.
        mine.id = UUID(); mine.name = "my grok"; mine.model = "grok-9-mini"; mine.endpoint = "https://api.x.ai/v1"
        try store.connectProvider(mine, apiKey: "xai-old-0123456789abcdef")
        m.paste("XAI_API_KEY=\(Self.grok)\n")
        await m.checkAll()
        try await untilRead(m)
        #expect(m.startingModel(m.rows[0]) == nil, "not replaced yet: it will not be saved")
        m.decideReplace(0, replace: true)
        try await untilRead(m)
        #expect(m.startingModel(m.rows[0])?.id == "grok-9-mini")
        #expect(try m.save() == 1)
        #expect(store.providers.count == 1 && store.providers[0].name == "my grok" && store.providers[0].model == "grok-9-mini")
        m.startWith(Self.grokModels[0], for: 0)
        #expect(try m.save() == 1)
        #expect(store.providers[0].model == "grok-9" && store.providers[0].equipped == ["grok-9-mini", "grok-9"])
        #expect(store.credential(for: store.providers[0]) == Self.grok)
    }

    /// protects: the model list over the found list is not leaving, and the sheet closed from it, or from a model's own
    /// page over it, is: then no key stays.
    @Test func openingTheListKeepsThePageAndClosingTheSheetFromItDoesNot() async throws {
        for closedFrom in [AddKeysModel.Page.models, .modelInfo] {
            let (m, store, _, _) = model(keepsKeys: .milliseconds(20))
            defer { cleanUp(store) }
            #expect(!m.shown(.found))
            m.paste("MISTRAL_API_KEY=\(Self.key)\n")
            await m.checkAll()
            m.shown(.models); m.hidden(.found)
            try await Task.sleep(for: .milliseconds(80))
            #expect(m.rows.count == 1 && m.rows[0].check == .works, "the list cleared the page under it")
            m.startWith(m.rows[0].models[1], for: 0)
            #expect(m.shown(.found)); m.hidden(.models)
            try await Task.sleep(for: .milliseconds(80))
            #expect(m.startingModel(m.rows[0])?.id == "mistral-small", "back on the found list, as it was")
            m.shown(.models); m.hidden(.found)
            if closedFrom == .modelInfo { m.shown(.modelInfo); m.hidden(.models) }
            m.hidden(closedFrom)
            for _ in 0..<500 where !m.rows.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            #expect(m.rows.isEmpty, "the sheet closed from its list kept the keys")
        }
    }
}
