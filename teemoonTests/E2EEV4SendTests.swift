//
//  E2EEV4SendTests.swift
//  teemoonTests
//
//  E2EE v4 on the send path, through HTTPTransport and near.ai's shared SDK, against teemoon's own reference copy of the model's
//  side: every sealed near.ai send is v4 and no answer sends it again, near.ai's unauthenticated `unsupported_encryption_version` (HTTP 400) included (audit 2026-12-08: a forger's
//  downgrade); the request names the attested model id; every reply opens through the v4 openers or the turn fails;
//  a seal that fails locally sends nothing.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("E2EE v4 on the send path", .serialized)
struct E2EEV4SendTests {

    struct Rig {
        let transport: HTTPTransport
        let peer: E2EEPeer
        let modelKey: Curve25519.Signing.PrivateKey
    }

    static func rig(model: String = "z-ai/glm-5.3-flash", attested: String? = nil,
                    extraParams: [String: String] = [:], sealable: Bool = true) throws -> Rig {
        V4Stub.reset()
        NearAIModelCatalog.seeTierListForTests()
        var provider = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1", model: model)
        provider.extraParams = extraParams
        let modelKey = Curve25519.Signing.PrivateKey()
        let pub = modelKey.publicKey.rawRepresentation
        var record = AttestationRecord(
            composeHash: "t", mrtd: "t", osImageHash: "t", intelQuote: "", composeManifest: nil, gpuArch: nil,
            gpuNodeComposeHash: nil, modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil,
            modelEd25519PubKey: pub, quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
            fetchedAt: Date(), providerID: UUID())
        record.attestedModelName = attested ?? model
        // A record no check made has a peer that seals nothing.
        let peer = try sealable ? .sealing(to: pub) : #require(E2EEPeer(record))
        let context = TEEContext(baseURL: try #require(provider.openAIBaseURL), model: provider.model, apiKey: "k",
                                 attestation: record, gpuNodeURL: nil, e2eePeer: peer)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [V4Stub.self]
        let transport = HTTPTransport(provider: provider, apiKey: "k", teeContext: context, tools: [],
                                      urlSession: URLSession(configuration: config), wire: .stubbed(URLSession(configuration: config)))
        return Rig(transport: transport, peer: peer, modelKey: modelKey)
    }

    static func run(_ rig: Rig, prompt: String = "hello") async throws -> TurnOutput {
        try await rig.transport.runTurn(messages: [["role": "user", "content": prompt]], includeTools: false,
                                        onPartialContent: { _ in })
    }

    static func version(_ request: URLRequest) -> String? {
        request.value(forHTTPHeaderField: "X-Encryption-Version")
    }

    // MARK: - The model's side of the wire

    struct Opened {
        let outer: [String: Any]
        let inner: [String: Any]
        let session: E2EEV4Session
    }

    /// Opens a v4 request as the model enclave would: the outer pair binds the AAD, the frame carries the nonce.
    static func openWire(_ request: URLRequest, modelKey: Curve25519.Signing.PrivateKey) throws -> Opened {
        let body = try #require(V4Stub.body(of: request))
        let outer = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let blob = try Data(hexString: try #require(outer["encrypted_request"] as? String))
        let ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: blob.prefix(32))
        let modelX = try Ed25519ToX25519.privateKey(seed: modelKey.rawRepresentation)
        let shared = try modelX.sharedSecretFromKeyAgreement(with: ephemeral).withUnsafeBytes { Data($0) }
        let replyKey = try Data(hexString: try #require(request.value(forHTTPHeaderField: "X-Client-Pub-Key")))
        let model = try #require(outer["model"] as? String)
        let stream = outer["stream"] as? Bool ?? false
        let aad = E2EEV4.requestAAD(suite: .ed25519, replyKey: replyKey, path: E2EEV4.chatPath, model: model,
                                    stream: stream)
        let frame = try E2EEV4ConformanceTests.openRequest(blob, suite: .ed25519, sharedSecret: shared, aad: aad)
        let parsed = try E2EEV4ConformanceTests.parseRequestFrame(frame)
        let inner = try #require(try JSONSerialization.jsonObject(with: parsed.inner) as? [String: Any])
        return Opened(outer: outer, inner: inner, session: E2EEV4Session(
            suite: .ed25519, replyKey: replyKey, sharedSecret: shared, requestNonce: parsed.nonce,
            path: E2EEV4.chatPath, stream: stream))
    }

    static func salt() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

    static func chunk(_ delta: [String: Any], finish: String? = nil) -> [String: Any] {
        ["id": "chatcmpl-v4", "object": "chat.completion.chunk",
         "choices": [["index": 0, "delta": delta, "finish_reason": finish.map { $0 as Any } ?? NSNull()]]]
    }

    /// A v4 stream: one `encrypted_event` per chunk, then `encrypted_end` and `[DONE]` unless left out.
    static func sse(_ chunks: [[String: Any]], session: E2EEV4Session, end: Bool = true, done: Bool = true,
                    after: String = "") throws -> Data {
        let salt = salt()
        var text = ""
        for (i, c) in chunks.enumerated() {
            let hex = try E2EEV4ConformanceTests.sealReply(c, session: session, salt: salt, kind: .streamEvent,
                                                           seq: UInt64(i), isFinal: false)
            text += "data: " + (try E2EEV4ConformanceTests.line("encrypted_event", hex)) + "\n\n"
        }
        if end {
            let hex = try E2EEV4ConformanceTests.sealReply(["chunk_count": chunks.count], session: session, salt: salt,
                                                           kind: .streamEnd, seq: UInt64(chunks.count), isFinal: true)
            text += "data: " + (try E2EEV4ConformanceTests.line("encrypted_end", hex)) + "\n\n"
        }
        if done { text += "data: [DONE]\n\n" }
        return Data((text + after).utf8)
    }

    static func json(_ inner: [String: Any], session: E2EEV4Session) throws -> Data {
        let hex = try E2EEV4ConformanceTests.sealReply(inner, session: session, salt: salt(), kind: .response, seq: 0,
                                                       isFinal: true)
        var outer: [String: Any] = ["object": "chat.completion", "encrypted_response": hex]
        if let id = inner["id"] { outer["id"] = id }
        return try JSONSerialization.data(withJSONObject: outer)
    }

    static func answerSSE(_ rig: Rig, _ chunks: [[String: Any]]) {
        V4Stub.respond = { request, _ in
            let wire = try Self.openWire(request, modelKey: rig.modelKey)
            return .init(status: 200, contentType: "text/event-stream", body: try Self.sse(chunks, session: wire.session))
        }
    }

    /// near.ai's gateway answer for a version it does not take (nearai/cloud-api ErrorResponse::new).
    static let unsupported = Data(#"{"error":{"message":"E2EE v4 is not supported on this endpoint","type":"unsupported_encryption_version","param":null,"code":null}}"#.utf8)

    // MARK: - v4 by default

    @Test func aSealedNearAISendGoesOutAsV4() async throws {
        let rig = try Self.rig()
        let seen = LockedBox<[Opened]>([])
        V4Stub.respond = { request, _ in
            let wire = try Self.openWire(request, modelKey: rig.modelKey)
            seen.withValue { $0.append(wire) }
            return .init(status: 200, contentType: "text/event-stream",
                         body: try Self.sse([Self.chunk(["content": "Hi"], finish: "stop")], session: wire.session))
        }
        let out = try await Self.run(rig, prompt: "the secret prompt")
        #expect(out.content == "Hi")
        let requests = V4Stub.requests.value
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(Self.version(request) == "4")
        #expect(request.value(forHTTPHeaderField: "X-Client-Pub-Key")?.count == 64)
        #expect(request.value(forHTTPHeaderField: "X-Model-Pub-Key") == rig.peer.modelPubKeyHex)
        let wireBody = String(decoding: try #require(V4Stub.body(of: request)), as: UTF8.self)
        #expect(!wireBody.contains("the secret prompt"), "nothing of the prompt in the clear")
        let opened = try #require(seen.value.first)
        #expect(Set(opened.outer.keys) == ["model", "encrypted_request", "stream"])
        let messages = try #require(opened.inner["messages"] as? [[String: Any]])
        #expect(messages.first?["content"] as? String == "the secret prompt")
    }

    @Test func aStreamedReplyOpensThroughTheV4Opener() async throws {
        let rig = try Self.rig()
        Self.answerSSE(rig, [
            Self.chunk(["role": "assistant", "content": ""]),
            Self.chunk(["reasoning_content": "thinking"]),
            Self.chunk(["content": "Hel"]),
            Self.chunk(["content": "lo"]),
            Self.chunk([:], finish: "stop"),
        ])
        let out = try await Self.run(rig)
        #expect(out.content == "Hello")
        #expect(out.reasoning == "thinking")
        #expect(out.finish == .stop)
        #expect(out.report.isE2EEActive)
    }

    /// near.ai lands many sealed events in one network read; the chat hears of them once, not once per event.
    @Test func sixtyEventsInOneReadReachTheChatAsOneUpdate() async throws {
        let rig = try Self.rig()
        let pieces = StreamPublishGateTests.pieces
        // One body, one `didLoad`: the whole stream is one read. No frame passes during it, however long opening takes.
        Self.answerSSE(rig, pieces.map { Self.chunk(["content": $0]) } + [Self.chunk([:], finish: "stop")])
        let log = StreamPublishGateTests.ManualTimer()
        var transport = rig.transport
        transport.publishSchedule = log.schedule
        let updates = LockedBox<[String]>([])
        let out = try await transport.runTurn(messages: [["role": "user", "content": "hello"]], includeTools: false,
                                              onPartialContent: { text in updates.withValue { $0.append(text) } })
        #expect(updates.value == [pieces.joined()], "one update, byte for byte the reply")
        #expect(out.content == pieces.joined())
        #expect(out.report.isE2EEActive)
        #expect(log.armed == 1)
        #expect(log.cancelled == 1, "the end of the stream cancels the waiting timer")
        log.fireAll()
        #expect(updates.value == [pieces.joined()], "a frame after the end publishes nothing")
    }

    /// Text opened before a bad event is never published: the turn fails whole, though the good ones came in the same read.
    @Test func aReadThatFailsToOpenPublishesNothing() async throws {
        let valid = Array(StreamPublishGateTests.pieces.prefix(30)).map { Self.chunk(["content": $0]) }
        let cases: [(String, (E2EEV4Session) throws -> Data)] = [
            ("a tampered event after valid ones", { s in
                let other = E2EEV4Session(suite: s.suite, replyKey: s.replyKey, sharedSecret: Data(repeating: 7, count: 32),
                                          requestNonce: s.requestNonce, path: s.path, stream: s.stream)
                return try Self.sse(valid, session: s, end: false, done: false)
                    + Self.sse([Self.chunk(["content": "forged"])], session: other) }),
            ("the same as the stream's last bytes, and then it closes", { s in
                try Self.sse(valid, session: s, end: false, done: false) + Data("data: {\"encrypted_event\":\"00\"}\n\n".utf8) }),
        ]
        for (name, body) in cases {
            let rig = try Self.rig()
            V4Stub.respond = { request, _ in
                let wire = try Self.openWire(request, modelKey: rig.modelKey)
                return .init(status: 200, contentType: "text/event-stream", body: try body(wire.session))
            }
            var transport = rig.transport
            transport.publishInterval = .seconds(60)
            let configured = transport
            let updates = LockedBox<[String]>([])
            await #expect(throws: (any Error).self, "\(name)") {
                _ = try await configured.runTurn(messages: [["role": "user", "content": "hello"]], includeTools: false,
                                                 onPartialContent: { text in updates.withValue { $0.append(text) } })
            }
            #expect(updates.value.isEmpty, "\(name)")
        }
    }

    /// protects: a sealed reply is whole at its authenticated end, with [DONE] or without, its call runs, and nothing after the end is
    /// text (2026-12-27).
    @Test func aSealedReplyIsWholeAtItsAuthenticatedEnd() async throws {
        let call: [String: Any] = ["tool_calls": [["index": 0, "id": "c", "function": ["name": "web_search", "arguments": "{}"]]]]
        let text = Self.chunk(["content": "The answer."]), stop = Self.chunk([:], finish: "stop")
        for (name, chunks, late, runs) in [("no [DONE]", [text, stop], false, false), ("more after the end", [text, stop], true, false),
                                           ("a completed call", [text, Self.chunk(call), Self.chunk([:], finish: "tool_calls")], false, true)] {
            let rig = try Self.rig()
            V4Stub.respond = { request, _ in
                let session = try Self.openWire(request, modelKey: rig.modelKey).session
                let tail = late ? try Self.sse([Self.chunk(["content": " Not this."])], session: session, end: false, done: false) : Data()
                return .init(status: 200, contentType: "text/event-stream", body: try Self.sse(chunks, session: session, done: false) + tail)
            }
            let out = try await Self.run(rig)
            #expect(out.content == "The answer." && out.finish != .endedWithoutDone && out.report.verify != nil, "\(name)")
            #expect(out.toolCalls.isEmpty != runs, "\(name)")
        }
    }

    /// protects: a sealed reply without its authenticated end is never whole or verified and runs no tool, but its text, each chunk of
    /// it authenticated, stays as cut short (2026-12-27).
    @Test func aSealedReplyWithoutItsEndIsCutShort() async throws {
        let call: [String: Any] = ["tool_calls": [["index": 0, "id": "c", "function": ["name": "web_search", "arguments": "{}"]]]]
        let cases: [(String, [[String: Any]], done: Bool)] = [
            ("closed", [Self.chunk(["content": "The "]), Self.chunk(["content": "answer."])], false),
            ("[DONE] without its end", [Self.chunk(["content": "The answer."])], true),
            ("finished, and no end", [Self.chunk(["content": "The answer."]), Self.chunk([:], finish: "stop")], false),
            ("a completed call", [Self.chunk(["content": "The answer."]), Self.chunk(call), Self.chunk([:], finish: "tool_calls")], false),
        ]
        for (name, chunks, done) in cases {
            let rig = try Self.rig()
            V4Stub.respond = { request, _ in
                let wire = try Self.openWire(request, modelKey: rig.modelKey)
                return .init(status: 200, contentType: "text/event-stream",
                             body: try Self.sse(chunks, session: wire.session, end: false, done: done))
            }
            let shown = LockedBox("")
            let out = try await rig.transport.runTurn(messages: [["role": "user", "content": "hello"]], includeTools: false,
                                                      onPartialContent: { shown.value = $0 })
            #expect(out.content == "The answer." && shown.value == "The answer.", "\(name)")
            #expect(out.finish == .endedWithoutDone && out.toolCalls.isEmpty && out.report.verify == nil, "\(name)")
            #expect(out.report.isE2EEActive && V4Stub.requests.value.count == 1, "\(name)")
        }
    }

    // MARK: - Any reply that does not open fails the send

    @Test func aStreamThatDoesNotOpenFailsTheSend() async throws {
        let cases: [(String, (Rig, E2EEV4Session) throws -> Data)] = [
            ("a plaintext chunk", { _, _ in
                Data("data: {\"id\":\"x\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"hi\"}}]}\n\ndata: [DONE]\n\n".utf8) }),
            ("nothing but [DONE]", { _, s in try Self.sse([], session: s, end: false) }),
            ("the body ends before a word", { _, s in try Self.sse([Self.chunk(["role": "assistant"])], session: s, end: false, done: false) }),
            ("an end that does not open", { _, s in
                try Self.sse([Self.chunk(["content": "a"])], session: s, end: false, done: false) + Data("data: {\"encrypted_end\":\"00\"}\n\ndata: [DONE]\n\n".utf8) }),
            ("an event only named the end", { _, s in
                let event = String(decoding: try Self.sse([Self.chunk(["content": "a"])], session: s, end: false, done: false), as: UTF8.self)
                return Data((event + event.replacingOccurrences(of: "encrypted_event", with: "encrypted_end")).utf8) }),
            ("the last event does not open, and ends in CRs", { _, s in
                try Self.sse([Self.chunk(["content": "a"])], session: s, end: false, done: false) + Data("data: {\"encrypted_event\":\"00\"}\r\r".utf8) }),
            ("the last event does not open, and has no blank line", { _, s in
                try Self.sse([Self.chunk(["content": "a"])], session: s, end: false, done: false) + Data("data: {\"encrypted_event\":\"00\"}\r\n".utf8) }),
            ("a frame sealed to another request", { rig, s in
                let other = E2EEV4Session(suite: s.suite, replyKey: s.replyKey, sharedSecret: Data(repeating: 7, count: 32),
                                          requestNonce: s.requestNonce, path: s.path, stream: s.stream)
                return try Self.sse([Self.chunk(["content": "a"])], session: other) }),
            ("an event: error", { _, _ in Data("event: error\ndata: {\"error\":{\"message\":\"x\"}}\n\n".utf8) }),
        ]
        for (name, make) in cases {
            let rig = try Self.rig()
            V4Stub.respond = { request, _ in
                let wire = try Self.openWire(request, modelKey: rig.modelKey)
                return .init(status: 200, contentType: "text/event-stream", body: try make(rig, wire.session))
            }
            await #expect(throws: LLMError.self, "\(name)") { _ = try await Self.run(rig) }
            #expect(V4Stub.requests.value.count == 1, "\(name): re-sent")
        }
    }

    @Test func aJSONReplyThatDoesNotOpenFailsTheSend() async throws {
        let plain: [String: Any] = ["id": "chatcmpl-j", "choices": [["index": 0, "finish_reason": "stop",
                                                                     "message": ["role": "assistant", "content": "hi"]]]]
        let cases: [(String, (E2EEV4Session) throws -> Data)] = [
            // Every sealed request asks for a stream; near.ai's own SDK refuses any other answer to one.
            ("a sealed reply that is no stream", { s in try Self.json(plain, session: s) }),
            ("a plaintext reply", { _ in try JSONSerialization.data(withJSONObject: plain) }),
            ("not JSON", { _ in Data("hello".utf8) }),
            ("a plaintext field beside the ciphertext", { s in
                var outer = try #require(try JSONSerialization.jsonObject(with: try Self.json(plain, session: s)) as? [String: Any])
                outer["choices"] = plain["choices"]
                return try JSONSerialization.data(withJSONObject: outer) }),
        ]
        for (name, make) in cases {
            let rig = try Self.rig()
            V4Stub.respond = { request, _ in
                let wire = try Self.openWire(request, modelKey: rig.modelKey)
                return .init(status: 200, contentType: "application/json", body: try make(wire.session))
            }
            await #expect(throws: LLMError.self, "\(name)") { _ = try await Self.run(rig) }
            #expect(V4Stub.requests.value.count == 1, "\(name): re-sent")
        }
    }

    // MARK: - unsupported_encryption_version fails closed

    /// The 400 is unauthenticated and near.ai never sends it on chat, so only a forger does: no v3 resend (audit 2026-12-08).
    @Test func unsupportedEncryptionVersionFailsTheTurnWithNoV3Resend() async throws {
        let rig = try Self.rig()
        V4Stub.respond = { _, _ in .init(status: 400, contentType: "application/json", body: Self.unsupported) }
        await #expect(throws: LLMError.self) { _ = try await Self.run(rig) }
        #expect(V4Stub.requests.value.count == 1, "exactly one request")
        #expect(V4Stub.requests.value.map(Self.version) == ["4"], "no v3 request leaves")
    }

    /// sendgate.json 0.9.4 encryptionVersion: the rows Android runs too.
    @Test func everyEncryptionVersionRowFailsWithOneV4Request() async throws {
        guard let v = try await SendGateRuleTests.vectors() else { return }
        #expect(v.encryptionVersion.count >= 3)
        for row in v.encryptionVersion {
            #expect(row.requestVersion == "4" && row.turn == "fails", "\(row.name): only a failed v4 turn is pinned")
            let rig = try Self.rig()
            V4Stub.respond = { _, _ in .init(status: row.status, contentType: "application/json", body: Data(row.body.utf8)) }
            await #expect(throws: LLMError.self, "\(row.name)") { _ = try await Self.run(rig) }
            #expect(V4Stub.requests.value.count == row.requests, "\(row.name)")
            #expect(V4Stub.requests.value.map(Self.version) == row.versionsOnWire.map(Optional.some), "\(row.name)")
        }
    }

    /// Nothing is remembered from the answer: the next send to that model is v4 again.
    @Test func theNextSendAfterUnsupportedIsStillV4() async throws {
        let first = try Self.rig()
        V4Stub.respond = { _, _ in .init(status: 400, contentType: "application/json", body: Self.unsupported) }
        await #expect(throws: LLMError.self) { _ = try await Self.run(first) }

        let second = try Self.rig()
        Self.answerSSE(second, [Self.chunk(["content": "again"], finish: "stop")])
        let out = try await Self.run(second)
        #expect(out.content == "again")
        #expect(V4Stub.requests.value.map(Self.version) == ["4"])
    }

    /// No answer, unsupported_encryption_version included, is ever sent again under v3.
    @Test func noAnswerFallsBackToV3() async throws {
        let answers: [(Int, String)] = [
            (400, String(decoding: Self.unsupported, as: UTF8.self)),
            (500, #"{"error":{"message":"Internal error","type":"server_error","param":null,"code":null}}"#),
            (401, #"{"error":{"message":"Invalid API key","type":"authentication_error","param":null,"code":null}}"#),
            (400, #"{"error":{"message":"Invalid X-Encryption-Version: 4. Must be 1, 2 or 3","type":"bad_request","param":null,"code":null}}"#),
            (400, #"{"error":{"message":"Model 'a' is an alias of 'b'. Model aliases are not supported with E2EE v4; use the canonical model name 'b'.","type":"model_alias_rejected","param":null,"code":null}}"#),
            (400, #"{"error":{"message":"Auto-redact is not supported with E2EE v4","type":"unsupported_parameter","param":null,"code":null}}"#),
            (400, #"{"error":{"message":"unsupported_encryption_version","type":"invalid_request_error","param":null,"code":null}}"#),
            (500, String(decoding: Self.unsupported, as: UTF8.self)),
            (400, "unsupported_encryption_version"),
            (503, ""),
        ]
        for (status, body) in answers {
            let rig = try Self.rig()
            V4Stub.respond = { _, _ in .init(status: status, contentType: "application/json", body: Data(body.utf8)) }
            await #expect(throws: LLMError.self, "\(status) \(body)") { _ = try await Self.run(rig) }
            #expect(V4Stub.requests.value.map(Self.version) == ["4"], "\(status) \(body)")
        }
    }

    @Test func aTransportErrorNeverFallsBack() async throws {
        let rig = try Self.rig()
        V4Stub.failure = URLError(.networkConnectionLost)
        await #expect(throws: (any Error).self) { _ = try await Self.run(rig) }
        #expect(V4Stub.requests.value.map(Self.version) == ["4"])
    }

    // MARK: - The chat's title request (the maintainer 2026-12-08: "Near ai ios doesnt seem to generate title")

    /// The title request goes out on the turn's sealed path with its own settings (ChatTitleRequest.liveTransport:
    /// lowest effort, a max_tokens cap): it must leave as v4 and its reply must come back as the title.
    @Test func theTitleRequestGoesOutSealedAsV4AndItsReplyComesBack() async throws {
        let rig = try Self.rig()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [V4Stub.self]
        let context = try #require(rig.transport.seal.context)
        let title = ChatTitleRequest.liveTransport(provider: rig.transport.provider, apiKey: "k", teeContext: context,
                                                   urlSession: URLSession(configuration: config), wire: .stubbed(URLSession(configuration: config)))
        let transport = try #require(title as? HTTPTransport)
        let seen = LockedBox<[Opened]>([])
        V4Stub.respond = { request, _ in
            let wire = try Self.openWire(request, modelKey: rig.modelKey)
            seen.withValue { $0.append(wire) }
            return .init(status: 200, contentType: "text/event-stream",
                         body: try Self.sse([Self.chunk(["content": "Weekend in Lisbon"], finish: "stop")], session: wire.session))
        }
        let outcome = await ChatTitleRequest.run(transport, provider: rig.transport.provider, threadID: UUID(), sealed: true,
                                                 firstUserText: "plan a weekend in lisbon", firstReply: "Day one: Alfama.")
        #expect(V4Stub.requests.value.map(Self.version) == ["4"], "the title request did not leave as v4: \(outcome.debugInfo.responseBody ?? "")")
        #expect(outcome.reply == "Weekend in Lisbon", "no title came back: \(outcome.debugInfo.responseBody ?? "nil")")
        if let inner = seen.value.first?.inner { print("[title] sealed body keys: \(inner.keys.sorted())") }
    }

    // MARK: - The model id

    /// v4 refuses aliases: the request names the id the enclave's attestation answered with.
    @Test func theRequestNamesTheAttestedModel() async throws {
        let canonical = "deepseek-ai/DeepSeek-V4.1-Flash-1017"
        let rig = try Self.rig(model: "deepseek-ai/deepseek-v4.1-flash-1017", attested: canonical)
        let seen = LockedBox<[Opened]>([])
        V4Stub.respond = { request, _ in
            let wire = try Self.openWire(request, modelKey: rig.modelKey)
            seen.withValue { $0.append(wire) }
            return .init(status: 200, contentType: "text/event-stream",
                         body: try Self.sse([Self.chunk(["content": "ok"], finish: "stop")], session: wire.session))
        }
        _ = try await Self.run(rig)
        let opened = try #require(seen.value.first)
        #expect(opened.outer["model"] as? String == canonical)
        #expect(opened.inner["model"] as? String == canonical)
    }

    // MARK: - The version the session shows

    @Test @MainActor func theSessionRecordsTheVersionThatWentOut() async throws {
        let rig = try Self.rig()
        Self.answerSSE(rig, [Self.chunk(["content": "Hi"], finish: "stop")])
        let v4 = try await Self.run(rig)
        let session = ConfidentialSession(providers: ProviderStore(inMemory: true))
        session.recordRequestOutcome(debugInfo: Self.debugInfo(v4.report), error: nil)
        #expect(session.lastSealedE2EEVersion == "4")
    }

    /// A failed turn's version comes from the error's request when the server answered it (formal/E2EEVersion.tla
    /// LastSealedIsUsed); a timeout or a seal that threw reads nil, never a version nothing carried.
    @Test @MainActor func aFailedTurnRecordsTheVersionOnlyWhenTheServerAnswered() async throws {
        let seeded = LastRequestDebugInfo(providerName: "near.ai", url: nil, requestHeaders: nil, requestBodyJSON: nil,
                                          responseBody: nil, toolCalls: [], threadID: UUID(), totalDuration: nil,
                                          timeToFirstToken: nil, outputTokens: nil, isE2EEActive: true)
        func outcome(_ rig: Rig) async throws -> String? {
            // A timeout reaches runTurn's caller as a URLError: no LLMError, nothing that says the request left.
            let error = try await #require(throws: (any Error).self) { _ = try await Self.run(rig) }
            let session = ConfidentialSession(providers: ProviderStore(inMemory: true))
            session.recordRequestOutcome(debugInfo: seeded, error: error as? LLMError)
            return session.lastSealedE2EEVersion
        }
        let answered = try Self.rig()
        V4Stub.respond = { _, _ in .init(status: 500, contentType: "application/json", body: Data(#"{"error":{"message":"x"}}"#.utf8)) }
        #expect(try await outcome(answered) == "4", "the sealed v4 request left and the server answered it")

        let timedOut = try Self.rig()
        V4Stub.failure = URLError(.timedOut)
        #expect(try await outcome(timedOut) == nil, "no answer: nothing proves the request left")

        let sealFails = try Self.rig(sealable: false)
        #expect(try await outcome(sealFails) == nil, "the seal threw: nothing left")
    }

    static func debugInfo(_ report: TurnReport) -> LastRequestDebugInfo {
        LastRequestDebugInfo(providerName: "near.ai", url: report.url, requestHeaders: report.requestHeaders,
                             requestBodyJSON: nil, responseBody: nil, toolCalls: [], threadID: UUID(),
                             totalDuration: nil, timeToFirstToken: nil, outputTokens: nil,
                             isE2EEActive: report.isE2EEActive)
    }

    // MARK: - Fail closed

    /// A seal that throws sends nothing.
    @Test func aSealThatFailsLocallySendsNothing() async throws {
        let rig = try Self.rig(sealable: false)
        V4Stub.respond = { _, _ in .init(status: 200, contentType: "text/event-stream", body: Data()) }
        await #expect(throws: LLMError.self) { _ = try await Self.run(rig) }
        #expect(V4Stub.requests.value.isEmpty, "nothing touched the wire")
    }

    @Test func aBodyOutsideTheAllowListSendsNothing() async throws {
        let rig = try Self.rig(extraParams: ["return_token_ids": "true"])
        V4Stub.respond = { _, _ in .init(status: 200, contentType: "text/event-stream", body: Data()) }
        await #expect(throws: LLMError.self) { _ = try await Self.run(rig) }
        #expect(V4Stub.requests.value.isEmpty)
    }
}

final class V4Stub: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable { var status: Int; var contentType: String; var body: Data }
    static let requests = LockedBox<[URLRequest]>([])
    nonisolated(unsafe) static var respond: (URLRequest, Int) throws -> Answer = { _, _ in
        Answer(status: 503, contentType: "application/json", body: Data())
    }
    nonisolated(unsafe) static var failure: URLError?

    static func reset() {
        requests.value = []
        respond = { _, _ in Answer(status: 503, contentType: "application/json", body: Data()) }
        failure = nil
    }

    static func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var copy = request
        copy.httpBody = Self.body(of: request)
        let index = Self.requests.withValue { list -> Int in
            list.append(copy)
            return list.count - 1
        }
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let answer = (try? Self.respond(copy, index)) ?? Answer(status: 599, contentType: "text/plain", body: Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil,
                                                              headerFields: ["Content-Type": answer.contentType])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
