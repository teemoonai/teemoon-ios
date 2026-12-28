//
//  AnthropicMessagesProviderTests.swift
//  teemoonTests
//
//  : which setups speak the Messages wire, and what every trust surface says about them. The maintainer, 2026-12-12:
//  near.ai serves Claude over /v1/messages in "confidential non-TEE mode" — plain TLS, the Mac confirmed
//  `x-serving-provider: non-attested` (conformance/anthropic-wire-via-nearai-nontee). Over this wire nothing is sealed or
//  attested, near.ai included, so no surface may say end-to-end encrypted or show its tier tags.
//  Also the key's save check and the model list from /v1/models (no compiled catalogue).
//

import Foundation
import Testing
@testable import teemoon

private func setup(_ endpoint: String, model: String = "claude-opus-5-5") -> Provider {
    Provider(name: "setup", endpoint: endpoint, model: model)
}

/// An id near.ai has not tiered yet: on the chat wire that alone attests (unknown is held to the attested path).
private let untieredNearAIModel = "zai-org/teemoon-untiered-test-model"

@Suite("Anthropic Messages provider")
struct AnthropicMessagesProviderTests {

    // MARK: which wire

    @Test(arguments: [
        ("https://api.anthropic.com/v1/messages", "https://api.anthropic.com/v1"),
        ("https://api.anthropic.com/v1", "https://api.anthropic.com/v1"),
        ("https://api.anthropic.com", "https://api.anthropic.com/v1"),
        ("https://cloud-api.near.ai/v1/messages", "https://cloud-api.near.ai/v1"),
        ("https://cloud-api.near.ai/v1/messages/", "https://cloud-api.near.ai/v1"),
        ("https://openrouter.ai/api/v1/messages", "https://openrouter.ai/api/v1"),
    ])
    func messagesEndpoints(endpoint: String, base: String) {
        let p = setup(endpoint)
        #expect(p.wireFormat == .anthropicMessages, "\(endpoint)")
        #expect(p.openAIBaseURL?.absoluteString == base, "\(endpoint)")
    }

    @Test(arguments: ["https://cloud-api.near.ai/v1", "https://cloud-api.near.ai/v1/chat/completions",
                      "https://openrouter.ai/api/v1", "https://api.fireworks.ai/inference/v1/chat/completions",
                      "http://100.100.1.2:11434/v1",
                      // A path ending /chat/completions wins even on Anthropic's host (the maintainer, 2026-12-22).
                      "https://api.anthropic.com/v1/chat/completions"])
    func everyOtherSetupStaysOpenAICompatible(endpoint: String) {
        #expect(setup(endpoint).wireFormat == .openAIChat)
    }

    // MARK: trust: plain TLS, near.ai included

    @Test func nearAIsMessagesWireIsNeverAttestedOrEncrypted() {
        let chat = setup("https://cloud-api.near.ai/v1", model: untieredNearAIModel)
        let messages = setup("https://cloud-api.near.ai/v1/messages", model: untieredNearAIModel)
        #expect(chat.capabilities.contains(.attestation), "control: the same model on the chat wire attests")
        #expect(!messages.capabilities.contains(.attestation))
        #expect(!messages.capabilities.contains(.endToEndEncryption))
        #expect(!messages.claimsEndToEndEncryption)
        #expect(messages.isNearAI, "still near.ai: its incident and exposure notices still apply")
        let claude = setup("https://cloud-api.near.ai/v1/messages", model: "anthropic/claude-haiku-5-5")
        #expect(!claude.capabilities.contains(.attestation) && !claude.claimsEndToEndEncryption)
    }

    @Test func anthropicsOwnHostClaimsNothing() {
        let p = setup("https://api.anthropic.com/v1/messages")
        #expect(p.capabilities.intersection([.attestation, .endToEndEncryption]).isEmpty)
        #expect(!p.claimsEndToEndEncryption)
    }

    /// The Where row, the chip caption and the model browser: the words that carry the claim.
    @Test func everyTrustSurfaceSaysNotEndToEndEncrypted() {
        let nearai = setup("https://cloud-api.near.ai/v1/messages", model: untieredNearAIModel)
        #expect(WhereProviderPresentation.placeCaption(for: nearai).hasSuffix("· not end-to-end encrypted"))
        #expect(!WhereProviderPresentation.placeCaption(for: nearai).contains("· end-to-end encrypted"))
        #expect(!WhereProviderPresentation.showsConfidentialityTags(for: nearai), "near.ai's per-model tiers don't apply here")
        #expect(WhereProviderPresentation.showsConfidentialityTags(for: setup("https://cloud-api.near.ai/v1", model: untieredNearAIModel)))

        let anthropic = setup("https://api.anthropic.com/v1/messages")
        let policy = WhereGetPolicy(filter: nil, providers: [anthropic], networkSatisfied: true, home: [:],
                                    credentialFor: { _ in "" }, credentialForEndpoint: { _ in "" })
        #expect(policy.readyCaption(for: anthropic)?.hasSuffix("· not end-to-end encrypted") == true)
        #expect(policy.readyCaption(for: nearai)?.contains("· end-to-end encrypted") == false)
    }

    /// A saved near.ai row says "end-to-end encrypted" for an own-fleet model; read over this wire it says nothing.
    @Test func aSavedRowsTierNoteIsDroppedOverThisWire() {
        let row = KnownModel(id: "zai-org/GLM-5", displayName: "GLM 5", vendor: "zai", price: "",
                             confidentialityNote: NearAIModelCatalog.Confidentiality.teeOwn.label)
        let messages = setup("https://cloud-api.near.ai/v1/messages")
        let chat = setup("https://cloud-api.near.ai/v1")
        #expect(LiveCatalogStore.asServed([row], by: messages).first?.confidentialityNote == nil)
        #expect(LiveCatalogStore.asServed([row], by: chat).first?.confidentialityNote == "end-to-end encrypted")
    }

    @Test func noEffortControlIsOfferedForABodyThatCannotCarryIt() {
        let nearai = setup("https://cloud-api.near.ai/v1/messages", model: "anthropic/claude-haiku-5-5")
        #expect(ReasoningControl.resolve(provider: nearai, serverKind: nil, modelParameters: nil) == ReasoningControl.none)
        #expect(ReasoningControl.resolve(provider: setup("https://cloud-api.near.ai/v1", model: "x"), serverKind: nil,
                                         modelParameters: nil) != ReasoningControl.none, "control")
    }

    // MARK: the key's save check

    @Test func aMessagesKeyIsCheckedAgainstAnthropicsOwnList() throws {
        let request = try #require(SaveKeyProbe.request(host: "api.anthropic.com", base: URL(string: "https://api.anthropic.com/v1")!,
                                                        model: "claude-opus-5-5", key: " sk-ant-x ", authHeaderName: nil))
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-x")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessagesRequest.version)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil, "the key goes to Anthropic only, as x-api-key")
        let invalid = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        #expect(SaveKeyProbe.verdict(status: 401, body: invalid) == .rejected)
        #expect(SaveKeyProbe.verdict(status: 200, body: Data("{\"data\":[]}".utf8)) == .accepted)
        #expect(SaveKeyProbe.verdict(status: 529, body: Data()) == .unchecked)
    }

    @MainActor @Test func aMessagesKeyRejectedOnSaveIsNotStored() async {
        let wire = KeyCheckWire(.status(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#))
        let store = ProviderStore(inMemory: true)
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.scheme = .https
        form.endpointHost = "api.anthropic.com/v1/messages"
        form.model = "claude-opus-5-5"
        form.name = "anthropic"
        form.apiKey = "sk-ant-bad"
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty)
        #expect(wire.requests.count == 1, "one request, to the provider being saved")
        #expect(wire.requests.first?.url?.host == "api.anthropic.com")
        #expect(wire.requests.first?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-bad")
    }

    /// The saved endpoint is the only record of the wire: it keeps /messages, and the probe lists /v1/models.
    @MainActor @Test(arguments: [("cloud-api.near.ai/v1/messages", "https://cloud-api.near.ai/v1/messages", "https://cloud-api.near.ai/v1"),
                                 ("api.anthropic.com", "https://api.anthropic.com/v1/messages", "https://api.anthropic.com/v1"),
                                 ("api.fireworks.ai/inference/v1", "https://api.fireworks.ai/inference/v1/chat/completions",
                                  "https://api.fireworks.ai/inference/v1")])
    func theFormSavesTheWiresOwnPath(typed: String, saved: String, probed: String) {
        let form = AddEditProviderModel(mode: .add)
        form.scheme = .https
        form.endpointHost = typed
        #expect(form.savedEndpoint == saved)
        #expect(form.probeBaseURL?.absoluteString == probed)
    }

    // MARK: models from /v1/models

    @Test func modelsComeFromTheLivePagedList() async throws {
        let page1 = #"""
        {"data":[{"type":"model","id":"claude-opus-5-5","display_name":"Claude Opus 5.5","created_at":"2026-10-01T00:00:00Z",
          "max_input_tokens":1000000,"max_tokens":128000,
          "capabilities":{"image_input":{"supported":true},"thinking":{"supported":true,"types":{"adaptive":{"supported":true}}}}},
         {"type":"model","id":"claude-old-1","display_name":"Old","lifecycle":"retired"}],
         "has_more":true,"first_id":"claude-opus-5-5","last_id":"claude-old-1"}
        """#
        let page2 = #"""
        {"data":[{"type":"model","id":"claude-haiku-4-5","display_name":"Claude Haiku 4.5","max_input_tokens":200000,
          "capabilities":{"image_input":{"supported":false},"thinking":{"supported":true,"types":{"adaptive":{"supported":false}}}},
          "lifecycle":{"status":"deprecated"}}],
         "has_more":false,"first_id":"claude-haiku-4-5","last_id":"claude-haiku-4-5"}
        """#
        MessagesWire.reset([.init(contentType: "application/json", body: page1), .init(contentType: "application/json", body: page2)])
        let result = await AnthropicAdapter.listModels(baseURL: URL(string: "https://api.anthropic.com/v1")!, apiKey: "sk-ant",
                                                       session: MessagesWire.session())
        guard case .connected(let models) = result else { Issue.record("\(result)"); return }
        #expect(models.map(\.id) == ["claude-opus-5-5", "claude-haiku-4-5"], "a retired model is never offered")
        #expect(models[0].displayName == "Claude Opus 5.5")
        #expect(models[0].capabilities == [.tools, .vision, .thinking])
        #expect(models[0].maxOutputTokens == 128_000)
        #expect(!models[0].contextWindow.isEmpty)
        #expect(models[1].capabilities == [.tools], "no adaptive support: thinking is omitted for it")
        let sent = MessagesWire.sent.value
        #expect(sent.map { $0.request.url?.absoluteString } == ["https://api.anthropic.com/v1/models?limit=1000",
                                                               "https://api.anthropic.com/v1/models?limit=1000&after_id=claude-old-1"])
        #expect(sent.allSatisfy { $0.request.value(forHTTPHeaderField: "x-api-key") == "sk-ant"
                                  && $0.request.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessagesRequest.version
                                  && $0.request.value(forHTTPHeaderField: "Authorization") == nil })
    }

    @Test func anthropicsHostListsThroughItsOwnAdapter() {
        #expect(EndpointModelCatalog.Source.resolve(host: "api.anthropic.com") == .anthropic)
        #expect(EndpointModelCatalog.Source.resolve(host: "cloud-api.near.ai") == .nearAI, "near.ai's Messages setup lists via near.ai")
        // protects: the near.ai key goes only to a verified gateway. Security review, 2026-12-23: an address typed with the
        // host's trailing dot was some other server's, and its key went out plain, unverified and unsealed.
        for host in ["cloud-api.near.ai.", "CLOUD-API.NEAR.AI.", "near.ai."] { #expect(Provider.isNearAIHost(host), "\(host)") }
        for host in ["evilnear.ai", "near.ai.evil.com", "near.ai.evil.com."] { #expect(!Provider.isNearAIHost(host), "\(host)") }
        #expect(!LiveCatalogStore.listIsPublic(.anthropic), "one account's list: stored under that key only")
    }
}
