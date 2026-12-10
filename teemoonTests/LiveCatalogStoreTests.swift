//
//  LiveCatalogStoreTests.swift
//  teemoonTests
//
//  The saved copy of what each server answered with. It is the only place a
//  model count, a browse row and a model's name come from, so what it keeps —
//  and what it refuses to keep — is the whole contract.
//

import Foundation
import Testing
@testable import teemoon

@Suite("LiveCatalogStore")
@MainActor
struct LiveCatalogStoreTests {

    private func tempStore() -> (LiveCatalogStore, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("catalog-\(UUID().uuidString)", isDirectory: true)
        return (LiveCatalogStore(directory: dir), dir)
    }

    private func rows(_ ids: [String]) -> [KnownModel] {
        ids.map { KnownModel(id: $0, displayName: $0, vendor: "v", price: "$1.00/$2.00") }
    }

    private var openRouter: Provider { .openRouter }
    private var fireworks: Provider { .fireworks }

    @Test func aSavedListSurvivesANewStore() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["a/one", "a/two"]), for: openRouter, apiKey: "")

        let reopened = LiveCatalogStore(directory: dir)
        #expect(reopened.count(for: openRouter, apiKey: "") == 2)
        #expect(reopened.model(id: "a/two", for: openRouter, apiKey: "")?.price == "$1.00/$2.00")
    }

    /// Rewrites every saved list as 1.0.6 wrote it (version 1).
    private func markSavedAsVersionOne(_ dir: URL) throws {
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            json["version"] = 1
            try JSONSerialization.data(withJSONObject: json).write(to: file)
        }
    }

    /// 2026-10-28: 1.0.6 saved Fireworks' no-capability fallback list over the real one (the deprecationDate
    /// decode break), and the Where sheet trusts a saved list for 24 h. A version-1 Fireworks list is dropped
    /// once, so the next look refetches.
    @Test func aFireworksListSavedByOneZeroSixIsNotServed() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["accounts/fireworks/models/glm-5p3-flash"]), for: fireworks, apiKey: "fw-key")
        try markSavedAsVersionOne(dir)

        let reopened = LiveCatalogStore(directory: dir)
        #expect(reopened.count(for: fireworks, apiKey: "fw-key") == nil)
    }

    /// Only Fireworks: near.ai's saved tiers are what keep an unseen third-party id from reading as own fleet.
    @Test func otherListsSavedByOneZeroSixAreKept() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["a/one", "a/two"]), for: openRouter, apiKey: "")
        try markSavedAsVersionOne(dir)

        let reopened = LiveCatalogStore(directory: dir)
        #expect(reopened.count(for: openRouter, apiKey: "") == 2)
    }

    /// No answer yet is nil, never 0: a row prints nothing rather than a number
    /// that reads as "this server has no models".
    @Test func anUnaskedServerHasNoCount() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(store.count(for: openRouter, apiKey: "") == nil)
        #expect(store.models(for: openRouter, apiKey: "").isEmpty)
    }

    /// A keyed list is one account's entitlements. A different key must not see
    /// them, and must not leave them behind either.
    @Test func aKeyedListBelongsToItsAccount() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["accounts/a/models/one"]), for: fireworks, apiKey: "key-one")
        #expect(store.count(for: fireworks, apiKey: "key-one") == 1)
        #expect(store.count(for: fireworks, apiKey: "key-two") == nil)

        store.record(rows(["accounts/b/models/x", "accounts/b/models/y"]),
                     for: fireworks, apiKey: "key-two")
        #expect(store.count(for: fireworks, apiKey: "key-two") == 2)
        #expect(store.count(for: fireworks, apiKey: "key-one") == nil, "the old account's list is gone")
    }

    /// A public list has no account in it, so one copy serves every key —
    /// including none.
    @Test func aPublicListIsNotScopedToAKey() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["a/one"]), for: openRouter, apiKey: "")
        #expect(store.count(for: openRouter, apiKey: "some-key") == 1)
    }

    @Test func forgettingAServerDropsEveryScope() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["accounts/a/models/one"]), for: fireworks, apiKey: "key-one")
        store.forget(endpoint: fireworks.endpoint)
        #expect(store.count(for: fireworks, apiKey: "key-one") == nil)
    }

    /// Badges age on disk. A row saved as "new" months ago must not still wear
    /// the badge when the copy is read back.
    @Test func savedBadgesAgeThemselves() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var fresh = KnownModel(id: "a/new", displayName: "New", vendor: "v", price: "")
        fresh.isNew = true
        fresh.created = Date()
        var old = KnownModel(id: "a/old", displayName: "Old", vendor: "v", price: "")
        old.isNew = true                                   // as saved, months ago
        old.created = Date(timeIntervalSinceNow: -60 * 24 * 3600)
        store.record([fresh, old], for: openRouter, apiKey: "")

        let reopened = LiveCatalogStore(directory: dir)
        let models = reopened.models(for: openRouter, apiKey: "")
        #expect(models.first { $0.id == "a/new" }?.isNew == true)
        #expect(models.first { $0.id == "a/old" }?.isNew == false)
    }

    /// A key never reaches the disk — not in a filename, not in a file.
    @Test func noKeyIsWrittenDown() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = "sk-secret-value-123"
        store.record(rows(["accounts/a/models/one"]), for: fireworks, apiKey: secret)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(!files.isEmpty)
        for file in files {
            #expect(!file.lastPathComponent.contains(secret))
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains(secret))
        }
    }

    // MARK: Audit 1.1.1 B5 — a saved list is named by its server, and goes with its key

    private func jsonFiles(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    }

    @Test func aSavedListsNameCarriesNoKey() {
        let (one, dirOne) = tempStore(), (two, dirTwo) = tempStore()
        defer { try? FileManager.default.removeItem(at: dirOne); try? FileManager.default.removeItem(at: dirTwo) }
        one.record(rows(["accounts/a/models/one"]), for: fireworks, apiKey: "sk-key-one")
        two.record(rows(["accounts/b/models/two"]), for: fireworks, apiKey: "sk-key-two")
        #expect(jsonFiles(dirOne).count == 1)
        #expect(jsonFiles(dirOne) == jsonFiles(dirTwo), "two keys, one server: the same name")
        for key in ["sk-key-one", "sk-key-two"] {
            let scope = LiveCatalogStore.scopeHash(key)
            let derived = [scope, String(scope.dropFirst(4)), LiveCatalogStore.hex(key).prefix(8).description,
                           LiveCatalogStore.hex(Provider.presetMatchKey(fireworks.endpoint) + "|" + scope)]
            for name in jsonFiles(dirOne) + jsonFiles(dirTwo) {
                #expect(!derived.contains { name.contains($0) }, "\(name)")
            }
        }
    }

    /// 1.1.0 named a keyed list hex(endpoint|key-<16 hex of the key>). Opening it adopts it under the server's
    /// name — the Where row's count survives the upgrade offline — and no file keeps the old name.
    @Test func aListSavedUnderTheOldNameIsAdoptedAndRenamed() throws {
        let (_, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let endpoint = Provider.presetMatchKey(fireworks.endpoint)
        func oldFile(_ endpoint: String, _ scope: String, _ ids: [String]) throws -> String {
            let entry = LiveCatalogStore.Entry(endpoint: endpoint, scope: scope, fetchedAt: Date(), models: rows(ids))
            let name = LiveCatalogStore.hex(endpoint + "|" + scope) + ".json"
            try JSONEncoder().encode(entry).write(to: dir.appendingPathComponent(name))
            return name
        }
        let keyed = try oldFile(endpoint, LiveCatalogStore.scopeHash("fw-key"), ["accounts/a/models/one", "accounts/a/models/two"])
        let open = try oldFile(Provider.presetMatchKey(openRouter.endpoint), "public", ["a/one"])

        let reopened = LiveCatalogStore(directory: dir)
        #expect(reopened.count(for: fireworks, apiKey: "fw-key") == 2)
        #expect(reopened.count(for: openRouter, apiKey: "") == 1)
        #expect(reopened.count(for: fireworks, apiKey: "another-key") == nil, "still that account's list")
        #expect(!jsonFiles(dir).contains(keyed) && !jsonFiles(dir).contains(open), "\(jsonFiles(dir))")
        #expect(jsonFiles(dir).count == 2)
        #expect(LiveCatalogStore(directory: dir).count(for: fireworks, apiKey: "fw-key") == 2, "and again on the next launch")
    }

    /// Deleting a key deletes the list that key fetched; a public list (near.ai's tiers) stays.
    @Test func deletingAKeyDeletesItsSavedList() throws {
        let (catalogue, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProviderStore(inMemory: true)
        store.followCapabilities(of: catalogue)
        let server = Provider(name: "test", endpoint: "https://catalog-\(UUID().uuidString.lowercased()).example.com/v1", model: "m")
        store.addProvider(server)
        defer { store.removeProvider(server) }
        try store.setCredential("sk-secret-b5", forProviderID: server.id)
        catalogue.record(rows(["one"]), for: server, apiKey: "sk-secret-b5")
        catalogue.record(rows(["a/one"]), for: openRouter, apiKey: "")
        #expect(jsonFiles(dir).count == 2)

        try store.setCredential("", forProviderID: server.id)
        #expect(jsonFiles(dir).count == 1, "the keyed list went with its key")
        #expect(catalogue.count(for: server, apiKey: "sk-secret-b5") == nil)
        #expect(LiveCatalogStore(directory: dir).count(for: openRouter, apiKey: "") == 1)

        try store.setCredential("sk-secret-b5", forProviderID: server.id)
        catalogue.record(rows(["one"]), for: server, apiKey: "sk-secret-b5")
        #expect(jsonFiles(dir).count == 2)
        store.removeProvider(server)
        #expect(jsonFiles(dir).count == 1, "removing the server removes its key and its list")
    }

    /// A refresh fetches once for a fresh copy, and shares one fetch between
    /// callers — opening the sheet twice is not two catalogue downloads.
    @Test func refreshHonoursAgeAndSharesOneFetch() async {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = LockedBox(0)
        store.list = { _, _, _, _ in
            calls.value += 1
            try? await Task.sleep(for: .milliseconds(20))
            return .connected([KnownModel(id: "a/one", displayName: "One", vendor: "v", price: "")])
        }

        async let first = store.refresh(openRouter, apiKey: "", maxAge: 3600)
        async let second = store.refresh(openRouter, apiKey: "", maxAge: 3600)
        _ = await (first, second)
        #expect(calls.value == 1, "concurrent callers share one fetch")

        await store.refresh(openRouter, apiKey: "", maxAge: 3600)
        #expect(calls.value == 1, "a fresh copy is not re-fetched")

        await store.refresh(openRouter, apiKey: "", maxAge: 0)
        #expect(calls.value == 2)
    }

    /// A failed refresh keeps what was there. An empty list on screen because
    /// the network blinked is worse than yesterday's list.
    @Test func aFailedRefreshKeepsTheSavedCopy() async {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["a/one", "a/two"]), for: openRouter, apiKey: "")
        store.list = { _, _, _, _ in .failed(.offline) }
        let refreshed = await store.refresh(openRouter, apiKey: "", maxAge: 0)
        #expect(refreshed == nil)
        #expect(store.count(for: openRouter, apiKey: "") == 2)
    }

    /// Counting a public catalogue must not hand it a credential it never
    /// asked for.
    @Test func aPublicListIsCountedWithoutTheKey() async {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sentKeys = LockedBox([String]())
        store.list = { _, _, key, _ in
            sentKeys.value = sentKeys.value + [key]
            return .connected([KnownModel(id: "a/one", displayName: "One", vendor: "v", price: "")])
        }
        await store.refresh(openRouter, apiKey: "sk-openrouter", maxAge: 0)
        await store.refresh(fireworks, apiKey: "sk-fireworks", maxAge: 0)
        #expect(sentKeys.value == ["", "sk-fireworks"])
    }

    /// near.ai's tiers ride with the rows, so a cold launch labels them from
    /// what near.ai said rather than from the id guess.
    @Test func nearAITiersAreSavedAndSeeded() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        NearAIModelCatalog.recordTiers(["moonshotai/kimi-k9": .teeThirdParty])
        store.record(rows(["moonshotai/kimi-k9"]), for: .nearAI, apiKey: "")
        NearAIModelCatalog.resetTierCache()
        #expect(NearAIModelCatalog.confidentiality(forID: "moonshotai/kimi-k9") == .unknown,
                "without the saved tier the guess answers unknown, never own-fleet")

        LiveCatalogStore(directory: dir).seedNearAITiers()
        #expect(NearAIModelCatalog.confidentiality(forID: "moonshotai/kimi-k9") == .teeThirdParty)
        NearAIModelCatalog.resetTierCache()
    }

    /// A near.ai list built while the endpoints directory was cold has no
    /// hosts. The directory, once on disk, answers for every own-fleet row —
    /// not only for rows that already had one.
    @Test func aColdListGetsItsHostsFromTheDirectoryOnReopen() throws {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        NearAIModelCatalog.recordTiers(["z-ai/glm-cold-test": .teeOwn])
        EndpointDirectory.rememberPersisted(["z-ai/glm-cold-test": "https://glm-cold.completions.near.ai/v1"])
        store.record(rows(["z-ai/glm-cold-test"]), for: .nearAI, apiKey: "")
        #expect(store.model(id: "z-ai/glm-cold-test", for: .nearAI, apiKey: "")?.directBaseURL == nil)

        let reopened = LiveCatalogStore(directory: dir)
        #expect(reopened.model(id: "z-ai/glm-cold-test", for: .nearAI, apiKey: "")?.directBaseURL
                == "https://glm-cold.completions.near.ai/v1")
        // And the picker offers the row in the same session, before any reopen.
        let choices = NearAIModelCatalog.encryptedChoices(from: store.models(for: .nearAI, apiKey: ""))
        #expect(choices.map(\.id) == ["z-ai/glm-cold-test"])
    }

    /// The daily refresh is for catalogues teemoon knows. A custom endpoint's
    /// `/models` may not exist, and sending its key there unprompted is not
    /// something a Where-sheet open consents to; a browse tap is.
    @Test func theDailyRefreshNeverProbesACustomEndpoint() async {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var asked: [EndpointModelCatalog.Source] = []
        store.list = { source, _, _, _ in asked.append(source); return .failed(.offline) }
        let custom = Provider(name: "mine", endpoint: "https://llm.example.com/v1/chat/completions", model: "m")
        await store.refreshAll([custom, .openRouter], maxAge: 0, credential: { _ in "sk-custom" })
        #expect(asked == [.openRouter])
    }

    /// 2026-11-26 device trace: the chat's body asks for the model's name on every draw (chipLabel → allModels),
    /// and each ask re-read and re-decoded every saved list on the main thread — 8 hitches as the keyboard rose.
    @Test func repeatedReadsDecodeTheSavedListsOnce() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(rows(["a/one", "a/two"]), for: openRouter, apiKey: "")
        store.record(rows(["accounts/fireworks/models/glm"]), for: fireworks, apiKey: "fw-key")

        let reopened = LiveCatalogStore(directory: dir)
        for _ in 0..<20 {
            #expect(reopened.allModels(forEndpoint: openRouter.endpoint).count == 2)
            _ = reopened.allModels(forEndpoint: fireworks.endpoint)
        }
        #expect(reopened.listsDecoded == 2, "one decode per saved list, not per read")
    }

    /// The scan runs once, so every later change must reach memory without one.
    @Test func writesAfterTheScanAreStillSeen() {
        let (store, dir) = tempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        LiveCatalogStore(directory: dir).record(rows(["a/one"]), for: openRouter, apiKey: "")
        #expect(store.allModels(forEndpoint: openRouter.endpoint).map(\.id) == ["a/one"], "another store's list")

        store.record(rows(["accounts/fireworks/models/glm"]), for: fireworks, apiKey: "fw-key")
        #expect(store.allModels(forEndpoint: fireworks.endpoint).count == 1)
        store.record(rows(["accounts/fireworks/models/kimi", "accounts/fireworks/models/qwen"]), for: fireworks, apiKey: "fw-other")
        #expect(store.allModels(forEndpoint: fireworks.endpoint).count == 2, "a new key's list replaces the old one")

        store.forgetAccount(endpoint: fireworks.endpoint)
        #expect(store.allModels(forEndpoint: fireworks.endpoint).isEmpty)
        store.forget(endpoint: openRouter.endpoint)
        #expect(store.allModels(forEndpoint: openRouter.endpoint).isEmpty)
        #expect(LiveCatalogStore(directory: dir).allModels(forEndpoint: openRouter.endpoint).isEmpty)
    }
}
