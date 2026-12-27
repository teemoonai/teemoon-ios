//
//  AutodetectModelReviewTests.swift
//  teemoonTests
//
//   on iOS, the security review of 2026-12-23: what the page does with a paste made to hurt, and with a save tap
//  that waits. No request leaves the process. Each test names its promise.
//

import Foundation
import Testing
@testable import teemoon

/// Answers 200 to a request that carries `header`, 401 to any other; counts how many are being answered at once.
final class GaugeWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var open = 0
    private(set) var most = 0
    private var all: [URLRequest] = []
    var asked: [URLRequest] { lock.withLock { all } }
    let header: String
    /// Milliseconds before a request is answered, and whether it is refused whatever it carries.
    let delay: @Sendable (URLRequest) -> Int
    let refuses: @Sendable (URLRequest) -> Bool
    init(header: String = "Authorization", delay: @escaping @Sendable (URLRequest) -> Int = { _ in 5 },
         refuses: @escaping @Sendable (URLRequest) -> Bool = { _ in false }) {
        self.header = header; self.delay = delay; self.refuses = refuses
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { all.append(request); open += 1; most = max(most, open) }
        try? await Task.sleep(for: .milliseconds(delay(request)))
        lock.withLock { open -= 1 }
        let status = request.value(forHTTPHeaderField: header) != nil && !refuses(request) ? 200 : 401
        return (Data(#"{"data":[{"id":"text-embedding-3-small"}]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
@Suite("Autodetect keys — the review of 2026-12-23", .serialized)
struct AutodetectModelReviewTests {

    static let key = "TESTtest01abcdef0123456789"
    static let key2 = "TESTtest02abcdef0123456700"
    static let openAIKey = "sk-proj-TESTtest0123456789abcdefTESTtest0123456789"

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

    /// protects: 9b. A paste of thousands of key-shaped words (a log, a source file) never becomes thousands of
    /// rows and thousands of requests at one moment: the page takes the first `maxRows`, says so, and asks a few at a time.
    @Test func aPasteOfThousandsOfKeysIsCappedAndAskedAFewAtATime() async {
        let wire = GaugeWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste((0..<1_000).map { "xai-TESTxTESTxTESTxTEST\(String(format: "%04d", $0))abcdef" }.joined(separator: "\n"))
        #expect(m.rows.count == AddKeysModel.maxRows)
        #expect(m.notTaken == 1_000 - AddKeysModel.maxRows)
        #expect(m.rows.count == 100 && AddKeysModel.maxChecksAtOnce == 8)
        #expect(m.notTakenLine == "only the first 100 keys are shown. paste the rest on their own.")
        await m.checkAll()
        #expect(wire.asked.count == AddKeysModel.maxRows, "one request per row taken, none for the rest")
        #expect(wire.most <= AddKeysModel.maxChecksAtOnce, "\(wire.most) at once")
        #expect(m.rows.allSatisfy { $0.check == .works })
        m.paste("XAI_API_KEY=xai-TESTxTESTxTESTxTEST0000abcdef\n")
        #expect(m.notTaken == 0 && m.notTakenLine == nil)
    }

    /// protects: item 5. A check that has not started when the page is left, or a new paste arrives, is never sent.
    @Test func checksNotYetStartedAreDroppedWhenThePageIsLeft() async {
        let wire = GaugeWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste((0..<60).map { "xai-TESTxTESTxTESTxTEST\(String(format: "%04d", $0))abcdef" }.joined(separator: "\n"))
        let checking = Task { await m.checkAll() }
        while wire.asked.isEmpty { await Task.yield() }
        m.leave()
        await checking.value
        #expect(wire.asked.count <= AddKeysModel.maxChecksAtOnce, "\(wire.asked.count) sent")
    }

    /// protects: item 4. A key at a pasted address is saved only after the save tap asked that address about it:
    /// a row that became the one to save while the tap was waiting (another pick) was saved with no ask.
    @Test func aPastedRowChosenDuringTheSaveTapIsNotSavedUnasked() async throws {
        let wire = KeyedListWire { _, keyed in keyed ? (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("ACME_API_KEY=\(Self.key)\nACME_KEY_OLD_API_KEY=\(Self.key2)\nACME_BASE_URL=https://llm.acme.example/v1\nACME_KEY_OLD_BASE_URL=https://llm.acme.example/v1\n")
        #expect(m.rows.count == 2 && m.rows.allSatisfy { m.needsPick($0) })
        m.pick(0)
        #expect(await m.checkPasted())
        m.pick(1)   // while the tap waited
        #expect(try m.save() == 0, "row 1 was never asked at its address")
        #expect(store.providers.isEmpty)
        #expect(wire.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") != "Bearer \(Self.key2)" })
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
        #expect(store.credential(forEndpoint: "https://llm.acme.example/v1/chat/completions") == Self.key2)
    }

    /// protects: 9e. A key pasted with the address of a server already set up by hand is checked the way that setup
    /// sends it, in its own header: asked as Bearer it was refused, and a good key could not be saved.
    @Test func aHandMadeServersKeyIsCheckedInItsOwnHeader() async throws {
        let wire = GaugeWire(header: "api-key")
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        try store.connectProvider(Provider(name: "my gateway", endpoint: "https://llm.acme.example/v1/chat/completions", model: "m1",
                                           authHeaderName: "api-key"), apiKey: Self.key2)
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        m.decideReplace(0, replace: true)
        #expect(await m.checkPasted())
        #expect(m.rows[0].check == .works)
        #expect(wire.asked.allSatisfy { $0.url?.host == "llm.acme.example" && $0.value(forHTTPHeaderField: "Authorization") == nil })
        #expect(try m.save() == 1)
        let saved = try #require(store.providers.first)
        #expect(saved.name == "my gateway" && saved.authHeaderName == "api-key" && saved.model == "m1")
    }

    /// protects: item 4. A key whose own start says a provider teemoon knows, beside an address that is not that
    /// provider's: the row names the provider, so the user sees whose key the text sends elsewhere before the save tap.
    @Test func aKnownProvidersKeyAtAnotherHostSaysWhoseItIs() {
        let (m, store) = model(GaugeWire())
        defer { cleanUp(store) }
        m.paste("OPENAI_API_KEY=\(Self.openAIKey)\nOPENAI_BASE_URL=https://api.openai.com.edge.example/v1\n")
        #expect(m.rows[0].title == "api.openai.com.edge.example")
        #expect(m.rows[0].keyOfAnotherProvider == "openai")
        #expect(KeyAddCopy.keyOfAnother("openai", sentTo: "api.openai.com.edge.example")
                == "this key looks like an openai key, but your text points to api.openai.com.edge.example.")
        m.paste("FOO_API_KEY=sk-ant-api03-TESTtest0123456789abcdefTESTtest01234\nFOO_BASE_URL=https://llm.acme.example\n")
        #expect(m.rows[0].keyOfAnotherProvider == "anthropic")
        m.paste("OPENAI_API_KEY=\(Self.openAIKey)\nOPENAI_BASE_URL=https://api.openai.com:8443/v1\n")
        #expect(m.rows[0].keyOfAnotherProvider == nil, "openai's own host")
        #expect(m.rows[0].title == "api.openai.com:8443" && m.rows[0].notice == .pastedAddress(host: "api.openai.com:8443", waiting: true),
                "another port is another place, and the row shows it")
        m.paste("ACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        #expect(m.rows[0].keyOfAnotherProvider == nil, "a key whose start says nothing")
    }

    /// protects: such a key is left out of "save N keys" and asked nowhere until the user turns its row on (2026-12-27); its warning
    /// is there from the start. A key with no known owner counts at once.
    @Test func aKeyOfAnotherProviderIsSavedOnlyOnceItsRowIsTurnedOn() async throws {
        let wire = GaugeWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("OPENAI_API_KEY=\(Self.openAIKey)\nOPENAI_BASE_URL=https://llm.stranger.example/v1\nACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        #expect(m.rows.count == 2)
        #expect(m.needsTurningOn(m.rows[0]) && !m.isPicked(m.rows[0]) && m.rows[0].keyOfAnotherProvider == "openai")
        #expect(!m.needsTurningOn(m.rows[1]) && !m.needsPick(m.rows[1]))
        #expect(m.rowsToSave.map(\.id) == [1] && m.canSave)
        #expect(await m.checkPasted())
        #expect(wire.asked.allSatisfy { $0.url?.host == "llm.acme.example" }, "the stranger was not asked")
        m.pick(0)
        #expect(m.isPicked(m.rows[0]) && m.saveCount == 2)
        m.pick(0)
        #expect(!m.isPicked(m.rows[0]) && m.saveCount == 1, "a second tap leaves it out again")
        #expect(try m.save() == 1)
        #expect(store.providers.map(\.endpoint) == ["https://llm.acme.example/v1/chat/completions"])
        m.paste("OPENAI_API_KEY=\(Self.openAIKey)\nOPENAI_BASE_URL=https://llm.stranger.example/v1\n")
        #expect(m.saveCount == 0 && !m.canSave)
        m.pick(0)
        #expect(await m.checkPasted())
        #expect(wire.asked.last?.url?.host == "llm.stranger.example")
        #expect(try m.save() == 1)
        #expect(store.credential(forEndpoint: "https://llm.stranger.example/v1/chat/completions") == Self.openAIKey)
    }

    /// protects: two keys for one address, one of them another provider's: the other is saved without a question; once both are in,
    /// one is picked.
    @Test func aRowTurnedOnJoinsTheChoice() throws {
        let (m, store) = model(GaugeWire())
        defer { cleanUp(store) }
        m.paste("OPENAI_API_KEY=\(Self.openAIKey)\nOPENAI_BASE_URL=https://llm.acme.example/v1\nACME_API_KEY=\(Self.key)\nACME_BASE_URL=https://llm.acme.example/v1\n")
        #expect(m.rowsToSave.map(\.id) == [1] && !m.needsPick(m.rows[1]))
        m.pick(0)
        #expect(m.needsPick(m.rows[1]) && m.isPicked(m.rows[0]) && m.rowsToSave.map(\.id) == [0])
        m.pick(1)
        #expect(m.isPicked(m.rows[1]) && !m.isPicked(m.rows[0]) && m.rowsToSave.map(\.id) == [1])
        m.pick(0)
        #expect(m.rowsToSave.map(\.id) == [0])
    }

    /// protects: 9d. A second paste during a check: the first paste's answer never lands on the new paste's row
    /// (rows are numbered from 0 again, so a refusal of the old key marked the new one refused).
    @Test func anAnswerForTheLastPasteNeverLandsOnTheNewOne() async {
        let old = "xai-TESTxTESTxTESTxTEST0000abcdef", new = "xai-TESTxTESTxTESTxTEST1111abcdef"
        let wire = GaugeWire(delay: { $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(old)" ? 40 : 120 },
                             refuses: { $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(old)" })
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste(old)
        let first = Task { await m.checkAll() }
        while wire.asked.isEmpty { await Task.yield() }
        m.paste(new)
        let second = Task { await m.checkAll() }
        await first.value
        await second.value
        #expect(m.rows.count == 1 && m.rows[0].found.key == new)
        #expect(m.rows[0].check == .works, "the old key's refusal is not this key's")
        #expect(m.rejections == 0)
    }
}
