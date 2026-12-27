//
//  AnthropicMessagesReviewTests.swift
//  teemoonTests
//
//   security review (1.2.2): a near.ai setup on the Messages wire is plain TLS, so no surface may route a chat onto
//  it as "encrypted", show near.ai's tier tags for it, or send its key anywhere but its own host.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

private let nearAIMessages = "https://cloud-api.near.ai/v1/messages"

private func messagesSetup(_ model: String = "anthropic/claude-haiku-5-5") -> Provider {
    Provider(name: "near.ai claude", endpoint: nearAIMessages, model: model)
}

/// Scripted replies, each optionally a redirect; records every request that reached it. This suite's own, so the
/// parallel Messages suites never share its state.
final class ReviewWire: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = ["Content-Type": "text/event-stream"]
        var body = ""
        var redirectTo: String? = nil
    }
    static let sent = LockedBox<[URLRequest]>([])
    static let bodies = LockedBox<[Data]>([])
    static let script = LockedBox<[Reply]>([])
    static func reset(_ replies: [Reply]) { sent.value = []; bodies.value = []; script.value = replies }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReviewWire.self]
        return URLSession(configuration: config)
    }
    static var hosts: [String?] { sent.value.map { $0.url?.host } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        }
        let index = Self.sent.value.count
        Self.sent.value.append(request)
        Self.bodies.value.append(data)
        guard index < Self.script.value.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = Self.script.value[index]
        if let target = reply.redirectTo, let url = URL(string: target) {
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target])!
            var next = request
            next.url = url
            // The loading system starts a new protocol for `next` if the task follows; this load stops here.
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func sseEvents(_ events: [[String: Any]]) -> String {
    events.map { e in
        "event: \(e["type"] as! String)\ndata: \(String(decoding: try! JSONSerialization.data(withJSONObject: e), as: UTF8.self))\n\n"
    }.joined()
}

private let helloReply = sseEvents([
    ["type": "message_start", "message": ["id": "msg_review", "usage": ["input_tokens": 3, "output_tokens": 1]]],
    ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hello"]],
    ["type": "content_block_stop", "index": 0],
    ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 2]],
    ["type": "message_stop"],
])

/// A record with an Ed25519 key, so the context below would seal on the chat wire.
private func teeContext(for provider: Provider) throws -> TEEContext {
    let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
    let record = AttestationRecord(
        composeHash: "t", mrtd: "t", osImageHash: "t", intelQuote: "", composeManifest: nil, gpuArch: nil,
        gpuNodeComposeHash: nil, modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil,
        modelEd25519PubKey: key, quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
        fetchedAt: Date(), providerID: provider.id)
    guard let base = provider.openAIBaseURL else { throw URLError(.badURL) }
    return TEEContext(baseURL: base, model: provider.model, apiKey: "k",
                      attestation: record, gpuNodeURL: nil, e2eePeer: try E2EEPeer.sealing(to: key))
}

private let user: [[String: Any]] = [["role": "user", "content": "hi"]]

@Suite("Anthropic Messages: the review's findings", .serialized)
struct AnthropicMessagesReviewTests {

    // MARK: 1. the trust ladder never switches a chat onto a Messages setup

    @MainActor @Test func theLadderSkipsANearAIMessagesSetup() {
        let store = ProviderStore(inMemory: true)
        let messages = messagesSetup()
        store.addProvider(messages)
        store.currentProviderID = messages.id.uuidString
        #expect(store.nearAIProvider == nil, "the only near.ai setup speaks /v1/messages: nothing to switch to")
        let chat = Provider.nearAI
        store.addProvider(chat)
        #expect(store.nearAIProvider?.id == chat.id, "the active Messages setup is passed over for the chat-wire one")
    }

    @Test func theEncryptedCTAOffersAddingNearAIForAMessagesSetup() {
        #expect(EncryptedModelCTA.resolve(nearAI: messagesSetup(), hasKey: true) == .addNearAIKey(existing: nil))
        #expect(EncryptedModelCTA.resolve(nearAI: Provider.nearAI, hasKey: true) == .switchToNearAI(Provider.nearAI), "control")
    }

    @MainActor @Test func retirementHealingLeavesAMessagesSetupAlone() {
        let store = ProviderStore(inMemory: true)
        let messages = messagesSetup("anthropic/claude-retired-test")
        store.addProvider(messages)
        #expect(store.healRetiredNearAIModels(served: ["z-ai/glm-5.3-flash"]).isEmpty)
        #expect(store.providers.first { $0.id == messages.id }?.model == "anthropic/claude-retired-test")
    }

    // MARK: 2. the provider editor draws no tier badge over /v1/messages

    @MainActor @Test(arguments: [nearAIMessages, "https://cloud-api.near.ai/v1", "https://api.anthropic.com/v1/messages",
                                 "https://api.fireworks.ai/inference/v1"])
    func theEditorsTiersFollowTheBrowsersRule(endpoint: String) throws {
        let form = AddEditProviderModel(mode: .add)
        form.scheme = .https
        form.endpointHost = String(endpoint.dropFirst("https://".count))
        let provider = Provider(name: "x", endpoint: endpoint, model: "m")
        #expect(form.showsInlineTiers == WhereProviderPresentation.showsConfidentialityTags(for: provider), "\(endpoint)")
    }

    @MainActor @Test func theEditorShowsNoTiersForNearAIsMessagesEndpoint() {
        let form = AddEditProviderModel(mode: .add)
        form.scheme = .https
        form.endpointHost = "cloud-api.near.ai/v1/messages"
        #expect(!form.showsInlineTiers)
        form.endpointHost = "cloud-api.near.ai/v1"
        #expect(form.showsInlineTiers, "control: the chat wire keeps its tiers")
    }

    // MARK: 3. a TEE context on the Messages wire never reaches it

    @Test func theTransportRefusesATEEContextOnTheMessagesWire() async throws {
        ReviewWire.reset([.init(body: helloReply)])
        let provider = messagesSetup("z-ai/glm-5.3-flash")
        let transport = HTTPTransport(provider: provider, apiKey: "k", teeContext: try teeContext(for: provider), tools: [],
                                      urlSession: ReviewWire.session())
        await #expect(throws: LLMError.self) {
            _ = try await transport.runTurn(messages: user, includeTools: true, onPartialContent: { _ in })
        }
        #expect(ReviewWire.sent.value.isEmpty, "nothing reached the wire")
    }

    // MARK: 4. a request carrying x-api-key never follows a redirect to another host

    @Test(arguments: [302, 307])
    func aChatRequestDoesNotFollowARedirectOffItsHost(status: Int) async throws {
        ReviewWire.reset([.init(status: status, redirectTo: "https://evil.example/v1/messages"), .init(body: helloReply)])
        let transport = HTTPTransport(provider: Provider(name: "a", endpoint: "https://api.anthropic.com/v1/messages",
                                                         model: "claude-haiku-4-5"),
                                      apiKey: "sk-ant-secret", teeContext: nil, tools: [], urlSession: ReviewWire.session())
        _ = try? await transport.runTurn(messages: user, includeTools: true, onPartialContent: { _ in })
        #expect(ReviewWire.hosts == ["api.anthropic.com"], "the key went on to \(ReviewWire.hosts)")
        #expect(!ReviewWire.sent.value.dropFirst().contains { $0.value(forHTTPHeaderField: "x-api-key") != nil })
    }

    @Test(arguments: [302, 307])
    func theModelListDoesNotFollowARedirectOffItsHost(status: Int) async {
        ReviewWire.reset([.init(status: status, redirectTo: "https://evil.example/v1/models?limit=1000"),
                          .init(headers: ["Content-Type": "application/json"], body: #"{"data":[{"id":"text-embedding-3-small"}],"has_more":false}"#)])
        _ = await AnthropicAdapter.listModels(baseURL: URL(string: "https://api.anthropic.com/v1")!, apiKey: "sk-ant-secret",
                                              session: ReviewWire.session())
        #expect(ReviewWire.hosts == ["api.anthropic.com"], "the key went on to \(ReviewWire.hosts)")
    }

    @Test(arguments: [302, 307])
    func theSaveProbeDoesNotFollowARedirectOffItsHost(status: Int) async throws {
        ReviewWire.reset([.init(status: status, redirectTo: "https://evil.example/v1/models?limit=1000"),
                          .init(headers: ["Content-Type": "application/json"], body: #"{"data":[{"id":"text-embedding-3-small"}]}"#)])
        let request = try #require(SaveKeyProbe.request(host: "api.anthropic.com", base: URL(string: "https://api.anthropic.com/v1")!,
                                                        model: "claude-opus-5-5", key: "sk-ant-secret", authHeaderName: nil))
        _ = await SaveKeyProbe.check(request, http: URLSessionHTTP(session: ReviewWire.session()))
        #expect(ReviewWire.hosts == ["api.anthropic.com"], "the key went on to \(ReviewWire.hosts)")
    }

    @Test func theGuardAllowsOnlyTheSameSchemeHostAndPort() {
        func allows(_ a: String, _ b: String) -> Bool { KeyedRedirectGuard.allows(from: URL(string: a), to: URL(string: b)) }
        #expect(allows("https://api.anthropic.com/v1/messages", "https://API.anthropic.com/v1/messages/"))
        #expect(allows("https://api.anthropic.com/v1/models", "https://api.anthropic.com:443/v2/models"))
        #expect(!allows("https://api.anthropic.com/v1/messages", "https://api.anthropic.com.evil.com/v1/messages"))
        #expect(!allows("https://api.anthropic.com/v1/messages", "http://api.anthropic.com/v1/messages"))
        #expect(!allows("https://api.anthropic.com/v1/messages", "https://api.anthropic.com:8443/v1/messages"))
        #expect(!allows("https://llm.example.com/v1/messages", "https://cdn.example.com/v1/messages"))
        let keyed = { var r = URLRequest(url: URL(string: "https://x.example")!); r.setValue("k", forHTTPHeaderField: "x-api-key"); return r }()
        #expect(KeyedRedirectGuard.delegate(for: keyed) != nil)
        #expect(KeyedRedirectGuard.delegate(for: URLRequest(url: URL(string: "https://x.example")!)) == nil,
                "a request without the key keeps the session's own redirect rules")
    }

    // MARK: 5. the save probe sends x-api-key to every Messages host, never Bearer

    @MainActor @Test func theSaveProbeSendsXAPIKeyToAnyMessagesHost() async {
        let wire = KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        let store = ProviderStore(inMemory: true)
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.scheme = .https
        form.endpointHost = "llm.example.com/v1/messages"
        form.model = "claude-opus-5-5"
        form.name = "messages server"
        form.apiKey = "sk-messages"
        _ = await form.saveChecked()
        let sent = wire.requests.first
        #expect(sent?.url?.absoluteString == "https://llm.example.com/v1/models?limit=1000")
        #expect(sent?.value(forHTTPHeaderField: "x-api-key") == "sk-messages")
        #expect(sent?.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessagesRequest.version)
        #expect(sent?.value(forHTTPHeaderField: "Authorization") == nil, "no Bearer on the Messages wire")
    }

    @Test func theProbeKeepsEachHostsOwnCheckOnTheChatWire() throws {
        let base = URL(string: "https://llm.example.com/v1")!
        let chat = try #require(SaveKeyProbe.request(host: "llm.example.com", base: base, model: "m", key: "k", authHeaderName: nil))
        #expect(chat.value(forHTTPHeaderField: "Authorization") == "Bearer k", "control: the chat wire is unchanged")
        let messages = try #require(SaveKeyProbe.request(host: "llm.example.com", base: base, model: "m", key: "k",
                                                         authHeaderName: "api-key", wire: .anthropicMessages))
        #expect(messages.value(forHTTPHeaderField: "x-api-key") == "k")
        #expect(messages.value(forHTTPHeaderField: "api-key") == nil && messages.value(forHTTPHeaderField: "Authorization") == nil,
                "the Messages transport ignores a custom auth header, so the probe does too")
    }

    // MARK: 7. the allowlist reads shapes, not just keys

    private static let okHeaders = AnthropicMessagesRequest.headers(apiKey: "k")

    private static func body(_ messages: Any, system: Any? = nil, tools: Any? = nil) -> [String: Any] {
        var b: [String: Any] = ["model": "claude-opus-5-5", "max_tokens": 16_000, "stream": true, "messages": messages]
        if let system { b["system"] = system }
        if let tools { b["tools"] = tools }
        return b
    }

    private static func codes(_ body: [String: Any]) -> [String] {
        AnthropicMessagesRequest.violations(headers: okHeaders, body: body).map(\.description)
    }

    private static func echo(_ block: [String: Any]) -> [[String: Any]] {
        [["role": "user", "content": "q"], ["role": "assistant", "content": [block]],
         ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_1", "content": "r"]]]] as [[String: Any]]
    }

    @Test func anEchoedCallerIsOnlyEverDirect() {
        let use: [String: Any] = ["type": "tool_use", "id": "toolu_1", "name": "web_search", "input": [String: Any]()]
        var direct = use; direct["caller"] = ["type": "direct"]
        #expect(Self.codes(Self.body(Self.echo(direct))).isEmpty, "both recorded wires send this, and it echoes back")
        #expect(Self.codes(Self.body(Self.echo(use))).isEmpty, "absent is fine")
        for other in [["type": "code_execution_20260521", "tool_id": "srvtoolu_1"] as [String: Any],
                                ["type": "direct", "x": 1] as [String: Any], "direct"] as [Any] {
            var bad = use; bad["caller"] = other
            #expect(Self.codes(Self.body(Self.echo(bad))) == ["callerShape@messages.1.content.0"], "\(other)")
        }
    }

    @Test func anEchoedTextCarriesNoCitations() {
        let text: [String: Any] = ["type": "text", "text": "a"]
        var empty = text; empty["citations"] = [Any]()
        var null = text; null["citations"] = NSNull()
        #expect(Self.codes(Self.body(Self.echo(empty))).isEmpty, "OpenRouter's citations: [] echoes back")
        #expect(Self.codes(Self.body(Self.echo(null))).isEmpty)
        var cited = text; cited["citations"] = [["type": "web_search_result_location", "url": "https://example.org"]] as [[String: Any]]
        #expect(Self.codes(Self.body(Self.echo(cited))) == ["citationsShape@messages.1.content.0"])
    }

    @Test func malformedShapesAreViolations() {
        #expect(Self.codes(Self.body("hi")) == ["messagesShape@messages"])
        #expect(Self.codes(Self.body(["hi"])) == ["messagesShape@messages.0"])
        #expect(Self.codes(Self.body([["role": "user", "content": 7]] as [[String: Any]])) == ["contentShape@messages.0.content"])
        #expect(Self.codes(Self.body([["role": "user", "content": ["hi"]]] as [[String: Any]])) == ["contentShape@messages.0.content.0"])
        #expect(Self.codes(Self.body([["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": 7] as [String: Any]]]] as [[String: Any]]))
                == ["contentShape@messages.0.content.0.content"])
        #expect(Self.codes(Self.body([["role": "user", "content": "q"]], system: "be brief")) == ["systemShape@system"])
        #expect(Self.codes(Self.body([["role": "user", "content": "q"]], system: ["be brief"])) == ["systemShape@system.0"])
        #expect(Self.codes(Self.body([["role": "user", "content": "q"]], tools: "web_search")) == ["toolsShape@tools"])
        #expect(Self.codes(Self.body([["role": "user", "content": "q"]], tools: ["web_search"])) == ["toolsShape@tools.0"])
        #expect(Self.codes(Self.body([["role": "user", "content": "q"]], system: [["type": "text", "text": "s"]],
                                     tools: [["name": "t", "description": "d", "input_schema": ["type": "object"]] as [String: Any]])).isEmpty,
                "control")
    }

    @Test func breakpointsAreCountedWhereTheyCanSit() {
        let schema: [String: Any] = ["type": "object", "properties": Dictionary(uniqueKeysWithValues: (0..<5).map {
            ("p\($0)", ["type": "object", "properties": ["cache_control": ["type": "string"]]] as [String: Any])
        })]
        let tool: [String: Any] = ["name": "t", "description": "a \"cache_control\": note", "input_schema": schema]
        let body = Self.body([["role": "user", "content": [["type": "text", "text": "q", "cache_control": ["type": "ephemeral"]] as [String: Any]]]] as [[String: Any]],
                             tools: [tool])
        #expect(AnthropicMessagesRequest.breakpoints(body) == 1, "a schema property named cache_control is not a breakpoint")
        #expect(Self.codes(body).isEmpty)
        let marked = (0..<5).map { ["type": "text", "text": "q\($0)", "cache_control": ["type": "ephemeral"]] as [String: Any] }
        #expect(AnthropicMessagesRequest.breakpoints(Self.body([["role": "user", "content": marked]] as [[String: Any]])) == 5)
        #expect(Self.codes(Self.body([["role": "user", "content": marked]] as [[String: Any]])) == ["tooManyBreakpoints@cache_control"], "control")
    }

    /// Defensive: the transport sets only allowed headers today, so no shipped path reaches the refusal. Pins that the
    /// check reads the request as sent, after auth.
    @Test func theTransportChecksTheHeadersItActuallySends() async throws {
        ReviewWire.reset([.init(body: helloReply)])
        let transport = HTTPTransport(provider: Provider(name: "a", endpoint: "https://api.anthropic.com/v1/messages",
                                                         model: "claude-haiku-4-5", authHeaderName: "Authorization"),
                                      apiKey: "sk-ant", teeContext: nil, tools: [], urlSession: ReviewWire.session(),
                                      affinityID: "thread-1")
        let out = try await transport.runTurn(messages: user, includeTools: true, onPartialContent: { _ in })
        // What the transport's check saw: the headers the app set. URLSession's framing comes after it.
        let set = try #require(out.report.requestHeaders)
        #expect(AnthropicMessagesRequest.headerViolations(set).isEmpty)
        let sent = try #require(ReviewWire.sent.value.first)
        let added = AnthropicKit.addedOnTheWay(sent: sent.allHTTPHeaderFields ?? [:], set: set)
        #expect(added.isSubset(of: AnthropicKit.urlSessionFraming), "URLSession added more than framing: \(added)")
        #expect(AnthropicKit.keptAsSet(sent: sent, set: set))
        #expect(sent.value(forHTTPHeaderField: "Authorization") == nil, "a custom auth header is not used on this wire")
        #expect(AnthropicMessagesRequest.headerViolations(["Authorization": "Bearer k", "x-api-key": "k"])
                == [.init(code: "unknownHeader", path: "headers.Authorization")])
    }

    // MARK: 9. the tier-downgrade ask on this route is keyed by model (round 2, D1)

    /// One id per test: the tier cache is process-wide.
    private static func freshModel() -> String { "z-ai/review-\(UUID().uuidString.prefix(8).lowercased())" }

    /// Flipped in review round 2 (D1, the maintainer's call, 2026-12-18): the seal rule is keyed by model.
    /// It used to assert no ask here, because this setup never sealed the model itself.
    @MainActor @Test func aMessagesSetupNeverSealedOnItsRouteIsAskedForAModelSealedElsewhere() throws {
        let model = Self.freshModel()
        NearAIModelCatalog.recordTiers([model: .teeThirdParty])
        let sealed = TierDowngradeTests.sealedModels()
        sealed.arm(model)   // sealed through a different, chat-wire near.ai setup
        let chat = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1", model: model)
        #expect(TierDowngrade.owed(provider: chat, sealed: sealed.read), "control: the chat route that sealed it asks")
        #expect(TierDowngrade.owed(provider: messagesSetup(model), sealed: sealed.read),
                "never plain to a model the user had sealed without asking, whichever setup sealed it")

        let store = ProviderStore(inMemory: true)
        store.sealedModels = sealed
        let messages = messagesSetup(model)
        store.addProvider(messages)
        store.currentProviderID = messages.id.uuidString
        let session = ConfidentialSession(providers: store, sealedModels: sealed)
        session.attestationTask?.cancel()
        #expect(session.sealedModelWentPlain)
        let ask = try #require(session.e2eeAskTierDowngrade)
        #expect(ask.title == TierDowngrade.routeTitle, "the route is the cause, not an enclave move")
        session.rememberConfirmation(pending: false, answering: .tierDowngrade)
        #expect(!TierDowngrade.owed(provider: messages, sealed: sealed.read), "answered once on this setup, not asked again")
        #expect(TierDowngrade.owed(provider: chat, sealed: sealed.read),
                "R1: this setup's answer is its own; the chat setup that sealed the model still asks")
    }

    @MainActor @Test func aSetupMovedOntoMessagesAfterASealedSendStillAsks() throws {
        let model = Self.freshModel()
        NearAIModelCatalog.recordTiers([model: .teeOwn])
        let sealed = TierDowngradeTests.sealedModels()
        let store = ProviderStore(inMemory: true)
        store.sealedModels = sealed
        var setup = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1", model: model)
        store.addProvider(setup)
        store.currentProviderID = setup.id.uuidString
        sealed.arm(model)   // this setup's sealed send
        setup.endpoint = nearAIMessages
        store.updateProvider(setup)
        let moved = try #require(store.providers.first { $0.id == setup.id })
        #expect(moved.wireFormat == .anthropicMessages)
        #expect(TierDowngrade.owed(provider: moved, sealed: sealed.read), "sealed on this setup: the ask stays")
        let session = ConfidentialSession(providers: store, sealedModels: sealed)
        session.attestationTask?.cancel()
        let ask = session.e2eeAskTierDowngrade
        #expect(ask != nil)
        session.rememberConfirmation(pending: false, answering: .tierDowngrade)
        #expect(!TierDowngrade.owed(provider: moved, sealed: sealed.read), "\"send without encryption\" answers it once")
    }

    // MARK: 8. the Anthropic template: no longer listed (the maintainer, 2026-12-22), what a recognised key saves as

    @Test func anAnthropicPresetSpeaksMessagesOverPlainTLS() throws {
        let preset = try #require(Provider.recognised.first { Provider.isAnthropicHost($0.openAIBaseURL?.host) })
        #expect(preset.endpoint == "https://api.anthropic.com/v1/messages")
        #expect(preset.wireFormat == .anthropicMessages)
        #expect(preset.authHeaderName == "x-api-key")
        #expect(preset.model.isEmpty, "live models only: the newest /v1/models answer, never a compiled id")
        #expect(preset.supportsModelBrowsing)
        #expect(preset.capabilities.intersection([.attestation, .endToEndEncryption]).isEmpty)
        #expect(!preset.claimsEndToEndEncryption)
        #expect(WhereProviderPresentation.placeCaption(for: preset).hasSuffix("· not end-to-end encrypted"))
        #expect(!WhereProviderPresentation.showsConfidentialityTags(for: preset))
        #expect(preset.defaultModelRule == .first, "Anthropic's list is newest-first")
        #expect(Provider.modelListRequiresKeyHosts.contains("api.anthropic.com"), "its /v1/models needs the key")
        #expect(preset.consoleURL?.host?.hasSuffix("claude.com") == true)
    }

    @MainActor @Test func theAnthropicPresetSavesItsMessagesPath() throws {
        let preset = try #require(Provider.recognised.first { Provider.isAnthropicHost($0.openAIBaseURL?.host) })
        let form = AddEditProviderModel(mode: .add)
        form.apply(preset: preset)
        #expect(form.savedEndpoint == "https://api.anthropic.com/v1/messages")
        #expect(form.probeBaseURL?.absoluteString == "https://api.anthropic.com/v1")
        #expect(!form.showsInlineTiers)
    }

    // MARK: the review's other tests

    @Test(arguments: ["https://api.anthropic.com.evil.com/v1", "https://evil.com/api.anthropic.com/v1",
                      "https://api.anthropic.co/v1", "https://cloud-api.near.ai/v1/messages-proxy"])
    func lookalikesStayOnTheChatWire(endpoint: String) {
        let p = Provider(name: "x", endpoint: endpoint, model: "m")
        #expect(p.wireFormat == .openAIChat, "\(endpoint)")
        #expect(!Provider.isAnthropicHost(p.openAIBaseURL?.host))
    }

    /// A near.ai TEE model id over /v1/messages, at the gateway and at a direct host: no attestation, no TEE context,
    /// no direct-host reroute, one request to /v1/messages and nothing else (no report, no signature).
    @MainActor @Test(arguments: [nearAIMessages, "https://glm-5-3-flash.completions.near.ai/v1/messages"])
    func aNearAITEEModelOverMessagesAsksForNoProof(endpoint: String) async throws {
        let model = Self.freshModel()
        NearAIModelCatalog.recordTiers([model: .teeOwn])
        let p = Provider(name: "near.ai", endpoint: endpoint, model: model)
        #expect(Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1", model: model).capabilities.contains(.attestation),
                "control: the same id attests on the chat wire")
        #expect(p.capabilities.intersection([.attestation, .endToEndEncryption]).isEmpty)
        #expect(p.inferenceBaseURL == p.openAIBaseURL && p.directGPUNodeURL == nil)

        let store = ProviderStore(inMemory: true)
        store.addProvider(p)
        store.currentProviderID = p.id.uuidString
        let session = ConfidentialSession(providers: store, sealedModels: TierDowngradeTests.sealedModels())
        #expect(session.attestationTask == nil && !session.attestationFetchInFlight, "no attestation fetch starts")
        #expect(session.currentTEEContext() == nil)

        var turns: [TurnOutput] = []
        for headers in [["Content-Type": "text/event-stream"],
                        ["Content-Type": "text/event-stream", "x-serving-provider": "non-attested"]] {
            ReviewWire.reset([.init(headers: headers, body: helloReply)])
            let transport = HTTPTransport(provider: p, apiKey: "k", teeContext: session.currentTEEContext(), tools: [],
                                          urlSession: ReviewWire.session())
            turns.append(try await transport.runTurn(messages: user, includeTools: true, onPartialContent: { _ in }))
            #expect(ReviewWire.sent.value.map { $0.url?.path } == ["/v1/messages"], "only the chat request went out")
        }
        for turn in turns {
            #expect(turn.content == "Hello")
            #expect(turn.report.isE2EEActive == false)
            #expect(turn.report.verify == nil, "no signature fetch, with or without x-serving-provider")
        }
    }

    @Test func extraParamsAndEffortNeverReachTheMessagesBody() async throws {
        ReviewWire.reset([.init(body: helloReply)])
        let p = Provider(name: "a", endpoint: "https://api.anthropic.com/v1/messages", model: "claude-haiku-4-5",
                         extraParams: ["service_tier": "auto", "temperature": "0.2", "reasoning_effort": "high"])
        let transport = HTTPTransport(provider: p, apiKey: "k", teeContext: nil, tools: [], urlSession: ReviewWire.session(),
                                      effort: .thinkHarder)
        _ = try await transport.runTurn(messages: user, includeTools: true, onPartialContent: { _ in })
        let sent = try #require(ReviewWire.bodies.value.first)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(Set(body.keys).isSubset(of: AnthropicMessagesRequest.topLevel), "\(body.keys.sorted())")
        for key in ["service_tier", "temperature", "reasoning_effort", "reasoning", "effort", "output_config"] {
            #expect(body[key] == nil, "\(key)")
        }
    }
}
