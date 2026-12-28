import Foundation
import Testing

@testable import NearAIInferenceSDK

@Suite struct E2EEV3Tests {
    let algos: [SigningAlgorithm] = [.ed25519, .ecdsa]
    func newKey(_ algo: SigningAlgorithm) -> E2EEKey { try! E2EEKey.generate(algo, entropy: SystemEntropy()) }
    func modelKey(_ key: E2EEKey) -> E2EEModelKey { E2EEModelKey(signingAlgorithm: key.algo, publicKey: key.public) }

    func encryptText(_ text: String, _ key: E2EEModelKey, aad: [UInt8]? = nil) throws -> String {
        try E2EECipher.encryptText(text, key: key, aad: aad, entropy: SystemEntropy())
    }

    @Test func protocolVectorsAndRoundTrip() throws {
        let ecdsaSecret = [UInt8](repeating: 0, count: 31) + [1]
        let vectors: [(E2EEKey, String, String)] = [
            (
                E2EEKey(algo: .ed25519, public: "", secret: Ed25519.x25519Secret(seed: [UInt8](repeating: 11, count: 32))),
                "07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7ca0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b743d22a6968fbbdf88cd066c79b3dacd53a6991f06ce8c564e03b7eb60e2376",
                "fixed v2 vector"
            ),
            (
                E2EEKey(algo: .ecdsa, public: "", secret: ecdsaSecret),
                "04c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee51ae168fea63dc339a3c58419466ceaeef7f632653266d0e1236431a950cfe52a000102030405060708090a0bb70c17944e668fbe04a547595e40927c708a34b9e7c4cb5b9917a6fb2240653b2a142b86",
                "near-ai ecdsa vector"
            ),
        ]
        for (key, ciphertext, want) in vectors { #expect(try E2EECipher.decryptText(ciphertext, key: key) == want) }
        for algo in algos {
            let key = newKey(algo)
            let encrypted = try encryptText("UTF-8: A é € 🌍", modelKey(key))
            #expect(try E2EECipher.decryptText(encrypted, key: key) == "UTF-8: A é € 🌍")
            let raw = unhex(encrypted)
            for i in raw.indices {
                var tampered = raw
                tampered[i] ^= 1
                expectCode(.e2eeDecryptionFailed, "byte \(i)") { _ = try E2EECipher.decryptText(Hex.encode(tampered), key: key) }
            }
            expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(String(encrypted.dropLast(2)), key: key) }
            expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(encrypted + "00", key: key) }
            expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText("zz", key: key) }
            expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(encrypted, key: newKey(algo)) }
            #expect(try E2EECipher.decryptText("", key: key) == "")
            expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decrypt("", key: key, aad: nil) }
        }
    }

    @Test func plaintextThatIsNotUtf8IsRefused() throws {
        for algo in algos {
            let key = newKey(algo)
            let sealed = try E2EECipher.encrypt([0xff, 0xfe], key: modelKey(key), aad: nil, entropy: SystemEntropy()).hex
            expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(sealed, key: key) }
        }
    }

    @Test func modelKeysThatAreNotKeysAreRefused() throws {
        let ed = modelKey(newKey(.ed25519)).publicKey
        let ec = modelKey(newKey(.ecdsa)).publicKey
        let zeros31 = String(repeating: "00", count: 31)
        let bad: [E2EEModelKey] = [
            E2EEModelKey(signingAlgorithm: .ed25519, publicKey: ""), E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "zz"),
            E2EEModelKey(signingAlgorithm: .ed25519, publicKey: String(ed.dropLast(2))),
            E2EEModelKey(signingAlgorithm: .ed25519, publicKey: ed + "00"),
            E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "02" + zeros31),
            E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "01" + zeros31), E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "00" + zeros31),
            E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "ec" + String(repeating: "ff", count: 30) + "7f"),
            E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: ""), E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: String(ec.dropLast(2))),
            E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: String(repeating: "00", count: 64)),
            E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: "05" + ec), E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: ed),
            E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: "02" + ec.prefix(64)),
        ]
        for key in bad {
            expectCode(.e2eeModelPublicKeyInvalid, key.publicKey) { _ = try encryptText("x", key) }
            expectCode(.e2eeModelPublicKeyInvalid, key.publicKey) {
                _ = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[{"role":"user","content":"x"}]}"#), key: key, version: .v3)
            }
            expectCode(.e2eeModelPublicKeyInvalid, key.publicKey) { _ = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m"}"#), key: key) }
        }
        let model = newKey(.ecdsa)
        #expect(try E2EECipher.decryptText(try encryptText("x", E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: "0X04" + model.public.uppercased())), key: model) == "x")
        let edModel = newKey(.ed25519)
        #expect(try E2EECipher.decryptText(try encryptText("x", E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "0x" + edModel.public.uppercased())), key: edModel) == "x")
    }

    @Test func richContentParts() throws {
        for algo in algos {
            let key = newKey(algo)
            let cipher = try encryptText("answer", modelKey(key))
            for (field, streaming) in [("message", false), ("delta", true)] {
                func body(_ parts: String) -> JSONObject { json(#"{"choices":[{"\#(field)":{"content":\#(parts)}}]}"#) }
                let part = #"{"type":"text","text":"\#(cipher)"}"#
                let ok = body("[\(part)]")
                try E2EEv3.decryptChat(ok, key: key, stream: streaming)
                #expect(text(GoJSON.encode(.object(ok))) == #"{"choices":[{"\#(field)":{"content":[{"text":"answer","type":"text"}]}}]}"#)
                try E2EEv3.decryptChat(body("[]"), key: key, stream: streaming)
                for invalid in ["\"plaintext\"", "0", "true", "null", "[\"nested\"]"] {
                    expectCode(.e2eeDecryptionFailed, invalid) { try E2EEv3.decryptChat(body("[\(part),\(invalid)]"), key: key, stream: streaming) }
                }
            }
        }
    }

    @Test func logprobsOfARefusalAreDecrypted() throws {
        for algo in algos {
            let key = newKey(algo)
            func sealed(_ text: String) throws -> String { try encryptText(text, modelKey(key)) }
            for (field, streaming) in [("message", false), ("delta", true)] {
                let body = json(
                    #"{"choices":[{"\#(field)":{"refusal":"\#(try sealed("no"))"},"logprobs":{"content":null,"refusal":[{"token":"\#(try sealed("n"))","bytes":"\#(try sealed("[110]"))","top_logprobs":[{"token":"\#(try sealed("o"))"}]}]}}]}"#)
                try E2EEv3.decryptChat(body, key: key, stream: streaming)
                let expected = json(#"{"choices":[{"\#(field)":{"refusal":"no"},"logprobs":{"content":null,"refusal":[{"token":"n","bytes":[110],"top_logprobs":[{"token":"o"}]}]}}]}"#)
                #expect(GoJSON.encode(.object(body)) == GoJSON.encode(.object(expected)))
                let clear = json(#"{"choices":[{"\#(field)":{},"logprobs":{"refusal":[{"token":"plain"}]}}]}"#)
                expectCode(.e2eeDecryptionFailed) { try E2EEv3.decryptChat(clear, key: key, stream: streaming) }
            }
        }
    }

    @Test func fixtureVectors() throws {
        let vectors = (fixture("test-fixtures/e2ee-v3.json") as! [String: Any]).list("vectors")
        #expect(vectors.count == 2)
        for v in vectors {
            let algo = try #require(SigningAlgorithm(rawValue: v.str("signing_algo")))
            let key = ModelSide.key(algo, secretHex: v.str("model_secret"), publicHex: v.str("model_public"))
            let model = E2EEModelKey(signingAlgorithm: algo, publicKey: v.str("model_public"))
            let replyAAD = try E2EEv3.requestAAD(algo, replyPublic: v.str("reply_public"))
            let aad = try #require(E2EEv3.fieldAAD(replyAAD, v.str("field")))
            #expect(Hex.encode(aad) == v.str("aad"))
            #expect(try E2EECipher.decryptText(v.str("ciphertext"), key: key, aad: aad) == v.str("plaintext"))
            if algo == .ecdsa {
                #expect(E2EEv3.fieldAAD(try E2EEv3.requestAAD(algo, replyPublic: String(v.str("reply_public").dropFirst(2))), v.str("field")) == aad)
            }
            let sealed = try E2EECipher.encryptText(v.str("plaintext"), key: model, aad: aad, entropy: FixedEntropy(v.hex("ephemeral_secret") + v.hex("nonce")))
            #expect(sealed == v.str("ciphertext"))
            #expect(try E2EECipher.decryptText(try encryptText(v.str("plaintext"), model, aad: aad), key: key, aad: aad) == v.str("plaintext"))
            let wrongKey = try E2EEv3.requestAAD(algo, replyPublic: v.str("model_public"))
            var wrongSuite = aad
            wrongSuite[22] = 255
            for wrong in [nil, E2EEv3.fieldAAD(wrongKey, v.str("field")), E2EEv3.fieldAAD(replyAAD, "tool_choice.function.name"), wrongSuite] {
                expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(v.str("ciphertext"), key: key, aad: wrong) }
            }
            let prepared = try PreparedE2EEChatRequest(
                request: chatRequest(
                    #"{"model":"test","messages":[{"role":"user","content":"private prompt"}],"tools":[{"type":"function","function":{"name":"private_tool","parameters":{"type":"object"}}}]}"#),
                key: model, version: .v3)
            #expect(prepared.request.headers["X-Encryption-Version"] == "3")
            let preparedAAD = try E2EEv3.requestAAD(algo, replyPublic: try #require(prepared.request.headers["X-Client-Pub-Key"]))
            let body = try #require(GoJSON.parseObject([UInt8](prepared.request.body!)))
            let message = try #require(body["messages"]?.arrayOrNil?.items[0].objectOrNil)
            let tool = try #require(body["tools"]?.arrayOrNil?.items[0].objectOrNil?["function"]?.objectOrNil)
            let fields: [(String?, String, String)] = [
                (message["content"]?.stringOrNil, "messages[].content", "private prompt"),
                (tool["name"]?.stringOrNil, "tools[].function.name", "private_tool"),
                (tool["parameters"]?.stringOrNil, "tools[].function.parameters", #"{"type":"object"}"#),
            ]
            for (cipherOrNil, label, expected) in fields {
                let cipher = try #require(cipherOrNil)
                #expect(try E2EECipher.decryptText(cipher, key: key, aad: E2EEv3.fieldAAD(preparedAAD, label)) == expected)
                expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(cipher, key: key) }
                expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decryptText(cipher, key: key, aad: E2EEv3.fieldAAD(preparedAAD, "tool_choice.function.name")) }
            }
            for clear in [
                #"{"choices":[{"message":{},"logprobs":{"content":[{"bytes":[115]}]}}]}"#,
                #"{"choices":[{"message":{"tool_calls":[{"function":{"arguments":"{}"}}]}}]}"#,
                #"{"choices":[{"message":{"tool_calls":[{"function":{"arguments":{"secret":true}}}]}}]}"#,
                #"{"choices":[{"message":{"content":"plaintext answer"}}]}"#,
                #"{"choices":[{"message":{"content":5}}]}"#,
            ] {
                expectCode(.e2eeDecryptionFailed, clear) { try E2EEv3.decryptChat(json(clear), key: key, stream: false) }
            }
        }
    }

    @Test func rejectsMalformedResponseContainers() async throws {
        for algo in algos {
            let prepared = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m"}"#), key: modelKey(newKey(algo)), version: .v3)
            for choice in [
                #"{"message":{"tool_calls":{"function":{"arguments":"plaintext"}}}}"#,
                #"{"message":{"tool_calls":[null]}}"#,
                #"{"message":{"tool_calls":[{"function":["plaintext"]}]}}"#,
                #"{"message":{"audio":[{"data":"plaintext"}]}}"#,
                #"{"message":{"function_call":["plaintext"]}}"#,
                #"{"logprobs":[]}"#,
                #"{"logprobs":{"content":{"token":"plaintext"}}}"#,
                #"{"logprobs":{"content":[null]}}"#,
                #"{"logprobs":{"content":[{"top_logprobs":{"token":"plaintext"}}]}}"#,
                #"{"message":"plaintext"}"#,
            ] {
                let body = #"{"id":"chat-containers","choices":[\#(choice)]}"#
                expectCode(.e2eeDecryptionFailed, choice) { _ = try prepared.decryptJSON(Data(body.utf8)) }
                let chunk = body.replacingOccurrences(of: "\"message\":", with: "\"delta\":")
                await expectCodeAsync(.e2eeDecryptionFailed, choice) { _ = try await prepared.decryptSSEAll(utf8("data: \(chunk)\n\n")) }
            }
            expectCode(.e2eeDecryptionFailed) { _ = try prepared.decryptJSON(Data(#"{"choices":{}}"#.utf8)) }
            expectCode(.e2eeDecryptionFailed) { _ = try prepared.decryptJSON(Data(#"{"choices":["x"]}"#.utf8)) }
            let valid = #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-1"}],"audio":null},"logprobs":null}]}"#
            #expect(text(try await prepared.decryptSSEAll(utf8("data: \(valid)\n\n"))) == "data: " + text(GoJSON.encode(.object(json(valid)))) + "\n\n")
            for notObject in ["", "[]", "null", "{", "{}x", "\"s\""] {
                expectCode(.apiInvalidResponse, notObject) { _ = try prepared.decryptJSON(Data(notObject.utf8)) }
            }
            await expectCodeAsync(.apiInvalidResponse) { _ = try await prepared.decryptSSEAll(utf8("data: {\n\n")) }
            expectCode(.apiInvalidResponse) { _ = try prepared.decryptJSON(Data([0x7b, 0x22, 0xff, 0x22, 0x3a, 0x31, 0x7d])) }
        }
    }

    private func field(_ body: JSONValue, _ path: String) -> (JSONObject, String) {
        let parts = path.split(separator: ".").map(String.init)
        var current = body
        for part in parts.dropLast() {
            if let array = current.arrayOrNil {
                current = array.items[Int(part)!]
            } else {
                current = current.objectOrNil![part]!
            }
        }
        return (current.objectOrNil!, parts.last!)
    }

    @Test func chatFieldContract() async throws {
        let input =
            #"{"model":"model","messages":[{"role":"assistant","content":[{"type":"text","text":"私密问题"}],"reasoning":"reason","reasoning_content":"thought","name":"helper","refusal":"refused","audio":{"data":"audio-bytes","format":"wav"},"tool_calls":[{"id":"call-1","function":{"name":"search","arguments":"{}"}}],"function_call":{"name":"legacy","arguments":"{}"}}],"tools":[{"type":"function","function":{"name":"search","description":"lookup","parameters":{}}}],"tool_choice":{"type":"function","function":{"name":"search"}},"function_call":{"name":"legacy"},"future_option":{"enabled":true}}"#
        let requestFields: [(String, String)] = [
            ("messages.0.content", #"[{"text":"私密问题","type":"text"}]"#),
            ("messages.0.reasoning", "reason"), ("messages.0.reasoning_content", "thought"),
            ("messages.0.name", "helper"), ("messages.0.refusal", "refused"), ("messages.0.audio.data", "audio-bytes"),
            ("messages.0.tool_calls.0.function.name", "search"), ("messages.0.tool_calls.0.function.arguments", "{}"),
            ("messages.0.function_call.name", "legacy"), ("messages.0.function_call.arguments", "{}"),
            ("tools.0.function.name", "search"), ("tools.0.function.description", "lookup"), ("tools.0.function.parameters", "{}"),
            ("tool_choice.function.name", "search"), ("function_call.name", "legacy"),
        ]
        for algo in algos {
            let model = newKey(algo)
            let headers: HTTPHeaders = ["Authorization": "Bearer caller", "Content-Digest": "stale", "x-encryption-version": "stale", "Content-Length": "1"]
            let request = chatRequest(input, url: "https://gateway.test/v1/chat/completions", headers: headers)
            let prepared = try PreparedE2EEChatRequest(request: request, key: modelKey(model), version: .v3)
            let other = try PreparedE2EEChatRequest(request: chatRequest(input), key: modelKey(model), version: .v3)
            #expect(prepared.request.headers["X-Client-Pub-Key"] != other.request.headers["X-Client-Pub-Key"], "requests reused a response decryption key")
            let wire = [UInt8](prepared.request.body!)
            let encrypted = try #require(GoJSON.parseObject(wire))
            let clientPublic = try #require(prepared.request.headers["X-Client-Pub-Key"])
            let aad = try E2EEv3.requestAAD(algo, replyPublic: clientPublic)
            for (path, expected) in requestFields {
                let (parent, name) = field(.object(encrypted), path)
                let ciphertext = try #require(parent[name]?.stringOrNil)
                #expect(ciphertext != expected, "\(path) was not encrypted")
                let plain = try E2EECipher.decryptText(ciphertext, key: model, aad: E2EEv3.fieldAAD(aad, path.replacingOccurrences(of: ".0", with: "[]")))
                #expect(plain == expected, "\(path)")
                parent[name] = path == "messages.0.content" || path == "tools.0.function.parameters" ? GoJSON.parse(utf8(plain))! : .string(plain)
            }
            #expect(JSONValue.object(json(input)) == .object(encrypted), "non-encrypted fields or structured content changed")
            let h = prepared.request.headers
            #expect(h["Authorization"] == "Bearer caller")
            #expect(h["Content-Digest"] == nil)
            #expect(h["Content-Length"] == nil)
            #expect(h["X-Signing-Algo"] == algo.rawValue)
            #expect(h["X-Model-Pub-Key"] == model.public)
            #expect(h["X-Encrypt-All-Fields"] == "true")
            #expect(h["X-No-Aliasing"] == "true")
            #expect(h.values("X-Encryption-Version") == ["3"])
            #expect(h["Content-Type"] == "application/json")
            #expect(prepared.request.url == request.url)
            #expect(prepared.request.method == "POST")
            for stream in [false, true] {
                let name = stream ? "delta" : "message"
                let plain =
                    #"{"id":"completion","choices":[{"FIELD":{"content":"answer","reasoning":"reason","reasoning_content":"thought","refusal":"no","audio":{"data":"audio","format":"wav"},"tool_calls":[{"id":"call-1","function":{"name":"search","arguments":"{}"}}],"function_call":{"name":"legacy","arguments":"{}"}},"logprobs":{"content":[{"token":"a","bytes":[97],"top_logprobs":[{"token":"b","bytes":[98]}]}]}},{"FIELD":{"content":[{"type":"text","text":"part"}]}}],"future_option":true}"#
                    .replacingOccurrences(of: "FIELD", with: name)
                let expected = json(plain)
                let payload = json(plain)
                var paths = [
                    "choices.0.FIELD.content", "choices.0.FIELD.reasoning", "choices.0.FIELD.reasoning_content", "choices.0.FIELD.refusal",
                    "choices.0.FIELD.audio.data", "choices.0.FIELD.tool_calls.0.function.name", "choices.0.FIELD.tool_calls.0.function.arguments",
                    "choices.0.FIELD.function_call.name", "choices.0.FIELD.function_call.arguments", "choices.1.FIELD.content.0.text",
                    "choices.0.logprobs.content.0.token", "choices.0.logprobs.content.0.bytes",
                    "choices.0.logprobs.content.0.top_logprobs.0.token", "choices.0.logprobs.content.0.top_logprobs.0.bytes",
                ]
                if stream {
                    for o in [expected, payload] { field(.object(o), "choices.0.delta.content").0["nearai_tool_result"] = .object(json(#"{"output":"tool output"}"#)) }
                    paths.append("choices.0.delta.nearai_tool_result.output")
                }
                let replyKey = E2EEModelKey(signingAlgorithm: algo, publicKey: clientPublic)
                for path in paths {
                    let (parent, leaf) = field(.object(payload), path.replacingOccurrences(of: "FIELD", with: name))
                    let value = parent[leaf]!.stringOrNil ?? text(GoJSON.encode(parent[leaf]!))
                    parent[leaf] = .string(try encryptText(value, replyKey))
                }
                let encoded = GoJSON.encode(.object(payload))
                if stream {
                    let tail = utf8("\n\ndata: [DONE]\n\ndata: ignored after [DONE]\n\n") + [0xff, 0xfe]
                    let sse = utf8("\u{FEFF}event: error\nevent: message\nid: event-1\ndata: ") + encoded + tail
                    for chunk in [Int.max, 1, 7] {
                        let visible = try await prepared.decryptSSEAll(sse, chunk: chunk)
                        let prefix = utf8("event: error\nevent: message\nid: event-1\n")
                        #expect(Array(visible.prefix(prefix.count)) == prefix, "SSE controls changed")
                        #expect(Array(visible.suffix(tail.count)) == tail, "the tail after [DONE] changed")
                        let record = Array(visible.dropLast(tail.count))
                        #expect(JSONValue.object(json(text(SSE.fields(record).data))) == .object(expected))
                    }
                } else {
                    #expect(GoJSON.parse([UInt8](try prepared.decryptJSON(Data(encoded)))) == .object(expected))
                    expectCode(.e2eeDecryptionFailed) { _ = try other.decryptJSON(Data(encoded)) }
                }
            }
        }
    }

    @Test func prepareRefusesRequestsUpstreamRefuses() throws {
        let key = modelKey(newKey(.ed25519))
        let url = URL(string: "https://example.test/v1/chat/completions")!
        for version in E2EEVersion.allCases {
            for body in ["{}", #"{"model":""}"#, #"{"model":1}"#, #"{"model":null}"#] {
                expectCode(.apiInvalidInput, body) { _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: key, version: version) }
            }
            for body in ["", "[]", "{", "null", #"{"model":"m"} x"#] {
                expectCode(.apiInvalidResponse, body) { _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: key, version: version) }
            }
            let get = try TransportRequest(method: "GET", url: url, body: Data(#"{"model":"m"}"#.utf8), purpose: .inference)
            expectCode(.apiInvalidInput) { _ = try PreparedE2EEChatRequest(request: get, key: key, version: version) }
            let noBody = try TransportRequest(method: "POST", url: url, purpose: .inference)
            expectCode(.apiInvalidInput) { _ = try PreparedE2EEChatRequest(request: noBody, key: key, version: version) }
            expectCode(.apiInvalidInput) { _ = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m"}"#), key: key, version: version, keyMode: "static", clock: SystemClock(), entropy: SystemEntropy()) }
        }
        expectCode(.e2eeDecryptionFailed) {
            _ = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[{"role":"user","content":5}]}"#), key: key, version: .v3)
        }
    }
}
