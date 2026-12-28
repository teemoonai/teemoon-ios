//
//  KeyProvidersTests.swift
//  teemoonTests
//
//  Autodetect keys, broad (the maintainer's call, 2026-12-22): most providers' keys are recognised and their address
//  filled in, so the user only taps save. This decides where a key is sent, so what is pinned is mostly where it is
//  NOT: never a second host, never a region nobody picked, never a pasted address before the save tap, never a key
//  that can't chat. The table is conformance/keyproviders.json; no request leaves the process.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Autodetect keys — the provider table")
struct KeyProviderTableTests {

    struct Fixture: Decodable {
        struct Address: Decodable { let region: String?; let base: String }
        struct Prefix: Decodable { let prefix: String; let body: String; let source: String }
        struct Entry: Decodable {
            let label: String; let names: [String]; let spoken: [String]; let prefixes: [Prefix]; let addresses: [Address]; let source: String; let wire: String
            var onlyItsPrefixes: Bool?
        }
        struct Never: Decodable { let prefix: String; let label: String; let why: String; let body: String; let source: String }
        struct Spoken: Decodable { let service: String; let spoken: [String] }
        struct LeftOut: Decodable { let word: String }
        let kitVersion: String
        let openAIMarker: String
        let presetSpoken: [Spoken]
        let compatibleWords: [String]
        let spokenLeftOut: [LeftOut]
        let providers: [Entry]
        let never_a_chat_key: [Never]
    }

    static func fixture(file: String = #filePath) throws -> Fixture? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/keyproviders.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private static func body(_ word: String) -> KeyStart.Body? { ["any": .any, "alnum": .alnum, "alnum+digit": .alnumWithDigit][word] }

    @Test func theTableIsTheFixtures() throws {
        guard let f = try Self.fixture() else { return }
        #expect(f.kitVersion == "0.3.0" && KeyProviderTable.servers.count == 63)
        #expect(KeyProviderTable.openAIMarker == f.openAIMarker)
        #expect(KeyProviderTable.servers == f.providers.map { p in
            KeyServer(label: p.label, names: p.names, spoken: p.spoken, prefixes: p.prefixes.map { KeyStart($0.prefix, Self.body($0.body)!) },
                      addresses: p.addresses.map { .init(region: $0.region, base: $0.base) }, messages: p.wire == "anthropic",
                      onlyItsPrefixes: p.onlyItsPrefixes ?? false)
        })
        #expect(KeyProviderTable.neverChat.map(\.prefix) == f.never_a_chat_key.map { KeyStart($0.prefix, Self.body($0.body)!) })
        #expect(KeyProviderTable.neverChat.map(\.label) == f.never_a_chat_key.map(\.label))
        #expect(KeyProviderTable.neverChat.map { KeyPasteConformanceTests.word($0.why) } == f.never_a_chat_key.map(\.why))
        #expect(KeyProviderTable.presetSpoken.map(\.service.rawValue) == f.presetSpoken.map(\.service))
        #expect(KeyProviderTable.presetSpoken.map(\.spoken) == f.presetSpoken.map(\.spoken))
        #expect(KeyProviderTable.compatibleWords == f.compatibleWords)
        let spoken = f.providers.flatMap(\.spoken) + f.presetSpoken.flatMap(\.spoken)
        #expect(Set(spoken).count == spoken.count, "a name is one provider's")
        #expect(spoken.allSatisfy { $0 == $0.lowercased() && !$0.isEmpty })
        #expect(Set(spoken).isDisjoint(with: f.spokenLeftOut.map(\.word)))
        #expect(f.providers.allSatisfy { !$0.source.isEmpty && $0.prefixes.allSatisfy { !$0.source.isEmpty } })
    }

    /// protects: a key goes only to its own provider's address. The ones found wrong or missing on 2026-12-23, by name.
    @Test func theAddressesCorrectedOn20261223() throws {
        for (name, base) in [("PERPLEXITY_API_KEY", "https://api.perplexity.ai/v1"),
                             ("COHERE_API_KEY", "https://api.cohere.ai/compatibility/v1"),
                             ("CO_API_KEY", "https://api.cohere.ai/compatibility/v1"),
                             ("DEEPINFRA_API_KEY", "https://api.deepinfra.com/v1/openai")] {
            #expect(try #require(KeyServer.named(name), "\(name)").addresses.map(\.base) == [base], "\(name)")
        }
    }

    @Test func noNamePrefixLabelOrHostIsTwoProviders() {
        let servers = KeyProviderTable.servers
        let names = servers.flatMap(\.names) + KeyPaste.names.keys
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0 == $0.uppercased() })
        let prefixes = servers.flatMap(\.prefixes).map(\.prefix) + KeyProviderTable.neverChat.map(\.prefix.prefix) + KeyPrefix.table.map(\.prefix)
        #expect(Set(prefixes).count == prefixes.count)
        let hosts = servers.flatMap(\.addresses).map { PastedAddress.host(of: $0.base) } + KeyService.allCases.compactMap(\.host)
        #expect(Set(hosts).count == hosts.count - 1, "brave's two services share one host; nothing else does")
        let labels = servers.map(\.label) + KeyService.allCases.map(\.displayName)
        #expect(Set(labels).count == labels.count)
    }

    /// Several addresses end in /openai, /api/paas/v4 or nothing. The saved endpoint must give back exactly the base.
    @Test func everyAddressMakesTheRightModelsAndChatURLs() throws {
        for server in KeyProviderTable.servers {
            #expect((1...2).contains(server.addresses.count))
            for address in server.addresses {
                #expect(address.base.hasPrefix("https://") && !address.base.hasSuffix("/"))
                let place = server.destination(address).provider
                let base = try #require(place.openAIBaseURL)
                #expect(base.absoluteString == address.base, "\(server.label)")
                #expect(place.wireFormat == (server.messages ? .anthropicMessages : .openAIChat))
                #expect(place.name == server.label && place.model.isEmpty && place.requiresAPIKey)
                #expect(place.authHeaderName == (server.messages ? "x-api-key" : nil))
                // HTTPTransport.runTurn's own path for each wire.
                let chat = base.appendingPathComponent(server.messages ? AnthropicMessagesRequest.path : "chat/completions")
                #expect(chat.absoluteString == address.base + (server.messages ? "/messages" : "/chat/completions"))
                let check = try #require(SaveKeyProbe.request(host: base.host, base: base, model: "", key: "TESTkey", authHeaderName: place.authHeaderName,
                                                              wire: place.wireFormat))
                #expect(check.url?.absoluteString == address.base + (server.messages ? "/models?limit=1000" : "/models"))
                #expect(check.value(forHTTPHeaderField: "Authorization") == (server.messages ? nil : "Bearer TESTkey"))
                #expect(check.value(forHTTPHeaderField: "x-api-key") == (server.messages ? "TESTkey" : nil))
            }
        }
        #expect(KeyServer.named("DEEPSEEK_API_KEY")?.destination(.init(region: nil, base: "https://api.deepseek.com")).endpoint
                == "https://api.deepseek.com/chat/completions")
    }
}

/// Answers per host and per whether a key came along; records what was asked.
final class KeyedListWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [URLRequest] = []
    private let answer: @Sendable (_ host: String, _ keyed: Bool) -> (Int, String)
    init(_ answer: @escaping @Sendable (String, Bool) -> (Int, String)) { self.answer = answer }
    var requests: [URLRequest] { lock.withLock { asked } }
    static func keyed(_ r: URLRequest) -> Bool {
        r.value(forHTTPHeaderField: "Authorization") != nil || r.value(forHTTPHeaderField: "x-api-key") != nil
    }
    /// The hosts a key reached.
    var keyedHosts: [String] { requests.filter(Self.keyed).compactMap { $0.url?.host } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { asked.append(request) }
        let (status, body) = answer(request.url!.host!, Self.keyed(request))
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
@Suite("Autodetect keys — where a key beside the presets goes")
struct AddServerKeysTests {

    static let key = "TESTtest01abcdef0123456789"
    static let key2 = "TESTtest02abcdef0123456700"

    private func model(_ wire: any HTTPClient) -> (AddKeysModel, ProviderStore) {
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

    private static func gated() -> KeyedListWire { KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (401, "{}") } }

    @Test func aTableProviderIsCheckedAtItsOwnAddressAndSavedAsACustomServer() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        #expect(m.rows[0].title == "mistral" && m.rows[0].service == nil && m.rows[0].notice == nil)
        await m.checkAll()
        #expect(m.rows[0].check == .works)
        #expect(wire.keyedHosts == ["api.mistral.ai"], "the key goes once, to one host")
        #expect(try m.save() == 1)
        let saved = try #require(store.providers.first)
        #expect(saved.name == "mistral" && saved.endpoint == "https://api.mistral.ai/v1/chat/completions")
        #expect(store.credential(forEndpoint: saved.endpoint) == Self.key)
        #expect(m.replaceQuestion(m.rows[0]) == nil)
    }

    /// A list open to anyone says yes to any key: "key works" would be made up.
    @Test func anOpenModelListNeverSaysTheKeyWorks() async {
        let wire = KeyedListWire { _, _ in (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("HF_TOKEN=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .couldNotCheck)
        #expect(m.saveCount == 1)
        #expect(wire.requests.filter(KeyedListWire.keyed).compactMap(\.url?.absoluteString)
                == ["https://router.huggingface.co/v1/models", "https://router.huggingface.co/v1/chat/completions"],
                "the list, then where the messages go; nowhere else")
        #expect(Set(wire.requests.compactMap { $0.url?.host }) == ["router.huggingface.co"])
    }

    @Test func aRegionIsAskedAndTheKeyGoesOnlyToThePickedOne() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MINIMAX_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .waitingForAnswer && m.rows[0].title == "minimax")
        #expect(wire.requests.isEmpty && m.saveCount == 0)
        // Today's question row offers these two. Neither is this row's question.
        await m.answer(0, .service(.nearAI))
        await m.answer(0, .otherCompatible)
        await m.answer(0, .region(.init(region: "china", base: "https://proxy.example.com/v1")))
        #expect(wire.requests.isEmpty && m.rows[0].check == .waitingForAnswer)
        let china = try #require(KeyServer.named("MINIMAX_API_KEY")).addresses[1]
        await m.answer(0, .region(china))
        #expect(m.rows[0].check == .works)
        #expect(wire.keyedHosts == ["api.minimax.cn"])
        #expect(wire.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil }, "the Messages wire is never Bearer")
        #expect(try m.save() == 1)
        #expect(store.providers.first?.endpoint == "https://api.minimax.cn/anthropic/v1/messages")
    }

    @Test func aPastedAddressIsAskedOnlyOnTheSaveTap() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("OPENAI_API_KEY=\(Self.key)\nOPENAI_BASE_URL=https://proxy.example.com/v1\n")
        await m.checkAll()
        #expect(wire.requests.isEmpty, "the text chose this host, so nothing goes there yet")
        #expect(m.rows[0].notice == .pastedAddress(host: "proxy.example.com", waiting: true))
        #expect(m.canSave && m.saveCount == 1)
        #expect(await m.checkPasted())
        #expect(wire.keyedHosts == ["proxy.example.com"], "never api.openai.com")
        #expect(m.rows[0].check == .works && m.rows[0].notice == .pastedAddress(host: "proxy.example.com", waiting: false))
        #expect(try m.save() == 1)
        #expect(store.providers.first?.endpoint == "https://proxy.example.com/v1/chat/completions")
        #expect(await m.checkPasted(), "asked once")
        #expect(wire.keyedHosts.count == 1)
    }

    @Test func aPastedAddressThatRefusesTheKeyStopsTheSave() async throws {
        let (m, store) = model(KeyedListWire { _, _ in (401, "{}") })
        defer { cleanUp(store) }
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        #expect(await m.checkPasted() == false)
        #expect(m.rows[0].check == .rejected && m.saveCount == 0)
        #expect(try m.save() == 0)
    }

    @Test func aPastedHostNeverSendsTheKeyToAPresetsOwnHost() async {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        // The save check of any *.openrouter.ai address is openrouter.ai's own key endpoint: another host.
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://eu.openrouter.ai/api/v1\n")
        #expect(await m.checkPasted())
        #expect(wire.requests.isEmpty && m.rows[0].check == .couldNotCheck)
    }

    /// "DeepSeek 密钥：sk-…": the words only offer an answer. Nothing goes anywhere before the user says yes.
    @Test func aHintIsOfferedFirstAndSendsNothingUntilConfirmed() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("DeepSeek 密钥：sk-\(Self.key)。\n")
        await m.checkAll()
        #expect(await m.checkPasted())
        let hint = KeyHint.server(try #require(KeyServer.named("DEEPSEEK_API_KEY")))
        #expect(m.rows[0].question == .service(hint: hint) && m.rows[0].title == KeyAddCopy.whichService)
        #expect(m.rows[0].choices == [.hinted, .service(.nearAI), .otherCompatible] && m.rows[0].preselected == .hinted)
        #expect(m.saveCount == 0 && wire.requests.isEmpty && m.rows[0].destination == nil && m.rows[0].service == nil)
        #expect(try m.save() == 0)
        await m.answer(0, .hinted)
        #expect(m.rows[0].check == .works && m.rows[0].question == nil && m.rows[0].title == "deepseek")
        #expect(wire.keyedHosts == ["api.deepseek.com"])
        #expect(try m.save() == 1)
        #expect(store.providers.first?.endpoint == "https://api.deepseek.com/chat/completions")
    }

    /// Confirming the provider doesn't pick its region, however Chinese the paste is.
    @Test func aHintWithTwoRegionsStillAsksWhich() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("月之暗面 key: sk-\(Self.key)\n")
        let kimi = try #require(KeyServer.named("MOONSHOT_API_KEY"))
        await m.answer(0, .region(kimi.addresses[1]))
        #expect(m.rows[0].answer == nil && wire.requests.isEmpty, "no region before the provider")
        await m.answer(0, .hinted)
        #expect(m.rows[0].question == .region(kimi, picked: kimi.addresses[1]) && m.rows[0].title == "moonshot (kimi)")
        #expect(m.rows[0].choices == kimi.addresses.map(KeyChoice.region) && m.rows[0].preselected == .region(kimi.addresses[1]))
        #expect(m.rows[0].check == .waitingForAnswer && m.saveCount == 0 && wire.requests.isEmpty)
        await m.answer(0, .region(.init(region: "china", base: "https://proxy.example.com/v1")))
        #expect(wire.requests.isEmpty)
        await m.answer(0, .region(kimi.addresses[0]))
        #expect(m.rows[0].check == .works && wire.keyedHosts == ["api.moonshot.ai"], "the pick wins over the preselection")
    }

    @Test func theHintIsOnlyOneAnswer() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("near.ai key: sk-\(Self.key)\ngroq key: \(Self.key2)\nsk-\(Self.key2)\n\(Self.key)\n")
        #expect(m.rows[0].choices == [.service(.nearAI), .otherCompatible] && m.rows[0].preselected == .service(.nearAI))
        #expect(m.rows[1].choices == [.hinted, .otherCompatible] && m.rows[1].check == .waitingForAnswer)
        #expect(m.rows[2].choices == [.service(.nearAI), .otherCompatible] && m.rows[2].preselected == nil)
        #expect(m.rows[3].question == nil && m.rows[3].check == .unknown, "no name, no question")
        await m.answer(1, .otherCompatible)
        #expect(m.rows[1].check == .notHere)
        await m.answer(1, .service(.nearAI))
        await m.answer(2, .hinted)
        await m.answer(3, .hinted)
        await m.answer(3, .otherCompatible)
        #expect(m.rows[1].check == .notHere && m.rows[2].check == .waitingForAnswer && m.rows[3].check == .unknown)
        #expect(wire.requests.isEmpty && m.saveCount == 0)
    }

    /// ARK_API_KEY is the name both volcengine's and byteplus's own examples use.
    @Test func anArkKeyAsksWhichOfTheTwo() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("# 豆包\nARK_API_KEY：\(Self.key)\n")
        await m.checkAll()
        let ark = try #require(KeyServer.named("ARK_API_KEY"))
        #expect(m.rows[0].preselected == .region(ark.addresses[1]) && wire.requests.isEmpty)
        await m.answer(0, .region(ark.addresses[1]))
        #expect(wire.keyedHosts == ["ark.cn-beijing.volces.com"])
    }

    @Test func aLookAlikeAddressIsNeverSentTheKey() async throws {
        for address in ["https://api.\u{043E}penai.com/v1", "https://api.openai\u{3002}com/v1", "https://to\u{212A}en.example.com/v1",
                        "https://api.\u{200B}openai.com/v1", "https://xn--pi-6kc.openai.com/v1"] {
            let wire = Self.gated()
            let (m, store) = model(wire)
            defer { cleanUp(store) }
            m.paste("OPENAI_API_KEY=\(Self.key)\nOPENAI_BASE_URL=\(address)\n")
            await m.checkAll()
            #expect(await m.checkPasted())
            #expect(m.rows[0].notice == .badAddress(.unreadable) && m.saveCount == 0 && wire.requests.isEmpty)
        }
    }

    @Test func badAddressesAndKeysThatCantChatAreNeverSentOrSaved() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("OPENAI_API_KEY=\(Self.key)\nOPENAI_BASE_URL=http://proxy.example.com/v1\nOPENAI_ADMIN_KEY=sk-admin-TESTtestTEST0123456789\n")
        await m.checkAll()
        #expect(await m.checkPasted())
        #expect(m.rows.map(\.notice) == [.badAddress(.notHTTPS(host: "proxy.example.com")),
                                         .notAChatKey(try #require(KeyProviderTable.neverChat.first { $0.label == "openai admin" }))])
        #expect(m.rows.map(\.check) == [.unknown, .unknown])
        #expect(m.saveCount == 0)
        #expect(try m.save() == 0)
        #expect(wire.requests.isEmpty && store.providers.isEmpty)
    }

    /// Reported 2026-12: this address answers an AQ. key 400 in words that name no key, which read as "couldn't check".
    @Test func googlesRefusalOfItsNewerKeysIsARefusal() async {
        let (m, store) = model(KeyedListWire { _, _ in (400, #"[{"error":{"code":400,"message":"Refused"}}]"#) })
        defer { cleanUp(store) }
        m.paste("GEMINI_API_KEY=AQ.Ab8TESTtestTEST0123456789_abcdefghijklmnop-TEST\nMISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .rejected && m.rows[0].notice == .newGoogleKeyRefused)
        #expect(m.rows[1].check == .couldNotCheck, "a 400 from anyone else says nothing about the key")
    }

    /// protects: a refused key is said to be refused, and "key works" is never made up. Asked without a key on 2026-12-23,
    /// together ai, baseten and greenpt refused in plain text and stackit with an empty 403.
    @Test(arguments: [("TOGETHER_API_KEY", 401, "Unauthorized"), ("BASETEN_API_KEY", 401, "please pass a valid api key"),
                      ("GREENPT_API_KEY", 401, "no"), ("STACKIT_API_KEY", 403, "")])
    func eachWayAProviderRefusesReadsAsRefused(name: String, status: Int, body: String) async {
        let (bad, badStore) = model(KeyedListWire { _, _ in (status, body) })
        defer { cleanUp(badStore) }
        bad.paste("\(name)=\(Self.key)\n")
        await bad.checkAll()
        #expect(bad.rows[0].check == .rejected && bad.saveCount == 0)
        let (good, goodStore) = model(KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (status, body) })
        defer { cleanUp(goodStore) }
        good.paste("\(name)=\(Self.key)\n")
        await good.checkAll()
        #expect(good.rows[0].check == .works)
    }

    /// protects: a key the provider takes is said to work (the maintainer, 2026-12-27: Google's was "couldn't check"). Its list
    /// came with the key, and the same request without it is refused: with any 4xx, Google's 404 too.
    @Test(arguments: [400, 401, 402, 403, 404, 405, 422])
    func aListRefusedWithoutTheKeySaysTheKeyWorks(status: Int) async {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (status, #"{"error":{"code":0}}"#) }
        for name in ["GEMINI_API_KEY", "MISTRAL_API_KEY"] {
            let (m, store) = model(wire)
            defer { cleanUp(store) }
            m.paste("\(name)=\(Self.key)\n")
            await m.checkAll()
            #expect(m.rows[0].check == .works && m.canSave, "\(name)")
        }
        #expect(wire.keyedHosts == ["generativelanguage.googleapis.com", "api.mistral.ai"], "each key is sent once")
    }

    /// protects: "key works" is never made up. Too slow, too many requests, a redirect and a server fault say nothing about the
    /// key; it is unchecked and still saves.
    @Test(arguments: [301, 302, 307, 408, 429, 500, 502, 503])
    func anAnswerThatIsNoRefusalProvesNothing(status: Int) async {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (status, "") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("GEMINI_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .couldNotCheck && m.saveCount == 1 && m.canSave)
        #expect(wire.keyedHosts == ["generativelanguage.googleapis.com"], "the key is sent once")
    }

    /// protects: no answer at all proves nothing either.
    @Test func aKeylessAskThatTimesOutProvesNothing() async {
        struct Silent: HTTPClient {
            func data(for request: URLRequest) async throws -> (Data, URLResponse) {
                guard KeyedListWire.keyed(request) else { throw URLError(.timedOut) }
                return (Data(#"{"data":[{"id":"text-embedding-3-small"}]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let (m, store) = model(Silent())
        defer { cleanUp(store) }
        m.paste("GEMINI_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .couldNotCheck && m.saveCount == 1)
    }

    /// protects: the same rule for a server that takes its key in x-api-key: a 404 without it is a refusal there too.
    @Test func aServerThatWantsXAPIKeyMayHideItsListWithA404() async throws {
        let wire = RequestWire { request in
            switch RequestWire.carried(request) {
            case "x-api-key": (200, #"{"object":"list","data":[{"id":"m1","object":"model"}]}"#)
            case "bearer": (401, "{}")
            default: (404, "{}")
            }
        }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        #expect(await m.checkPasted())
        #expect(m.rows[0].check == .works)
    }

    /// protects: near.ai's key goes only to near.ai's own check (KeyCheckHTTP takes the report to a verified gateway),
    /// never to the open model list of a near.ai address out of the text.
    @Test(arguments: [("https://glm.completions.near.ai/v1", "/v1/attestation/report"), ("https://other.near.ai/v1/messages", "/v1/messages")])
    func aKeyAtAnotherOfNearsAddressesIsNeverSentToItsList(address: String, path: String) async {
        let wire = KeyedListWire { _, _ in (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MY_API_KEY=\(Self.key)\nMY_BASE_URL=\(address)\n")
        #expect(await m.checkPasted() == false)
        #expect(m.rows[0].check == .rejected)
        #expect(wire.requests.map { $0.url?.path } == [path])
    }

    @Test func twoKeysForOneAddressArePickedFromAndASavedKeyIsAskedAbout() async throws {
        let (m, store) = model(Self.gated())
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\nMISTRAL_API_KEY=\(Self.key2)\n")
        await m.checkAll()
        #expect(m.rows.allSatisfy { m.needsPick($0) } && m.saveCount == 0)
        m.pick(1)
        #expect(try m.save() == 1)
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.replaceQuestion(m.rows[0]) == "replace your mistral key …6700 with …6789?")
        #expect(m.saveCount == 0)
        m.paste("MISTRAL_API_KEY=\(Self.key2)\n")
        #expect(m.rows[0].check == .alreadySaved)
    }

    /// Pasted under openai's name, but this is grok's own address: it is saved as grok, not as a second setup.
    @Test func aPastedPresetAddressIsThePreset() async throws {
        let wire = Self.gated()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("OPENAI_API_KEY=\(Self.key)\nOPENAI_BASE_URL=https://api.x.ai/v1\n")
        #expect(wire.requests.isEmpty && m.rows[0].notice == .pastedAddress(host: "api.x.ai", waiting: true))
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
        #expect(store.providers.first?.id == Provider.grok.id)
    }
}
