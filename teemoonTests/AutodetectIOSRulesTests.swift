//
//  AutodetectIOSRulesTests.swift
//  teemoonTests
//
//   on iOS, from what the Android build of the same screen found (2026-12-22). Each test names its promise.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Autodetect keys — the rules the Android build found", .serialized)
struct AutodetectIOSRulesTests {

    static let key = "TESTtest01abcdef0123456789"

    private func model(_ wire: KeyedListWire) -> (AddKeysModel, ProviderStore) {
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

    /// protects: 9c. "key works" only when the same list refuses a request with no key; a keyless ask that
    /// merely fails (a 503, offline) said "works" before.
    @Test func aKeylessAskThatFailsLeavesTheKeyUnchecked() async {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (503, "busy") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .couldNotCheck)
        #expect(m.saveCount == 1, "it still saves, as typed")
    }

    /// protects: 9d. An answer counts only while its question is open: a double tap sent the key twice.
    @Test func aSecondTapOnAnAnswerSendsNothing() async {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("deepseek key: sk-\(Self.key)\n")
        #expect(m.rows[0].question == .service(hint: .server(KeyServer.named("DEEPSEEK_API_KEY")!)))
        #expect(m.rows[0].preselected == .hinted)
        await m.answer(0, .hinted)
        #expect(m.rows[0].check == .works)
        await m.answer(0, .hinted)
        await m.answer(0, .otherCompatible)
        #expect(wire.keyedHosts == ["api.deepseek.com"], "the key went once")
        #expect(m.rows[0].check == .works)
    }

    /// protects: 9d. A choice the row does not show is no answer.
    @Test func aChoiceTheQuestionDoesNotShowIsIgnored() async {
        let wire = KeyedListWire { _, _ in (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MOONSHOT_API_KEY=\(Self.key)\n")
        await m.answer(0, .service(.nearAI))
        await m.answer(0, .hinted)
        #expect(wire.requests.isEmpty)
        #expect(m.rows[0].check == .waitingForAnswer)
    }

    /// protects: 9f. Every accepted key is saved with a model of its own list; a provider of the table has no default
    /// rule, so it was saved with none and its first send had no model. Since 2026-12-26 the user picks it.
    @Test func aTableProviderIsSavedWithTheModelPickedFromItsList() async throws {
        let lists = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        let list = #"{"object":"list","data":[{"id":"mistral-large","object":"model"},{"id":"mistral-small","object":"model"}]}"#
        let wire = KeyedListWire { _, keyed in keyed ? (200, list) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.catalogStore = lists
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        m.startWith(m.rows[0].models[0], for: 0)
        #expect(try m.save() == 1)
        await m.listing?.value
        let saved = try #require(store.providers.first)
        #expect(saved.model == "mistral-large")
    }

    /// protects: 9f. Leaving the page while the save tap checks a pasted address saves nothing.
    @Test func leavingDuringTheSaveTapsCheckSavesNothing() async {
        let store = ProviderStore(inMemory: true)
        let m = AddKeysModel(http: SlowWire())
        m.providerStore = store
        defer { cleanUp(store) }
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        #expect(m.rows[0].placeName == "llm.acme.example")
        let tap = Task { await m.checkPasted() }
        while m.rows[0].check != .checking { await Task.yield() }
        m.leave()
        #expect(await tap.value == false)
    }

    /// protects: item 4 / 9a. A row whose address came from the paste is titled, and saved, with the host, never
    /// with a name from the text: a paste could call a stranger's server "openai prod".
    @Test func aPastedAddressIsNamedByItsHost() async throws {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("OPENAI_PROD_API_KEY=\(Self.key)\nOPENAI_PROD_BASE_URL=https://llm.stranger.example/v1\n")
        #expect(m.rows[0].title == "llm.stranger.example")
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
        #expect(store.providers.first?.name == "llm.stranger.example")
    }

    /// protects: 9e. A key for a server already set up by hand replaces only the key, never its label or header.
    @Test func aHandMadeServerKeepsItsLabelAndHeader() async throws {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        var mine = Provider(name: "my mistral", endpoint: "https://api.mistral.ai/v1/chat/completions", model: "m1",
                            authHeaderName: "X-My-Key")
        mine.id = UUID()
        try store.connectProvider(mine, apiKey: "old-key-0000")
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        if let row = m.rows.first, m.replaceQuestion(row) != nil { m.decideReplace(row.id, replace: true) }
        #expect(try m.save() == 1)
        let saved = try #require(store.providers.first { $0.sameEndpoint(as: mine) })
        #expect(store.providers.count == 1)
        #expect(saved.name == "my mistral")
        #expect(saved.authHeaderName == "X-My-Key")
        #expect(saved.model == "m1")
        #expect(store.credential(forEndpoint: saved.endpoint) == Self.key)
    }

    /// protects: 9b. One very long line, and thousands of dots, read in bounded time (Android: 7 s for 200,000
    /// characters; thousands of dots crashed its parser).
    @Test func aVeryLongLineAndThousandsOfDotsAreReadQuickly() {
        let clock = ContinuousClock()
        let long = String(repeating: "word \(Self.key) ", count: 200_000 / 32)
        let dots = String(repeating: "a.", count: 20_000) + " " + String(repeating: ".", count: 20_000)
        let host = "https://" + String(repeating: "a.", count: 5_000) + "example/v1"
        let took = clock.measure {
            _ = KeyPaste.redact(long)
            _ = KeyPaste.redact(dots)
            _ = KeyPaste.redact("FOO_API_KEY=\(Self.key)\nFOO_BASE_URL=\(host)\n")
        }
        print("timing: 216 long-line parse \(took)")
        #expect(took < .seconds(3), "took \(took)")
    }

    /// protects: 9g. 20,000 keys under one stem with 20,000 addresses: each looked at every address again.
    /// Measured against itself, so the machine's speed cancels out: 16 times the keys and addresses take about 16 times
    /// as long, and some 40 times when every key reads every address again. The fastest of three runs of each size
    /// counts. Eight addresses a key, so that the repeated reading outweighs the rest of the parse.
    @Test func manyKeysUnderOneStemAreNotQuadratic() {
        let clock = ContinuousClock()
        func pasted(keys: Int) -> String {
            let addresses = String(repeating: "FOO_BASE_URL=https://llm.foo.example/v1\n", count: 8)
            return (0..<keys).map { "FOO_API_KEY=TESTtest\(String(format: "%06d", $0))abcdef0123\n" + addresses }.joined()
        }
        func fastest(_ text: String) -> Duration {
            (0..<3).map { _ in clock.measure { _ = KeyPaste.parse(text) } }.min()!
        }
        let small = fastest(pasted(keys: 100)), large = fastest(pasted(keys: 1_600))
        print("timing: one-stem parse \(small) at 100 keys, \(large) at 1600")
        #expect(large < small * 25, "16 times the text took \(large / small) times as long: \(small), \(large)")
    }

    /// protects: item 5. The autodetect check at a table provider, Bearer and x-api-key, follows no redirect off
    /// its own address.
    @Test(arguments: ["MISTRAL_API_KEY=TESTtest01abcdef0123456789",
                      "ANTHROPIC_API_KEY=sk-ant-api03-TESTtestTEST_test-0123456789abcdefghijklmnopqrstuvwxyz"])
    func theAutodetectCheckFollowsNoRedirectElsewhere(paste: String) async {
        ListRedirectWire.reset(redirectTo: "https://elsewhere.example/v1/models")
        let m = AddKeysModel(http: URLSessionHTTP(session: ListRedirectWire.session()))
        let store = ProviderStore(inMemory: true)
        m.providerStore = store
        defer { cleanUp(store) }
        m.paste(paste + "\n")
        await m.checkAll()
        #expect(!ListRedirectWire.hosts.contains("elsewhere.example"))
        #expect(m.rows[0].check != .works)
    }
}

/// protects: 9g. The custom server form's shared ask: a server that refuses the key as Bearer but shows its list to
/// anyone must not read as taking it in x-api-key.
@Suite("ServerAPI — an open list takes no key in the other header")
struct ServerAPIOpenListTests {
    @Test func bearerRefusedAndAnOpenListIsStillARefusal() async {
        let asked = LockedBox<[URLRequest]>([])
        let send: ServerAPI.Send = { request in
            asked.value.append(request)
            let status = request.value(forHTTPHeaderField: "Authorization") != nil ? 401 : 200
            let body = #"{"object":"list","data":[{"id":"m1","object":"model"}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let found = await ServerAPI.detect(baseURL: URL(string: "https://open.example.com/v1")!, apiKey: "k-123",
                                           known: nil, send: send)
        #expect(found.authHeaderName == nil, "x-api-key was never what took the key")
        #expect(found.result == .failed(.unauthorized))
        #expect(asked.value.filter { $0.value(forHTTPHeaderField: "x-api-key") == "k-123" || $0.value(forHTTPHeaderField: "Authorization") != nil }.count == 2,
                "the key is sent twice at most")
    }
}

/// Answers every request after a moment, refusing a request with no key.
private struct SlowWire: HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await Task.sleep(for: .milliseconds(300))
        let keyed = KeyedListWire.keyed(request)
        return (Data((keyed ? #"{"data":[{"id":"text-embedding-3-small"}]}"# : "{}").utf8),
                HTTPURLResponse(url: request.url!, statusCode: keyed ? 200 : 401, httpVersion: nil, headerFields: nil)!)
    }
}
