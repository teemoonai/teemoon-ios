//
//  AnthropicMessagesRequest.swift
//  teemoon
//
//  The Messages API request (docs/ANTHROPIC_MESSAGES.md §3, §8, §9): the engine's OpenAI-shape history mapped
//  to a body, and the allowlist that body must pass before it may go on the wire. Kit: conformance/anthropicmessages.json.
//

import Foundation

enum AnthropicMessagesRequest {

    static let version = "2026-10-21"
    static let path = "messages"
    /// The response's own content blocks, put on an assistant message by `GenerationEngine` for the echo.
    static let privateBlocksKey = "teemoon.anthropicContent"
    static let mediaTypes: Set<String> = ["image/gif", "image/jpeg", "image/png", "image/webp"]
    static let defaultMaxTokens = 16_000
    static let maxBreakpoints = 4

    enum Thinking: Equatable { case none, adaptive }

    enum MappingError: String, Error, Equatable {
        case imageURL, imageMediaType, unknownPart, lateSystem, unknownRole, turnOrder
    }

    struct Violation: Equatable, Hashable, CustomStringConvertible {
        let code: String
        let path: String
        var description: String { "\(code)@\(path)" }
    }

    struct Refused: Error, Equatable {
        let violations: [Violation]
    }

    /// The headers every request carries. Never `Authorization`, never `anthropic-beta`. `url`: where they go (KeyEntry.isClean).
    static func headers(apiKey: String, to url: URL? = nil) -> [String: String] {
        var headers = ["anthropic-version": version, "content-type": "application/json"]
        if KeyEntry.isClean(apiKey, at: url) { headers["x-api-key"] = apiKey }
        return headers
    }

    /// Adaptive thinking only where Anthropic's own /v1/models said the saved model supports it (its adapter is the one
    /// that sets `.thinking` from `capabilities.thinking.types.adaptive`). Elsewhere the field is omitted, never disabled.
    static func thinking(for provider: Provider) -> Thinking {
        Provider.isAnthropicHost(provider.openAIBaseURL?.host) && provider.modelCapabilities?.contains(.thinking) == true
            ? .adaptive : .none
    }

    // MARK: - Mapping

    /// `tools` are wire-ready client tools (`name`, `description`, `parameters`); `includeTools` false keeps them and
    /// adds `tool_choice: none`, because a changed `tools` invalidates the turn's thinking (§5.2).
    static func body(messages: [[String: Any]], tools: [[String: Any]], includeTools: Bool,
                     model: String, maxTokens: Int, thinking: Thinking) throws -> [String: Any] {
        var systemText: String?
        var start = 0
        while start < messages.count, messages[start]["role"] as? String == "system" {
            let text = messages[start]["content"] as? String ?? ""
            systemText = systemText.map { $0 + "\n\n" + text } ?? text
            start += 1
        }
        var turns: [(role: String, blocks: [[String: Any]])] = []
        for message in messages[start...] {
            var blocks: [[String: Any]] = []
            var role = "user"
            switch message["role"] as? String ?? "" {
            case "system":
                throw MappingError.lateSystem
            case "user":
                blocks = try userBlocks(message["content"])
            case "assistant":
                blocks = try assistantBlocks(message)
                role = "assistant"
            case "tool":
                blocks = [["type": "tool_result", "tool_use_id": message["tool_call_id"] as? String ?? "",
                           "content": message["content"] as? String ?? ""]]
            default:
                throw MappingError.unknownRole
            }
            if blocks.isEmpty { continue }
            if let last = turns.last, last.role == role {
                turns[turns.count - 1].blocks += blocks   // tool results, then the engine's notice: one user turn
            } else {
                turns.append((role, blocks))
            }
        }
        guard turns.first?.role == "user", turns.last?.role == "user" else { throw MappingError.turnOrder }

        var body: [String: Any] = ["model": model, "max_tokens": maxTokens, "stream": true]
        var wireMessages = turns.map { ["role": $0.role, "content": $0.blocks] as [String: Any] }
        var system: [[String: Any]]?
        if let systemText, !systemText.isEmpty { system = [["type": "text", "text": systemText]] }
        var wireTools: [[String: Any]]?
        if !tools.isEmpty {
            wireTools = tools.map { tool -> [String: Any] in
                ["name": tool["name"] as? String ?? "", "description": tool["description"] as? String ?? "",
                 "input_schema": tool["parameters"] ?? ["type": "object"]]
            }
            if !includeTools { body["tool_choice"] = ["type": "none"] }
        }
        if thinking == .adaptive { body["thinking"] = ["type": "adaptive", "display": "summarized"] }

        // Breakpoint 1: the end of the stable prefix (system, else the last tool). Breakpoint 2: the last block.
        if var s = system {
            s[s.count - 1]["cache_control"] = ["type": "ephemeral"]
            system = s
        } else if var t = wireTools {
            t[t.count - 1]["cache_control"] = ["type": "ephemeral"]
            wireTools = t
        }
        var lastTurn = wireMessages[wireMessages.count - 1]
        var lastBlocks = lastTurn["content"] as? [[String: Any]] ?? []
        lastBlocks[lastBlocks.count - 1]["cache_control"] = ["type": "ephemeral"]
        lastTurn["content"] = lastBlocks
        wireMessages[wireMessages.count - 1] = lastTurn

        body["messages"] = wireMessages
        if let system { body["system"] = system }
        if let wireTools { body["tools"] = wireTools }
        return body
    }

    private static func userBlocks(_ content: Any?) throws -> [[String: Any]] {
        if let text = content as? String { return text.isEmpty ? [] : [["type": "text", "text": text]] }
        var blocks: [[String: Any]] = []
        for part in content as? [[String: Any]] ?? [] {
            switch part["type"] as? String ?? "" {
            case "text":
                if let text = part["text"] as? String, !text.isEmpty { blocks.append(["type": "text", "text": text]) }
            case "image_url":
                blocks.append(try imageBlock((part["image_url"] as? [String: Any])?["url"] as? String ?? ""))
            default:
                throw MappingError.unknownPart
            }
        }
        return blocks
    }

    /// A remote URL would make the provider fetch it: refused before any body exists.
    private static func imageBlock(_ url: String) throws -> [String: Any] {
        guard url.hasPrefix("data:") else { throw MappingError.imageURL }
        let comma = url.firstIndex(of: ",") ?? url.endIndex
        let head = url[url.index(url.startIndex, offsetBy: 5)..<comma]
        let data = comma < url.endIndex ? String(url[url.index(after: comma)...]) : ""
        let media = String(head.split(separator: ";", omittingEmptySubsequences: false).first ?? "")
        guard head.hasSuffix(";base64"), mediaTypes.contains(media) else { throw MappingError.imageMediaType }
        return ["type": "image", "source": ["type": "base64", "media_type": media, "data": data]]
    }

    private static func assistantBlocks(_ message: [String: Any]) throws -> [[String: Any]] {
        if let echoed = message[privateBlocksKey] as? [[String: Any]] { return echoed }
        var blocks: [[String: Any]] = []
        if let text = message["content"] as? String, !text.isEmpty { blocks.append(["type": "text", "text": text]) }
        for call in message["tool_calls"] as? [[String: Any]] ?? [] {
            let fn = call["function"] as? [String: Any] ?? [:]
            let arguments = (fn["arguments"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "{}"
            let input = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) ?? [String: Any]()
            blocks.append(["type": "tool_use", "id": call["id"] as? String ?? "", "name": fn["name"] as? String ?? "",
                           "input": input])
        }
        return blocks
    }

    // MARK: - Bytes

    /// Sorted keys, compact, UTF-8, `/` as `\/`: the kit's `bodyBytes`.
    static func bytes(_ body: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    }

    // MARK: - Allowlist

    static let topLevel: Set<String> = ["cache_control", "max_tokens", "messages", "model", "stream", "system",
                                        "thinking", "tool_choice", "tools"]
    static let allowedHeaders: Set<String> = ["anthropic-version", "content-type", "x-api-key"]
    private static let userBlockFields: [String: Set<String>] = [
        "text": ["type", "text", "cache_control"], "image": ["type", "source", "cache_control"],
        "tool_result": ["type", "tool_use_id", "content", "is_error", "cache_control"],
    ]
    /// `caller` on tool_use is only ever `{"type":"direct"}` (both recorded wires); `citations` on text only empty or
    /// null (OpenRouter sends `[]`). teemoon asks for nothing citable and runs no server tool, so anything else is not
    /// its echo. Shapes: `checkAssistantBlock`.
    private static let assistantBlockFields: [String: Set<String>] = [
        "text": ["type", "text", "citations"], "thinking": ["type", "thinking", "signature"],
        "redacted_thinking": ["type", "data"], "tool_use": ["type", "id", "name", "input", "caller"],
    ]
    private static let serverToolPrefixes: [(prefix: String, code: String)] = [
        ("web_search_", "serverTool"), ("web_fetch_", "serverTool"), ("code_execution_", "serverTool"),
        ("computer_", "serverTool"), ("bash_", "serverTool"), ("text_editor_", "serverTool"), ("memory_", "serverTool"),
        ("tool_search_tool_", "serverTool"), ("browser_", "serverTool"), ("mcp_toolset", "mcpServers"),
    ]

    /// Every rule the request breaks. Empty means it may go on the wire.
    static func violations(headers: [String: String], body: [String: Any]) -> [Violation] {
        headerViolations(headers) + bodyViolations(body)
    }

    /// The transport runs this on the request's own headers once auth is set, not on `headers(apiKey:)`.
    static func headerViolations(_ headers: [String: String]) -> [Violation] {
        var out: [Violation] = []
        for name in headers.keys.sorted() {
            let lower = name.lowercased()
            if lower == "anthropic-beta" { out.append(.init(code: "betaHeader", path: "headers." + name)) }
            else if !allowedHeaders.contains(lower) { out.append(.init(code: "unknownHeader", path: "headers." + name)) }
        }
        return out
    }

    static func bodyViolations(_ body: [String: Any]) -> [Violation] {
        var out: [Violation] = []
        for key in body.keys.sorted() {
            if key == "mcp_servers" { out.append(.init(code: "mcpServers", path: key)) }
            else if key == "container" { out.append(.init(code: "container", path: key)) }
            else if !topLevel.contains(key) { out.append(.init(code: "unknownTopLevel", path: key)) }
        }
        if !isTrue(body["stream"]) { out.append(.init(code: "notStreaming", path: "stream")) }
        if let thinking = body["thinking"] {
            let t = thinking as? [String: Any] ?? [:]
            let display = t["display"] as? String ?? "summarized"
            let ok = t["type"] as? String == "adaptive" && Set(t.keys).isSubset(of: ["type", "display"])
                && (t["display"] == nil || t["display"] is String) && ["summarized", "omitted"].contains(display)
            if !ok { out.append(.init(code: "thinkingShape", path: "thinking")) }
        }
        if let choice = body["tool_choice"] {
            let c = choice as? [String: Any] ?? [:]
            if !(c.count == 1 && c["type"] as? String == "none") { out.append(.init(code: "toolChoice", path: "tool_choice")) }
        }
        let tools = shaped(body["tools"], at: "tools", code: "toolsShape", into: &out)
        for (k, tool) in tools {
            let type = tool["type"] as? String
            if tool["type"] != nil, type != "custom" {
                let code = serverToolPrefixes.first(where: { type?.hasPrefix($0.prefix) == true })?.code ?? "serverTool"
                out.append(.init(code: code, path: "tools.\(k)"))
            } else {
                if !Set(tool.keys).isSubset(of: ["name", "description", "input_schema", "cache_control", "type"]) {
                    out.append(.init(code: "unknownField", path: "tools.\(k)"))
                }
                checkCache(tool, at: "tools.\(k)", into: &out)
            }
        }
        for (k, block) in shaped(body["system"], at: "system", code: "systemShape", into: &out) {
            if block["type"] as? String != "text" || !Set(block.keys).isSubset(of: ["type", "text", "cache_control"]) {
                out.append(.init(code: "blockType", path: "system.\(k)"))
            } else {
                if !(block["text"] is String) { out.append(.init(code: "fieldType", path: "system.\(k)")) }
                checkCache(block, at: "system.\(k)", into: &out)
            }
        }
        checkCache(body, at: "", into: &out)
        if breakpoints(body) > maxBreakpoints { out.append(.init(code: "tooManyBreakpoints", path: "cache_control")) }
        for (m, message) in shaped(body["messages"], at: "messages", code: "messagesShape", into: &out) {
            // The role is the message's: checked once, whatever its content (empty or absent included).
            let role = message["role"] as? String ?? ""
            guard role == "user" || role == "assistant" else {
                out.append(.init(code: "role", path: "messages.\(m)"))
                continue
            }
            if !Set(message.keys).isSubset(of: ["role", "content"]) { out.append(.init(code: "unknownField", path: "messages.\(m)")) }
            let content: Any?
            if let text = message["content"] as? String { content = [["type": "text", "text": text]] } else { content = message["content"] }
            for (k, block) in shaped(content, at: "messages.\(m).content", code: "contentShape", into: &out) {
                let at = "messages.\(m).content.\(k)"
                if role == "user" { checkUserBlock(block, at: at, into: &out) } else { checkAssistantBlock(block, at: at, into: &out) }
            }
        }
        return out
    }

    /// `cache_control` markers where one can sit: the body, system blocks, tools, content blocks and a tool_result's
    /// blocks. A schema property or a text that spells the word is not one.
    static func breakpoints(_ body: [String: Any]) -> Int {
        func marked(_ x: Any) -> Int { (x as? [String: Any])?["cache_control"] == nil ? 0 : 1 }
        func list(_ x: Any?) -> [Any] { x as? [Any] ?? [] }
        var n = marked(body)
        for b in list(body["system"]) + list(body["tools"]) { n += marked(b) }
        for message in list(body["messages"]) {
            for block in list((message as? [String: Any])?["content"]) {
                n += marked(block)
                for inner in list((block as? [String: Any])?["content"]) { n += marked(inner) }
            }
        }
        return n
    }

    /// `value` as a list of objects, absent as empty. Not a list: one `code` at `at`; an element not an object: one at
    /// `at.k`, and it is skipped.
    private static func shaped(_ value: Any?, at: String, code: String,
                               into out: inout [Violation]) -> [(Int, [String: Any])] {
        guard let value else { return [] }
        guard let list = value as? [Any] else {
            out.append(.init(code: code, path: at))
            return []
        }
        return list.enumerated().compactMap { (k, item) -> (Int, [String: Any])? in
            if let object = item as? [String: Any] { return (k, object) }
            out.append(.init(code: code, path: "\(at).\(k)"))
            return nil
        }
    }

    /// A `cache_control` marker is exactly `{type: ephemeral}`: no ttl, no other type or JSON shape.
    private static func checkCache(_ object: [String: Any], at: String, into out: inout [Violation]) {
        guard let marker = object["cache_control"] else { return }
        let ok = (marker as? [String: Any]).map { $0.count == 1 && $0["type"] as? String == "ephemeral" } ?? false
        if !ok { out.append(.init(code: "cacheControlShape", path: at.isEmpty ? "cache_control" : at + ".cache_control")) }
    }

    private static func isTrue(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
        return n.boolValue
    }

    private static func checkSource(_ source: [String: Any], at: String, into out: inout [Violation]) {
        switch source["type"] as? String ?? "" {
        case "base64":
            if !mediaTypes.contains(source["media_type"] as? String ?? "") { out.append(.init(code: "imageMediaType", path: at)) }
            if !Set(source.keys).isSubset(of: ["type", "media_type", "data"]) { out.append(.init(code: "unknownField", path: at)) }
        case "url": out.append(.init(code: "imageURL", path: at))
        case "file": out.append(.init(code: "filesAPI", path: at))
        default: out.append(.init(code: "unknownSource", path: at))
        }
    }

    private static func checkUserBlock(_ block: [String: Any], at: String, nested: Bool = false,
                                       into out: inout [Violation]) {
        let type = block["type"] as? String ?? ""
        if type == "document" {
            let source = (block["source"] as? [String: Any])?["type"] as? String
            out.append(.init(code: source == "file" ? "filesAPI" : source == "url" ? "documentURL" : "blockType", path: at))
            return
        }
        guard let allowed = userBlockFields[type], !(nested && type == "tool_result") else {
            out.append(.init(code: "blockType", path: at))
            return
        }
        if !Set(block.keys).isSubset(of: allowed) { out.append(.init(code: "unknownField", path: at)) }
        if type == "text", !(block["text"] is String) { out.append(.init(code: "fieldType", path: at)) }
        checkCache(block, at: at, into: &out)
        if type == "image" { checkSource(block["source"] as? [String: Any] ?? [:], at: at + ".source", into: &out) }
        if type == "tool_result", !(block["content"] is String) {
            for (j, b) in shaped(block["content"], at: at + ".content", code: "contentShape", into: &out) {
                let innerAt = "\(at).content.\(j)"
                if ["text", "image"].contains(b["type"] as? String ?? "") {
                    checkUserBlock(b, at: innerAt, nested: true, into: &out)
                } else {
                    out.append(.init(code: "blockType", path: innerAt))
                }
            }
        }
    }

    private static func checkAssistantBlock(_ block: [String: Any], at: String, into out: inout [Violation]) {
        let type = block["type"] as? String ?? ""
        if type == "server_tool_use" || type.hasSuffix("_tool_result") {
            out.append(.init(code: "serverTool", path: at))
        } else if let allowed = assistantBlockFields[type] {
            // cache_control on a thinking block is a 400; teemoon places none on assistant blocks.
            if !Set(block.keys).isSubset(of: allowed) { out.append(.init(code: "unknownField", path: at)) }
            if (type == "text" && !(block["text"] is String))
                || (type == "thinking" && !(block["thinking"] is String && block["signature"] is String)) {
                out.append(.init(code: "fieldType", path: at))
            }
            if type == "tool_use", let caller = block["caller"],
               !((caller as? [String: Any]).map { $0.count == 1 && $0["type"] as? String == "direct" } ?? false) {
                out.append(.init(code: "callerShape", path: at))
            }
            if type == "text", let citations = block["citations"], !(citations is NSNull),
               (citations as? [Any])?.isEmpty != true {
                out.append(.init(code: "citationsShape", path: at))
            }
        } else {
            out.append(.init(code: "blockType", path: at))
        }
    }
}
