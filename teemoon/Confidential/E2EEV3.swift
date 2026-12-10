//
//  E2EEV3.swift
//  teemoon
//
//  near.ai E2EE v3 (docs/E2EE_V3.md): the request AAD and field labels, and the strict reply opener.
//  Written from near.ai's protocol doc (inference-proxy docs/e2ee.md); nothing here is copied from its SDK.
//

import CryptoKit
import Foundation

enum E2EEV3 {
    /// The only version a sealed request carries. No answer from the server sends v2: near.ai defines no trusted
    /// "v3 unsupported" signal (docs/E2EE_V3.md "Downgrade rule"). Do not add a fallback here or in the transport.
    static let version = "3"
    static let domain = Data("nearai-e2ee-request-v3".utf8)
}

enum E2EESuite: UInt8 {
    case ecdsa = 1
    case ed25519 = 2
}

/// The v3 request field labels. `[]` is literal: every array position shares its label.
enum E2EEFieldLabel: String, CaseIterable {
    case messagesContent = "messages[].content"
    case messagesReasoningContent = "messages[].reasoning_content"
    case messagesReasoning = "messages[].reasoning"
    case messagesName = "messages[].name"
    case messagesRefusal = "messages[].refusal"
    case messagesAudioData = "messages[].audio.data"
    case toolCallName = "messages[].tool_calls[].function.name"
    case toolCallArguments = "messages[].tool_calls[].function.arguments"
    case messageFunctionCallName = "messages[].function_call.name"
    case messageFunctionCallArguments = "messages[].function_call.arguments"
    case toolName = "tools[].function.name"
    case toolDescription = "tools[].function.description"
    case toolParameters = "tools[].function.parameters"
    case toolChoiceName = "tool_choice.function.name"
    case functionCallName = "function_call.name"
}

/// `"nearai-e2ee-request-v3" ‖ suite ‖ reply public key`. Never empty, so a v3 field can't be sealed without it.
struct E2EERequestAAD: Equatable {
    let prefix: Data

    init(suite: E2EESuite, replyPublicKey: Data) throws {
        var key = Data(replyPublicKey)
        switch suite {
        case .ed25519:
            guard key.count == 32 else { throw E2EEError.invalidKeyLength }
        case .ecdsa:
            if key.count == 64 { key.insert(0x04, at: 0) }
            guard key.count == 65, key.first == 0x04 else { throw E2EEError.invalidKeyLength }
        }
        prefix = E2EEV3.domain + Data([suite.rawValue]) + key
    }

    func field(_ label: E2EEFieldLabel) -> Data {
        prefix + Data([0]) + Data(label.rawValue.utf8)
    }
}

/// Opens a v3 reply (JSON or one SSE line) strictly: every protected container must have its type and every protected
/// value must open, or the whole reply is refused. Replies use empty AAD. Never pass ciphertext through on failure.
struct E2EEReplyOpener {
    let peer: E2EEPeer

    func openChat(_ body: [String: Any], streaming: Bool) throws -> [String: Any] {
        var out = body
        guard let choices = try array(body["choices"], "choices") else { return out }
        out["choices"] = try choices.enumerated().map { i, raw -> Any in
            let path = "choices[\(i)]"
            guard var choice = raw as? [String: Any] else { throw E2EEError.malformedReply(path) }
            let key = streaming ? "delta" : "message"
            if let message = try object(choice[key], "\(path).\(key)") {
                choice[key] = try openMessage(message, path: "\(path).\(key)", streaming: streaming)
            }
            if let logprobs = try object(choice["logprobs"], "\(path).logprobs") {
                var opened = logprobs
                for list in ["content", "refusal"] {
                    if let entries = try array(logprobs[list], "\(path).logprobs.\(list)") {
                        opened[list] = try openLogprobs(entries, path: "\(path).logprobs.\(list)")
                    }
                }
                choice["logprobs"] = opened
            }
            return choice
        }
        return out
    }

    /// One SSE line. Comments, `event:` lines, empty data and `[DONE]` pass; a chunk without `choices` passes.
    func openSSELine(_ line: String) throws -> String {
        guard line.hasPrefix("data:") else { return line }
        var payload = line.dropFirst(5)
        if payload.first == " " { payload = payload.dropFirst() }
        let data = String(payload)
        if data.isEmpty || data == "[DONE]" { return line }
        guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)),
              let chunk = json as? [String: Any] else { throw E2EEError.malformedReply("SSE data") }
        guard chunk["choices"] != nil, !(chunk["choices"] is NSNull) else { return line }
        let opened = try openChat(chunk, streaming: true)
        let bytes = try JSONSerialization.data(withJSONObject: opened, options: [.withoutEscapingSlashes])
        return "data: " + String(decoding: bytes, as: UTF8.self)
    }

    private func openMessage(_ message: [String: Any], path: String, streaming: Bool) throws -> [String: Any] {
        var m = message
        switch message["content"] {
        case nil, is NSNull: break
        case let text as String: m["content"] = try open(text, "\(path).content")
        case let parts as [Any]:
            m["content"] = try parts.enumerated().map { i, raw -> Any in
                guard let part = raw as? [String: Any] else { throw E2EEError.malformedReply("\(path).content[\(i)]") }
                return try strings(["text"], in: part, path: "\(path).content[\(i)]")
            }
        default: throw E2EEError.malformedReply("\(path).content")
        }
        m = try strings(["reasoning_content", "reasoning", "refusal"], in: m, path: path)
        if let audio = try object(message["audio"], "\(path).audio") {
            m["audio"] = try strings(["data"], in: audio, path: "\(path).audio")
        }
        if let calls = try array(message["tool_calls"], "\(path).tool_calls") {
            m["tool_calls"] = try calls.enumerated().map { i, raw -> Any in
                let callPath = "\(path).tool_calls[\(i)]"
                guard var call = raw as? [String: Any] else { throw E2EEError.malformedReply(callPath) }
                if let fn = try object(call["function"], "\(callPath).function") {
                    call["function"] = try strings(["name", "arguments"], in: fn, path: "\(callPath).function")
                }
                return call
            }
        }
        if let fn = try object(message["function_call"], "\(path).function_call") {
            m["function_call"] = try strings(["name", "arguments"], in: fn, path: "\(path).function_call")
        }
        if streaming, let result = try object(message["nearai_tool_result"], "\(path).nearai_tool_result") {
            m["nearai_tool_result"] = try strings(["output"], in: result, path: "\(path).nearai_tool_result")
        }
        return m
    }

    private func openLogprobs(_ entries: [Any], path: String) throws -> [Any] {
        try entries.enumerated().map { i, raw -> Any in
            let entryPath = "\(path)[\(i)]"
            guard var entry = raw as? [String: Any] else { throw E2EEError.malformedReply(entryPath) }
            entry = try strings(["token"], in: entry, path: entryPath)
            switch entry["bytes"] {
            case nil, is NSNull: break
            case let sealed as String:
                let text = try open(sealed, "\(entryPath).bytes")
                guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
                else { throw E2EEError.malformedReply("\(entryPath).bytes") }
                entry["bytes"] = value
            default: throw E2EEError.malformedReply("\(entryPath).bytes")
            }
            if let top = try array(entry["top_logprobs"], "\(entryPath).top_logprobs") {
                entry["top_logprobs"] = try openLogprobs(top, path: "\(entryPath).top_logprobs")
            }
            return entry
        }
    }

    private func strings(_ keys: [String], in object: [String: Any], path: String) throws -> [String: Any] {
        var out = object
        for key in keys {
            switch object[key] {
            case nil, is NSNull: continue
            case let text as String: out[key] = try open(text, "\(path).\(key)")
            default: throw E2EEError.malformedReply("\(path).\(key)")
            }
        }
        return out
    }

    /// `""` is the protocol's encrypted empty field.
    private func open(_ hex: String, _ path: String) throws -> String {
        if hex.isEmpty { return "" }
        do { return try peer.decrypt(hex) } catch { throw E2EEError.decryptionFailed }
    }

    private func object(_ value: Any?, _ path: String) throws -> [String: Any]? {
        switch value {
        case nil, is NSNull: return nil
        case let o as [String: Any]: return o
        default: throw E2EEError.malformedReply(path)
        }
    }

    private func array(_ value: Any?, _ path: String) throws -> [Any]? {
        switch value {
        case nil, is NSNull: return nil
        case let a as [Any]: return a
        default: throw E2EEError.malformedReply(path)
        }
    }
}

/// The expert view's line on the encryption node: which E2EE version the last sealed request used.
enum E2EEVersionCopy {
    static func version(sentWith headers: [String: String]?) -> String? {
        headers?.first { $0.key.caseInsensitiveCompare("X-Encryption-Version") == .orderedSame }?.value
    }

    /// Final wording (the maintainer in pm, 2026-11-29, pm/features/1.1.2-plan.md): 1.1.1's label · value style. A change is
    /// a new go.
    static func expertLine(version: String?) -> String? {
        version.map { "encryption · near.ai E2EE v\($0)" }
    }
}
