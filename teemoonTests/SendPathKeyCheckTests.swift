//
//  SendPathKeyCheckTests.swift
//  teemoonTests
//
//  protects: 3b (Android's hand check g, the 1.2.2 emulator run, 2026-12-22): a custom server whose model
//  list is open to anyone said "connected" for a wrong key and saved it; the first send met a 401. After the list
//  accepted a typed key the form POSTs `{}` once to the setup's own send address with the headers a send carries:
//  401, or a 400/403/422 that names the key as wrong, refuses the key; any other 403 is unchecked (the maintainer's
//  call, 2026-12-23); any other 400/422 takes it; anything else is as before. Never for a known provider, never without a
//  typed key. A home server is asked the same way (the review of 2026-12-23). Fake wires only.
//

import Foundation
import Testing
@testable import teemoon

private let wrongKey = #"{"error":{"message":"Incorrect API key provided: ba***."}}"#

@MainActor
@Suite("A custom server's send address checks a key its open list took")
struct SendPathKeyCheckTests {
    /// GET (the list check) answers 200 with one model; POST (the send address) answers `post`.
    final class OpenListWire: HTTPClient, @unchecked Sendable {
        let post: Int
        let postBody: String
        private let lock = NSLock()
        private var asked: [URLRequest] = []
        init(post: Int, body: String = #"{"error":"x"}"#) { self.post = post; postBody = body }
        var posts: [URLRequest] { lock.withLock { asked.filter { $0.httpMethod == "POST" } } }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            lock.withLock { asked.append(request) }
            let isPost = request.httpMethod == "POST"
            let body = isPost ? postBody : #"{"object":"list","data":[{"id":"m1","object":"model"}]}"#
            return (Data(body.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: isPost ? post : 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func form(_ address: String, key: String, store: ProviderStore, pick: ServerAPI.Choice? = nil,
                      header: String = "", start: AddEditProviderModel.CustomStart = .cloudKey,
                      kind: LocalServerKind = .unknown) async throws -> AddEditProviderModel {
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: start)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in kind },
            listOllama: { _ in .connected([KnownModel(id: "m1", displayName: "m1", vendor: "", price: "")]) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .connected([KnownModel(id: "m1", displayName: "m1", vendor: "", price: "")]) },
            loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.loadInitialValues()
        form.endpointHost = address
        form.endpointEdited(address)
        if let pick { form.pickAPI(pick) }
        form.apiKey = key
        await form.connect()
        form.authHeaderName = header
        form.name = "box"
        if form.model.isEmpty { form.model = "m1" }
        return form
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers { try? store.setCredential("", forProviderID: p.id); store.removeProvider(p) }
    }

    @Test(arguments: [(401, #"{"error":"x"}"#), (400, wrongKey), (403, wrongKey), (422, wrongKey)])
    func aKeyTheSendAddressRefusesIsNotSaved(status: Int, body: String) async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("api.example.com/v1", key: "bad", store: store)
        let wire = OpenListWire(post: status, body: body)
        form.keyCheckHTTP = wire
        #expect(await form.saveChecked() == false, "\(status): a refused key was saved")
        #expect(store.providers.isEmpty)
        #expect(form.keyRejected)
        let post = try #require(wire.posts.first, "no send-address check was made")
        #expect(wire.posts.count == 1)
        #expect(post.url?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer bad")
        #expect(post.httpBody == Data("{}".utf8))
    }

    /// protects: the review of 2026-12-23. A 403 for another reason (a firewall, no permission) read as a wrong key, so
    /// the place could not be saved at all; the form must not call it connected either.
    @Test(arguments: ["<html>Forbidden</html>", #"{"error":{"message":"Your API key does not have permission to use this model"}}"#])
    func a403ForAnotherReasonIsUncheckedAndSavesOnTheUsersWord(body: String) async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("api.example.com/v1", key: "maybe", store: store)
        try #require(form.connectedLine != nil, "precondition: the open list connected")
        let wire = OpenListWire(post: 403, body: body)
        form.keyCheckHTTP = wire
        #expect(await form.saveChecked() == false)
        #expect(form.keyUnchecked && !form.keyRejected)
        #expect(store.providers.isEmpty)
        #expect(form.connectedLine == nil && form.shownConn != .connected, "\"connected\" over an unchecked key")
        form.skipsKeyCheck = true   // "save without checking"
        #expect(await form.saveChecked())
        #expect(store.credential(for: try #require(store.providers.first)) == "maybe")
        #expect(wire.posts.count == 1, "saving without checking asked again")
    }

    @Test(arguments: [400, 422, 404, 500, 307])
    func anyOtherAnswerSavesAsBefore(status: Int) async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("api.example.com/v1", key: "good-key", store: store)
        let wire = OpenListWire(post: status)
        form.keyCheckHTTP = wire
        #expect(await form.saveChecked(), "\(status): not saved")
        #expect(wire.posts.count == 1)
    }

    // MARK: A home server (the review of 2026-12-23)

    /// protects: a home server with a key and an open model list said connected for a wrong key: only a public custom
    /// server's send address was asked. ollama's list carries no key at all, so its save asked nobody.
    @Test(arguments: ["192.168.1.5:8000/v1", "box.example-net.ts.net/v1", "box.local:8000/v1"], [LocalServerKind.unknown, .ollama])
    func aHomeServersWrongKeyIsNotSaved(address: String, kind: LocalServerKind) async throws {
        for start in [AddEditProviderModel.CustomStart.computer, .cloudKey] {
            let store = ProviderStore(inMemory: true)
            defer { cleanUp(store) }
            let form = try await form(address, key: "bad", store: store, start: start, kind: kind)
            try #require(form.isSelfHosted && form.localKind == kind, "precondition")
            let wire = OpenListWire(post: 401)
            form.keyCheckHTTP = wire
            #expect(await form.saveChecked() == false, "a refused key was saved")
            #expect(form.keyRejected && form.connectedLine == nil)
            #expect(store.providers.isEmpty)
            #expect(wire.posts.count == 1)
            #expect(wire.posts.first?.url?.path == "/v1/chat/completions")
            #expect(wire.posts.first?.value(forHTTPHeaderField: "Authorization") == "Bearer bad")
        }
    }

    /// A key the send address refused, saved again while that address says nothing (a 500): still refused.
    @Test(arguments: [LocalServerKind.unknown, .ollama])
    func aRefusedKeyIsNotSavedOnAServersSilence(kind: LocalServerKind) async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("192.168.1.5:8000/v1", key: "bad", store: store, start: .computer, kind: kind)
        form.keyCheckHTTP = OpenListWire(post: 401)
        #expect(await form.saveChecked() == false)
        form.keyCheckHTTP = OpenListWire(post: 500)
        #expect(await form.saveChecked() == false, "a refused key was saved")
        #expect(form.keyRejected && store.providers.isEmpty)
    }

    @Test(arguments: [LocalServerKind.unknown, .ollama])
    func aHomeServersRightKeyIsSaved(kind: LocalServerKind) async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("192.168.1.5:8000/v1", key: "good", store: store, start: .computer, kind: kind)
        form.keyCheckHTTP = OpenListWire(post: 400)
        #expect(await form.saveChecked())
        #expect(form.conn == .connected)
        #expect(store.credential(for: try #require(store.providers.first)) == "good")
    }

    @Test(arguments: [LocalServerKind.unknown, .ollama])
    func aHomeServerWithNoKeyTypedIsAskedNothing(kind: LocalServerKind) async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("192.168.1.5:8000/v1", key: "", store: store, start: .computer, kind: kind)
        let wire = OpenListWire(post: 401)
        form.keyCheckHTTP = wire
        #expect(await form.saveChecked())
        #expect(wire.posts.isEmpty, "no key was typed, and the send address was asked")
    }

    /// A rename of a saved home server is not a new key: its send address is not asked.
    @Test func aSavedHomeServersOwnKeyIsNotAskedAgain() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let box = Provider(name: "box", endpoint: "http://192.168.1.5:8000/v1/chat/completions", model: "m1",
                           requiresAPIKey: true)
        store.addProvider(box)
        try store.setCredential("saved", forProviderID: box.id)
        let form = AddEditProviderModel(mode: .edit(box))
        form.providerStore = store
        form.loadInitialValues()
        form.name = "the box"
        let wire = OpenListWire(post: 401)
        form.keyCheckHTTP = wire
        #expect(await form.saveChecked())
        #expect(wire.posts.isEmpty)
        #expect(store.providers.first?.name == "the box")
    }

    @Test func messagesGoesToItsOwnPathWithItsOwnHeaders() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = try await form("api.example.com/v1", key: "bad", store: store, pick: .messages)
        let wire = OpenListWire(post: 401)
        form.keyCheckHTTP = wire
        #expect(await form.saveChecked() == false)
        let post = try #require(wire.posts.first)
        #expect(post.url?.absoluteString == "https://api.example.com/v1/messages")
        #expect(post.value(forHTTPHeaderField: "x-api-key") == "bad")
        #expect(post.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aCustomHeaderGoesUnderThatHeader() {
        let request = SaveKeyProbe.sendPathRequest(endpoint: "https://api.example.com/v1/chat/completions", key: "k",
                                                   authHeaderName: "X-Box-Key")!
        #expect(request.value(forHTTPHeaderField: "X-Box-Key") == "k")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(KeyedRedirectGuard.delegate(for: request) is RefusesRedirects, "the check follows a redirect")
    }

    /// protects: a UI test's fake key made a real request to the send address: only the list check answered it itself.
    @Test func aUITestsKeyMakesNoRequest() async throws {
        let wire = OpenListWire(post: 401)
        let request = try #require(SaveKeyProbe.sendPathRequest(endpoint: "https://api.example.com/v1/chat/completions",
                                                                key: "k", authHeaderName: nil))
        let uitesting = ["teemoon", "--uitesting"]
        #expect(await SaveKeyProbe.checkSendPath(request, key: "sk-uitest-ok", http: wire, arguments: uitesting) == .accepted)
        #expect(await SaveKeyProbe.checkSendPath(request, key: "sk-uitest-bad", http: wire, arguments: uitesting) == .rejected)
        #expect(await SaveKeyProbe.checkSendPath(request, key: "sk-uitest-offline", http: wire, arguments: uitesting) == .unchecked)
        #expect(wire.posts.isEmpty, "a fake key was sent")
        #expect(await SaveKeyProbe.checkSendPath(request, key: "sk-uitest-ok", http: wire, arguments: ["teemoon"]) == .rejected,
                "control: any other launch asks")
        #expect(wire.posts.count == 1)
    }

    @Test func neverForAKnownProvider() async throws {
        let store = ProviderStore(inMemory: true)
        defer { cleanUp(store) }
        let form = AddEditProviderModel(mode: .add, initialPreset: .fireworks)
        form.providerStore = store
        form.loadInitialValues()
        form.apiKey = "fw-key-0123456789"
        form.name = "fw"
        let wire = OpenListWire(post: 401)
        form.keyCheckHTTP = wire
        _ = await form.saveChecked()
        #expect(wire.posts.isEmpty, "a known provider's send address was posted to")
    }
}
