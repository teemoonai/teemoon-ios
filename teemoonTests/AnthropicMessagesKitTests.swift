//
//  AnthropicMessagesKitTests.swift
//  teemoonTests
//
//   (the maintainer, 2026-12-15: the release after 1.2.1). Every vector of conformance/anthropicmessages.json
//  (kit 0.1.1, docs/ANTHROPIC_MESSAGES.md) against the production mapper, checker, decoder and stream reader.
//  The kit is Python-generated (`make anthropicmessages-check`); Android runs the same JSON on the JVM.
//

import Foundation
import Testing
@testable import teemoon

enum AnthropicKit {
    /// The kit as parsed JSON, or nil where the source tree is not reachable (on a device).
    static func load(file: String = #filePath) throws -> [String: Any]? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/anthropicmessages.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    }

    static func vectors(_ kit: [String: Any]) -> [String: Any] { kit["vectors"] as? [String: Any] ?? [:] }

    /// Framing URLSession adds after the transport's header check (HTTPTransport.checkMessagesHeaders), never the app.
    /// The kit's allowlist judges what the app sets; it is not widened for these (the maintainer's call, 2026-12-19).
    static let urlSessionFraming: Set<String> = ["content-length", "accept-encoding"]

    /// Header names on the wire that the app did not set, lowercased.
    static func addedOnTheWay(sent: [String: String], set: [String: String]) -> Set<String> {
        Set(sent.keys.map { $0.lowercased() }).subtracting(set.keys.map { $0.lowercased() })
    }

    /// Every header the app set reached the wire with its value unchanged.
    static func keptAsSet(sent: URLRequest, set: [String: String]) -> Bool {
        set.allSatisfy { sent.value(forHTTPHeaderField: $0.key) == $0.value }
    }

    /// A conformance input → `AnthropicMessagesRequest.body`'s arguments.
    static func body(_ input: [String: Any]) throws -> [String: Any] {
        try AnthropicMessagesRequest.body(
            messages: input["messages"] as? [[String: Any]] ?? [],
            tools: input["tools"] as? [[String: Any]] ?? [],
            includeTools: input["includeTools"] as? Bool ?? true,
            model: input["model"] as? String ?? "",
            maxTokens: input["maxTokens"] as? Int ?? 0,
            thinking: input["thinking"] as? String == "adaptive" ? .adaptive : .none)
    }

    static func canonical(_ any: Any) -> String {
        guard JSONSerialization.isValidJSONObject(any),
              let data = try? JSONSerialization.data(withJSONObject: any, options: .sortedKeys) else { return "\(any)" }
        return String(decoding: data, as: UTF8.self)
    }

    static func withoutCacheControl(_ any: Any) -> Any {
        if let d = any as? [String: Any] { return d.filter { $0.key != "cache_control" }.mapValues(withoutCacheControl) }
        if let a = any as? [Any] { return a.map(withoutCacheControl) }
        return any
    }

    static func int(_ any: Any?) -> Int? { any is NSNull ? nil : any as? Int }
    static func string(_ any: Any?) -> String? { any is NSNull ? nil : any as? String }

    /// Each `data:` line's object, in order, as the wire carries them.
    static func events(_ raw: String) -> [[String: Any]] {
        raw.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line in
            let line = line.hasSuffix("\r") ? line.dropLast() : line
            guard line.hasPrefix("data:") else { return nil }
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            return try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        }
    }
}

@Suite("Anthropic Messages kit 0.1.1")
struct AnthropicMessagesKitTests {

    @Test func kitIsTheVersionThisCodeImplements() throws {
        guard let kit = try AnthropicKit.load() else { return }
        #expect(kit["kitVersion"] as? String == "0.1.2")
        let wire = try #require(kit["wire"] as? [String: Any])
        #expect(wire["encrypted"] as? Bool == false)
        #expect(wire["attested"] as? Bool == false)
        #expect((wire["headers"] as? [String: String])?["anthropic-version"] == AnthropicMessagesRequest.version)
        #expect(wire["path"] as? String == "/v1/" + AnthropicMessagesRequest.path)
        let mapping = try #require(kit["mapping"] as? [String: Any])
        #expect(mapping["privateKey"] as? String == AnthropicMessagesRequest.privateBlocksKey)
        let allow = try #require(kit["allowlist"] as? [String: Any])
        #expect(Set(allow["topLevel"] as? [String] ?? []) == AnthropicMessagesRequest.topLevel)
        #expect(Set(allow["headers"] as? [String] ?? []) == AnthropicMessagesRequest.allowedHeaders)
        #expect(allow["maxBreakpoints"] as? Int == AnthropicMessagesRequest.maxBreakpoints)
        #expect(Set((allow["imageSource"] as? [String: Any])?["media_type"] as? [String] ?? []) == AnthropicMessagesRequest.mediaTypes)
    }

    // MARK: requests

    @Test func everyRequestVectorMapsToItsBytes() throws {
        guard let kit = try AnthropicKit.load() else { return }
        let cases = try #require(AnthropicKit.vectors(kit)["requests"] as? [[String: Any]])
        #expect(cases.count == 7)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let input = try #require(c["input"] as? [String: Any])
            let expect = try #require(c["expect"] as? [String: Any])
            let body = try AnthropicKit.body(input)
            let bytes = String(decoding: try AnthropicMessagesRequest.bytes(body), as: UTF8.self)
            #expect(bytes == expect["bodyBytes"] as? String, "\(name): body bytes")
            let headers = AnthropicMessagesRequest.headers(apiKey: input["apiKey"] as? String ?? "")
            #expect(headers == expect["headers"] as? [String: String], "\(name): headers")
            #expect(AnthropicMessagesRequest.violations(headers: headers, body: body).isEmpty, "\(name): passes the checker")
            #expect(AnthropicMessagesRequest.breakpoints(body) <= 2, "\(name): teemoon places at most two breakpoints")
        }
    }

    @Test func cacheMarkersMoveButThePrefixHolds() throws {
        guard let kit = try AnthropicKit.load() else { return }
        let pair = try #require(AnthropicKit.vectors(kit)["cachePlacement"] as? [String: Any])
        let send1 = try #require(pair["send1"] as? [String: Any]), send2 = try #require(pair["send2"] as? [String: Any])
        let b1 = try AnthropicKit.body(try #require(send1["input"] as? [String: Any]))
        let b2 = try AnthropicKit.body(try #require(send2["input"] as? [String: Any]))
        #expect(String(decoding: try AnthropicMessagesRequest.bytes(b1), as: UTF8.self) == send1["bodyBytes"] as? String)
        #expect(String(decoding: try AnthropicMessagesRequest.bytes(b2), as: UTF8.self) == send2["bodyBytes"] as? String)
        #expect(AnthropicMessagesRequest.breakpoints(b1) == 2 && AnthropicMessagesRequest.breakpoints(b2) == 2)
        let s1 = AnthropicKit.canonical(AnthropicKit.withoutCacheControl(b1))
        let s2 = AnthropicKit.canonical(AnthropicKit.withoutCacheControl(b2))
        var shared = AnthropicKit.canonical(AnthropicKit.withoutCacheControl(b1["messages"] ?? [Any]()))
        shared.removeLast()   // through the last message both sends carry
        let end = try #require(s1.range(of: shared)).upperBound
        let prefix = String(s1[..<end])
        #expect(s2.hasPrefix(prefix))
        #expect(prefix.utf8.count == pair["sharedPrefixBytesWithoutMarkers"] as? Int)
    }

    // MARK: refusals

    @Test func everyRefusalVectorIsRefusedForItsReason() throws {
        guard let kit = try AnthropicKit.load() else { return }
        // The kit's own count, never a constant: round 2 grew it from 26 to 33 and a pinned number went stale.
        let cases = try #require(AnthropicKit.vectors(kit)["refusals"] as? [[String: Any]])
        #expect(!cases.isEmpty)
        let names = cases.map { $0["name"] as? String ?? "?" }
        #expect(Set(names).count == cases.count, "every refusal vector has its own name")
        var checked: [String] = []
        for (name, c) in zip(names, cases) {
            let expect = try #require(c["expect"] as? [String: Any], "\(name)")
            if let input = c["mapperInput"] as? [String: Any] {
                let error = try #require(AnthropicMessagesRequest.MappingError(rawValue: expect["mappingError"] as? String ?? ""),
                                         "\(name): unknown mappingError")
                #expect(throws: error, "\(name)") { try AnthropicKit.body(input) }
                checked.append(name)
                continue
            }
            let got = AnthropicMessagesRequest.violations(headers: c["headers"] as? [String: String] ?? [:],
                                                          body: c["body"] as? [String: Any] ?? [:])
            let want = (expect["violations"] as? [[String: String]] ?? []).map {
                AnthropicMessagesRequest.Violation(code: $0["code"] ?? "", path: $0["path"] ?? "")
            }
            #expect(!want.isEmpty, "\(name): a refusal vector must name what it refuses")
            #expect(got == want, "\(name)")
            checked.append(name)
        }
        #expect(checked == names, "every vector in the kit was checked")
    }

    /// Both recorded wires (near.ai non-TEE, OpenRouter) put `caller: {type: direct}` on every tool_use, and the echo is
    /// unchanged: the checker must let that block back out, or every tool round would refuse its own follow-up.
    @Test func anEchoedToolUseWithItsCallerPasses() throws {
        let echoed: [[String: Any]] = [["type": "tool_use", "id": "toolu_1", "name": "web_search",
                                        "input": [String: Any](), "caller": ["type": "direct"]]]
        let history: [[String: Any]] = [
            ["role": "user", "content": "hi"],
            ["role": "assistant", "content": "", AnthropicMessagesRequest.privateBlocksKey: echoed],
            ["role": "tool", "tool_call_id": "toolu_1", "content": "r"],
        ]
        let input: [String: Any] = ["model": "claude-opus-5-5", "maxTokens": 16_000, "thinking": "none",
                                    "includeTools": true, "tools": [[String: Any]](), "messages": history]
        var body = try AnthropicKit.body(input)
        #expect(AnthropicMessagesRequest.violations(headers: AnthropicMessagesRequest.headers(apiKey: "k"), body: body).isEmpty)
        var messages = body["messages"] as? [[String: Any]] ?? []
        let marked: [[String: Any]] = [["type": "tool_use", "id": "toolu_1", "name": "web_search",
                                        "input": [String: Any](), "cache_control": ["type": "ephemeral"]]]
        messages[1]["content"] = marked
        body["messages"] = messages
        #expect(AnthropicMessagesRequest.violations(headers: [:], body: body)
                == [.init(code: "unknownField", path: "messages.1.content.0")], "any other added field still refuses")
    }

    @Test func aLateSystemMessageAndAnAssistantLastThrow() {
        #expect(throws: AnthropicMessagesRequest.MappingError.lateSystem) {
            try AnthropicKit.body(["messages": [["role": "user", "content": "a"], ["role": "system", "content": "b"]] as [[String: Any]]])
        }
        #expect(throws: AnthropicMessagesRequest.MappingError.turnOrder) {
            try AnthropicKit.body(["messages": [["role": "user", "content": "a"], ["role": "assistant", "content": "b"]] as [[String: Any]]])
        }
    }

    // MARK: streams

    @Test func everyStreamVectorDecodesToItsTurn() throws {
        guard let kit = try AnthropicKit.load() else { return }
        let streams = try #require(AnthropicKit.vectors(kit)["streams"] as? [String: Any])
        let cases = try #require(streams["cases"] as? [[String: Any]])
        #expect(cases.count == 9)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let expect = try #require(c["expect"] as? [String: Any])
            let turn = try #require(expect["turn"] as? [String: Any])
            let decoder = AnthropicStreamDecoder()
            var texts: [String] = [], reasoning = ""
            for event in AnthropicKit.events(c["raw"] as? String ?? "") {
                let step = decoder.consume(event)
                if !step.text.isEmpty { texts.append(step.text) }
                reasoning += step.reasoning
            }
            #expect(texts == (expect["textDeltas"] as? [String] ?? []).filter { !$0.isEmpty }, "\(name): text deltas")
            #expect(reasoning == (expect["reasoningDeltas"] as? [String] ?? []).joined(), "\(name): reasoning deltas")
            #expect(decoder.content == turn["content"] as? String, "\(name): content")
            #expect(decoder.reasoning == turn["reasoning"] as? String, "\(name): reasoning")
            let calls = decoder.toolCalls.keys.sorted().map { i -> [String: Any] in
                let call = decoder.toolCalls[i]!
                return ["index": i, "id": call.id, "name": call.name, "arguments": call.arguments]
            }
            #expect(AnthropicKit.canonical(calls) == AnthropicKit.canonical(turn["toolCalls"] ?? [Any]()), "\(name): tool calls")
            #expect(decoder.stopReason == AnthropicKit.string(turn["stopReason"]), "\(name): stop reason")
            #expect(decoder.messageID == AnthropicKit.string(turn["messageID"]), "\(name): message id")
            #expect(decoder.promptTokens == AnthropicKit.int(turn["promptTokens"]), "\(name): prompt tokens")
            #expect(decoder.cachedTokens == AnthropicKit.int(turn["cachedTokens"]), "\(name): cached tokens")
            #expect(decoder.cacheWriteTokens == AnthropicKit.int(turn["cacheWriteTokens"]), "\(name): cache writes")
            #expect(decoder.completionTokens == AnthropicKit.int(turn["completionTokens"]), "\(name): completion tokens")
            if let error = expect["error"] as? [String: Any] {
                #expect(decoder.error == .init(type: AnthropicKit.string(error["type"]), message: AnthropicKit.string(error["message"]),
                                               status: AnthropicKit.int(error["status"])), "\(name): error")
                #expect(decoder.assistantContent == nil, "\(name): a failed turn echoes nothing")
            } else {
                #expect(decoder.error == nil, "\(name)")
                let finish = HTTPTransport.turnEnd(finishReason: decoder.finishReason, streamed: true, sawDone: decoder.terminated)
                #expect(finish.rawValue == AnthropicKit.string(turn["finish"]), "\(name): finish")
                #expect((finish == .length) == (turn["wasTruncated"] as? Bool), "\(name): truncated")
                #expect(AnthropicKit.canonical(decoder.assistantContent ?? []) == AnthropicKit.canonical(turn["assistantContent"] ?? [Any]()),
                        "\(name): the echo")
            }
        }
    }

    /// The same raw streams through `SSEStreamParser`, fed line by line exactly as `HTTPTransport` feeds it.
    @Test func everyStreamVectorReadsThroughTheParser() throws {
        guard let kit = try AnthropicKit.load() else { return }
        let streams = try #require(AnthropicKit.vectors(kit)["streams"] as? [String: Any])
        for c in try #require(streams["cases"] as? [[String: Any]]) {
            let name = c["name"] as? String ?? "?"
            let expect = try #require(c["expect"] as? [String: Any])
            let turn = try #require(expect["turn"] as? [String: Any])
            let parser = SSEStreamParser(hasTools: true, tools: [], wire: .anthropicMessages)
            var detected = false
            for line in (c["raw"] as? String ?? "").split(separator: "\n") {
                if parser.consume(Data((String(line) + "\n\n").utf8)).toolCallDetected { detected = true }
                if parser.sawDone || parser.streamFailed { break }
            }
            let sawDoneOnWire = parser.sawDone
            if expect["error"] is [String: Any] {
                #expect(parser.streamFailed, "\(name): the turn fails")
                #expect(parser.accumulatedContent == turn["content"] as? String, "\(name): what streamed before it")
                continue
            }
            if !detected, parser.consume(Data("data: [DONE]\n\n".utf8)).toolCallDetected { detected = true }
            #expect(parser.accumulatedContent == turn["content"] as? String, "\(name): content")
            #expect(parser.visibleContent == turn["content"] as? String, "\(name): nothing elided on this wire")
            #expect(parser.accumulatedReasoning == turn["reasoning"] as? String, "\(name): reasoning")
            #expect(detected == !(turn["toolCalls"] as? [Any] ?? []).isEmpty, "\(name): tool round")
            #expect(parser.toolCallStates.keys.sorted().map { parser.toolCallStates[$0]!.arguments }
                    == (turn["toolCalls"] as? [[String: Any]] ?? []).map { $0["arguments"] as? String ?? "" }, "\(name): arguments")
            #expect(parser.chatCompletionID == AnthropicKit.string(turn["messageID"]), "\(name)")
            #expect(parser.promptTokens == AnthropicKit.int(turn["promptTokens"]), "\(name): card prompt")
            #expect(parser.cachedTokens == AnthropicKit.int(turn["cachedTokens"]), "\(name): card cache")
            let finish = HTTPTransport.turnEnd(finishReason: parser.lastFinishReason, streamed: true, sawDone: sawDoneOnWire)
            #expect(finish.rawValue == AnthropicKit.string(turn["finish"]), "\(name): finish")
        }
    }

    // MARK: HTTP errors

    /// The kit's error bodies through the production error line (the same `apiErrorMessage` every provider uses).
    /// teemoon does not retry (§11 Q9), so `retry-after` and `request-id` are read by nothing yet.
    @Test func everyHTTPErrorVectorReadsAsItsMessage() throws {
        guard let kit = try AnthropicKit.load() else { return }
        let errors = try #require(AnthropicKit.vectors(kit)["httpErrors"] as? [String: Any])
        for c in try #require(errors["cases"] as? [[String: Any]]) {
            let expect = try #require(c["expect"] as? [String: Any])
            let status = try #require(c["status"] as? Int)
            let line = apiErrorMessage(from: c["body"] as? String ?? "", httpStatus: status, provider: "anthropic")
            #expect(line == "anthropic (http \(status)): \(expect["message"] as? String ?? "")")
            let type = try #require(expect["type"] as? String)
            #expect(AnthropicStreamDecoder.errorStatus[type] == status, "\(type) means \(status) in the stream too")
        }
    }
}
