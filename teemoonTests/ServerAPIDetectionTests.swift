//
//  ServerAPIDetectionTests.swift
//  teemoonTests
//
//  protects: a custom server is asked in the API it speaks, with the key only in the header that API uses, only at the
//  host the user typed (the maintainer's call, 2026-12-22: the custom server form handles both APIs). Anthropic is not a listed provider, and a setup saved from the beta preset keeps
//  working. Every request here goes to a recording fake: no live calls.
//

import Foundation
import Testing
@testable import teemoon

/// Answers each request from `script` in order and records what was asked.
private final class FakeServer: @unchecked Sendable {
    struct Answer { var status: Int; var body: String; var headers: [String: String] = [:] }
    private let lock = NSLock()
    private var script: [(URLRequest) -> Answer]
    private(set) var asked: [URLRequest] = []

    init(_ script: [(URLRequest) -> Answer]) { self.script = script }

    var send: ServerAPI.Send {
        { request in
            let answer: Answer = self.lock.withLock {
                self.asked.append(request)
                return self.script.isEmpty ? Answer(status: 500, body: "") : self.script.removeFirst()(request)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                           headerFields: answer.headers)!
            return (Data(answer.body.utf8), response)
        }
    }
}

private let openAIList = #"{"object":"list","data":[{"id":"glm-5","object":"model","owned_by":"x"}]}"#
private let messagesList = #"{"data":[{"id":"claude-sonnet-5","type":"model","display_name":"Claude Sonnet 5"}],"has_more":false}"#
private let unauthorized = #"{"error":"unauthorized"}"#

private func ok(_ body: String) -> (URLRequest) -> FakeServer.Answer { { _ in .init(status: 200, body: body) } }
private func status(_ code: Int, _ headers: [String: String] = [:]) -> (URLRequest) -> FakeServer.Answer {
    { _ in .init(status: code, body: unauthorized, headers: headers) }
}

@Suite("ServerAPI detection on the wire")
struct ServerAPIDetectionTests {
    let base = URL(string: "https://llm.example.com/v1")!

    @Test func anthropicsHostIsMessagesFromItsAddress() {
        #expect(ServerAPI.fromAddress("https://api.anthropic.com/v1") == .anthropicMessages)
        #expect(ServerAPI.fromAddress("https://api.anthropic.com") == .anthropicMessages)
        // A path ending /chat/completions wins even there.
        #expect(ServerAPI.fromAddress("https://api.anthropic.com/v1/chat/completions") == .openAIChat)
        #expect(Provider(name: "a", endpoint: "https://api.anthropic.com/v1/chat/completions", model: "m").wireFormat
                == .openAIChat)
    }

    @Test func anAddressEndingInMessagesIsMessages() {
        #expect(ServerAPI.fromAddress("https://llm.example.com/v1/messages") == .anthropicMessages)
        #expect(ServerAPI.fromAddress("https://llm.example.com/anthropic/messages/") == .anthropicMessages)
        #expect(ServerAPI.fromAddress("https://llm.example.com/v1") == nil)
    }

    @Test func aKnownMessagesServerIsAskedOnlyWithXAPIKey() async {
        let server = FakeServer([ok(messagesList)])
        let found = await ServerAPI.detect(baseURL: base, apiKey: "k-1", known: .anthropicMessages, send: server.send)
        #expect(found.wire == .anthropicMessages)
        #expect(found.authHeaderName == "x-api-key")
        #expect(server.asked.count == 1)
        #expect(server.asked[0].value(forHTTPHeaderField: "x-api-key") == "k-1")
        #expect(server.asked[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(server.asked[0].value(forHTTPHeaderField: "anthropic-version") != nil)
        guard case .connected(let models) = found.result else { Issue.record("not connected"); return }
        #expect(models.map(\.id) == ["claude-sonnet-5"])
    }

    @Test func aV1ServerWhoseListHasAnthropicsShapeIsMessages() async {
        let server = FakeServer([ok(messagesList), ok(messagesList)])
        let found = await ServerAPI.detect(baseURL: base, apiKey: "k-1", known: nil, send: server.send)
        #expect(found.wire == .anthropicMessages)
        #expect(found.authHeaderName == "x-api-key")
        // Bearer first; the list said Messages, so it was asked again the Messages way.
        #expect(server.asked.count == 2)
        #expect(server.asked[0].value(forHTTPHeaderField: "Authorization") == "Bearer k-1")
        #expect(server.asked[1].value(forHTTPHeaderField: "x-api-key") == "k-1")
        #expect(server.asked[1].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func theListShapeRule() {
        #expect(ServerAPI.isMessagesList(Data(messagesList.utf8)))
        #expect(!ServerAPI.isMessagesList(Data(openAIList.utf8)))
        #expect(!ServerAPI.isMessagesList(Data(#"{"data":[]}"#.utf8)))
        #expect(!ServerAPI.isMessagesList(Data(#"{"data":[{"id":"a","type":"model","object":"model"}]}"#.utf8)))
        #expect(!ServerAPI.isMessagesList(Data(#"{"data":[{"id":"a","type":"model"},{"id":"b"}]}"#.utf8)))
    }

    @Test func aServerThatOffersBothWorksEitherWay() async {
        let server = FakeServer([ok(openAIList)])
        let auto = await ServerAPI.detect(baseURL: base, apiKey: "k-1", known: nil, send: server.send)
        #expect(auto.wire == .openAIChat)
        #expect(auto.authHeaderName == nil)
        #expect(server.asked.count == 1)

        let chosen = FakeServer([ok(openAIList)])
        let messages = await ServerAPI.detect(baseURL: base, apiKey: "k-1",
                                              known: ServerAPI.Choice.messages.wire, send: chosen.send)
        #expect(messages.wire == .anthropicMessages)
        #expect(chosen.asked.count == 1)
        #expect(chosen.asked[0].value(forHTTPHeaderField: "Authorization") == nil)
        guard case .connected = messages.result else { Issue.record("not connected"); return }
    }

    @Test func aServerThatOnlyTakesXAPIKeyIsAskedTwiceAndRemembersTheHeader() async {
        let server = FakeServer([status(401), ok(openAIList), status(401)])
        let found = await ServerAPI.detect(baseURL: base, apiKey: "k-1", known: nil, send: server.send)
        #expect(found.wire == .openAIChat)
        #expect(found.authHeaderName == "x-api-key")
        //  9g: then once with no key, refused, so x-api-key really took it. The key went twice, no more.
        #expect(server.asked.count == 3)
        #expect(server.asked[1].value(forHTTPHeaderField: "x-api-key") == "k-1")
        #expect(server.asked[2].value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(server.asked[2].value(forHTTPHeaderField: "Authorization") == nil)
        guard case .connected = found.result else { Issue.record("not connected"); return }
    }

    @Test func aServerThatRefusesBothIsUnauthorisedAfterExactlyTwoAsks() async {
        let server = FakeServer([status(401), status(401), ok(openAIList)])
        let found = await ServerAPI.detect(baseURL: base, apiKey: "k-1", known: nil, send: server.send)
        #expect(found.result == .failed(.unauthorized))
        #expect(server.asked.count == 2, "no third try")
    }

    @Test func aRedirectIsAnAnswerNotAPlaceToSendTheKey() async {
        let server = FakeServer([status(302, ["Location": "https://elsewhere.example.net/v1/models"]), ok(openAIList)])
        let found = await ServerAPI.detect(baseURL: base, apiKey: "k-1", known: nil, send: server.send)
        if case .connected = found.result { Issue.record("a redirect must not connect") }
        #expect(server.asked.count == 1, "nothing is asked after a redirect, not even the other header")
        #expect(server.asked.allSatisfy { $0.url?.host == "llm.example.com" })
    }

    @Test func theLiveSessionFollowsNoRedirect() async {
        let from = URL(string: "https://llm.example.com/v1/models")!
        let task = URLSession.shared.dataTask(with: from)
        let response = HTTPURLResponse(url: from, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": "https://elsewhere.example.net/v1/models"])!
        var next = URLRequest(url: URL(string: "https://elsewhere.example.net/v1/models")!)
        next.setValue("k-1", forHTTPHeaderField: "x-api-key")
        let followed = await RefusesRedirects.shared.urlSession(.shared, task: task,
                                                                willPerformHTTPRedirection: response, newRequest: next)
        #expect(followed == nil)
        // Same host too: detection follows no redirect at all.
        let same = await RefusesRedirects.shared.urlSession(.shared, task: task, willPerformHTTPRedirection: response,
                                                            newRequest: URLRequest(url: URL(string: "https://llm.example.com/v2/models")!))
        #expect(same == nil)
    }

    @Test func theChoiceWinsAndAnUnknownWordIsAutomatic() {
        var p = Provider(name: "c", endpoint: "https://llm.example.com/v1/chat/completions", model: "m")
        #expect(p.wireFormat == .openAIChat)
        p.apiChoice = "messages"
        #expect(p.wireFormat == .anthropicMessages)
        p.apiChoice = "carrier-pigeon"
        #expect(p.wireFormat == .openAIChat)
        #expect(ServerAPI.Choice(stored: "chat-completions") == .chatCompletions)
        #expect(ServerAPI.Choice(stored: nil) == nil)
    }
}

@MainActor
@Suite("Custom server form: one API for the check, the save and the send")
struct CustomServerFormAPITests {

    private func form(found: ServerAPI.Found, asked: @escaping @Sendable (Provider.WireFormat?) -> Void = { _ in })
        -> AddEditProviderModel {
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        form.scheme = .https
        form.endpointHost = "llm.example.com/v1"
        form.apiKey = "k-1"
        var catalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown },
            listOllama: { _ in .failed(.offline) },
            listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) },
            loadedOllama: { _ in [] },
            loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        catalog.detectServer = { _, _, known in asked(known); return found }
        form.probeCatalog = catalog
        return form
    }

    private let claude = KnownModel(id: "claude-sonnet-5", displayName: "Claude Sonnet 5", vendor: "anthropic", price: "")

    @Test func aListFoundToBeMessagesSavesAsMessagesWithItsHeader() async {
        let form = form(found: .init(wire: .anthropicMessages, authHeaderName: "x-api-key", result: .connected([claude])))
        await form.probe(userInitiated: true)
        #expect(form.conn == .connected)
        #expect(form.apiWire == .anthropicMessages)
        #expect(form.savedEndpoint == "https://llm.example.com/v1/messages")
        #expect(form.authHeaderName == "x-api-key")
        #expect(form.apiFound == .messages)
        // The send reads the same answer.
        #expect(Provider(name: "c", endpoint: form.savedEndpoint, model: "m").wireFormat == .anthropicMessages)
    }

    @Test func editingTheAddressForgetsTheFoundAPIAndHeader() async {
        let form = form(found: .init(wire: .anthropicMessages, authHeaderName: "x-api-key", result: .connected([claude])))
        await form.probe(userInitiated: true)
        form.endpointHost = "other.example.com/v1"
        form.endpointEdited("other.example.com/v1")
        #expect(form.apiWire == .openAIChat)
        #expect(form.authHeaderName.isEmpty)
        #expect(form.savedEndpoint == "https://other.example.com/v1/chat/completions")
    }

    @Test func theChoiceUnderAdvancedIsAskedSavedAndWins() async {
        let seen = Recorder()
        let form = form(found: .init(wire: .anthropicMessages, authHeaderName: "x-api-key", result: .connected([claude])),
                        asked: { seen.add($0) })
        form.pickAPI(.messages)
        await form.probe(userInitiated: true)
        #expect(seen.values == [.anthropicMessages], "the choice is the known API the probe asks with")
        #expect(form.savedEndpoint.hasSuffix("/v1/messages"))
        form.pickAPI(.chatCompletions)
        #expect(form.savedEndpoint == "https://llm.example.com/v1/chat/completions")
        #expect(form.showsAPIChoice)
    }

    @Test func nearAIAndTheListedProvidersShowNoAPIRow() {
        let near = AddEditProviderModel(mode: .add, initialPreset: .nearAI)
        near.loadInitialValues()
        #expect(!near.showsAPIChoice)
        let grok = AddEditProviderModel(mode: .add, initialPreset: .grok)
        grok.loadInitialValues()
        #expect(!grok.showsAPIChoice)
    }

    @Test func anAnthropicKeyInAnEmptyCustomFormBringsAnthropicsAddress() {
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        form.loadInitialValues()
        form.paste("sk-ant-api03-abc")
        #expect(form.fullEndpoint == "https://api.anthropic.com/v1/messages")
        #expect(form.apiWire == .anthropicMessages)
        // An address already typed is the user's.
        let typed = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        typed.loadInitialValues()
        typed.endpointHost = "proxy.example.com/v1"
        typed.paste("sk-ant-api03-abc")
        #expect(typed.fullEndpoint == "https://proxy.example.com/v1")
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Provider.WireFormat?] = []
    func add(_ v: Provider.WireFormat?) { lock.withLock { stored.append(v) } }
    var values: [Provider.WireFormat?] { lock.withLock { stored } }
}

@MainActor
@Suite("Anthropic is not a listed provider")
struct AnthropicNotListedTests {

    /// What the 1.2.x beta preset saved: Anthropic's endpoint, its header, a model.
    private let beta = Provider(name: "Anthropic claude-sonnet-5", endpoint: "https://api.anthropic.com/v1/messages",
                                model: "claude-sonnet-5", authHeaderName: "x-api-key", supportsModelBrowsing: true)

    @Test func itIsInNoListButStillRecognised() {
        #expect(!Provider.presets.contains { $0.id == Provider.anthropic.id })
        #expect(Provider.recognised.contains { $0.id == Provider.anthropic.id })
        // : a recognised key goes to the table's anthropic, a custom server at the same address.
        #expect(KeyServer.anthropic.destination(KeyServer.anthropic.addresses[0]).endpoint == "https://api.anthropic.com/v1/messages")
        #expect(KeyServer.anthropic.label == "anthropic")
        #expect(!Provider.presets.map { $0.name.lowercased() }.contains("anthropic"))
    }

    @Test func aSavedBetaSetupSurvivesTheMove() throws {
        let snapshot = ProviderConfigProjection.snapshot(providers: [beta], currentProviderID: beta.id.uuidString)
        let stored = try JSONEncoder().encode(snapshot)
        #expect(!String(decoding: stored, as: UTF8.self).contains("apiChoice"), "nothing new is written for it")
        let read = ProviderConfigProjection.providers(from: try JSONDecoder().decode(ConfigSnapshot.self, from: stored))
        let back = try #require(read.providers.first)
        #expect(read.currentProviderID == beta.id.uuidString)
        #expect(back.endpoint == beta.endpoint)
        #expect(back.model == "claude-sonnet-5")
        #expect(back.authHeaderName == "x-api-key")
        #expect(back.wireFormat == .anthropicMessages)
        // Its key is stored by endpoint, which did not move.
        #expect(ProviderStore.endpointKey(back.endpoint) == ProviderStore.endpointKey(beta.endpoint))
        #expect(back.canonicalName == "anthropic")
        #expect(back.defaultModelRule != nil)
    }

    @Test func aSavedBetaSetupOpensInTheCustomServerForm() {
        let form = AddEditProviderModel(mode: .edit(beta))
        form.loadInitialValues()
        #expect(form.matchedCloudPreset == nil)
        #expect(form.showsAPIChoice)
        #expect(form.savedEndpoint == "https://api.anthropic.com/v1/messages")
        #expect(form.apiFound == .messages)
    }
}
