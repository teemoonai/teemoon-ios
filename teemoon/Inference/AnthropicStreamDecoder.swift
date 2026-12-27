//
//  AnthropicStreamDecoder.swift
//  teemoon
//
//  Messages API SSE events → one turn (docs/ANTHROPIC_MESSAGES.md §4). `SSEStreamParser` hands it each `data:` object;
//  it never reads the `event:` name. Kit: conformance/anthropicmessages.json `streams`.
//

import Foundation

final class AnthropicStreamDecoder {

    /// What one event added that the reader shows or times: visible text and thinking text, in arrival order.
    struct Step: Equatable {
        var text = ""
        var reasoning = ""
    }

    struct StreamError: Equatable {
        let type: String?
        let message: String?
        /// The type's HTTP meaning, for the error copy (overloaded_error → 529).
        let status: Int?
    }

    static let errorStatus: [String: Int] = [
        "invalid_request_error": 400, "authentication_error": 401, "billing_error": 402, "permission_error": 403,
        "not_found_error": 404, "request_too_large": 413, "rate_limit_error": 429, "api_error": 500,
        "timeout_error": 504, "overloaded_error": 529,
    ]

    private(set) var messageID: String?
    private(set) var content = ""
    private(set) var reasoning = ""
    private(set) var stopReason: String?
    /// `message_stop` arrived: the counterpart of `[DONE]`.
    private(set) var terminated = false
    private(set) var error: StreamError?
    /// Cumulative: `message_start`'s, overwritten field by field by each `message_delta`.
    private(set) var usage: [String: Any] = [:]
    /// Finished tool_use blocks, keyed by block index (sorted keys are call order).
    private(set) var toolCalls: [Int: ToolCallState] = [:]

    private var blocks: [Int: [String: Any]] = [:]
    private var toolJSON: [Int: String] = [:]
    private var needsSeparator: Set<Int> = []
    /// How much of any call's arguments came so far, finished or not.
    private(set) var callBytes = 0

    /// Reads one `data:` object. After `message_stop` or an `error`, nothing more is read.
    @discardableResult
    func consume(_ event: [String: Any]) -> Step {
        var step = Step()
        guard !terminated, error == nil else { return step }
        switch event["type"] as? String ?? "" {
        case "message_start":
            let message = event["message"] as? [String: Any] ?? [:]
            messageID = message["id"] as? String
            for (k, v) in message["usage"] as? [String: Any] ?? [:] { usage[k] = v }
        case "content_block_start":
            guard let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { break }
            if block["type"] as? String == "tool_use" { toolJSON[index] = "" }
            if block["type"] as? String == "thinking", !reasoning.isEmpty, (block["thinking"] as? String ?? "").isEmpty {
                needsSeparator.insert(index)
            }
            blocks[index] = block
        case "content_block_delta":
            guard let index = event["index"] as? Int, var block = blocks[index] else { break }
            let delta = event["delta"] as? [String: Any] ?? [:]
            let blockType = block["type"] as? String
            switch delta["type"] as? String ?? "" {
            case "text_delta" where blockType == "text":
                let chunk = delta["text"] as? String ?? ""
                block["text"] = (block["text"] as? String ?? "") + chunk
                content += chunk
                step.text += chunk
            case "thinking_delta" where blockType == "thinking":
                let chunk = delta["thinking"] as? String ?? ""
                if !chunk.isEmpty {
                    if needsSeparator.remove(index) != nil {
                        reasoning += "\n\n"
                        step.reasoning += "\n\n"
                    }
                    reasoning += chunk
                    step.reasoning += chunk
                }
                block["thinking"] = (block["thinking"] as? String ?? "") + chunk
            case "signature_delta" where blockType == "thinking":
                block["signature"] = (block["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
            case "input_json_delta" where blockType == "tool_use":
                let part = delta["partial_json"] as? String ?? ""
                toolJSON[index, default: ""] += part
                callBytes += part.utf8.count
            default:
                break   // a new delta type: ignored
            }
            blocks[index] = block
        case "content_block_stop":
            guard let index = event["index"] as? Int, var block = blocks[index] else { break }
            needsSeparator.remove(index)
            if block["type"] as? String == "tool_use" {
                let fragments = toolJSON.removeValue(forKey: index) ?? ""
                let arguments = fragments.isEmpty ? "{}" : fragments   // near.ai sends one empty fragment for no input
                block["input"] = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) ?? [String: Any]()
                blocks[index] = block
                var call = ToolCallState()
                call.id = block["id"] as? String ?? ""
                call.name = block["name"] as? String ?? ""
                call.arguments = arguments
                toolCalls[index] = call
            }
        case "message_delta":
            if let delta = event["delta"] as? [String: Any], delta.keys.contains("stop_reason") {
                stopReason = delta["stop_reason"] as? String
            }
            for (k, v) in event["usage"] as? [String: Any] ?? [:] { usage[k] = v }
        case "message_stop":
            terminated = true
        case "error":
            let body = event["error"] as? [String: Any] ?? [:]
            let type = body["type"] as? String
            error = StreamError(type: type, message: body["message"] as? String, status: type.flatMap { Self.errorStatus[$0] })
        default:
            break   // ping, and event types added later
        }
        return step
    }

    // MARK: - The turn

    private func tokens(_ key: String) -> Int? { usage[key] as? Int }

    /// input + cache writes + cache reads, so cached ⊂ prompt as on the OpenAI wire (the card's cache %).
    var promptTokens: Int? {
        guard let input = tokens("input_tokens") else { return nil }
        return input + (tokens("cache_creation_input_tokens") ?? 0) + (tokens("cache_read_input_tokens") ?? 0)
    }
    var cachedTokens: Int? { tokens("cache_read_input_tokens") }
    var cacheWriteTokens: Int? { tokens("cache_creation_input_tokens") }
    var completionTokens: Int? { tokens("output_tokens") }

    /// The stop reason in the OpenAI reader's terms, for `HTTPTransport.turnEnd`: nil for a tool round, a pause, or
    /// anything unknown (`.none` once `message_stop` was seen).
    var finishReason: String? {
        switch stopReason ?? "" {
        case "end_turn", "stop_sequence": "stop"
        case "max_tokens", "model_context_window_exceeded": "length"
        case "refusal": "content_filter"
        default: nil
        }
    }

    /// The response's content in block order, as the next request of this turn echoes it. nil after an error.
    var assistantContent: [[String: Any]]? {
        guard error == nil else { return nil }
        return blocks.keys.sorted().compactMap { blocks[$0] }
    }

    /// `assistantContent` as `Sendable` bytes for `TurnOutput`.
    var assistantContentData: Data? {
        assistantContent.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
    }
}
