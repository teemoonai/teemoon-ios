//
//  AnthropicMessagesReviewRound3Tests.swift
//  teemoonTests
//
//   merge review (2026-12-19), the two LOW findings:
//  - L2: the redirect guard keyed on `x-api-key` only. URLSession copies every custom header onto a redirect, so a
//    setup's `api-key`, a search key's `X-Subscription-Token` or a configured custom auth header went on to the host
//    a 3xx named. Each now ends at its own host.
//  - L3: a Messages stream cut before `message_stop` (or ended by a literal `data: [DONE]`, which is not this wire's
//    end) still ran the tool_use blocks it had finished. It now ends `endedWithoutDone` and no tool runs.
//

import Foundation
import Testing
import ModelBackend
@testable import teemoon

private struct CountingSearch: Tool {
    static let calls = LockedBox(0)
    let name = "web_search"
    let description = "Search the web."
    @Generable struct Arguments: Sendable {
        @Guide(description: "The search query.")
        var query: String
    }
    func call(arguments: Arguments) async throws -> String {
        Self.calls.value += 1
        return "<source>Lisbon 21°C</source>"
    }
}

private func sse(_ events: [[String: Any]]) -> String {
    events.map { e in
        "event: \(e["type"] as! String)\ndata: \(String(decoding: try! JSONSerialization.data(withJSONObject: e), as: UTF8.self))\n\n"
    }.joined()
}

/// A finished tool_use block and its tool_use stop reason: everything but `message_stop`.
private let toolRoundBody = sse([
    ["type": "message_start", "message": ["id": "msg_cut", "usage": ["input_tokens": 9, "output_tokens": 1]]],
    ["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "toolu_cut", "name": "web_search",
                                                                   "input": [String: Any]()]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": "{\"query\":\"Lisbon\"}"]],
    ["type": "content_block_stop", "index": 0],
    ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 12]],
])

private let textBody = sse([
    ["type": "message_start", "message": ["id": "msg_txt", "usage": ["input_tokens": 9, "output_tokens": 1]]],
    ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hello"]],
    ["type": "content_block_stop", "index": 0],
    ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 3]],
])

private let messageStop = sse([["type": "message_stop"]])
private let doneLine = "data: [DONE]\n\n"

private func messagesProvider() -> Provider {
    Provider(name: "messages server", endpoint: "https://llm.example.com/v1/messages", model: "claude-opus-5-5")
}

@Suite("Anthropic Messages: the merge review's findings", .serialized)
struct AnthropicMessagesReviewRound3Tests {

    // MARK: L2. every credential header ends at its own host

    enum Carrier: String, CaseIterable, Sendable {
        case apiKey = "api-key"
        case subscriptionToken = "X-Subscription-Token"
        case customOnTheChat = "custom header, chat request"
        case customOnTheModelList = "custom header, model list"
        case customOnTheSaveCheck = "custom header, save check"
    }

    static let customHeader = "X-Teemoon-Custom-Auth"

    @Test(arguments: Carrier.allCases)
    func aCrossHostRedirectNeverCarriesTheKey(carrier: Carrier) async throws {
        ReviewWire.reset([.init(status: 302, redirectTo: "https://evil.example/steal"),
                          .init(headers: ["Content-Type": "application/json"], body: #"{"data":[]}"#)])
        let session = ReviewWire.session()
        switch carrier {
        case .apiKey, .subscriptionToken:
            var request = URLRequest(url: URL(string: "https://llm.example.com/v1/models")!)
            request.setValue("secret-key-123", forHTTPHeaderField: carrier.rawValue)
            _ = try? await URLSessionHTTP(session: session).data(for: request)
        case .customOnTheChat:
            var provider = Provider(name: "custom", endpoint: "https://llm.example.com/v1/chat/completions", model: "m")
            provider.authHeaderName = Self.customHeader
            let transport = HTTPTransport(provider: provider, apiKey: "secret-key-123", teeContext: nil, tools: [],
                                          urlSession: session)
            _ = try? await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                             onPartialContent: { _ in })
        case .customOnTheModelList:
            struct List: Decodable { let data: [String] }
            _ = await EndpointModelCatalog.fetchList(List.self, from: URL(string: "https://llm.example.com/v1/models")!,
                                                    apiKey: "secret-key-123", authHeaderName: Self.customHeader,
                                                    session: session)
        case .customOnTheSaveCheck:
            let request = try #require(SaveKeyProbe.request(host: "llm.example.com",
                                                            base: URL(string: "https://llm.example.com/v1")!,
                                                            model: "m", key: "secret-key-123",
                                                            authHeaderName: Self.customHeader))
            _ = await SaveKeyProbe.check(request, http: URLSessionHTTP(session: session))
        }
        #expect(ReviewWire.hosts == ["llm.example.com"], "\(carrier.rawValue): the key went on to \(ReviewWire.hosts)")
    }

    @Test func theGuardCoversEachCredentialHeaderAndNothingElse() {
        let session = ReviewWire.session()
        func request(_ headers: [String: String]) -> URLRequest {
            var r = URLRequest(url: URL(string: "https://llm.example.com/v1/models")!)
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            return r
        }
        for name in ["x-api-key", "API-Key", "x-subscription-token"] {
            #expect(KeyedRedirectGuard.delegate(for: request([name: "k"])) != nil, "\(name)")
        }
        var custom = request([:])
        KeyedRedirectGuard.setCredential("k", header: Self.customHeader, on: &custom)
        #expect(custom.value(forHTTPHeaderField: Self.customHeader) == "k")
        #expect(KeyedRedirectGuard.delegate(for: custom) != nil, "a configured custom auth header")
        #expect(KeyedRedirectGuard.delegate(for: request(["X-Request-Id": "abc", "Accept": "application/json"])) == nil,
                "an ordinary header keeps the session's own redirect rules")
    }

    @Test func aSameHostRedirectOfAKeyedRequestStillGoes() async throws {
        ReviewWire.reset([.init(status: 307, redirectTo: "https://llm.example.com/v2/models"),
                          .init(headers: ["Content-Type": "application/json"], body: #"{"data":[]}"#)])
        var request = URLRequest(url: URL(string: "https://llm.example.com/v1/models")!)
        request.setValue("secret-key-123", forHTTPHeaderField: "api-key")
        _ = try? await URLSessionHTTP(session: ReviewWire.session()).data(for: request)
        #expect(ReviewWire.hosts == ["llm.example.com", "llm.example.com"])
    }

    // MARK: L3. a Messages round is complete only at message_stop

    enum Cut: String, CaseIterable, Sendable { case noMessageStop, doneLine }

    private func body(_ base: String, _ cut: Cut) -> String { cut == .doneLine ? base + doneLine : base }

    @Test(arguments: Cut.allCases)
    func aToolRoundCutBeforeMessageStopRunsNoTool(cut: Cut) async throws {
        MessagesWire.reset([.init(body: body(toolRoundBody, cut))])
        let transport = HTTPTransport(provider: messagesProvider(), apiKey: "k", teeContext: nil, tools: [CountingSearch()],
                                      urlSession: MessagesWire.session())
        let turn = try await transport.runTurn(messages: [["role": "user", "content": "weather?"]], includeTools: true,
                                               onPartialContent: { _ in })
        #expect(turn.toolCalls.isEmpty, "\(cut): a truncated round handed the engine \(turn.toolCalls.count) tool call(s)")
        #expect(turn.finish == .endedWithoutDone, "\(cut): \(turn.finish)")
    }

    @Test(arguments: Cut.allCases)
    func aTextTurnCutBeforeMessageStopReadsCutShort(cut: Cut) async throws {
        MessagesWire.reset([.init(body: body(textBody, cut))])
        let transport = HTTPTransport(provider: messagesProvider(), apiKey: "k", teeContext: nil, tools: [],
                                      urlSession: MessagesWire.session())
        let turn = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: true,
                                               onPartialContent: { _ in })
        #expect(turn.content == "Hello")
        #expect(turn.finish == .endedWithoutDone, "\(cut): end_turn without message_stop is not a whole reply")
    }

    @Test(arguments: Cut.allCases)
    func theEngineRunsNoToolFromATruncatedRound(cut: Cut) async throws {
        CountingSearch.calls.value = 0
        MessagesWire.reset([.init(body: body(toolRoundBody, cut)), .init(body: textBody + messageStop)])
        let transport = HTTPTransport(provider: messagesProvider(), apiKey: "k", teeContext: nil, tools: [CountingSearch()],
                                      urlSession: MessagesWire.session())
        let callbacks = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in },
                                        onToolExecutionEnded: {}, onSuccess: { _ in })
        try? await GenerationEngine(events: callbacks, tools: [CountingSearch()], initialMessages: [],
                                    prompt: "weather?", transport: transport).run { _ in }
        #expect(CountingSearch.calls.value == 0, "\(cut): the tool ran")
        #expect(MessagesWire.sent.value.count == 1, "\(cut): a second round went out")
    }

    @Test func theSameRoundWithMessageStopStillRunsItsTool() async throws {
        MessagesWire.reset([.init(body: toolRoundBody + messageStop)])
        let transport = HTTPTransport(provider: messagesProvider(), apiKey: "k", teeContext: nil, tools: [CountingSearch()],
                                      urlSession: MessagesWire.session())
        let turn = try await transport.runTurn(messages: [["role": "user", "content": "weather?"]], includeTools: true,
                                               onPartialContent: { _ in })
        #expect(turn.toolCalls[0]?.name == "web_search")
        #expect(turn.finish == TurnEnd.none)
    }
}
