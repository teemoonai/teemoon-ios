//
//  AnthropicSpellingTests.swift
//  teemoonTests
//
//  Anthropic's address is stored bare, as /v1 or as /v1/messages, and each sends to the last. They counted as two places
//  and a pasted key could leave two setups (2026-12-26). Autodetect now finds the setup it has and asks about its key; the
//  setup keeps its spelling and its key's account: nothing in the Keychain moves. No body here waits, so no other test writes
//  these accounts in between.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Anthropic's address, however it is spelled, is one place", .serialized)
struct AnthropicSpellingTests {

    nonisolated static let spellings = ["https://api.anthropic.com", "https://api.anthropic.com/", "https://api.anthropic.com/v1",
                                        "https://API.anthropic.com/v1/", "https://api.anthropic.com/v1/messages"]

    private func cleanUp() {
        for spelling in Self.spellings {
            if let account = ProviderStore.keyAccount(endpoint: spelling) { try? Keychain.delete(for: account) }
        }
    }

    @Test(arguments: spellings)
    func everySpellingIsAnthropic(_ endpoint: String) {
        let p = Provider(name: "x", endpoint: endpoint, model: "m")
        #expect(p.sameEndpoint(as: .anthropic) && p.wireFormat == .anthropicMessages)
        #expect(p.openAIBaseURL?.appendingPathComponent("messages").absoluteString.lowercased() == "https://api.anthropic.com/v1/messages")
    }

    /// protects: places that send differently are never folded: another host's /v1 is chat completions, its /v1/messages not.
    @Test func nothingElseIsFolded() {
        func same(_ a: String, _ b: String) -> Bool { Provider.presetMatchKey(a) == Provider.presetMatchKey(b) }
        #expect(!same("https://cloud-api.near.ai/v1", "https://cloud-api.near.ai/v1/messages"))
        #expect(!same("https://api.anthropic.com/v1/chat/completions", "https://api.anthropic.com/v1/messages"))
        #expect(!same("http://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"))
        #expect(!same("https://api.anthropic.com.example/v1", "https://api.anthropic.com/v1/messages"))
        let store = ProviderStore(inMemory: true)
        store.addProvider(Provider(name: "a", endpoint: "https://llm.example.com/v1", model: "m"))
        store.addProvider(Provider(name: "b", endpoint: "https://llm.example.com/v1/messages", model: "m"))
        #expect(store.providers.count == 2)
    }

    /// protects: autodetect finds the setup Anthropic already has, however it is spelled, asks about its key and replaces that
    /// one: one setup, its label, its address and its Keychain account as they were.
    @Test(arguments: spellings)
    func autodetectReplacesTheKeyOfTheSetupItHas(_ stored: String) throws {
        cleanUp()
        defer { cleanUp() }
        let store = ProviderStore(inMemory: true)
        let old = "sk-ant-api03-OLDoldOLDoldOLDoldOLDold0123456789", new = "sk-ant-api03-NEWnewNEWnewNEWnewNEWnew0123456789"
        try store.connectProvider(Provider(name: "mine", endpoint: stored, model: "claude-a"), apiKey: old)
        let m = AddKeysModel.asksNobody()
        m.providerStore = store
        m.paste("ANTHROPIC_API_KEY=\(new)")
        let row = try #require(m.rows.first)
        #expect(m.replaceQuestion(row) != nil, "a key replaced unasked, or a second setup")
        let had = try #require(store.record(at: Provider.anthropic))
        try store.connectProvider(had, apiKey: new)
        #expect(store.providers.count == 1 && store.providers[0].name == "mine" && store.providers[0].model == "claude-a")
        #expect(store.providers[0].endpoint == stored && store.credential(for: store.providers[0]) == new)
        #expect(m.replaceQuestion(row) == nil)
    }

    /// protects: the key form asks nothing, so Anthropic added there under another spelling is a second setup: the first
    /// keeps its name, model, header, options and key.
    @Test func anotherSpellingInTheKeyFormWritesOverNothing() throws {
        cleanUp()
        defer { cleanUp() }
        let store = ProviderStore(inMemory: true)
        let mine = Provider(name: "mine", endpoint: "https://api.anthropic.com/v1", model: "claude-a", authHeaderName: "x-api-key",
                            extraParams: ["temperature": "0"])
        try store.connectProvider(mine, apiKey: "sk-ant-first")
        let second = store.addProvider(Provider(name: "anthropic", endpoint: "https://api.anthropic.com/v1/messages", model: "claude-b"))
        try store.setCredential("sk-ant-second", forProviderID: second)
        #expect(second != mine.id && store.providers.count == 2 && store.providers[0] == mine)
        #expect(store.credential(for: mine) == "sk-ant-first")
        #expect(store.providers.last.map { store.credential(for: $0) } == "sk-ant-second")
    }

    /// protects: of two old setups, a keyless one never shows, sends or saves the other's key, and a key removed stays removed.
    @Test func aKeylessSetupNeverReadsTheOthersKey() throws {
        cleanUp()
        defer { cleanUp() }
        let store = ProviderStore(inMemory: true)
        let short = Provider(name: "a", endpoint: "https://api.anthropic.com/v1", model: "m")
        let long = Provider(name: "b", endpoint: "https://api.anthropic.com/v1/messages", model: "m")
        store.providers = [short, long]
        try store.setCredential("sk-ant-short", forProviderID: short.id)
        #expect(store.credential(forEndpoint: long.endpoint) == nil && store.browseCredential(for: long).isEmpty)
        #expect(!store.hasCredential(for: long))
        #expect(store.credential(anySpellingOf: long.endpoint) == "sk-ant-short", "autodetect asks before it replaces")
        #expect(store.record(at: long)?.id == short.id, "and it replaces the key it asked about")
        try store.setCredential("", forProviderID: short.id)
        #expect(store.credential(anySpellingOf: long.endpoint) == nil)
    }

    /// protects: a list saved when bare and /v1 had names of their own is still found, and forgetting it leaves the list of a
    /// chat-completions setup at the same host.
    @Test func savedListsAreFoundAndForgottenOnTheirOwn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let row = KnownModel(id: "claude-a", displayName: "Claude A", vendor: "Anthropic", price: "")
        let old = LiveCatalogStore.Entry(endpoint: "https://api.anthropic.com/v1", scope: LiveCatalogStore.scopeHash("k"),
                                         fetchedAt: Date(), models: [row])
        try JSONEncoder().encode(old).write(to: dir.appendingPathComponent(LiveCatalogStore.hex(old.endpoint) + ".json"))
        let lists = LiveCatalogStore(directory: dir)
        let messages = Provider(name: "a", endpoint: "https://api.anthropic.com/v1", model: "m")
        let chat = Provider(name: "c", endpoint: "https://api.anthropic.com/v1/chat/completions", model: "m")
        #expect(lists.models(for: messages, apiKey: "k").map(\.id) == ["claude-a"])
        lists.record([row], for: chat, apiKey: "k")
        lists.forgetAccount(endpoint: "https://api.anthropic.com/v1/messages")
        #expect(lists.models(for: messages, apiKey: "k").isEmpty && lists.models(for: chat, apiKey: "k").count == 1)
        #expect(Provider.presetMatchKey(chat.presetMatchKey) == chat.presetMatchKey)
    }

    /// protects: two setups an older version left stay as they are, each with its own key: neither is lost or swapped.
    @Test func twoOldSetupsKeepTheirOwnKeys() throws {
        cleanUp()
        defer { cleanUp() }
        let store = ProviderStore(inMemory: true)
        let short = Provider(name: "a", endpoint: "https://api.anthropic.com/v1", model: "m")
        let long = Provider(name: "b", endpoint: "https://api.anthropic.com/v1/messages", model: "m")
        store.providers = [short, long]   // past `addProvider`, as an older version stored them
        try store.setCredential("sk-ant-short", forProviderID: short.id)
        try store.setCredential("sk-ant-long", forProviderID: long.id)
        store.mergeDuplicateEndpointsForTesting()
        #expect(store.providers.count == 2)
        #expect(store.credential(forEndpoint: long.endpoint) == "sk-ant-long" && store.credential(forEndpoint: short.endpoint) == "sk-ant-short")
        try store.connectProvider(Provider(name: "c", endpoint: long.endpoint, model: "m"), apiKey: "sk-ant-new")
        #expect(store.credential(for: long) == "sk-ant-new" && store.credential(for: short) == "sk-ant-short")
        store.removeProvider(long)
        #expect(store.credential(for: short) == "sk-ant-short")
    }

    /// protects: a setup saved before its list was read never empties the model the place had, and no row of "ready now" is
    /// for a model with no name: it would be titled with the provider's.
    @Test func noModelWithNoName() {
        let store = ProviderStore(inMemory: true)
        store.addProvider(Provider(name: "a", endpoint: "https://api.anthropic.com/v1/messages", model: "claude-a"))
        store.addProvider(Provider(name: "b", endpoint: "https://api.anthropic.com/v1/messages/", model: ""))
        #expect(store.providers.map(\.model) == ["claude-a"] && store.providers.map(\.equipped) == [["claude-a"]])
        #expect(Provider(name: "a", endpoint: "https://llm.example.com/v1", model: "", equippedModels: ["", "m"]).equipped == ["m"])
        #expect(Provider(name: "a", endpoint: "https://llm.example.com/v1", model: "", equippedModels: [""]).equipped.isEmpty)
    }
}
