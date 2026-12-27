//
//  AnthropicKeyDetectionTests.swift
//  teemoonTests
//
//  : an Anthropic key is recognised on the phone like the other services (the maintainer's call, 2026-12-20).
//  Before, sk-ant- fell through to sk- and asked "near.ai or another openai-compatible server", and
//  ANTHROPIC_API_KEY was an unknown variable whose value was dropped. The guess never sends the key anywhere; only
//  the save check does, to api.anthropic.com's /v1/models with x-api-key and anthropic-version, never Bearer.
//  Since Anthropic is no preset: a recognised key is a custom server from KeyProviderTable, like the others.
//

import Foundation
import Testing
@testable import teemoon

@Suite("an Anthropic key is recognised from its prefix and its variable name")
struct AnthropicKeyDetectionTests {

    static let ant = "sk-ant-api03-TESTtestTEST_test-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_testAA"
    static let proj = "sk-proj-TESTtestTESTtest0123456789abcdefABCDEF"
    static let or = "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"

    // MARK: KeyPrefix

    @Test func anSkAntKeyGuessesAnthropic() {
        #expect(KeyPrefix.guess(Self.ant) == .server(.anthropic))
        #expect(KeyPrefix.guess("  \(Self.ant)\n") == .server(.anthropic))
        #expect(KeyPrefix.guess(Self.ant)?.isDefinite == true)
    }

    @Test func aBareSkProjKeyIsOpenAIsAndOpenRouterIsStillOpenRouter() throws {
        #expect(KeyPrefix.guess(Self.proj) == .server(try #require(KeyServer.named("OPENAI_API_KEY"))))
        #expect(KeyPrefix.guess("sk-an") == .askSK, "only the whole sk-ant- says anthropic")
        #expect(KeyPrefix.guess(Self.or) == .service(.openRouter))
    }

    @Test func skAntIsTheTablesAndThePresetsNoLongerKnowIt() {
        #expect(KeyPrefix.table.first?.prefix == "sk-or-v1-")
        #expect(!KeyPrefix.table.contains { $0.prefix == "sk-ant-" }, "a preset's prefix table; anthropic is none")
        #expect(KeyServer.anthropic.prefixes.contains { $0.prefix == "sk-ant-" })
        #expect(KeyPrefix.guess("sk-ant-admin01-TESTtestTEST_0123456789-abcdef") != .server(.anthropic), "admin keys can't chat")
    }

    // MARK: KeyPaste

    @Test(arguments: ["ANTHROPIC_API_KEY", "ANTHROPIC_KEY", "CLAUDE_API_KEY", "anthropic_api_key"])
    func anthropicsVariableNamesSayAnthropic(name: String) {
        let found = KeyPaste.parse("\(name)=\(Self.ant)\n").found
        #expect(found == [KeyPaste.Found(key: Self.ant, name: name, verdict: .server(.anthropic))])
    }

    @Test func aPasteWithAnthropicOpenRouterAndABareSkProjKey() throws {
        let result = KeyPaste.parse("ANTHROPIC_API_KEY=\(Self.ant)\n\(Self.proj)\n\(Self.or)\n")
        #expect(result.found == [
            KeyPaste.Found(key: Self.ant, name: "ANTHROPIC_API_KEY", verdict: .server(.anthropic)),
            KeyPaste.Found(key: Self.proj, name: nil, verdict: .server(try #require(KeyServer.named("OPENAI_API_KEY")))),
            KeyPaste.Found(key: Self.or, name: nil, verdict: .service(.openRouter)),
        ])
        #expect(result.ignoredLines == 0)
    }

    @Test func aBareSkAntKeyAndAnUnknownVariableGoByThePrefix() {
        #expect(KeyPaste.parse("here it is \(Self.ant) ok").found.map(\.verdict) == [.server(.anthropic)])
        #expect(KeyPaste.parse("MY_LLM_KEY=\(Self.ant)").found.map(\.verdict) == [.server(.anthropic)])
    }

    @Test func aNameThatDisagreesWithTheKeyIsAMismatch() {
        #expect(KeyPaste.parse("NEAR_AI_API_KEY=\(Self.ant)").found.map(\.verdict)
                == [.mismatch(looksLike: .server(.anthropic))])
        #expect(KeyPaste.parse("ANTHROPIC_API_KEY=sk-0123456789abcdef0123456789abcdef").found.map(\.verdict)
                == [.mismatch(looksLike: .askSK)])
    }

    // MARK: Where it is saved

    @Test func theDetectedKeyIsACustomServerAtAnthropicsAddressNeverAPreset() {
        let to = KeyServer.anthropic.destination(KeyServer.anthropic.addresses[0])
        #expect(to.label == "anthropic")
        #expect(to.messages)
        #expect(to.endpoint == Provider.anthropic.endpoint)
        #expect(to.provider.id != Provider.anthropic.id, "a custom server of its own, not the old preset's id")
        #expect(to.provider.authHeaderName == "x-api-key")
        #expect(to.provider.wireFormat == .anthropicMessages)
        #expect(!Provider.presets.contains { $0.sameEndpoint(as: to.provider) })
        #expect(KeyService.allCases.allSatisfy { $0.preset?.id != Provider.anthropic.id })
    }

    @MainActor @Test func theKeyFormHandedAnAnthropicKeyChecksItWithAnthropicsOwnList() async {
        let wire = SequencedKeyWire([401])
        let store = ProviderStore(inMemory: true)
        defer {
            for p in store.providers { try? store.setCredential("", forProviderID: p.id); store.removeProvider(p) }
        }
        let form = AddEditProviderModel(mode: .add, keyOverride: Self.ant, initialPreset: Provider.anthropic)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.loadInitialValues()
        #expect(form.apiKey == Self.ant)
        #expect(form.canSave, "no shipped default: the model comes from the list its key opens")
        #expect(await form.saveChecked() == false, "401 refuses the save")
        #expect(store.providers.isEmpty)
        let asked = wire.requests
        #expect(asked.count == 1)
        #expect(asked.first?.url?.host == "api.anthropic.com")
        #expect(asked.first?.url?.path == "/v1/models")
        #expect(asked.first?.value(forHTTPHeaderField: "x-api-key") == Self.ant)
        #expect(asked.first?.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessagesRequest.version)
        #expect(asked.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }
}

@MainActor
@Suite("add several keys checks and saves an Anthropic key with Anthropic only")
struct AnthropicAddKeysTests {

    private func model(_ wire: HostKeyWire) -> (AddKeysModel, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        let model = AddKeysModel(http: wire)
        model.providerStore = store
        return (model, store)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    @Test func anAnthropicKeyIsCheckedWithTheMessagesListAndSavedAsACustomServer() async throws {
        let wire = KeyedListWire { host, keyed in
            host == "api.anthropic.com" ? (keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}],"has_more":false}"#) : (401, "{}")) : (500, "")
        }
        let m = AddKeysModel(http: wire)
        let store = ProviderStore(inMemory: true)
        m.providerStore = store
        defer { cleanUp(store) }
        m.paste("ANTHROPIC_API_KEY=\(AnthropicKeyDetectionTests.ant)\n")
        #expect(wire.requests.isEmpty, "the paste guesses on the phone; nothing is sent until the check")
        #expect(m.rows.count == 1)
        #expect(m.rows.first?.service == nil, "no preset")
        #expect(m.rows.first?.placeName == "anthropic")
        await m.checkAll()
        let asked = wire.requests
        #expect(asked.count == 2, "the list with the key, then once without it")
        #expect(asked.allSatisfy { $0.url?.host == "api.anthropic.com" && $0.url?.path == "/v1/models" })
        #expect(asked.first?.value(forHTTPHeaderField: "x-api-key") == AnthropicKeyDetectionTests.ant)
        #expect(asked.first?.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessagesRequest.version)
        #expect(asked.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil }, "never Bearer")
        #expect(asked.last?.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(m.rows.first?.check == .works)
        #expect(try m.save() == 1)
        #expect(store.credential(forEndpoint: Provider.anthropic.endpoint) == AnthropicKeyDetectionTests.ant)
        let saved = try #require(store.providers.first { $0.sameEndpoint(as: .anthropic) })
        #expect(saved.wireFormat == .anthropicMessages)
        #expect(saved.authHeaderName == "x-api-key")
    }

    @Test func aRejectedAnthropicKeyIsNeverSaved() async throws {
        let wire = HostKeyWire(["api.anthropic.com": (401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste(AnthropicKeyDetectionTests.ant)
        await m.checkAll()
        #expect(m.rows.first?.check == .rejected)
        #expect(try m.save() == 0)
        #expect(store.providers.isEmpty)
    }
}
