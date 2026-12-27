//
//  AddKeysModelTests.swift
//  teemoonTests
//
//   D1 + D2, "add several keys". One box takes any paste (KeyPaste); the found keys are shown in full (the
//  maintainer's call, 2026-12-15: "we can show the keys since we are running local") and the raw paste never again. Each key is checked
//  only with its own provider, with the shipped save check (SaveKeyProbe: near.ai's attestation report, openrouter's
//  /auth/key, grok and fireworks /models; nvidia, brave answers and the web-search key not checked; 402 = a real
//  key). A provider that already has a key asks before replacing it. Nothing is saved until save.
//

import Foundation
import Testing
@testable import teemoon

/// Answers by host; records what was asked. Never touches the network.
final class HostKeyWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let answers: [String: (Int, String)]
    private var asked: [URLRequest] = []
    init(_ answers: [String: (Int, String)]) { self.answers = answers }
    var requests: [URLRequest] { lock.withLock { asked } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { asked.append(request) }
        guard let (status, body) = answers[request.url?.host ?? ""] else { throw URLError(.notConnectedToInternet) }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

extension AddKeysModel {
    /// A paste as the card hands it over.
    func paste(_ text: String) { apply(KeyPaste.parse(text)) }
}

@MainActor
@Suite("D1/D2 — add several keys")
struct AddKeysModelTests {

    static let or1 = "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"
    static let or2 = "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"
    static let xai = "xai-TESTxTESTxTESTxTEST0123456789abcdefABCDEF0123456789abcdefABCDEF0123456789"
    static let nv = "nvapi-TEST_test-TEST_test-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJ"
    static let fw = "fw_TESTtestTESTtest0123456789ab"
    static let bsa = "BSATESTtestTESTtest0123456789a"
    static let near = "sk-0123456789abcdef0123456789abcdef"

    static let allWork: [String: (Int, String)] = [
        "openrouter.ai": (200, "{}"), "api.x.ai": (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#), "api.fireworks.ai": (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#),
        "cloud-api.near.ai": (200, "{}"),
    ]

    final class WebSearchKey { var saved = ""; var writes = 0 }
    /// What a model-list stub was asked, as "host key".
    final class Asked: @unchecked Sendable { var lines: [String] = [] }

    private func model(_ wire: HostKeyWire, web: WebSearchKey = WebSearchKey()) -> (AddKeysModel, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        let model = AddKeysModel(http: wire)
        model.providerStore = store
        model.webSearchKey = { web.saved }
        model.saveWebSearchKey = { web.saved = $0; web.writes += 1 }
        return (model, store)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    private func row(_ m: AddKeysModel, _ key: String) -> AddKeysModel.Row? { m.rows.first { $0.found.key == key } }

    /// protects: a preview or a test that draws the page with a key on it sends that key nowhere, not even on a save
    /// (a hosted test asked api.x.ai with one, 2026-12-24).
    @Test func aModelForAPreviewAsksNobody() async throws {
        let m = AddKeysModel.asksNobody(), store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        m.providerStore = store
        m.paste("OPENROUTER_API_KEY=\(Self.or1)\nXAI_API_KEY=\(Self.xai)\nNEAR_AI_API_KEY=\(Self.near)\n")
        await m.checkAll()
        #expect(m.rows.map(\.check) == [.couldNotCheck, .couldNotCheck, .couldNotCheck])
        #expect(m.canSave && m.saveCount == 3, "the line says the key can be saved")
        #expect(KeyAddCopy.couldNotCheck("grok") == "couldn't check this key with grok. you can still save it.")
        #expect(!(m.http is KeyCheckHTTP) && m.catalogStore !== LiveCatalogStore.shared)
        _ = try m.save()
        await m.listing?.value
        #expect(store.providers.allSatisfy { m.catalogStore.models(for: $0, apiKey: "").isEmpty })
    }

    @Test func aPasteBecomesTheFoundListAndTheIgnoredCount() async {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        m.paste("HOME=/Users/someone\nGITHUB_TOKEN=ghp_EXAMPLEexampleEXAMPLEexample012345\nOPENROUTER_API_KEY=\(Self.or1)\nXAI_API_KEY=\(Self.xai)\n")
        #expect(m.rows.map(\.found.key) == ["", Self.or1, Self.xai], "shown in full; the github token is named and not kept")
        #expect(m.rows[0].title == "github")
        #expect(m.ignoredLines == 1)
        #expect(m.ignoredLines == 1 && KeyAddCopy.ignoredLines(1) == "ignored 1 other line")
        #expect(!String(describing: m.rows).contains("ghp_EXAMPLE"))
    }

    @Test func eachKeyIsCheckedOnlyWithItsOwnProvider() async {
        let wire = HostKeyWire(Self.allWork)
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("\(Self.or1)\n\(Self.xai)\n\(Self.fw)\n\(Self.nv)\nBRAVE_SEARCH_API_KEY=\(Self.bsa)\n")
        await m.checkAll()
        let asked = wire.requests.map { ($0.url!.host!, $0.url!.path, $0.value(forHTTPHeaderField: "Authorization") ?? "") }
        #expect(asked.count == 3, "nvidia and the web-search key are not checked")
        #expect(asked.contains { $0 == ("openrouter.ai", "/api/v1/auth/key", "Bearer \(Self.or1)") })
        #expect(asked.contains { $0 == ("api.x.ai", "/v1/models", "Bearer \(Self.xai)") })
        #expect(asked.contains { $0 == ("api.fireworks.ai", "/inference/v1/models", "Bearer \(Self.fw)") })
        #expect(row(m, Self.or1)?.check == .works)
        #expect(row(m, Self.nv)?.check == .notChecked(.nvidia))
        #expect(row(m, Self.bsa)?.check == .notChecked(.webSearch))
        #expect(store.providers.isEmpty, "nothing is saved until save")
    }

    @Test func theShippedVerdictsMapToRows() async {
        let wire = HostKeyWire(["openrouter.ai": (401, #"{"error":"no"}"#),
                                "api.x.ai": (400, #"{"error":"Incorrect API key provided: xa***."}"#),
                                "api.fireworks.ai": (402, #"{"error":"no credit"}"#)])
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("\(Self.or1) \(Self.xai) \(Self.fw)")
        await m.checkAll()
        #expect(row(m, Self.or1)?.check == .rejected)
        #expect(row(m, Self.xai)?.check == .rejected)
        // Round 31 (the maintainer's call, 2026-12-18): a 402 is a real key with no credit, never "works"; it saves.
        #expect(row(m, Self.fw)?.check == .noCredit, "402 is a real key with no credit")
        #expect(m.saveCount == 1)
    }

    @Test func offlineSaysCouldNotCheckAndStillSaves() async {
        let (m, store) = model(HostKeyWire([:]))
        defer { cleanUp(store) }
        m.paste(Self.fw)
        await m.checkAll()
        #expect(row(m, Self.fw)?.check == .couldNotCheck)
        #expect(m.saveCount == 1)
    }

    @Test func askingRowsWaitForAnAnswerThenCheckWithThatProviderOnly() async {
        let wire = HostKeyWire(Self.allWork)
        let web = WebSearchKey()
        let (m, store) = model(wire, web: web)
        defer { cleanUp(store) }
        m.paste("\(Self.near)\n\(Self.bsa)\n")
        await m.checkAll()
        #expect(wire.requests.isEmpty, "no guess is tried against providers")
        #expect(m.saveCount == 0)
        await m.answer(row(m, Self.near)!.id, .service(.nearAI))
        #expect(wire.requests.count == 1)
        #expect(wire.requests.first?.url?.host == "cloud-api.near.ai")
        #expect(wire.requests.first?.url?.path == "/v1/attestation/report")
        await m.answer(row(m, Self.bsa)!.id, .service(.braveAnswers))
        #expect(row(m, Self.bsa)?.check == .notChecked(.braveAnswers))
        #expect(wire.requests.count == 1)
        #expect(m.saveCount == 2)
    }

    /// protects: "both" saves the key in both places (the maintainer, 2026-12-22): Brave's search and answers keys look alike. Each place
    /// keeps its own saved key unless its replacing was said yes to, and a second key for one of them asks which.
    @Test func aBraveKeyForBothIsSavedInBothPlaces() async throws {
        let wire = HostKeyWire(Self.allWork), web = WebSearchKey(), answers = Provider.braveAnswers.endpoint
        let (m, store) = model(wire, web: web)
        defer { cleanUp(store) }
        m.paste(Self.bsa)
        #expect(m.rows[0].choices == [.service(.braveSearch), .service(.braveAnswers), .bothBrave])
        #expect(KeyAddCopy.braveBoth == "both")
        #expect(m.rows[0].preselected == nil && m.saveCount == 0, "a question, never a guess")
        await m.answer(0, .bothBrave)
        #expect(m.rows[0].title == "brave web search and brave answers" && m.rows[0].check == .notChecked(.braveAnswers))
        #expect(m.announcement.contains("brave web search and brave answers"))
        #expect(m.saveCount == 1 && m.canSave, "one key")
        #expect(try m.save() == 1)
        await m.listing?.value
        #expect(web.saved == Self.bsa && store.credential(forEndpoint: answers) == Self.bsa && store.providers.count == 1)
        #expect(wire.requests.isEmpty)
        #expect(m.saveCount == 1 && m.replaceQuestion(m.rows[0]) == nil, "the count under the check does not roll to 0")
        m.paste(Self.bsa)
        await m.answer(0, .bothBrave)
        #expect(m.rows[0].check == .alreadySaved && m.saveCount == 0)

        // Web search has another key: kept unless told to replace, and the answers place is saved either way.
        web.saved = "BSAoldoldoldoldold0001"
        cleanUp(store)
        m.paste(Self.bsa)
        await m.answer(0, .bothBrave)
        #expect(m.replaceQuestion(m.rows[0]) == "replace your brave web search key …0001 with …789a?")
        m.decideReplace(0, replace: false)
        #expect(try m.save() == 1)
        #expect(web.saved == "BSAoldoldoldoldold0001" && store.credential(forEndpoint: answers) == Self.bsa)

        // Both have another key: a line for each, and yes is for both.
        cleanUp(store)
        try store.connectProvider(.braveAnswers, apiKey: "BSAoldoldoldoldold0002")
        m.paste(Self.bsa)
        await m.answer(0, .bothBrave)
        #expect(m.replaceQuestion(m.rows[0])
                == "replace your brave web search key …0001 with …789a?\nreplace your brave answers key …0002 with …789a?")
        #expect(m.saveCount == 0, "neither is replaced unasked")
        m.decideReplace(0, replace: true)
        #expect(try m.save() == 1)
        #expect(web.saved == Self.bsa && store.credential(forEndpoint: answers) == Self.bsa)

        // A second key for the answers place: only the picked one goes there.
        let other = "BSATESTtestTESTtest0123456789b"
        web.saved = ""
        cleanUp(store)
        m.paste("\(Self.bsa)\nBRAVE_ANSWERS_API_KEY=\(other)\n")
        await m.answer(0, .bothBrave)
        #expect(m.rows.allSatisfy { m.needsPick($0) })
        // Nothing of the row is saved while one of its places waits for the pick: the page closed over the open question.
        #expect(m.saveCount == 0 && !m.canSave)
        #expect(try m.save() == 0)
        #expect(web.saved.isEmpty)
        #expect(m.rows.map { m.pickLine($0) } == Array(repeating: "brave answers takes one key — pick the one to save", count: 2),
                "only the place in question")
        m.pick(1)
        #expect(m.isPicked(m.rows[1]) && !m.isPicked(m.rows[0]))
        #expect(try m.save() == 2)
        #expect(web.saved == Self.bsa && store.credential(forEndpoint: answers) == other)
        await m.listing?.value
    }

    /// protects: a save that fails at one of Brave's two places never says both are saved. The row stays, and the next tap writes
    /// only what is missing.
    @Test func aFailedSaveOfOneBravePlaceClaimsNeither() async throws {
        struct Refused: Error {}
        let web = WebSearchKey(), answers = Provider.braveAnswers.endpoint
        let (m, store) = model(HostKeyWire(Self.allWork), web: web)
        defer { cleanUp(store) }
        m.saveWebSearchKey = { _ in throw Refused() }
        m.paste(Self.bsa)
        await m.answer(0, .bothBrave)
        #expect(throws: Refused.self) { try m.save() }
        #expect(web.saved.isEmpty && store.providers.isEmpty, "the second is not written after the first failed")
        #expect(m.rows[0].check == .notChecked(.braveAnswers) && m.saveCount == 1 && m.canSave)

        // The other way round: web search took it and the answers place did not.
        m.saveWebSearchKey = { web.saved = $0; web.writes += 1 }
        web.saved = Self.bsa
        #expect(m.rows[0].check != .alreadySaved && m.replaceQuestion(m.rows[0]) == nil && m.saveCount == 1)
        m.paste(Self.bsa)
        await m.answer(0, .bothBrave)
        #expect(m.rows[0].check == .notChecked(.braveAnswers), "one of two is not already saved")
        #expect(try m.save() == 1)
        #expect(web.writes == 0 && store.credential(forEndpoint: answers) == Self.bsa, "only the missing one is written")
        await m.listing?.value
    }

    /// protects: a yes to replacing one saved key is no yes to another that comes up later: the question is asked again.
    @Test func aReplaceAnswerHoldsOnlyForTheLinesItWasGivenTo() async throws {
        let web = WebSearchKey(), answers = Provider.braveAnswers.endpoint, later = "BSAoldoldoldoldold0002"
        let (m, store) = model(HostKeyWire(Self.allWork), web: web)
        defer { cleanUp(store) }
        web.saved = "BSAoldoldoldoldold0001"
        m.paste(Self.bsa)
        await m.answer(0, .bothBrave)
        m.decideReplace(0, replace: true)
        #expect(m.replaceAnswer(m.rows[0]) == true && m.saveCount == 1)
        // The answers place gets a key of its own while the page is up.
        try store.connectProvider(.braveAnswers, apiKey: later)
        #expect(m.replaceQuestion(m.rows[0])?.contains("brave answers key …0002") == true)
        #expect(m.replaceAnswer(m.rows[0]) == nil && m.saveCount == 0)
        #expect(try m.save() == 0)
        #expect(web.saved == "BSAoldoldoldoldold0001" && store.credential(forEndpoint: answers) == later)
        m.decideReplace(0, replace: true)
        #expect(try m.save() == 1)
        #expect(web.saved == Self.bsa && store.credential(forEndpoint: answers) == Self.bsa)
        await m.listing?.value
    }

    @Test func anotherServerIsNotSavedHere() async {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        m.paste(Self.near)
        await m.answer(m.rows[0].id, .otherCompatible)
        #expect(m.rows[0].check == .notHere)
        #expect(m.saveCount == 0)
    }

    @Test func mismatchedAndUnknownRowsAreNeverCheckedOrSaved() async {
        let wire = HostKeyWire(Self.allWork)
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("FIREWORKS_API_KEY=\(Self.xai)\nabcdef0123456789abcdef0123456789\n")
        await m.checkAll()
        #expect(wire.requests.isEmpty)
        #expect(m.rows.map(\.check) == [.mismatch, .unknown])
        #expect(m.saveCount == 0)
    }

    @Test func twoKeysForOneProviderSaveOnlyThePickedOne() async throws {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        m.paste("\(Self.or1)\n\(Self.or2)\n")
        await m.checkAll()
        #expect(m.rows.allSatisfy { m.needsPick($0) })
        #expect(m.saveCount == 0)
        m.pick(row(m, Self.or2)!.id)
        #expect(m.saveCount == 1)
        #expect(try m.save() == 1)
        #expect(store.credential(forEndpoint: Provider.openRouter.endpoint) == Self.or2)
    }

    @Test func aProviderWithAKeyAsksBeforeReplacing() async throws {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        try store.connectProvider(.openRouter, apiKey: Self.or2)
        m.paste(Self.or1)
        await m.checkAll()
        let r = try #require(m.rows.first)
        #expect(m.replaceQuestion(r) == "replace your openrouter key …0000 with …e8f9?")
        #expect(m.saveCount == 0, "unanswered keeps the saved one")
        m.decideReplace(r.id, replace: false)
        #expect(m.saveCount == 0)
        m.decideReplace(r.id, replace: true)
        #expect(m.saveCount == 1)
        #expect(try m.save() == 1)
        #expect(store.credential(forEndpoint: Provider.openRouter.endpoint) == Self.or1)
        #expect(store.providers.filter { Provider.presetMatchKey($0.endpoint) == Provider.presetMatchKey(Provider.openRouter.endpoint) }.count == 1)
    }

    /// protects: C, for the moment the check is drawn after a save, every row asked to replace the key just saved with itself.
    @Test func aKeyJustSavedDoesNotAskToReplaceItself() async throws {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        m.paste(Self.or1 + "\n" + Self.xai)
        await m.checkAll()
        #expect(try m.save() == 2)
        #expect(m.rows.allSatisfy { m.replaceQuestion($0) == nil })
        #expect(m.saveCount == 2, "the count under the check does not roll to 0")
    }

    @Test func theSameKeyAlreadySavedIsNotOfferedAgain() async throws {
        let wire = HostKeyWire(Self.allWork)
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        try store.connectProvider(.openRouter, apiKey: Self.or1)
        m.paste(Self.or1)
        await m.checkAll()
        #expect(m.rows.first?.check == .alreadySaved)
        #expect(wire.requests.isEmpty)
        #expect(m.saveCount == 0)
    }

    @Test func saveWritesEachProviderAndTheWebSearchKey() async throws {
        let web = WebSearchKey()
        let (m, store) = model(HostKeyWire(Self.allWork), web: web)
        defer { cleanUp(store) }
        m.paste("OPENROUTER_API_KEY=\(Self.or1)\nNVIDIA_API_KEY=\(Self.nv)\nBRAVE_SEARCH_API_KEY=\(Self.bsa)\n")
        await m.checkAll()
        #expect(m.saveCount == 3)
        #expect(KeyAddCopy.saveN(m.saveCount) == "save 3 keys")
        #expect(try m.save() == 3)
        #expect(store.credential(forEndpoint: Provider.openRouter.endpoint) == Self.or1)
        #expect(store.credential(forEndpoint: Provider.nvidia.endpoint) == Self.nv)
        #expect(web.saved == Self.bsa)
        #expect(web.writes == 1)
    }

    @Test func aRejectedKeyIsNeverSaved() async throws {
        let (m, store) = model(HostKeyWire(["openrouter.ai": (401, "{}")]))
        defer { cleanUp(store) }
        m.paste(Self.or1)
        await m.checkAll()
        #expect(try m.save() == 0)
        #expect(store.providers.isEmpty)
    }

    @Test func saveWaitsForChecksInFlight() async {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        m.paste(Self.or1)
        #expect(m.rows.first?.check == .checking || m.rows.first?.check == .idle)
        #expect(!m.canSave)
        await m.checkAll()
        #expect(m.canSave)
    }

    /// protects: the keychain refuses a found key: no setup without a key is left (2026-12-27: "fireworks, 1 model, needs key"), the
    /// key stays on the page, and the same tap saves it once the keychain works again.
    @Test func aRefusedKeyLeavesNoSetup() async throws {
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        let real = store.storeKey
        store.storeKey = { _, _ in throw Keychain.KeychainError.saveFailed(-25308) }
        m.paste("FIREWORKS_API_KEY=\(Self.fw)\n")
        await m.checkAll()
        #expect(throws: Keychain.KeychainError.self) { try m.save() }
        #expect(store.providers.isEmpty && store.currentProviderID == nil)
        #expect(m.rows.count == 1 && m.canSave)
        store.storeKey = real
        #expect(try m.save() == 1)
        #expect(store.credential(for: try #require(store.providers.first)) == Self.fw)
    }

    /// protects: 's review. After an autodetect save the where chip read "glm-5.3-flash", the id's tail; after a
    /// key-form save it reads the list's own name. The save asks for the saved providers' lists, as the where sheet
    /// does: a public list without the key, and never a provider no key was saved for.
    @Test func anAutodetectSaveNamesItsModelAsAKeyFormSaveDoes() async throws {
        let asked = Asked()
        let lists = LiveCatalogStore(directory: nil, list: { source, base, key, _ in
            asked.lines.append("\(base.host ?? "") \(key)")
            guard source == .nearAI else { return .failed(.offline) }
            return .connected([KnownModel(id: "z-ai/glm-5.3-flash", displayName: "GLM 5.3 Flash", vendor: "Z.ai", price: "")])
        })
        let (m, store) = model(HostKeyWire(Self.allWork))
        defer { cleanUp(store) }
        m.catalogStore = lists
        m.paste("NEAR_AI_API_KEY=\(Self.near)\nXAI_API_KEY=\(Self.xai)\n")
        await m.checkAll()
        #expect(try m.save() == 2)
        await m.listing?.value

        let active = try #require(store.activeProvider)
        #expect(active.isNearAI)
        let name = lists.allModels(forEndpoint: active.endpoint).first { $0.id.lowercased() == active.model.lowercased() }?.displayName
        #expect(WhereProviderPresentation.modelLabel(for: active, catalogName: name) == "glm 5.3 flash")
        #expect(asked.lines.sorted() == ["api.x.ai \(Self.xai)", "cloud-api.near.ai "],
                "near.ai's list is public: no key goes with it; grok's key goes only to grok")
    }

    /// protects: the review of the one-sheet change (2026-12-22). "autodetect keys" saved a recognised Anthropic key
    /// as a custom server with no model, so its first send had none. The key's own list names the first one.
    @Test func anAutodetectedAnthropicKeyIsSavedWithTheFirstModelOfItsOwnList() async throws {
        let lists = LiveCatalogStore(directory: nil, list: { source, _, _, _ in
            guard source == .anthropic else { return .failed(.offline) }
            return .connected([KnownModel(id: "claude-new", displayName: "Claude New", vendor: "Anthropic", price: ""),
                               KnownModel(id: "claude-old", displayName: "Claude Old", vendor: "Anthropic", price: "")])
        })
        let (m, store) = model(HostKeyWire(["api.anthropic.com": (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#)]))
        defer { cleanUp(store) }
        m.catalogStore = lists
        m.paste("ANTHROPIC_API_KEY=sk-ant-api03-TESTtestTESTtestTESTtestTESTtestTESTtestTESTtest0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQR-TESTtestAA\n")
        await m.checkAll()
        #expect(try m.save() == 1)
        await m.listing?.value

        let saved = try #require(store.providers.first { Provider.isAnthropicHost($0.openAIBaseURL?.host) })
        #expect(saved.model == "claude-new", "an Anthropic setup saved by autodetect has no model")
    }

    /// protects: the same review. Pasting the key again must not empty the model a saved Anthropic setup already has.
    @Test func anAutodetectedAnthropicKeyKeepsTheModelAlreadySaved() async throws {
        let lists = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        let (m, store) = model(HostKeyWire(["api.anthropic.com": (200, #"{"data":[{"id":"text-embedding-3-small"}]}"#)]))
        defer { cleanUp(store) }
        var had = Provider.anthropic
        had.id = UUID()
        had.model = "claude-kept"
        try store.connectProvider(had, apiKey: "sk-ant-old")
        m.catalogStore = lists
        m.paste("ANTHROPIC_API_KEY=sk-ant-api03-TESTtestTESTtestTESTtestTESTtestTESTtestTESTtest0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQR-TESTtestAA\n")
        await m.checkAll()
        if let row = m.rows.first, m.replaceQuestion(row) != nil { m.decideReplace(row.id, replace: true) }
        #expect(try m.save() == 1)
        await m.listing?.value

        let saved = try #require(store.providers.first { Provider.isAnthropicHost($0.openAIBaseURL?.host) })
        #expect(saved.model == "claude-kept", "the saved model was emptied")
    }
}
