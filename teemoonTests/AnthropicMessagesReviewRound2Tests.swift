//
//  AnthropicMessagesReviewRound2Tests.swift
//  teemoonTests
//
//   security review, round 2 (2026-12-18). The seal rule is keyed by model (D1): any near.ai setup about to send
//  plain asks for a model in the sealed record, whichever setup sealed it. Deleting one setup never wipes another's
//  record (D2). near.ai's Messages key check is a free POST /v1/messages (D3). The ask names the route when the route
//  is the cause (D4). Keyed requests never redirect on a pinned near.ai session. The maintainer's calls,
//  2026-12-18.
//

import Foundation
import Testing
@testable import teemoon

private let nearAIChat = "https://cloud-api.near.ai/v1/chat/completions"
private let nearAIMessagesEndpoint = "https://cloud-api.near.ai/v1/messages"

@MainActor
@Suite("Anthropic Messages: the review's round-2 findings")
struct AnthropicMessagesReviewRound2Tests {

    /// One id per test: the tier cache is process-wide and the suites run in parallel.
    private static func freshModel() -> String { "z-ai/round2-\(UUID().uuidString.prefix(8).lowercased())" }

    private static func store(_ sealed: SealedModels) -> ProviderStore {
        let store = ProviderStore(inMemory: true)
        store.sealedModels = sealed
        return store
    }

    private static func session(_ store: ProviderStore, _ sealed: SealedModels) -> ConfidentialSession {
        let session = ConfidentialSession(providers: store, sealedModels: sealed)
        session.attestationTask?.cancel()
        return session
    }

    // MARK: 1. a route change keeps the ask for every sealed model, not only the one held at the move

    @Test func aSetupMovedOntoMessagesAsksForEveryModelItSealed() throws {
        let m = Self.freshModel(), n = Self.freshModel()
        NearAIModelCatalog.recordTiers([m: .teeOwn, n: .teeOwn])
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        var setup = Provider(name: "near.ai", endpoint: nearAIChat, model: m)
        setup.equippedModels = [m, n]
        store.addProvider(setup)
        store.currentProviderID = setup.id.uuidString
        sealed.arm(m)   // both sent sealed on the chat wire
        sealed.arm(n)

        setup.endpoint = nearAIMessagesEndpoint   // moved onto /v1/messages holding M
        store.updateProvider(setup)
        let moved = try #require(store.providers.first { $0.id == setup.id })
        #expect(moved.wireFormat == .anthropicMessages && moved.model == m)
        #expect(TierDowngrade.owed(provider: moved, sealed: sealed.read), "M, held at the move, asks")

        store.activate(modelID: n, on: moved)
        let picked = try #require(store.providers.first { $0.id == setup.id })
        #expect(picked.model == n)
        #expect(TierDowngrade.owed(provider: picked, sealed: sealed.read),
                "N was sealed too: picking it after the move asks, though the move armed nothing for it")
        let ask = try #require(Self.session(store, sealed).e2eeAskTierDowngrade)
        #expect(ask.title == TierDowngrade.routeTitle)
    }

    // MARK: 2 (D2). deleting one setup never wipes another's seal record

    @Test func deletingOneNearAISetupKeepsTheOthersRecord() {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let chat = Provider(name: "near.ai", endpoint: nearAIChat, model: m)
        let messages = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        store.addProvider(chat)
        store.addProvider(messages)
        sealed.arm(m)
        sealed.arm(TierDowngrade.setupMark(for: messages))   // a 1.2.2 dev build's per-setup mark

        store.removeProvider(messages)
        #expect(sealed.ids == [m], "only the deleted setup's own mark goes; the model it never owned stays")
        NearAIModelCatalog.recordTiers([m: .teeThirdParty])
        #expect(TierDowngrade.owed(provider: chat, sealed: sealed.read), "the chat setup still asks before going plain")

        store.removeProvider(chat)
        #expect(sealed.ids.isEmpty, "the last near.ai setup takes the record with it")
    }

    /// Stricter than "the last sealable setup": under D1 a Messages setup reads the record too, so it keeps it.
    @Test func deletingTheChatSetupKeepsTheRecordForARemainingMessagesSetup() {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let chat = Provider(name: "near.ai", endpoint: nearAIChat, model: m)
        let messages = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        store.addProvider(chat)
        store.addProvider(messages)
        sealed.arm(m)
        store.removeProvider(chat)
        #expect(sealed.ids == [m])
        #expect(TierDowngrade.owed(provider: messages, sealed: sealed.read), "never plain to M without asking")
    }

    @Test func deletingAnotherProviderLeavesTheRecordAlone() {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let fireworks = Provider(name: "fw", endpoint: "https://api.fireworks.ai/inference/v1/chat/completions", model: "x")
        store.addProvider(Provider(name: "near.ai", endpoint: nearAIChat, model: m))
        store.addProvider(fireworks)
        sealed.arm(m)
        store.removeProvider(fireworks)
        #expect(sealed.ids == [m])
    }

    // MARK: 4. a merge of two records keeps the survivor's marks right

    @Test func aMergeMovesTheLosersMarksOntoTheKeptRecord() throws {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let loser = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        var kept = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        kept.id = UUID()
        store.providers.append(loser)
        store.providers.append(kept)
        store.currentProviderID = kept.id.uuidString   // the selected record survives
        sealed.arm(TierDowngrade.setupMark(for: loser))

        store.mergeDuplicateEndpointsForTesting()

        let survivor = try #require(store.providers.first { $0.id == kept.id })
        #expect(store.providers.filter { $0.isNearAI }.count == 1)
        #expect(sealed.ids == [TierDowngrade.setupMark(for: survivor)], "the loser's mark moved, none left orphaned")
        #expect(TierDowngrade.owed(provider: survivor, sealed: sealed.read))
        let session = Self.session(store, sealed)
        session.rememberConfirmation(pending: false, answering: .tierDowngrade)
        #expect(!TierDowngrade.owed(provider: survivor, sealed: sealed.read), "\"send without encryption\" answers the kept record's ask")
        #expect(sealed.ids == [TierDowngrade.setupMark(for: survivor), TierDowngrade.acceptedMark(for: survivor)])
    }

    @Test func aMergeMovesTheLosersAnswerOntoTheKeptRecord() throws {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let loser = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        var kept = loser
        kept.id = UUID()
        store.providers.append(loser)
        store.providers.append(kept)
        store.currentProviderID = kept.id.uuidString
        sealed.arm(m)
        TierDowngrade.accept(loser, sealed: sealed)   // the loser answered the route ask
        store.mergeDuplicateEndpointsForTesting()
        let survivor = try #require(store.providers.first { $0.id == kept.id })
        #expect(sealed.ids == [m, TierDowngrade.acceptedMark(for: survivor)])
        #expect(!TierDowngrade.owed(provider: survivor, sealed: sealed.read), "the answer survives the merge")
    }

    @Test func aMergeWithOnlyTheModelInTheRecordStillAsks() throws {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let loser = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        var kept = loser
        kept.id = UUID()
        store.providers.append(loser)
        store.providers.append(kept)
        store.currentProviderID = loser.id.uuidString   // the loser is selected: it survives under its own id
        sealed.arm(m)
        store.mergeDuplicateEndpointsForTesting()
        let survivor = try #require(store.providers.first { $0.isNearAI })
        #expect(sealed.ids == [m])
        #expect(TierDowngrade.owed(provider: survivor, sealed: sealed.read))
    }

    /// A demotion's answer (chat wire) removes the id and every setup's legacy mark for it (rule 3).
    @Test func answeringADemotionClearsEverySetupsMarkForThatModel() {
        let m = Self.freshModel(), other = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let chat = Provider(name: "near.ai", endpoint: nearAIChat, model: m)
        let a = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        let b = Provider(name: "near.ai claude 2", endpoint: "https://glm-5-3-flash.completions.near.ai/v1/messages", model: m)
        sealed.arm(m)
        sealed.arm(TierDowngrade.setupMark(for: a))
        sealed.arm(TierDowngrade.setupMark(for: b))
        sealed.arm(other)
        TierDowngrade.accept(chat, sealed: sealed)
        #expect(sealed.ids == [other], "answered for the model: no setup's stale mark asks again")
        #expect(!TierDowngrade.owed(provider: b, sealed: sealed.read))
    }

    // MARK: R1 (the maintainer's call, 2026-12-18): a route answer is that setup's own; the model stays armed

    @Test func aRouteAnswerOnOneSetupLeavesTheChatSetupArmed() throws {
        let m = Self.freshModel()
        NearAIModelCatalog.recordTiers([m: .teeOwn])
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let a = Provider(name: "near.ai", endpoint: nearAIChat, model: m)
        let b = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        store.addProvider(a)
        store.addProvider(b)
        sealed.arm(m)   // A sent M sealed
        store.currentProviderID = b.id.uuidString
        let session = Self.session(store, sealed)
        #expect(session.e2eeAskTierDowngrade != nil, "precondition: B's route ask")
        session.rememberConfirmation(pending: false, answering: .tierDowngrade)
        #expect(!TierDowngrade.owed(provider: b, sealed: sealed.read), "B answered: not asked again")
        #expect(sealed.ids.contains(m), "M stays armed")

        NearAIModelCatalog.recordTiers([m: .teeThirdParty])   // near.ai demotes M
        #expect(TierDowngrade.owed(provider: a, sealed: sealed.read), "A still asks before going plain")

        sealed.arm(m)   // A seals M again (alternating the two setups)
        #expect(!TierDowngrade.owed(provider: b, sealed: sealed.read), "B is not asked again")

        store.removeProvider(b)
        #expect(sealed.ids == [m], "B's answer goes with B")
    }

    @Test func anUnreadableRecordClaimsNoEarlierSealedSend() throws {
        let m = Self.freshModel()
        let url = FileManager.default.temporaryDirectory.appending(path: "sealed-\(UUID().uuidString)/nearai-sealed-models.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let sealed = SealedModels(defaults: TierDowngradeTests.defaults(), file: ProtectedFile(url: url))
        #expect(sealed.read == .unreadable, "precondition")
        let store = Self.store(sealed)
        let b = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        store.addProvider(b)
        store.currentProviderID = b.id.uuidString
        let ask = try #require(Self.session(store, sealed).e2eeAskTierDowngrade, "unreadable: ask, never plain")
        #expect(ask.message == TierDowngrade.routeMessage)
        #expect(!ask.message.contains("earlier messages"))
    }

    // MARK: 4 (D4). the ask's words name the route when the route is the cause

    @Test func theRouteAskSaysTheRouteNotAnEnclaveMove() throws {
        let m = Self.freshModel()
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let messages = Provider(name: "near.ai claude", endpoint: nearAIMessagesEndpoint, model: m)
        store.addProvider(messages)
        store.currentProviderID = messages.id.uuidString
        sealed.arm(m)
        let ask = try #require(Self.session(store, sealed).e2eeAskTierDowngrade)
        let name = ModelCatalog.compactName(forID: m)
        #expect(ask.title == "send without end-to-end encryption?")
        #expect(ask.message == "this setup uses near.ai's Messages API, which isn't end-to-end encrypted. near.ai can read this message. earlier messages to \(name) were end-to-end encrypted.")
        #expect(ask.choices == [.sendAnyway, .dontSend] && ask.kind == .tierDowngrade, "buttons as the existing ask")
        #expect(!ask.message.contains("enclaves"))
    }

    @Test func aChatWireDemotionKeepsTheApprovedWords() throws {
        let m = Self.freshModel()
        NearAIModelCatalog.recordTiers([m: .teeThirdParty])
        let sealed = TierDowngradeTests.sealedModels()
        let store = Self.store(sealed)
        let chat = Provider(name: "near.ai", endpoint: nearAIChat, model: m)
        store.addProvider(chat)
        store.currentProviderID = chat.id.uuidString
        sealed.arm(m)
        let ask = try #require(Self.session(store, sealed).e2eeAskTierDowngrade)
        #expect(ask.title == TierDowngrade.title(model: ModelCatalog.compactName(forID: m)))
        #expect(ask.message == TierDowngrade.message(model: ModelCatalog.compactName(forID: m)))
    }

    // MARK: 5 (D3). near.ai's save check on a Messages setup

    @Test func nearAIsMessagesKeyCheckIsAFreePostToMessages() throws {
        let request = try #require(SaveKeyProbe.request(host: "cloud-api.near.ai", base: URL(string: "https://cloud-api.near.ai/v1")!,
                                                        model: "anthropic/claude-haiku-5-5", key: " sk-near ", authHeaderName: nil,
                                                        wire: .anthropicMessages))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://cloud-api.near.ai/v1/messages")
        #expect(request.httpBody == Data("{}".utf8), "no model, no messages: nothing is billed")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-near")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(SaveKeyProbe.isNearMessagesProbe(request))
        let chat = try #require(SaveKeyProbe.request(host: "cloud-api.near.ai", base: URL(string: "https://cloud-api.near.ai/v1")!,
                                                     model: "z-ai/glm-5.3-flash", key: "k", authHeaderName: nil))
        #expect(chat.url?.path == "/v1/attestation/report", "control: the chat wire keeps the attestation-report check")
        #expect(!SaveKeyProbe.isNearMessagesProbe(chat))
    }

    @Test(arguments: [(401, SaveKeyProbe.Verdict.rejected), (403, .rejected), (400, .accepted), (500, .unchecked),
                      (503, .unchecked), (200, .unchecked), (402, .unchecked), (429, .unchecked)])
    func nearAIsMessagesKeyCheckReadsOnlyAuthStatuses(status: Int, verdict: SaveKeyProbe.Verdict) async throws {
        let request = try #require(SaveKeyProbe.request(host: "cloud-api.near.ai", base: URL(string: "https://cloud-api.near.ai/v1")!,
                                                        model: "m", key: "k", authHeaderName: nil, wire: .anthropicMessages))
        let wire = KeyCheckWire(.status(status, #"{"error":{"type":"invalid_request_error","message":"missing field model"}}"#))
        #expect(await SaveKeyProbe.check(request, http: wire) == verdict, "\(status)")
    }

    @Test func nearAIsMessagesKeyCheckOfflineIsUnchecked() async throws {
        let request = try #require(SaveKeyProbe.request(host: "cloud-api.near.ai", base: URL(string: "https://cloud-api.near.ai/v1")!,
                                                        model: "m", key: "k", authHeaderName: nil, wire: .anthropicMessages))
        #expect(await SaveKeyProbe.check(request, http: KeyCheckWire(.offline)) == .unchecked)
    }

    @Test func aFourHundredStaysUncheckedOffNearAIsMessagesProbe() {
        #expect(SaveKeyProbe.verdict(status: 400, body: Data(#"{"error":"missing field model"}"#.utf8)) == .unchecked,
                "control: only the near.ai Messages probe reads 400 as past auth")
    }

    @Test func theFormSendsNearAIsMessagesProbe() async {
        let wire = KeyCheckWire(.status(400, #"{"error":"missing field model"}"#))
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = ProviderStore(inMemory: true)
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.scheme = .https
        form.endpointHost = "cloud-api.near.ai/v1/messages"
        form.model = "anthropic/claude-haiku-5-5"
        form.name = "near.ai claude"
        form.apiKey = "sk-near"
        _ = await form.saveChecked()
        let sent = wire.requests.first
        #expect(sent?.httpMethod == "POST")
        #expect(sent?.url?.absoluteString == "https://cloud-api.near.ai/v1/messages")
        #expect(sent?.value(forHTTPHeaderField: "x-api-key") == "sk-near")
        #expect(wire.requests.count == 1)
    }

    // MARK: 6. a keyed request on a pinned near.ai session, or to near.ai, never redirects

    @Test func aKeyedRequestNeverRedirectsOnAPinnedSessionOrNearAI() {
        func follows(_ a: String, _ b: String) -> Bool {
            KeyedRedirectGuard.follows(from: URL(string: a), to: URL(string: b))
        }
        #expect(!follows(nearAIMessagesEndpoint, "https://cloud-api.near.ai/v2/messages"), "near.ai: never")
        #expect(!follows("https://glm-5-3-flash.completions.near.ai/v1/messages",
                         "https://glm-5-3-flash.completions.near.ai/v1/messages/"))
        #expect(follows("https://api.anthropic.com/v1/messages", "https://api.anthropic.com/v2/messages"),
                "control: an unpinned non-near.ai host keeps same-host redirects")
    }

    // MARK: 8. the allowlist's residue, beyond the kit's one-violation vectors

    @Test func theRoleIsCheckedOnceAndBlocksAreTyped() {
        func codes(_ body: [String: Any]) -> [String] { AnthropicMessagesRequest.bodyViolations(body).map(\.description) }
        func body(_ messages: Any, system: Any? = nil, tools: Any? = nil) -> [String: Any] {
            var b: [String: Any] = ["model": "m", "max_tokens": 16, "stream": true, "messages": messages]
            if let system { b["system"] = system }
            if let tools { b["tools"] = tools }
            return b
        }
        let two: [[String: Any]] = [["type": "text", "text": "a"], ["type": "text", "text": "b"]]
        #expect(codes(body([["role": "system", "content": two]] as [[String: Any]])) == ["role@messages.0"], "once, not per block")
        #expect(codes(body([["content": "q"]] as [[String: Any]])) == ["role@messages.0"], "no role at all")
        #expect(codes(body([["role": "user", "content": "q", "cache_control": ["type": "ephemeral"]] as [String: Any]]))
                == ["unknownField@messages.0"])
        #expect(codes(body([["role": "user", "content": "q"]], system: [["type": "text", "text": 7] as [String: Any]]))
                == ["fieldType@system.0"])
        #expect(codes(body([["role": "user", "content": "q"]],
                           system: [["type": "text", "text": "s", "cache_control": ["type": "ephemeral", "ttl": "5m"]] as [String: Any]]))
                == ["cacheControlShape@system.0.cache_control"])
        #expect(codes(body([["role": "user", "content": "q"]],
                           tools: [["name": "t", "input_schema": ["type": "object"], "cache_control": "ephemeral"] as [String: Any]]))
                == ["cacheControlShape@tools.0.cache_control"])
        let nested: [String: Any] = ["type": "tool_result", "tool_use_id": "t",
                                     "content": [["type": "text", "text": "r", "cache_control": [String: Any]()] as [String: Any]]]
        #expect(codes(body([["role": "user", "content": [nested]]] as [[String: Any]]))
                == ["cacheControlShape@messages.0.content.0.content.0.cache_control"])
        #expect(codes(body([["role": "assistant", "content": [["type": "thinking", "thinking": "t", "signature": 1] as [String: Any]]]]
                           as [[String: Any]])) == ["fieldType@messages.0.content.0"])
        #expect(codes(body([["role": "user", "content": [["type": "text", "text": "q", "cache_control": ["type": "ephemeral"]] as [String: Any]]]]
                           as [[String: Any]])).isEmpty, "control")
    }
}
