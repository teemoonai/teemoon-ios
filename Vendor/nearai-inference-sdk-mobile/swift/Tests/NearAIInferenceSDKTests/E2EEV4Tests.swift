import Foundation
import Testing

@testable import NearAIInferenceSDK

@Suite struct E2EEV4Tests {
    let fx = fixture("test-fixtures/e2ee-v4.json") as! [String: Any]
    let exact = goFixture("test-fixtures/e2ee-v4.json")
    let chat = "/v1/chat/completions"
    func suites() -> [[String: Any]] { ["ecdsa", "ed25519"].map { fx.obj("suites").obj($0) } }

    @Test func padmeAndFraming() throws {
        let cases = fx.list("padme_cases")
        #expect(cases.count == 16)
        for c in cases {
            let input = c.int("input")
            #expect(E2EEv4.padmeLen(input) == c.int("padme"))
            #expect(E2EEv4.paddedFrameLen(input, minBlock: E2EEv4.requestMinPadBlock) == c.int("req_padded"))
            #expect(E2EEv4.paddedFrameLen(input, minBlock: E2EEv4.responseMinPadBlock) == c.int("resp_padded"))
        }
        let request = try E2EEv4.encodeRequestFrame(clientUnixSeconds: 1_700_000_000, requestNonce: [UInt8](repeating: 0xaa, count: 16), innerJSON: utf8(#"{"model":"m"}"#))
        #expect(request.count == 256)
        let decoded = try ModelSide.decodeRequestFrame(request)
        #expect(decoded.unixSeconds == 1_700_000_000)
        #expect(decoded.inner == utf8(#"{"model":"m"}"#))
        let response = ModelSide.encodeResponseFrame(utf8("{}"))
        #expect(try E2EEv4.decodeResponseFrame(response) == utf8("{}"))
        var badPadding = response
        badPadding[badPadding.count - 1] = 1
        func zeros(_ n: Int, _ set: (Int, UInt8)) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: n)
            b[set.0] = set.1
            return b
        }
        let bad: [[UInt8]] = [
            badPadding,
            response + [0],
            Array(response.dropLast()),
            Array(response[0..<3]),
            [UInt8](repeating: 0, count: 64),
            zeros(64, (3, 61)),
            zeros(64, (0, 0x80)),
            zeros(128, (3, 2)),
        ]
        for (i, frame) in bad.enumerated() {
            expectCode(.e2eeDecryptionFailed, "frame \(i)") { _ = try E2EEv4.decodeResponseFrame(frame) }
        }
    }

    @Test func anAllZeroX25519SharedSecretIsRefused() {
        let ed = fx.obj("suites").obj("ed25519")
        let modelKey = ModelSide.key(.ed25519, secretHex: ed.str("model_private_key_hex"), publicHex: ed.str("model_public_key_hex"))
        let bad = fx.str("non_contributory_x25519_pub_hex") + String(repeating: "01", count: 24) + String(repeating: "02", count: 16)
        expectCode(.e2eeDecryptionFailed) { _ = try E2EECipher.decrypt(bad, key: modelKey, aad: nil) }
    }

    @Test func sharedVectors() throws {
        for (name, suite) in zip(["ecdsa", "ed25519"], suites()) {
            let exactSuite = exact.member("suites").member(name)
            let algo = try #require(SigningAlgorithm(rawValue: suite.str("signing_algo")))
            let modelKey = ModelSide.key(algo, secretHex: suite.str("model_private_key_hex"), publicHex: suite.str("model_public_key_hex"))
            let client = suite.str("client_public_key_header_hex")
            let endpoint = suite.str("endpoint_path")
            let nonce = suite.hex("request_nonce_hex")
            let salt = suite.hex("response_salt_hex")
            let canonical = try E2EECipher.canonicalReplyKey(algo, client)
            #expect(canonical.key == suite.hex("canonical_reply_public_key_hex"))
            #expect(Int(canonical.suite) == suite.int("suite_id"))
            let request = suite.obj("request")
            let aad = try E2EEv4.requestAAD(algo, replyPublic: client, endpointPath: endpoint, outerModel: suite.str("model"), outerStream: request.bool("stream"))
            #expect(Hex.encode(aad) == request.str("aad_hex"))
            let opened = try E2EECipher.decrypt(request.str("ciphertext_hex"), key: modelKey, aad: aad)
            #expect(Hex.encode(opened.sharedSecret) == request.str("shared_secret_hex"))
            let frame = try ModelSide.decodeRequestFrame(opened.plaintext)
            #expect(frame.unixSeconds == UInt64(suite.int("unix_secs")))
            #expect(frame.nonce == nonce)
            #expect(GoJSON.parse(frame.inner) == .object(exactSuite.member("request").member("inner_json")))
            let jr = suite.obj("json_response")
            func kind(_ f: [String: Any]) -> UInt8 { UInt8(f.int("frame_kind")) }
            func seq(_ f: [String: Any]) -> UInt64 { UInt64(f.int("chunk_seq")) }
            #expect(Hex.encode(try E2EEv4.deriveResponseKey(sharedSecret: opened.sharedSecret, responseSalt: salt, algo: algo, replyPublic: client, requestNonce: nonce)) == jr.str("response_key_hex"))
            #expect(
                Hex.encode(try E2EEv4.responseAAD(algo, replyPublic: client, requestNonce: nonce, responseSalt: salt, endpointPath: endpoint, outerStream: false, frameKind: kind(jr), chunkSeq: seq(jr), isFinal: jr.bool("is_final")))
                    == jr.str("aad_hex"))
            let payload = try E2EEv4.decryptPayload(
                jr.str("ciphertext_hex"), algo: algo, replyPublic: client, sharedSecret: opened.sharedSecret, requestNonce: nonce, endpointPath: endpoint,
                outerStream: false, frameKind: kind(jr), chunkSeq: seq(jr), isFinal: jr.bool("is_final"), expectedSalt: nil)
            #expect(payload.salt == salt)
            #expect(JSONValue.object(payload.body) == .object(exactSuite.member("json_response").member("plaintext")))
            func refused(
                endpointPath: String? = nil, stream: Bool = false, frameKind: UInt8? = nil, chunkSeq: UInt64? = nil, isFinal: Bool? = nil,
                reply: String? = nil, shared: [UInt8]? = nil, requestNonce: [UInt8]? = nil, expectedSalt: [UInt8]? = nil,
                sourceLocation: SourceLocation = #_sourceLocation
            ) {
                expectCode(.e2eeDecryptionFailed, sourceLocation: sourceLocation) {
                    _ = try E2EEv4.decryptPayload(
                        jr.str("ciphertext_hex"), algo: algo, replyPublic: reply ?? client, sharedSecret: shared ?? opened.sharedSecret,
                        requestNonce: requestNonce ?? nonce, endpointPath: endpointPath ?? endpoint, outerStream: stream, frameKind: frameKind ?? kind(jr),
                        chunkSeq: chunkSeq ?? seq(jr), isFinal: isFinal ?? jr.bool("is_final"), expectedSalt: expectedSalt)
                }
            }
            func flipped(_ b: [UInt8], _ at: Int) -> [UInt8] {
                var c = b
                c[at] ^= 1
                return c
            }
            refused(endpointPath: "/v1/embeddings")
            refused(stream: true)
            refused(frameKind: E2EEv4.frameKindStreamEvent)
            refused(chunkSeq: 1)
            refused(isFinal: false)
            refused(reply: suite.str("model_public_key_hex"))
            refused(shared: flipped(opened.sharedSecret, 0))
            refused(requestNonce: flipped(nonce, 15))
            refused(expectedSalt: flipped(salt, 0))
            let streamRequest = suite.obj("stream_request")
            let streamAAD = try E2EEv4.requestAAD(algo, replyPublic: client, endpointPath: endpoint, outerModel: suite.str("model"), outerStream: true)
            #expect(Hex.encode(streamAAD) == streamRequest.str("aad_hex"))
            let streamOpened = try E2EECipher.decrypt(streamRequest.str("ciphertext_hex"), key: modelKey, aad: streamAAD)
            #expect(Hex.encode(streamOpened.sharedSecret) == streamRequest.str("shared_secret_hex"))
            let sse = suite.obj("sse")
            #expect(Hex.encode(try E2EEv4.deriveResponseKey(sharedSecret: streamOpened.sharedSecret, responseSalt: salt, algo: algo, replyPublic: client, requestNonce: nonce)) == sse.str("response_key_hex"))
            let frames = sse.list("events") + [sse.obj("end"), sse.obj("abort")]
            #expect(frames.count == 4)
            let exactSSE = exactSuite.member("sse")
            let exactFrames = exactSSE.members("events") + [exactSSE.member("end"), exactSSE.member("abort")]
            #expect(exactFrames.count == frames.count)
            for (f, exactFrame) in zip(frames, exactFrames) {
                #expect(
                    Hex.encode(try E2EEv4.responseAAD(algo, replyPublic: client, requestNonce: nonce, responseSalt: salt, endpointPath: endpoint, outerStream: true, frameKind: kind(f), chunkSeq: seq(f), isFinal: f.bool("is_final")))
                        == f.str("aad_hex"))
                let got = try E2EEv4.decryptPayload(
                    f.str("ciphertext_hex"), algo: algo, replyPublic: client, sharedSecret: streamOpened.sharedSecret, requestNonce: nonce, endpointPath: endpoint,
                    outerStream: true, frameKind: kind(f), chunkSeq: seq(f), isFinal: f.bool("is_final"), expectedSalt: salt)
                #expect(JSONValue.object(got.body) == .object(exactFrame.member("plaintext")))
            }
        }
    }

    struct Exchange {
        let prepared: PreparedE2EEChatRequest
        let reply: String
        let shared: [UInt8]
        let nonce: [UInt8]
    }

    func exchange(_ algo: SigningAlgorithm, _ model: E2EEKey, _ body: String, url: String? = nil, endpointPath: String? = nil, stream: Bool) throws -> Exchange {
        let key = E2EEModelKey(signingAlgorithm: algo, publicKey: model.public)
        let request = chatRequest(body, url: url ?? "https://example.test\(chat)")
        let prepared =
            try endpointPath.map { try PreparedE2EEChatRequest(v4Request: request, key: key, endpointPath: $0, clock: ClockAt(seconds: 1_796_050_000)) }
            ?? PreparedE2EEChatRequest(request: request, key: key, clock: ClockAt(seconds: 1_796_050_000))
        let wire = try #require(GoJSON.parseObject([UInt8](prepared.request.body!)))
        let reply = try #require(prepared.request.headers["X-Client-Pub-Key"])
        let opened = try E2EECipher.decrypt(
            wire["encrypted_request"]!.stringOrNil!, key: model,
            aad: try E2EEv4.requestAAD(algo, replyPublic: reply, endpointPath: chat, outerModel: "test-model", outerStream: stream))
        let frame = try ModelSide.decodeRequestFrame(opened.plaintext)
        #expect(frame.unixSeconds == 1_796_050_000)
        #expect(frame.inner == utf8(body))
        return Exchange(prepared: prepared, reply: reply, shared: opened.sharedSecret, nonce: frame.nonce)
    }

    @Test func jsonRoundTripAndMaliciousResponses() async throws {
        for algo in SigningAlgorithm.allCases {
            let model = try E2EEKey.generate(algo, entropy: SystemEntropy())
            let body = #"{"model":"test-model","stream":null,"messages":[{"role":"user","content":"secret"}]}"#
            let x = try exchange(algo, model, body, url: "https://example.test/api\(chat)", endpointPath: "/api\(chat)", stream: false)
            let wireBytes = [UInt8](x.prepared.request.body!)
            let wire = try #require(GoJSON.parseObject(wireBytes))
            #expect(Set(wire.fields.keys.map { text($0) }) == ["encrypted_request", "model", "stream"])
            #expect(wire["stream"] == .bool(false))
            #expect(!text(wireBytes).contains("secret"))
            let h = x.prepared.request.headers
            #expect(h["X-Encryption-Version"] == "4")
            #expect(h["X-Encrypt-All-Fields"] == nil)
            #expect(h["X-Key-Mode"] == nil)
            #expect(h["X-No-Aliasing"] == "true")
            #expect(h["X-Model-Pub-Key"] == model.public)
            let salt = SystemEntropy().bytes(16)
            let inner = #"{"id":"chatcmpl-real","object":"chat.completion","model":"test-model","choices":[{"index":0,"message":{"role":"assistant","content":"ok"}}]}"#
            func seal(_ payload: String, kind: UInt8 = E2EEv4.frameKindResponse, seq: UInt64 = 0, final: Bool = true, stream: Bool = false, endpoint: String? = nil) -> String {
                ModelSide.seal(payload, algo, reply: x.reply, shared: x.shared, requestNonce: x.nonce, salt: salt, endpoint: endpoint ?? chat, outerStream: stream, kind: kind, seq: seq, isFinal: final)
            }
            let enc = seal(inner)
            let plain = GoJSON.parse([UInt8](try x.prepared.decryptJSON(Data(#"{"id":"chatcmpl-real","model":"outer-model-override","encrypted_response":"\#(enc)"}"#.utf8))))
            #expect(plain == .object(json(inner)), "outer metadata must not reach the decrypted JSON")
            _ = try x.prepared.decryptJSON(Data(#"{"encrypted_response":"\#(enc)"}"#.utf8))
            _ = try x.prepared.decryptJSON(Data(#"{"id":null,"created":1700000000,"usage":{},"object":"x","service_tier":null,"encrypted_response":"\#(enc)"}"#.utf8))
            let bad: [String] = [
                #"{"encrypted_response":"\#(enc)","choices":[]}"#,
                #"{"choices":[{"index":0,"message":{"content":"forged"}}]}"#,
                #"{"encrypted_response":"\#(enc)","error":{"message":"forged"}}"#,
                #"{"id":"chatcmpl-real"}"#,
                #"{"id":"tampered-outer","encrypted_response":"\#(enc)"}"#,
                #"{"untrusted_extra":"evil","encrypted_response":"\#(enc)"}"#,
                #"{"id":"","encrypted_response":"\#(enc)"}"#,
                #"{"id":5,"encrypted_response":"\#(enc)"}"#,
                #"{"created":1.5,"encrypted_response":"\#(enc)"}"#,
                #"{"created":"now","encrypted_response":"\#(enc)"}"#,
                #"{"usage":[],"encrypted_response":"\#(enc)"}"#,
                #"{"model":5,"encrypted_response":"\#(enc)"}"#,
                #"{"encrypted_response":""}"#,
                #"{"encrypted_response":null}"#,
                #"{"encrypted_response":["\#(enc)"]}"#,
                #"{"encrypted_response":"\#(enc.dropLast(2))"}"#,
                #"{"encrypted_response":"\#(enc)00"}"#,
                #"{"encrypted_response":"zz"}"#,
                #"{"encrypted_event":"\#(enc)"}"#,
                #"{"encrypted_response":"\#(seal(inner, kind: E2EEv4.frameKindStreamEvent))"}"#,
                #"{"encrypted_response":"\#(seal(inner, seq: 1))"}"#,
                #"{"encrypted_response":"\#(seal(inner, final: false))"}"#,
                #"{"encrypted_response":"\#(seal(inner, stream: true))"}"#,
                #"{"encrypted_response":"\#(seal(inner, endpoint: "/v1/embeddings"))"}"#,
                #"{"id":"chatcmpl-real","encrypted_response":"\#(seal(#"{"object":"chat.completion"}"#))"}"#,
            ]
            for (i, b) in bad.enumerated() {
                expectCode(.e2eeDecryptionFailed, "response \(i)") { _ = try x.prepared.decryptJSON(Data(b.utf8)) }
            }
            var nonZeroPad = ModelSide.encodeResponseFrame(utf8("{}"))
            nonZeroPad[63] = 1
            let frames: [[UInt8]] = [
                ModelSide.encodeResponseFrame(utf8("[]")), ModelSide.encodeResponseFrame(utf8("{}x")),
                ModelSide.encodeResponseFrame([0x7b, 0x22, 0xff, 0x22, 0x3a, 0x31, 0x7d]),
                ModelSide.encodeResponseFrame(utf8("{}")) + [0], nonZeroPad,
                utf8("{}"), [],
            ]
            for (i, frame) in frames.enumerated() {
                let sealed = ModelSide.sealFrame(frame, algo, reply: x.reply, shared: x.shared, requestNonce: x.nonce, salt: salt, endpoint: chat, outerStream: false, kind: E2EEv4.frameKindResponse, seq: 0, isFinal: true)
                expectCode(.e2eeDecryptionFailed, "frame \(i)") { _ = try x.prepared.decryptJSON(Data(#"{"encrypted_response":"\#(sealed)"}"#.utf8)) }
            }
            let other = try exchange(algo, model, body, stream: false)
            expectCode(.e2eeDecryptionFailed) { _ = try other.prepared.decryptJSON(Data(#"{"encrypted_response":"\#(enc)"}"#.utf8)) }
            expectCode(.apiInvalidResponse) { _ = try x.prepared.decryptJSON(Data("[]".utf8)) }
            await expectCodeAsync(.e2eeDecryptionFailed) { _ = try await x.prepared.decryptSSEAll(utf8("data: [DONE]\n\n")) }
        }
    }

    @Test func sseRoundTripAndMaliciousStreams() async throws {
        for algo in SigningAlgorithm.allCases {
            let model = try E2EEKey.generate(algo, entropy: SystemEntropy())
            let x = try exchange(algo, model, #"{"model":"test-model","stream":true,"messages":[{"role":"user","content":"hi"}]}"#, stream: true)
            #expect(GoJSON.parseObject([UInt8](x.prepared.request.body!))?["stream"] == .bool(true))
            expectCode(.e2eeDecryptionFailed) { _ = try x.prepared.decryptJSON(Data(#"{"encrypted_response":"00"}"#.utf8)) }
            let salt = SystemEntropy().bytes(16)
            func seal(_ payload: String, _ kind: UInt8, _ seq: UInt64, _ final: Bool, salt s: [UInt8]? = nil) -> String {
                ModelSide.seal(payload, algo, reply: x.reply, shared: x.shared, requestNonce: x.nonce, salt: s ?? salt, endpoint: chat, outerStream: true, kind: kind, seq: seq, isFinal: final)
            }
            let event = E2EEv4.frameKindStreamEvent
            let end = E2EEv4.frameKindStreamEnd
            let abort = E2EEv4.frameKindStreamAbort
            let ev0 = seal(#"{"id":"c1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"Hi"}}]}"#, event, 0, false)
            let ev1 = seal(#"{"id":"c1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":" there"}}]}"#, event, 1, false)
            let end1 = seal(#"{"chunk_count":1}"#, end, 1, true)
            let end2 = seal(#"{"chunk_count":2}"#, end, 2, true)
            func data(_ body: String) -> String { "data: \(body)\n\n" }
            let done = "data: [DONE]\n\n"
            let full = ": keep-alive\n\n" + data(#"{"id":"c1","model":"outer-model","encrypted_event":"\#(ev0)"}"#) + data(#"{"id":"c1","encrypted_end":"\#(end1)"}"#) + done
            for chunk in [Int.max, 1, 5, 64] {
                let out = text(try await x.prepared.decryptSSEAll(utf8(full), chunk: chunk))
                #expect(sameBytes(out, "data: " + #"{"choices":[{"delta":{"content":"Hi"},"index":0}],"id":"c1","object":"chat.completion.chunk"}"# + "\n\n" + done))
            }
            let lf = data(#"{"encrypted_event":"\#(ev0)"}"#) + data(#"{"encrypted_event":"\#(ev1)"}"#) + data(#"{"encrypted_end":"\#(end2)"}"#) + done
            let two = utf8("\u{FEFF}") + lf.utf8.flatMap { $0 == 0x0a ? [0x0d, 0x0a] : [$0] } + utf8(" \r\n\u{a0}\u{2028}")
            for chunk in [Int.max, 1, 3] {
                let out = try await x.prepared.decryptSSEAll(two, chunk: chunk)
                let s = text(out)
                #expect(s.contains(#""content":"Hi""#) && s.contains(#""content":" there""#) && out.suffix(done.utf8.count).elementsEqual(done.utf8), "\(s)")
            }
            let wrongCountEnd = seal(#"{"chunk_count":99}"#, end, 1, true)
            let incompleteAbort = seal(#"{"chunk_count":1,"error":{"message":"boom","type":"upstream_error"}}"#, abort, 1, true)
            let splicedEnd = seal(#"{"chunk_count":1}"#, end, 1, true, salt: SystemEntropy().bytes(16))
            let otherID = seal(#"{"id":"c2","choices":[]}"#, event, 1, false)
            let emptyID = seal(#"{"id":"","choices":[]}"#, event, 0, false)
            let numericID = seal(#"{"id":7,"choices":[]}"#, event, 0, false)
            let e0 = data(#"{"encrypted_event":"\#(ev0)"}"#)
            let e1 = data(#"{"encrypted_event":"\#(ev1)"}"#)
            let n1 = data(#"{"encrypted_end":"\#(end1)"}"#)
            let n2 = data(#"{"encrypted_end":"\#(end2)"}"#)
            let bad: [String] = [
                e0 + done,
                e0,
                e0 + n1,
                data(#"{"id":"outer-tamper","encrypted_event":"\#(ev0)"}"#) + n1 + done,
                data(#"{"encrypted_event":"\#(ev0)","untrusted_extra":1}"#) + n1 + done,
                e0 + "event: error\n" + data(#"{"error":{"message":"forged"}}"#),
                e0 + data(#"{"error":{"message":"forged"}}"#),
                data(#"{"encrypted_event":"\#(ev0)","choices":[]}"#) + n1 + done,
                e0 + data(#"{"encrypted_end":"\#(wrongCountEnd)"}"#) + done,
                e0 + data(#"{"encrypted_abort":"\#(incompleteAbort)"}"#) + done,
                e0 + data(#"{"encrypted_end":"\#(splicedEnd)"}"#) + done,
                e0 + n1 + done + "trailing garbage",
                e1 + e0 + n2 + done,
                e0 + e0 + n2 + done,
                e1 + n2 + done,
                e0 + n2 + done,
                data(#"{"encrypted_end":"\#(ev0)"}"#) + done,
                data(#"{"encrypted_event":"\#(end1)"}"#) + done,
                e0 + n1 + n1 + done,
                e0 + n1 + e1 + done,
                data(#"{"encrypted_event":"\#(ev0)","encrypted_end":"\#(end1)"}"#) + done,
                e0 + data(#"{"encrypted_event":"\#(otherID)"}"#) + n2 + done,
                data(#"{"encrypted_event":"\#(emptyID)"}"#) + n1 + done,
                data(#"{"encrypted_event":"\#(numericID)"}"#) + n1 + done,
                data(#"{"encrypted_event":""}"#) + done,
                data(#"{"encrypted_event":null}"#) + done,
                data("{}") + done,
                data("[]") + done,
                data("not json") + done,
                "data\n\n" + done,
                done,
                "",
                ": only a comment\n\n",
                e0 + n1 + done + done,
                e0 + n1 + done + "\u{200b}",
                data(#"{"id":"other","encrypted_event":"\#(ev0)"}"#) + n1 + done,
                e0 + data(#"{"id":"other","encrypted_end":"\#(end1)"}"#) + done,
            ]
            for (i, sse) in bad.enumerated() {
                for chunk in [Int.max, 1] {
                    await expectCodeAsync(.e2eeDecryptionFailed, "stream \(i)") { _ = try await x.prepared.decryptSSEAll(utf8(sse), chunk: chunk) }
                }
            }
            await expectCodeAsync(.apiInvalidResponse) { _ = try await x.prepared.decryptSSEAll([0xff, 0x0a, 0x0a]) }
            await expectCodeAsync(.e2eeDecryptionFailed) { _ = try await x.prepared.decryptSSEAll(utf8(e0 + n1 + done) + [0xc2]) }
            let abort1 = seal(#"{"chunk_count":1,"error":{"message":"Upstream request failed","type":"upstream_error","code":502}}"#, abort, 1, true)
            let aborted = await expectCodeAsync(.apiStreamAborted) { _ = try await x.prepared.decryptSSEAll(utf8(e0 + data(#"{"encrypted_abort":"\#(abort1)"}"#) + done)) }
            #expect(aborted?.details == ["providerErrorType": "upstream_error", "providerErrorCode": "502", "providerMessage": "Upstream request failed"])
            let abortNull = seal(#"{"chunk_count":0,"error":{"message":"m","type":"t","code":null}}"#, abort, 0, true)
            #expect(await expectCodeAsync(.apiStreamAborted) { _ = try await x.prepared.decryptSSEAll(utf8(data(#"{"encrypted_abort":"\#(abortNull)"}"#))) }?.details["providerErrorCode"] == "")
            let abortText = seal(#"{"chunk_count":0,"error":{"message":"m","type":"t","code":"rate_limited"}}"#, abort, 0, true)
            #expect(await expectCodeAsync(.apiStreamAborted) { _ = try await x.prepared.decryptSSEAll(utf8(data(#"{"encrypted_abort":"\#(abortText)"}"#))) }?.details["providerErrorCode"] == "rate_limited")
            for payload in [
                #"{"chunk_count":0,"error":{"message":"m","type":"t","code":1.5}}"#,
                #"{"chunk_count":0,"error":{"message":"","type":"t","code":1}}"#,
                #"{"chunk_count":0,"error":{"message":"m","type":"t","code":1},"extra":1}"#,
                #"{"chunk_count":1,"error":{"message":"m","type":"t","code":1}}"#,
                #"{"chunk_count":-0,"error":{"message":"m","type":"t","code":1}}"#,
                #"{"chunk_count":0,"error":"boom"}"#,
            ] {
                let sealed = seal(payload, abort, 0, true)
                await expectCodeAsync(.e2eeDecryptionFailed, payload) { _ = try await x.prepared.decryptSSEAll(utf8(data(#"{"encrypted_abort":"\#(sealed)"}"#))) }
            }
            for count in ["1.0", "1e0", "-1", "\"1\""] {
                let sealed = seal(#"{"chunk_count":\#(count)}"#, end, 1, true)
                await expectCodeAsync(.e2eeDecryptionFailed, count) { _ = try await x.prepared.decryptSSEAll(utf8(e0 + data(#"{"encrypted_end":"\#(sealed)"}"#) + done)) }
            }
        }
    }

    @Test func eventsAreHandedOnBeforeTheEndButAnIncompleteStreamAlwaysFails() async throws {
        let algo = SigningAlgorithm.ed25519
        let model = try E2EEKey.generate(algo, entropy: SystemEntropy())
        let x = try exchange(algo, model, #"{"model":"test-model","stream":true}"#, stream: true)
        let salt = [UInt8](repeating: 3, count: 16)
        let ev0 = ModelSide.seal(#"{"id":"c1"}"#, algo, reply: x.reply, shared: x.shared, requestNonce: x.nonce, salt: salt, endpoint: chat, outerStream: true, kind: E2EEv4.frameKindStreamEvent, seq: 0, isFinal: false)
        let end1 = ModelSide.seal(#"{"chunk_count":1}"#, algo, reply: x.reply, shared: x.shared, requestNonce: x.nonce, salt: salt, endpoint: chat, outerStream: true, kind: E2EEv4.frameKindStreamEnd, seq: 1, isFinal: true)
        let first = utf8("data: {\"id\":\"c1\"}\n\n")
        let core = x.prepared.newSSECore()
        #expect(try core.feed(utf8("data: {\"encrypted_event\":\"\(ev0)\"}\n\n")) == [first])
        #expect(try core.feed(utf8("data: {\"encrypted_end\":\"\(end1)\"}\n\n")).isEmpty)
        #expect(try core.feed(utf8("data: [DONE]\n\n")).isEmpty)
        #expect(try core.feed(utf8(" \n")).isEmpty)
        #expect(try core.end() == [utf8("data: [DONE]\n\n")])
        let cut = x.prepared.newSSECore()
        _ = try cut.feed(utf8("data: {\"encrypted_event\":\"\(ev0)\"}\n\n"))
        expectCode(.e2eeDecryptionFailed) { _ = try cut.end() }
        let mixed = x.prepared.newSSECore()
        #expect(try mixed.feed(utf8("data: {\"encrypted_event\":\"\(ev0)\"}\n\ndata: {}\n\n")) == [first])
        expectCode(.e2eeDecryptionFailed) { try mixed.throwIfFailed() }
        expectCode(.e2eeDecryptionFailed) { _ = try mixed.feed([]) }
        expectCode(.e2eeDecryptionFailed) { _ = try mixed.end() }
        var received: [[UInt8]] = []
        await expectCodeAsync(.e2eeDecryptionFailed) {
            for try await piece in x.prepared.decryptSSE(bodyStream([utf8("data: {\"encrypted_event\":\"\(ev0)\"}\n\ndata: {}\n\n")])) { received.append([UInt8](piece)) }
        }
        #expect(received == [first])
        let bounded = x.prepared.newSSECore(maxRecordBytes: 64)
        expectCode(.apiBodyTooLarge) { _ = try bounded.feed([UInt8](repeating: UInt8(ascii: "a"), count: 65)) }
    }

    @Test func aStreamIsRefusedAtTheRecordThatIsWrong() async throws {
        for algo in SigningAlgorithm.allCases {
            let model = try E2EEKey.generate(algo, entropy: SystemEntropy())
            let x = try exchange(algo, model, #"{"model":"test-model","stream":true,"messages":[]}"#, stream: true)
            let salt = SystemEntropy().bytes(16)
            func seal(_ payload: String, _ kind: UInt8, _ seq: UInt64, _ final: Bool, of e: Exchange? = nil) -> String {
                let e = e ?? x
                return ModelSide.seal(payload, algo, reply: e.reply, shared: e.shared, requestNonce: e.nonce, salt: salt, endpoint: chat, outerStream: true, kind: kind, seq: seq, isFinal: final)
            }
            let ev0 = seal(#"{"id":"c1","choices":[]}"#, E2EEv4.frameKindStreamEvent, 0, false)
            let end1 = seal(#"{"chunk_count":1}"#, E2EEv4.frameKindStreamEnd, 1, true)
            let endWithMore = seal(#"{"chunk_count":1,"usage":{}}"#, E2EEv4.frameKindStreamEnd, 1, true)
            let abort1 = seal(#"{"chunk_count":1,"error":{"message":"m","type":"t","code":1}}"#, E2EEv4.frameKindStreamAbort, 1, true)
            func data(_ body: String) -> String { "data: \(body)\n\n" }
            let done = "data: [DONE]\n\n"
            let e0 = data(#"{"encrypted_event":"\#(ev0)"}"#)
            let end = data(#"{"encrypted_end":"\#(end1)"}"#)
            let first = #"data: {"choices":[],"id":"c1"}"# + "\n\n"
            #expect(text(try await x.prepared.decryptSSEAll(utf8(e0 + end + done))) == first + done)
            let bad = [
                e0 + "data\n\n" + end + done,
                e0 + "data:\n\n" + end + done,
                e0 + "data: \n\n" + end + done,
                data(#"{"id":7,"encrypted_event":"\#(ev0)"}"#) + end + done,
                data(#"{"id":"","encrypted_event":"\#(ev0)"}"#) + end + done,
                e0 + data(#"{"id":["c1"],"encrypted_end":"\#(end1)"}"#) + done,
                e0 + data(#"{"encrypted_end":"\#(endWithMore)"}"#) + done,
                e0 + data(#"{"id":"other","encrypted_abort":"\#(abort1)"}"#),
            ]
            for (i, sse) in bad.enumerated() {
                for chunk in [Int.max, 1] {
                    await expectCodeAsync(.e2eeDecryptionFailed, "stream \(i)") { _ = try await x.prepared.decryptSSEAll(utf8(sse), chunk: chunk) }
                }
            }
            for outer in [#""id":"c1","#, ""] {
                await expectCodeAsync(.apiStreamAborted) { _ = try await x.prepared.decryptSSEAll(utf8(e0 + data("{\(outer)\"encrypted_abort\":\"\(abort1)\"}"))) }
            }
            for cut in [String(e0.dropLast(2)), String(e0.dropLast(1)), e0 + String(end.dropLast(2)), e0 + end + String(done.dropLast(2)) + "x"] {
                for chunk in [Int.max, 1] {
                    var received: [String] = []
                    await expectCodeAsync(.e2eeDecryptionFailed, "cut: \(cut.count)") {
                        for try await piece in x.prepared.decryptSSE(bodyStream(chunks(utf8(cut), chunk))) { received.append(text([UInt8](piece))) }
                    }
                    #expect(received == [first], "cut: \(cut.count)")
                }
            }
            let plain = try exchange(algo, model, #"{"model":"test-model","messages":[]}"#, stream: false)
            let theirs = seal(#"{"id":"c1","choices":[]}"#, E2EEv4.frameKindStreamEvent, 0, false, of: plain)
            let core = plain.prepared.newSSECore()
            expectCode(.e2eeDecryptionFailed) { _ = try core.feed(utf8(data(#"{"encrypted_event":"\#(theirs)"}"#))) }
        }
    }

    @Test func staleHeaderFieldsDoNotSurvive() throws {
        let key = E2EEModelKey(signingAlgorithm: .ed25519, publicKey: try E2EEKey.generate(.ed25519, entropy: SystemEntropy()).public)
        let stale = HTTPHeaders([
            ("x-key-mode", "ephemeral"), ("X-ENCRYPT-ALL-FIELDS", "true"), ("x-signing-algo", "ecdsa"), ("X-Client-Pub-Key", "00"),
            ("x-model-pub-key", "00"), ("X-Encryption-Version", "9"), ("content-length", "3"), ("Content-MD5", "x"), ("digest", "x"),
            ("Content-Digest", "x"), ("Repr-Digest", "x"), ("content-encoding", "gzip"), ("ETag", "x"), ("Last-Modified", "x"),
            ("Transfer-Encoding", "chunked"), ("Trailer", "x"), ("content-type", "text/plain"), ("X-No-Aliasing", "false"), ("Authorization", "Bearer k"),
        ])
        for version in E2EEVersion.allCases {
            let h = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#, headers: stale), key: key, version: version).request.headers
            let names = h.map { $0.name.lowercased() }
            #expect(Set(names).count == names.count, "a field is there twice")
            var expected = [
                "authorization": "Bearer k", "content-type": "application/json", "x-signing-algo": "ed25519", "x-model-pub-key": key.publicKey,
                "x-no-aliasing": "true", "x-encryption-version": "\(version.rawValue)", "x-client-pub-key": h["X-Client-Pub-Key"] ?? "",
            ]
            if version == .v3 { expected["x-encrypt-all-fields"] = "true" }
            #expect(Dictionary(uniqueKeysWithValues: h.map { ($0.name.lowercased(), $0.value) }) == expected)
            #expect(h["X-Client-Pub-Key"]?.count == 64)
        }
    }

    @Test func requestsUpstreamRefuses() throws {
        let key = E2EEModelKey(signingAlgorithm: .ed25519, publicKey: try E2EEKey.generate(.ed25519, entropy: SystemEntropy()).public)
        for body in ["{\"model\":\" \\t\u{a0}\"}", #"{"model":"m","stream":"yes"}"#, #"{"model":"m","stream":1}"#] {
            expectCode(.apiInvalidInput, body) { _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: key) }
        }
        for endpoint in E2EEv4.supportedEndpoints {
            let prepared = try PreparedE2EEChatRequest(v4Request: chatRequest(#"{"model":"m","stream":true}"#, url: "https://example.test/prefix\(endpoint)?x=1"), key: key)
            let outer = try #require(GoJSON.parseObject([UInt8](prepared.request.body!)))
            #expect(outer.has("stream") == E2EEv4.supportsStream(endpoint), "\(endpoint)")
        }
        for url in ["https://example.test/v1/messages", "https://example.test/v1/responses", "https://example.test/", "https://example.test/v1/chat/completions/x", "https://example.test/v1/chat/completions/"] {
            expectCode(.apiInvalidInput, url) { _ = try PreparedE2EEChatRequest(v4Request: chatRequest(#"{"model":"m"}"#, url: url), key: key) }
        }
        expectCode(.apiInvalidInput) { _ = try PreparedE2EEChatRequest(v4Request: chatRequest(#"{"model":"m"}"#), key: key, endpointPath: "/v1/unknown") }
        _ = try PreparedE2EEChatRequest(v4Request: chatRequest(#"{"model":"m","stream":"x"}"#, url: "https://example.test/v1/embeddings"), key: key)
    }

    @Test func ephemeralKeyMode() throws {
        let ed = E2EEModelKey(signingAlgorithm: .ed25519, publicKey: try E2EEKey.generate(.ed25519, entropy: SystemEntropy()).public)
        let body = #"{"model":"canonical/model","messages":[]}"#
        expectCode(.apiInvalidInput) { _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: ed, version: .v3, keyMode: .ephemeral) }
        #expect(try PreparedE2EEChatRequest(request: chatRequest(body), key: ed, version: .v4, keyMode: .ephemeral).request.headers["X-Key-Mode"] == "ephemeral")
        #expect(try PreparedE2EEChatRequest(request: chatRequest(body), key: ed, keyMode: .ephemeral).request.headers["X-Key-Mode"] == "ephemeral")
        #expect(try PreparedE2EEChatRequest(request: chatRequest(body), key: ed, keyMode: nil).request.headers["X-Key-Mode"] == nil)
        #expect(E2EEKeyMode.allCases.map(\.rawValue) == ["ephemeral"], "upstream accepts no other key mode")
        #expect(
            try PreparedE2EEChatRequest(request: chatRequest(body), key: ed, version: .v4, keyMode: "", clock: SystemClock(), entropy: SystemEntropy())
                .request.headers["X-Key-Mode"] == nil)
        expectCode(.apiInvalidInput) {
            _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: ed, version: .v4, keyMode: "Ephemeral", clock: SystemClock(), entropy: SystemEntropy())
        }
        expectCode(.apiInvalidInput) {
            _ = try PreparedE2EEChatRequest(v4Request: chatRequest(body), key: ed, endpointPath: "", keyMode: "static", clock: SystemClock(), entropy: SystemEntropy())
        }
        let vectors = (fixture("test-fixtures/ephemeral-model-key.json") as! [String: Any]).list("vectors")
        let pub = try #require(vectors.first { $0.str("algorithm") == "ecdsa" }).str("public_key")
        for encoded in [pub, "04" + pub, "0x04" + pub.uppercased()] {
            let key = E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: encoded)
            for endpoint in ["/v1/chat/completions", "/v1/embeddings", "/v1/messages", "/v1/responses", "/v1/rerank", "/v1/score"] {
                let request = chatRequest(#"{"model":"model","messages":[]}"#, url: "https://example.test\(endpoint)")
                if endpoint != chat {
                    expectCode(.apiInvalidInput, endpoint) { _ = try PreparedE2EEChatRequest(v4Request: request, key: key, endpointPath: "", keyMode: .ephemeral) }
                    continue
                }
                #expect(try PreparedE2EEChatRequest(v4Request: request, key: key, endpointPath: "", keyMode: .ephemeral).request.headers["X-Model-Pub-Key"] == pub, "noncanonical pin")
            }
        }
        #expect(try PreparedE2EEChatRequest(request: chatRequest(body), key: E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: "04" + pub)).request.headers["X-Model-Pub-Key"] == "04" + pub)
        expectCode(.e2eeModelPublicKeyInvalid) {
            _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "zz"), keyMode: .ephemeral)
        }
        let hybrid = "0\(6 + Int(unhex(pub)[63] & 1))" + pub
        #expect(try PreparedE2EEChatRequest(request: chatRequest(body), key: E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: hybrid)).request.headers["X-Model-Pub-Key"] == hybrid)
        expectCode(.e2eeModelPublicKeyInvalid) {
            _ = try PreparedE2EEChatRequest(request: chatRequest(body), key: E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: hybrid), keyMode: .ephemeral)
        }
    }

    @Test func ephemeralModelKeyBindingVectors() throws {
        let f = fixture("test-fixtures/ephemeral-model-key.json") as! [String: Any]
        let signer = f.hex("signer")
        let got = EphemeralModelKey.binding(publicKey: signer, model: f.str("model"), algo: .ed25519)
        #expect(got == Array(f.hex("report_data")[0..<32]))
        #expect(got != EphemeralModelKey.binding(publicKey: signer, model: "different-model", algo: .ed25519))
        #expect(got != EphemeralModelKey.binding(publicKey: [UInt8](repeating: 0x11, count: 32), model: f.str("model"), algo: .ed25519))
        #expect(got != signer)
        let ecdsaKey = f.hex("ecdsa_public_key")
        #expect(Hex.encode(EphemeralModelKey.binding(publicKey: ecdsaKey, model: f.str("model"), algo: .ecdsa)) + f.str("nonce") == f.str("ecdsa_report_data"))
        #expect(EphemeralModelKey.binding(publicKey: ecdsaKey, model: f.str("model"), algo: .ecdsa) != EphemeralModelKey.binding(publicKey: ecdsaKey, model: f.str("model"), algo: .ed25519))
        let vectors = f.list("vectors")
        #expect(vectors.count == 8)
        for v in vectors {
            let algo = try #require(SigningAlgorithm(rawValue: v.str("algorithm")))
            let digest = EphemeralModelKey.binding(publicKey: v.hex("public_key"), model: v.str("model"), algo: algo)
            #expect((Hex.encode(digest) + f.str("nonce") == v.str("report_data")) == !(v["tls_fingerprint"] is String))
            #expect(digest != EphemeralModelKey.binding(publicKey: v.hex("public_key"), model: "other-model", algo: algo), "model not bound")
        }
    }
}
