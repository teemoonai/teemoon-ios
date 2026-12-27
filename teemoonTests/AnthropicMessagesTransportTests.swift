//
//  AnthropicMessagesTransportTests.swift
//  teemoonTests
//
//  : the Messages wire through the real HTTPTransport and GenerationEngine, only the server stubbed.
//  What leaves (path, headers, bytes), what comes back (turn, echo, card usage), the errors, and the tool round's
//  echo of thinking and tool_use blocks (docs/ANTHROPIC_MESSAGES.md §3–§5).
//

import Foundation
import Testing
import ModelBackend
@testable import teemoon

/// Answers each request with the next scripted reply; records what was sent.
final class MessagesWire: URLProtocol, @unchecked Sendable {
    struct Reply { var status = 200; var contentType = "text/event-stream"; var body: String }
    struct Sent { let request: URLRequest; let body: Data }
    static let sent = LockedBox<[Sent]>([])
    static let script = LockedBox<[Reply]>([])
    static func reset(_ replies: [Reply]) { sent.value = []; script.value = replies }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MessagesWire.self]
        return URLSession(configuration: config)
    }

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
        Self.sent.value.append(Sent(request: request, body: data))
        guard index < Self.script.value.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = Self.script.value[index]
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": reply.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct KitSearch: Tool {
    let name = "web_search"
    let description = "Search the web."
    @Generable struct Arguments: Sendable {
        @Guide(description: "The search query.")
        var query: String
    }
    func call(arguments: Arguments) async throws -> String { "<source>Lisbon 21°C</source>" }
}

private func sse(_ events: [[String: Any]]) -> String {
    events.map { e in
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: e), as: UTF8.self)
        return "event: \(e["type"] as! String)\ndata: \(json)\n\n"
    }.joined()
}

private let textReply = sse([
    ["type": "message_start", "message": ["id": "msg_t", "usage": ["input_tokens": 12, "cache_read_input_tokens": 2048,
                                                                    "cache_creation_input_tokens": 0, "output_tokens": 1]]],
    ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
    ["type": "ping"],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Hello"]],
    ["type": "content_block_stop", "index": 0],
    ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 5]],
    ["type": "message_stop"],
])

/// A thinking block (summary + signature), a redacted one, and a tool_use carrying near.ai's `caller`.
private let toolRoundReply = sse([
    ["type": "message_start", "message": ["id": "msg_r", "usage": ["input_tokens": 600, "output_tokens": 1]]],
    ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "Search for it."]],
    ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "SIG_A"]],
    ["type": "content_block_stop", "index": 0],
    ["type": "content_block_start", "index": 1, "content_block": ["type": "redacted_thinking", "data": "REDACTED"]],
    ["type": "content_block_stop", "index": 1],
    ["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "toolu_1", "name": "web_search",
                                                                   "input": [String: Any](), "caller": ["type": "direct"]]],
    ["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "{\"query\":\"Lisbon\"}"]],
    ["type": "content_block_stop", "index": 2],
    ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 40]],
    ["type": "message_stop"],
])

private func anthropic(_ model: String = "claude-haiku-4-5", caps: ModelCapabilities? = nil,
                       endpoint: String = "https://api.anthropic.com/v1/messages") -> Provider {
    Provider(name: "anthropic", endpoint: endpoint, model: model, modelCapabilities: caps)
}

private func sentBody(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("Anthropic Messages transport", .serialized)
struct AnthropicMessagesTransportTests {

    @Test func plainChatLeavesAsTheKitsBytesToMessages() async throws {
        MessagesWire.reset([.init(body: textReply)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "sk-ant-api03-CONFORMANCE", teeContext: nil,
                                      tools: [], urlSession: MessagesWire.session(), effort: .thinkHarder,
                                      affinityID: "thread-1")
        let out = try await transport.runTurn(messages: [["role": "user", "content": "What is a tide pool?\n\n[Sent at 9:41 AM]"]],
                                              includeTools: true, onPartialContent: { _ in })
        let sent = try #require(MessagesWire.sent.value.first)
        #expect(sent.request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(sent.request.httpMethod == "POST")
        #expect(sent.request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-api03-CONFORMANCE")
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-version") == AnthropicMessagesRequest.version)
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == nil, "never Bearer on this wire")
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        // The allowlist judges the headers the app set (what checkMessagesHeaders sees); URLSession's framing is apart.
        let set = try #require(out.report.requestHeaders)
        let names = Set(set.keys.map { $0.lowercased() })
        #expect(names.isSubset(of: AnthropicMessagesRequest.allowedHeaders), "no affinity header: \(names)")
        let added = AnthropicKit.addedOnTheWay(sent: sent.request.allHTTPHeaderFields ?? [:], set: set)
        #expect(added.isSubset(of: AnthropicKit.urlSessionFraming), "URLSession added more than framing: \(added)")
        #expect(AnthropicKit.keptAsSet(sent: sent.request, set: set))
        guard let kit = try AnthropicKit.load() else { return }
        let plain = try #require((AnthropicKit.vectors(kit)["requests"] as? [[String: Any]])?.first { $0["name"] as? String == "plain-chat" })
        let expect = try #require(plain["expect"] as? [String: Any])
        #expect(String(decoding: sent.body, as: UTF8.self) == expect["bodyBytes"] as? String,
                "effort is never merged into this body")
    }

    /// Adaptive thinking only where Anthropic's own list said so; the title's max_tokens is the transport's override.
    @Test func chatWithSystemLeavesAsTheKitsBytes() async throws {
        guard let kit = try AnthropicKit.load() else { return }
        let vector = try #require((AnthropicKit.vectors(kit)["requests"] as? [[String: Any]])?.first { $0["name"] as? String == "chat-with-system" })
        let input = try #require(vector["input"] as? [String: Any])
        MessagesWire.reset([.init(body: textReply)])
        var provider = anthropic("claude-opus-5-5", caps: [.tools, .thinking])
        provider.extraParams = ["service_tier": "auto", "temperature": "0.7"]
        let transport = HTTPTransport(provider: provider, apiKey: "sk-ant-api03-CONFORMANCE", teeContext: nil,
                                      tools: [], urlSession: MessagesWire.session(), maxTokens: 64_000)
        _ = try await transport.runTurn(messages: input["messages"] as? [[String: Any]] ?? [], includeTools: true,
                                        onPartialContent: { _ in })
        let sent = try #require(MessagesWire.sent.value.first)
        #expect(String(decoding: sent.body, as: UTF8.self) == (vector["expect"] as? [String: Any])?["bodyBytes"] as? String,
                "extra parameters never reach this body")
    }

    @Test func thinkingIsAdaptiveOnlyOnAnthropicsOwnListsWord() {
        #expect(AnthropicMessagesRequest.thinking(for: anthropic(caps: [.thinking])) == .adaptive)
        #expect(AnthropicMessagesRequest.thinking(for: anthropic(caps: [.tools])) == .none)
        #expect(AnthropicMessagesRequest.thinking(for: anthropic(caps: nil)) == .none)
        let nearai = anthropic("anthropic/claude-haiku-5-5", caps: [.thinking], endpoint: "https://cloud-api.near.ai/v1/messages")
        #expect(AnthropicMessagesRequest.thinking(for: nearai) == .none, "near.ai's `reasoning` feature is not adaptive support")
    }

    @Test func aTextTurnReadsIntoTheTurnAndTheCard() async throws {
        MessagesWire.reset([.init(body: textReply)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [],
                                      urlSession: MessagesWire.session())
        let shown = LockedBox<[String]>([])
        let turn = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: true) {
            shown.value.append($0)
        }
        #expect(turn.content == "Hello")
        #expect(shown.value.last == "Hello")
        #expect(turn.finish == .stop)
        #expect(turn.toolCalls.isEmpty)
        #expect(turn.report.promptTokens == 12 + 2048, "input + cache writes + cache reads")
        #expect(turn.report.cachedTokens == 2048, "cached ⊂ prompt, so the card's cache % reads as on OpenAI")
        #expect(turn.report.isE2EEActive == false)
        #expect(turn.report.verify == nil, "no signature story on this wire")
        #expect(turn.completionTokens == 5)
    }

    @Test func aToolRoundCarriesItsBlocksForTheEcho() async throws {
        MessagesWire.reset([.init(body: toolRoundReply)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [KitSearch()],
                                      urlSession: MessagesWire.session())
        let turn = try await transport.runTurn(messages: [["role": "user", "content": "weather?"]], includeTools: true,
                                               onPartialContent: { _ in })
        #expect(turn.toolCalls[2]?.name == "web_search")
        #expect(turn.toolCalls[2]?.arguments == "{\"query\":\"Lisbon\"}")
        #expect(turn.reasoning == "Search for it.")
        #expect(turn.finish == TurnEnd.none)
        let blockData = try #require(turn.assistantBlocks)
        let blocks = try #require(try JSONSerialization.jsonObject(with: blockData) as? [[String: Any]])
        #expect(blocks.map { $0["type"] as? String } == ["thinking", "redacted_thinking", "tool_use"])
        #expect(blocks[0]["signature"] as? String == "SIG_A")
        #expect((blocks[2]["caller"] as? [String: String]) == ["type": "direct"], "kept as received")
    }

    /// The engine's second request echoes the round's blocks unchanged, then the tool_result, with `tools` byte-identical.
    @Test func theEngineEchoesThinkingAndToolUseWithinTheTurn() async throws {
        MessagesWire.reset([.init(body: toolRoundReply), .init(body: textReply)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [KitSearch()],
                                      urlSession: MessagesWire.session())
        let callbacks = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in },
                                        onToolExecutionEnded: {}, onSuccess: { _ in })
        try await GenerationEngine(events: callbacks, tools: [KitSearch()],
                                   initialMessages: [WireMessage(role: "system", content: "be brief")],
                                   prompt: "weather?", transport: transport).run { _ in }
        let sent = MessagesWire.sent.value
        try #require(sent.count == 2)
        let first = try sentBody(sent[0].body), second = try sentBody(sent[1].body)
        #expect(AnthropicKit.canonical(first["tools"] ?? [Any]()) == AnthropicKit.canonical(second["tools"] ?? [Any]()))
        let messages = try #require(second["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        let echoed = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(echoed.map { $0["type"] as? String } == ["thinking", "redacted_thinking", "tool_use"])
        #expect(echoed[0]["signature"] as? String == "SIG_A" && echoed[1]["data"] as? String == "REDACTED")
        #expect(echoed.allSatisfy { $0["cache_control"] == nil }, "never a breakpoint on an assistant block")
        let results = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(results.first?["type"] as? String == "tool_result")
        #expect(results.first?["tool_use_id"] as? String == "toolu_1")
        #expect(AnthropicMessagesRequest.violations(headers: AnthropicMessagesRequest.headers(apiKey: "k"), body: second).isEmpty)
        #expect(!String(decoding: sent[1].body, as: UTF8.self).contains(AnthropicMessagesRequest.privateBlocksKey))
    }

    /// Spent rounds keep `tools` and say `tool_choice: none`; the engine's notice joins the results' user turn.
    @Test func spentRoundsKeepToolsAndSayNone() async throws {
        MessagesWire.reset([.init(body: toolRoundReply), .init(body: textReply)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [KitSearch()],
                                      urlSession: MessagesWire.session())
        let callbacks = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in },
                                        onToolExecutionEnded: {}, onSuccess: { _ in })
        try await GenerationEngine(events: callbacks, tools: [KitSearch()], initialMessages: [], prompt: "weather?",
                                   transport: transport, maxToolRounds: 1).run { _ in }
        let sent = MessagesWire.sent.value
        try #require(sent.count == 2)
        let first = try sentBody(sent[0].body), second = try sentBody(sent[1].body)
        #expect(first["tool_choice"] == nil)
        #expect((second["tool_choice"] as? [String: String]) == ["type": "none"])
        let strip = { (b: [String: Any]) in AnthropicKit.canonical(AnthropicKit.withoutCacheControl(b["tools"] ?? [Any]())) }
        #expect(strip(first) == strip(second), "tools never change inside a turn (the prefix check)")
        let last = try #require((second["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
        #expect(last.map { $0["type"] as? String } == ["tool_result", "text"], "results first, then the notice")
    }

    @Test func anErrorEventAfterA200FailsTheTurnAsItsStatus() async throws {
        let failing = sse([
            ["type": "message_start", "message": ["id": "msg_e", "usage": ["input_tokens": 1, "output_tokens": 1]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Tide pools are"]],
            ["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": " never read"]],
        ])
        MessagesWire.reset([.init(body: failing)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [],
                                      urlSession: MessagesWire.session())
        do {
            _ = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: true,
                                            onPartialContent: { _ in })
            Issue.record("an error event must fail the turn")
        } catch let error as LLMError {
            #expect(error.httpStatus == 529)
            #expect(error.userMessage == "anthropic is busy right now. try again in a minute.")
            #expect(error.responseBody?.contains("never read") == false, "nothing after the error event is read")
        }
    }

    @Test(arguments: [(401, "authentication_error", "invalid x-api-key", true),
                      (402, "billing_error", "Your credit balance is too low", true),
                      (429, "rate_limit_error", "Number of request tokens has exceeded your per-minute rate limit", false),
                      (529, "overloaded_error", "Overloaded", false)])
    func anHTTPErrorIsWordedFromItsBody(status: Int, type: String, message: String, keyLine: Bool) async throws {
        let body = #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"},"request_id":"req_1"}"#
        MessagesWire.reset([.init(status: status, contentType: "application/json", body: body)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [],
                                      urlSession: MessagesWire.session())
        do {
            _ = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: true,
                                            onPartialContent: { _ in })
            Issue.record("HTTP \(status) must throw")
        } catch let error as LLMError {
            #expect(error.httpStatus == status)
            // "Busy" reads in plain words, the provider's own below them (the maintainer's call, 2026-12-23).
            let busy = [429: "anthropic isn't taking more requests right now. try again in a minute.", 529: "anthropic is busy right now. try again in a minute."]
            #expect(error.userMessage == busy[status] ?? "anthropic (http \(status)): \(message)")
            #expect(error.responseBody?.contains(message) == true)
            #expect(error.isKeyRejection == keyLine)
        }
        #expect(MessagesWire.sent.value.count == 1, "no automatic retry (§11 Q9)")
    }

    @Test func aBodyOutsideTheAllowlistNeverReachesTheWire() async throws {
        MessagesWire.reset([.init(body: textReply)])
        let transport = HTTPTransport(provider: anthropic(), apiKey: "k", teeContext: nil, tools: [],
                                      urlSession: MessagesWire.session())
        do {
            _ = try await transport.runTurn(
                messages: [["role": "user", "content": [["type": "text", "text": "this?"],
                                                        ["type": "image_url", "image_url": ["url": "https://example.org/a.png"]]]
                                                       as [[String: Any]]]],
                includeTools: true, onPartialContent: { _ in })
            Issue.record("a remote image must be refused")
        } catch let error as LLMError {
            #expect(error.underlyingError as? AnthropicMessagesRequest.MappingError == .imageURL)
        }
        #expect(MessagesWire.sent.value.isEmpty, "refused before the wire")
    }

    @Test func theOpenAIBodyNeverCarriesTheEchoKey() {
        let messages: [[String: Any]] = [["role": "assistant", "content": "x", AnthropicMessagesRequest.privateBlocksKey: [[String: Any]]()]]
        #expect(HTTPTransport.withoutPrivateKeys(messages).first?.keys.sorted() == ["content", "role"])
    }

    // MARK: recorded wires (conformance/anthropic-wire-via-*)

    /// near.ai f5: a tool_use with no input sends ONE empty `partial_json` (OpenRouter sends "{}"); both read as {}.
    @Test(arguments: ["anthropic-wire-via-nearai-nontee", "anthropic-wire-via-openrouter"])
    func aRecordedNoArgumentToolCallReadsAsAnEmptyObject(dir: String) throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/\(dir)/f5.response.sse")
        let raw = try String(contentsOf: url, encoding: .utf8)
        let parser = SSEStreamParser(hasTools: true, tools: [], wire: .anthropicMessages)
        var detected = false
        for line in raw.split(separator: "\n") {
            if parser.consume(Data((String(line) + "\n\n").utf8)).toolCallDetected { detected = true }
            if parser.sawDone { break }
        }
        #expect(detected)
        #expect(parser.toolCallStates.values.map(\.arguments) == ["{}"])
        let echo = try #require(parser.anthropic?.assistantContent)
        let body = try AnthropicMessagesRequest.body(
            messages: [["role": "user", "content": "time?"],
                       ["role": "assistant", "content": "", AnthropicMessagesRequest.privateBlocksKey: echo],
                       ["role": "tool", "tool_call_id": parser.toolCallStates.values.first?.id ?? "", "content": "noon"]],
            tools: [["name": "get_time", "description": "time", "parameters": ["type": "object"]]],
            includeTools: true, model: "claude-haiku-5-5", maxTokens: 16_000, thinking: .none)
        #expect(AnthropicMessagesRequest.violations(headers: AnthropicMessagesRequest.headers(apiKey: "k"), body: body).isEmpty,
                "the recorded block goes back out as it came")
    }
}
