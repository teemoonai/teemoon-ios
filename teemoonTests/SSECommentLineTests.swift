//
//  SSECommentLineTests.swift
//  teemoonTests
//
//  SSE comment lines through the real transport (pm 2026-12-09: android answered "127.0.0.1 sent an empty answer" on
//  marketing's fixture, ": " + 8 KB of x before each "data:" line). A short keep-alive as OpenRouter sends, an 8 KB
//  comment in its own event and inside the data's event, and an 8 KB data line.
//

import Foundation
import Testing
@testable import teemoon

@Suite("SSE comment lines", .serialized)
struct SSECommentLineTests {

    private func run(_ body: String) async throws -> TurnOutput {
        CannedReplyProtocol.body = body
        CannedReplyProtocol.contentType = "text/event-stream"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CannedReplyProtocol.self]
        let provider = Provider(name: "p", endpoint: "https://sse-comments.invalid/v1", model: "m")
        let t = HTTPTransport(provider: provider, apiKey: "k", teeContext: nil, tools: [],
                              urlSession: URLSession(configuration: config))
        return try await t.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                   onPartialContent: { _ in })
    }

    private func data(_ text: String) -> String { #"data: {"choices":[{"delta":{"content":"\#(text)"}}]}"# }
    private let stop = #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#
    private let comment8K = ": " + String(repeating: "x", count: 8192)

    @Test func aShortKeepAliveCommentIsSkipped() async throws {
        let body = ": keep-alive\n\n" + data("Hello") + "\n\n: OPENROUTER PROCESSING\n\n" + data(" there") + "\n\n"
            + stop + "\n\ndata: [DONE]\n\n"
        let out = try await run(body)
        #expect(out.content == "Hello there")
        #expect(out.finish == .stop)
    }

    @Test func an8KBCommentInItsOwnEventIsSkipped() async throws {
        let body = comment8K + "\n\n" + data("Hello") + "\n\n" + comment8K + "\n\n" + data(" there") + "\n\n"
            + stop + "\n\ndata: [DONE]\n\n"
        let out = try await run(body)
        #expect(out.content == "Hello there")
        #expect(out.finish == .stop)
    }

    /// Marketing's fixture: the comment is the event's first line, the data its second.
    @Test func an8KBCommentBeforeTheDataInOneEventIsSkipped() async throws {
        let body = comment8K + "\n" + data("Hello") + "\n\n" + comment8K + "\n" + data(" there") + "\n\n"
            + comment8K + "\n" + stop + "\n\n" + comment8K + "\ndata: [DONE]\n\n"
        let out = try await run(body)
        #expect(out.content == "Hello there")
        #expect(out.finish == .stop)
    }

    @Test func an8KBDataLineIsRead() async throws {
        let long = String(repeating: "y", count: 8192)
        let body = data(long) + "\n\n" + stop + "\n\ndata: [DONE]\n\n"
        let out = try await run(body)
        #expect(out.content == long)
        #expect(out.finish == .stop)
    }
}
