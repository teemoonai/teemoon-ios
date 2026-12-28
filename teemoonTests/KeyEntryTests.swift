//
//  KeyEntryTests.swift
//  teemoonTests
//
//  A provider is only ever sent a key entered for it (2026-12-27: a form saved and sent every key of a pasted line). The rule
//  from conformance/keyentry.json, which Android reads too; then every screen that takes a key, the store and the headers.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("A key entered for one provider", .serialized)
struct KeyEntryTests {

    struct Table: Decodable {
        let placeholders: [String]
        let notPlaceholders: [String]
        let cases: [Case]
        let stored: [Stored]
        let storable: [Storable]
        struct Case: Decodable { let note: String; let input: String; let place: String; let expect: Expect }
        struct Stored: Decodable { let stored: String; let at: String?; let sends: String? }
        struct Storable: Decodable { let key: String; let at: String; let may: Bool }
        enum Expect: Decodable, Equatable {
            case key(String), word(String)
            init(from decoder: Decoder) throws {
                if let word = try? decoder.singleValueContainer().decode(String.self) { self = .word(word); return }
                self = .key(try decoder.singleValueContainer().decode([String: String].self)["key"] ?? "")
            }
        }
    }

    private static func table() throws -> Table {
        try JSONDecoder().decode(Table.self, from: TestFixture.conformance("keyentry.json"))
    }

    private static func place(_ word: String) throws -> KeyEntry.Place {
        if word == "custom" { return .anyServer }
        if word == "home" { return .ownMachine }
        if let service = KeyService(rawValue: word) { return .service(service) }
        return .server(try #require(KeyProviderTable.servers.first { $0.label == word }, "\(word)"))
    }

    private static func address(_ place: KeyEntry.Place) -> URL? {
        switch place {
        case .service(let s): s.preset.flatMap { URL(string: $0.endpoint) }
        case .server(let s): s.addresses.first.flatMap { URL(string: $0.base) }
        case .ownMachine: URL(string: "http://192.168.1.20:8080/v1/chat/completions")
        case .anyServer: URL(string: "https://llm.example.com/v1/chat/completions")
        }
    }

    private static func said(_ taken: KeyEntry.Taken) -> Table.Expect {
        switch taken {
        case .key(let key): .key(key)
        case .empty: .word("empty")
        case .refused(.noKey): .word("no key")
        case .refused(.several): .word("several")
        case .refused(.another): .word("another")
        case .refused(.notAChatKey): .word("never")
        }
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theSharedCases() throws {
        let table = try Self.table()
        #expect(table.cases.count >= 115)
        for c in table.cases {
            let taken = KeyEntry.take(c.input, for: try Self.place(c.place))
            #expect(Self.said(taken) == c.expect, "\(c.note)")
            // What was taken is taken again as it is: a save judges what a paste filled in.
            if case .key(let key) = taken { #expect(KeyEntry.take(key, for: try Self.place(c.place)) == .key(key), "\(c.note)") }
        }
        for word in table.placeholders { #expect(KeyPaste.isPlaceholder(word), "\(word)") }
        for key in table.notPlaceholders { #expect(!KeyPaste.isPlaceholder(key), "\(key)") }
        for c in table.stored {
            let at = "\(c.stored.debugDescription) \(c.at ?? "")"
            #expect(KeyEntry.usable(c.stored, at: Self.address(try Self.place(c.at ?? "fireworks"))) == c.sends, "\(at)")
            if c.at != "custom", c.at != "home" { #expect(KeyEntry.usable(c.stored) == c.sends, "\(at)") }
        }
    }

    /// protects: spaces in a key only on the user's own machines; what an earlier version stored for a public one goes on as it is.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func whatMayBeStored() throws {
        for c in try Self.table().storable {
            #expect(KeyEntry.mayStore(c.key, for: Self.address(try Self.place(c.at))) == c.may, "\(c.key.debugDescription) \(c.at)")
        }
        for host in ["localhost", "127.0.0.1", "10.0.0.7", "192.168.1.20", "100.101.102.103", "studio.local", "box.example.ts.net"] {
            #expect(KeyEntry.Place.at("http://\(host):8080/v1") == .ownMachine, "\(host)")
        }
        #expect(KeyEntry.Place.at("https://10.0.0.7.example.com/v1") == .anyServer)
    }

    /// protects: autodetect never offers a placeholder, whatever its name: NVIDIA has no key check, so "save 1 key" stood beside
    /// `your-key-here` (2026-12-27). A paste of nothing else says "no keys found".
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func autodetectOffersNoPlaceholder() throws {
        for word in try Self.table().placeholders {
            for text in ["NVIDIA_API_KEY=\(word)", "FIREWORKS_API_KEY=\"\(word)\"", "MISTRAL_API_KEY: \(word)", word] {
                #expect(KeyPaste.parse(text).found.isEmpty, "\(text)")
            }
        }
        let mixed = KeyPaste.parse("NVIDIA_API_KEY=your-key-here\nFIREWORKS_API_KEY=\(Self.fw)\n")
        #expect(mixed.found.map(\.key) == [Self.fw] && mixed.ignoredLines == 1)
        let card = KeyPasteCard()
        card.arrived("NVIDIA_API_KEY=your-key-here")
        #expect(card.phase == .noKeysFound)
    }

    @Test func aFieldKnowsItsProviderByTheAddress() {
        for preset in Provider.presets {
            let service = KeyService.service(for: preset)
            #expect(service != nil && KeyEntry.Place.at(preset.endpoint) == service.map(KeyEntry.Place.service), "\(preset.name)")
        }
        #expect(KeyEntry.Place.at(Provider.anthropic.endpoint) == .server(.anthropic))
        #expect(KeyEntry.Place.at("https://proxy.example.com/v1") == .anyServer)
        #expect(KeyEntry.Place.at("") == .anyServer)
    }

    // MARK: - The screens

    private static let xai = AddKeysModelTests.xai, or1 = AddKeysModelTests.or1, nv = AddKeysModelTests.nv, fw = AddKeysModelTests.fw
    private static var line: String { "OPENROUTER_API_KEY=\(or1) XAI_API_KEY=\(xai)" }
    private static var env: String { "OPENROUTER_API_KEY=\(or1)\nFIREWORKS_API_KEY=\"\(fw)\"\nXAI_API_KEY=\(xai)\n" }

    private func form(_ preset: Provider, wire: KeyCheckWire) -> (AddEditProviderModel, ProviderStore, LockedBox<[String]>) {
        let store = ProviderStore(inMemory: true), listed = LockedBox<[String]>([])
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = store
        form.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, key, _ in listed.value.append(key); return .failed(.offline) }, loadedOllama: { _ in [] },
            loadedLMStudio: { _ in [] }, validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.apply(preset: preset)
        form.name = preset.name
        return (form, store, listed)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    /// protects: the fault itself, typed and pasted: two other providers' keys in NVIDIA's form. Nothing is filled, saved or asked.
    @Test func aFormTakesNoOtherProvidersKeys() async {
        let wire = KeyCheckWire(.status(200, "{}"))
        let (form, store, listed) = form(.nvidia, wire: wire)
        defer { cleanUp(store) }
        form.paste(Self.line)
        #expect(form.apiKey.isEmpty)
        #expect(form.keyFieldError == KeyAddCopy.pickOne("nvidia") && form.keyRejections == 1)
        form.apiKey = Self.line
        await form.probe()
        await form.probe(userInitiated: true)
        #expect(await form.saveChecked() == false)
        #expect(form.save() == false)
        form.skipsKeyCheck = true
        #expect(await form.saveChecked() == false)
        #expect(store.providers.isEmpty && wire.requests.isEmpty && listed.value.isEmpty)
    }

    @Test func aFormTakesItsOwnKeyOutOfTheText() async throws {
        let wire = KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        let (form, store, _) = form(.fireworks, wire: wire)
        defer { cleanUp(store) }
        form.paste(Self.env)
        #expect(form.apiKey == Self.fw)
        form.apiKey = "export FIREWORKS_API_KEY='\(Self.fw)'"   // typed, or pasted by the field's own menu
        #expect(await form.saveChecked())
        #expect(store.credential(for: try #require(store.providers.first)) == Self.fw)
        #expect(wire.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer \(Self.fw)"])
    }

    /// protects: one key of another provider is refused as autodetect refuses it; the key in the field stays.
    @Test func anotherProvidersKeyIsRefusedAndTheFieldStays() {
        let (form, store, _) = form(.fireworks, wire: KeyCheckWire(.offline))
        defer { cleanUp(store) }
        form.paste(Self.fw)
        form.paste(Self.xai)
        #expect(form.apiKey == Self.fw && form.keyRejections == 1)
        form.paste("sk-ant-admin01-TESTtest0123456789abcdef")
        #expect(form.keyFieldError == "not saved. admin keys can't chat.")
    }

    @Test func aServerOfTheUsersOwnTakesAnyOneWord() {
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        form.endpointHost = "llm.example.com/v1"
        form.paste("hunter2")
        #expect(form.apiKey == "hunter2")
        form.paste(Self.line)
        #expect(form.apiKey == "hunter2" && form.keyRejections == 1)
    }

    /// protects: a saved setup whose key looks like another's (saved before the rule) can still be renamed.
    @Test func aSavedKeyIsNotJudgedAgain() async throws {
        let wire = KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#))
        let (_, store, _) = form(.fireworks, wire: wire)
        defer { cleanUp(store) }
        var setup = Provider.fireworks
        setup.id = UUID()
        store.addProvider(setup)
        try store.setCredential("sk-an-older-kind-of-key", forProviderID: setup.id)
        let edit = AddEditProviderModel(mode: .edit(try #require(store.providers.first)))
        edit.providerStore = store
        edit.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        edit.keyCheckHTTP = wire
        edit.loadInitialValues()
        edit.name = "work"
        #expect(await edit.saveChecked())
        #expect(store.providers.first?.name == "work")
    }

    /// protects: the key card at send, the same: "save and send" stored a pasted .env over the saved key.
    @Test func theKeyCardTakesOnlyItsProvidersKey() async throws {
        let wire = KeyCheckWire(.status(200, #"{"data":[{"id":"text-embedding-3-small"}]}"#)), store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        store.addProvider(.nvidia)
        let card = KeyFixModel(kind: .rejected, provider: .nvidia, http: wire)
        card.paste(Self.line)
        #expect(card.key.isEmpty && card.rejections == 1 && card.refusedLine == KeyAddCopy.pickOne("nvidia"))
        card.key = Self.line
        #expect(await card.save(into: store) == false)
        #expect(store.credential(for: .nvidia).isEmpty && wire.requests.isEmpty)
        card.key = "NVIDIA_API_KEY=\(Self.nv)"
        #expect(await card.save(into: store))
        #expect(card.key == Self.nv && card.refusedLine == nil && store.credential(for: .nvidia) == Self.nv)
    }

    /// protects: the keychain refuses the key and the card says so, as the form does; the key stays, and the same tap saves it once
    /// the keychain works again.
    @Test func theKeyCardSaysThatTheKeychainRefused() async {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        store.addProvider(.nvidia)
        let real = store.storeKey
        store.storeKey = { _, _ in throw Keychain.KeychainError.saveFailed(-25308) }
        let card = KeyFixModel(kind: .rejected, provider: .nvidia, http: KeyCheckWire(.offline))
        card.key = Self.nv
        #expect(await card.save(into: store) == false)
        #expect(card.refusedLine == "couldn't save the api key" && card.key == Self.nv && card.canSave && card.rejections == 1)
        store.storeKey = real
        #expect(await card.save(into: store))
        #expect(card.refusedLine == nil && store.credential(for: .nvidia) == Self.nv)
    }

    @Test func theSearchCardTakesOnlyABraveKey() async {
        let asked = LockedBox<[String]>([]), accepted = LockedBox<[String]>([])
        let model = WebSearchOfferModel(checker: { asked.value.append($0); return .valid }, beat: {})
        await model.paste(Self.line, onAccepted: { accepted.value.append($0) })
        #expect(asked.value.isEmpty && accepted.value.isEmpty && model.key.isEmpty)
        await model.paste("BRAVE_SEARCH_API_KEY=\(AddKeysModelTests.bsa)", onAccepted: { accepted.value.append($0) })
        #expect(asked.value == [AddKeysModelTests.bsa] && accepted.value == [AddKeysModelTests.bsa])
    }

    /// protects: a key of the user's own server that worked in 1.2.1 keeps working (2026-12-27): llama.cpp takes any text for
    /// --api-key, so one with a space is typed, checked, stored and sent as it is. Never at a known provider.
    @Test func aKeyWithASpaceWorksAtTheUsersOwnServer() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let own = Provider(name: "my server", endpoint: "http://192.168.1.20:8080/v1/chat/completions", model: "m1")
        store.addProvider(own)
        store.addProvider(.fireworks)
        try Keychain.save("my secret", for: try #require(ProviderStore.keyAccount(for: own)))   // as 1.2.1 left it
        #expect(store.credential(for: own) == "my secret")
        try store.setCredential("another secret", forProviderID: own.id)
        #expect(store.credential(for: own) == "another secret")
        #expect(throws: Keychain.KeychainError.self) { try store.setCredential("my secret", forProviderID: Provider.fireworks.id) }
        #expect(throws: Keychain.KeychainError.self) { try store.setCredential("my secret \(Self.fw)", forProviderID: own.id) }
        let base = try #require(own.openAIBaseURL)
        let asked = SaveKeyProbe.request(host: base.host, base: base, model: "m1", key: "my secret", authHeaderName: nil)
        #expect(asked?.value(forHTTPHeaderField: "Authorization") == "Bearer my secret")
        let card = KeyFixModel(kind: .rejected, provider: own, http: KeyCheckWire(.offline))
        card.paste("my secret")
        #expect(card.key == "my secret" && card.rejections == 0)
        #expect(AnthropicMessagesRequest.headers(apiKey: "my secret", to: base)["x-api-key"] == "my secret")
        #expect(AnthropicMessagesRequest.headers(apiKey: "my secret", to: URL(string: "https://api.anthropic.com/v1"))["x-api-key"] == nil)
    }

    /// protects: the same key at a public server nobody knows: typed it is refused; stored there by 1.2.1 it is still sent, exactly as it
    /// was, and the setup can be renamed without losing it (2026-12-27).
    @Test func aKeyWithASpaceAtAPublicServerIsOnlyKept() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let theirs = Provider(name: "gateway", endpoint: "https://llm.example.com/v1/chat/completions", model: "m1"), url = theirs.openAIBaseURL
        store.addProvider(theirs)
        #expect(throws: Keychain.KeychainError.self) { try store.setCredential("my secret", forProviderID: theirs.id) }
        #expect(throws: Keychain.KeychainError.self) { try store.connectProvider(theirs, apiKey: "my secret") }
        let account = try #require(ProviderStore.keyAccount(for: theirs))
        try Keychain.save("my secret", for: account)
        #expect(store.credential(for: theirs) == "my secret")
        var request = URLRequest(url: try #require(url))
        KeyedRedirectGuard.setBearer("my secret", on: &request)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer my secret")

        let edit = AddEditProviderModel(mode: .edit(theirs))
        edit.providerStore = store
        edit.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        edit.keyCheckHTTP = KeyCheckWire(.offline)
        edit.loadInitialValues()
        edit.name = "renamed"
        #expect(await edit.saveChecked())
        #expect(store.providers.first?.name == "renamed" && store.credential(for: theirs) == "my secret")
        edit.apiKey = "another secret"
        #expect(await edit.saveChecked() == false)
        #expect(edit.keyRejections == 1 && store.credential(for: theirs) == "my secret")

        try Keychain.save("my secret \(Self.fw)", for: account)
        #expect(store.credential(for: theirs).isEmpty, "a known provider's key stands in it")
    }

    // MARK: - The hard stop

    private static let bad = ["a b", "a\nb", "a\r\nb", "a\tb", "a\u{0}b", "a\u{A0}b", "a\u{200B}b"]

    /// protects: whatever the caller, such text never reaches the keychain or a header.
    @Test func whatIsNoKeyIsNeverStoredNorPutIntoAHeader() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        store.addProvider(.fireworks)
        let url = try #require(URL(string: "https://api.fireworks.ai/inference/v1/models")), own = try #require(URL(string: "http://192.168.1.20:8080/v1"))
        for bad in Self.bad {
            #expect(throws: Keychain.KeychainError.self) { try store.setCredential(bad, forProviderID: Provider.fireworks.id) }
            #expect(throws: Keychain.KeychainError.self) { try store.connectProvider(.grok, apiKey: bad) }
            var request = URLRequest(url: url)
            KeyedRedirectGuard.setBearer(bad, on: &request)
            KeyedRedirectGuard.setKey(bad, header: "x-api-key", on: &request)
            KeyedRedirectGuard.setCredential(bad, header: "X-Mine", on: &request)
            #expect((request.allHTTPHeaderFields ?? [:]).isEmpty, "\(bad.debugDescription)")
            #expect(AnthropicMessagesRequest.headers(apiKey: bad)["x-api-key"] == nil)
            let base = try #require(URL(string: "https://api.fireworks.ai/inference/v1"))
            #expect(SaveKeyProbe.request(host: base.host, base: base, model: "m", key: bad, authHeaderName: nil) == nil)
            #expect(SaveKeyProbe.sendPathRequest(endpoint: "https://api.fireworks.ai/inference/v1/chat/completions", key: bad, authHeaderName: nil) == nil)
            #expect(await ProviderKeyValidator.validate(key: bad, endpoint: .openRouter, http: KeyCheckWire(.offline)) == .unauthorized)
            // A server of the user's own may have a key with a space inside; nothing else of these.
            #expect(KeyEntry.isClean(bad, at: own) == (bad == "a b"), "\(bad.debugDescription)")
            let brave = KeyCheckWire(.status(200, "{}"))
            #expect(await BraveWebSearchTool.checkKey(bad, http: brave) == .rejected)
            #expect(brave.requests.isEmpty)
        }
        #expect(store.credential(for: .fireworks).isEmpty && store.providers.map(\.id) == [Provider.fireworks.id])
    }

    /// protects: what an earlier version stored is handed to nobody. The send asks for a key before anything leaves (SendPrepTests:
    /// `mustRefuseMissingKey`), and a good key with a line end at its end still works.
    @Test func aBadKeyAnEarlierVersionStoredIsNone() throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        store.addProvider(.fireworks)
        let account = try #require(ProviderStore.keyAccount(for: .fireworks))
        try Keychain.save(Self.line, for: account)
        #expect(store.credential(for: .fireworks).isEmpty && !store.hasCredential(for: .fireworks))
        #expect(ChatViewModel.mustRefuseMissingKey(provider: .fireworks, credential: store.credential(for: .fireworks)))
        try Keychain.save(Self.fw + "\n", for: account)
        #expect(store.credential(for: .fireworks) == Self.fw)
    }

    /// protects: the transport itself, should one ever get there: refused as a rejected key, and no request is made.
    @Test func theTransportSendsNothingWithOne() async {
        let transport = HTTPTransport(provider: .fireworks, apiKey: Self.line, teeContext: nil, tools: [], urlSession: .shared)
        do {
            _ = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false, onPartialContent: { _ in })
            Issue.record("it was sent")
        } catch {
            #expect((error as? LLMError)?.httpStatus == 401 && (error as? LLMError)?.requestHeaders == nil)
        }
    }
}
