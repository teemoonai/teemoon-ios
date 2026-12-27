// Ported from nearai/inference-sdk go/e2ee.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum E2EEv3 {
    private static let requestDomain = Array("nearai-e2ee-request-v3".utf8)

    static func requestAAD(_ algo: SigningAlgorithm, replyPublic: String) throws -> [UInt8] {
        let (suite, key) = try E2EECipher.canonicalReplyKey(algo, replyPublic)
        return requestDomain + [suite] + key
    }

    static func fieldAAD(_ aad: [UInt8]?, _ field: String) -> [UInt8]? {
        guard let aad, !aad.isEmpty else { return nil }
        return aad + [0] + Array(field.utf8)
    }

    private static func objects(_ value: JSONValue?) -> [JSONObject] {
        value?.arrayOrNil?.items.compactMap(\.objectOrNil) ?? []
    }

    private static func transformFields(_ target: JSONObject?, _ fields: [String], _ transform: (String, String) throws -> String) throws {
        guard let target else { return }
        for field in fields {
            guard let value = target.nonNull(field) else { continue }
            guard let text = value.stringOrNil else { throw e2eeDecryptionFailed() }
            target[field] = .string(try transform(field, text))
        }
    }

    static func encryptChat(_ body: JSONObject, key: E2EEModelKey, aad: [UInt8], entropy: any Entropy) throws {
        func encryptFields(_ target: JSONObject?, _ path: String, _ fields: String...) throws {
            try transformFields(target, fields) { field, text in
                try E2EECipher.encryptText(text, key: key, aad: fieldAAD(aad, "\(path).\(field)"), entropy: entropy)
            }
        }
        for m in objects(body["messages"]) {
            if let list = m["content"]?.arrayOrNil {
                m["content"] = .string(String(decoding: GoJSON.encode(.array(list)), as: UTF8.self))
            }
            try encryptFields(m, "messages[]", "content", "reasoning_content", "reasoning", "name", "refusal")
            try encryptFields(m["audio"]?.objectOrNil, "messages[].audio", "data")
            for call in objects(m["tool_calls"]) {
                try encryptFields(call["function"]?.objectOrNil, "messages[].tool_calls[].function", "name", "arguments")
            }
            try encryptFields(m["function_call"]?.objectOrNil, "messages[].function_call", "name", "arguments")
        }
        for tool in objects(body["tools"]) {
            let fn = tool["function"]?.objectOrNil
            try encryptFields(fn, "tools[].function", "name", "description")
            if let fn, let parameters = fn["parameters"] {
                let encoded = String(decoding: GoJSON.encode(parameters), as: UTF8.self)
                fn["parameters"] = .string(
                    try E2EECipher.encryptText(encoded, key: key, aad: fieldAAD(aad, "tools[].function.parameters"), entropy: entropy))
            }
        }
        try encryptFields(body["tool_choice"]?.objectOrNil?["function"]?.objectOrNil, "tool_choice.function", "name")
        try encryptFields(body["function_call"]?.objectOrNil, "function_call", "name")
    }

    private static func responseObject(_ value: JSONValue?) throws -> JSONObject? {
        guard let value, !value.isNull else { return nil }
        guard let object = value.objectOrNil else { throw e2eeDecryptionFailed() }
        return object
    }

    private static func responseObjects(_ value: JSONValue?) throws -> [JSONObject] {
        guard let value, !value.isNull else { return [] }
        guard let items = value.arrayOrNil else { throw e2eeDecryptionFailed() }
        return try items.items.map {
            guard let object = try responseObject($0) else { throw e2eeDecryptionFailed() }
            return object
        }
    }

    static func decryptChat(_ body: JSONObject, key: E2EEKey, stream: Bool) throws {
        let decrypt: (String, String) throws -> String = { _, text in try E2EECipher.decryptText(text, key: key) }
        func decryptObject(_ value: JSONValue?, _ fields: String...) throws {
            try transformFields(try responseObject(value), fields, decrypt)
        }
        let field = stream ? "delta" : "message"
        for choice in try responseObjects(body["choices"]) {
            let m = try responseObject(choice[field])
            try transformFields(m, ["reasoning_content", "reasoning", "refusal"], decrypt)
            if let parts = m?["content"]?.arrayOrNil {
                for part in parts.items {
                    guard let object = part.objectOrNil else { throw e2eeDecryptionFailed() }
                    try transformFields(object, ["text"], decrypt)
                }
            } else {
                try transformFields(m, ["content"], decrypt)
            }
            try decryptObject(m?["audio"], "data")
            for call in try responseObjects(m?["tool_calls"]) {
                try decryptObject(call["function"], "name", "arguments")
            }
            try decryptObject(m?["function_call"], "name", "arguments")
            if stream { try decryptObject(m?["nearai_tool_result"], "output") }
            let logprobs = try responseObject(choice["logprobs"])
            for name in ["content", "refusal"] {
                try decryptLogprobs(logprobs?[name], key: key)
            }
        }
    }

    private static func decryptLogprobs(_ value: JSONValue?, key: E2EEKey) throws {
        for entry in try responseObjects(value) {
            try transformFields(entry, ["token"]) { _, text in try E2EECipher.decryptText(text, key: key) }
            if let bytes = entry.nonNull("bytes") {
                guard let text = bytes.stringOrNil else { throw e2eeDecryptionFailed() }
                let plain = try E2EECipher.decryptText(text, key: key)
                guard let parsed = GoJSON.parse(Array(plain.utf8)) else { throw e2eeDecryptionFailed() }
                entry["bytes"] = parsed
            }
            try decryptLogprobs(entry["top_logprobs"], key: key)
        }
    }
}
