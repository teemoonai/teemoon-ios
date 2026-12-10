//
//  E2EEV3TransportTests.swift
//  teemoonTests
//
//  docs/E2EE_V3.md through HTTPTransport: what a sealed turn puts on the wire, how strict its reply is, and that no
//  answer from the server ever sends the request again under v2 or in plaintext (conformance/e2ee-v3.json `downgrade`).
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("E2EE v3 through the transport", .serialized)
struct E2EEV3TransportTests {

    struct Rig {
        let transport: HTTPTransport
        let peer: E2EEPeer
    }

    static func rig(tools: Bool = false) throws -> Rig {
        V3Stub.reset()
        NearAIModelCatalog.seeTierListForTests()
        let provider = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1", model: "z-ai/glm-5.3-flash")
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let peer = try E2EEPeer(modelEd25519PubKey: key)
        let record = AttestationRecord(
            composeHash: "t", mrtd: "t", osImageHash: "t", intelQuote: "", composeManifest: nil, gpuArch: nil,
            gpuNodeComposeHash: nil, modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil,
            modelEd25519PubKey: key, quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
            fetchedAt: Date(), providerID: UUID())
        let context = TEEContext(baseURL: try #require(provider.openAIBaseURL), model: provider.model, apiKey: "k",
                                 attestation: record, gpuNodeURL: nil, e2eePeer: peer)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [V3Stub.self]
        let transport = HTTPTransport(provider: provider, apiKey: "k", teeContext: context,
                                      tools: tools ? [BraveWebSearchTool(apiKey: "b")] : [],
                                      urlSession: URLSession(configuration: config), e2eeVersions: .v3Only())
        return Rig(transport: transport, peer: peer)
    }

    static func seal(_ text: String, for peer: E2EEPeer) throws -> String {
        try E2EEEnvelope.seal(plaintext: Data(text.utf8), recipientPubKey: peer.agreementKey.publicKey).hexString
    }

    static func sse(_ chunks: [[String: Any]], done: Bool = true, after: String = "") throws -> Data {
        var text = ""
        for chunk in chunks {
            text += "data: " + String(decoding: try JSONSerialization.data(withJSONObject: chunk), as: UTF8.self) + "\n\n"
        }
        if done { text += "data: [DONE]\n\n" }
        return Data((text + after).utf8)
    }

    static func chunk(_ delta: [String: Any], finish: String? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var choice: [String: Any] = ["index": 0, "delta": delta, "finish_reason": finish ?? NSNull()]
        for (k, v) in extra { choice[k] = v }
        return ["id": "chatcmpl-v3t", "object": "chat.completion.chunk", "choices": [choice]]
    }

    static func run(_ rig: Rig, tools: Bool = false) async throws -> TurnOutput {
        try await rig.transport.runTurn(messages: [["role": "user", "content": "hello"]], includeTools: tools,
                                        onPartialContent: { _ in })
    }

    // MARK: - The wire

    @Test func aSealedRequestGoesOutAsV3WithEveryHeader() async throws {
        let rig = try Self.rig()
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: try Self.sse([Self.chunk(["content": try Self.seal("hi", for: rig.peer)], finish: "stop")]))
        _ = try await Self.run(rig)
        let request = try #require(V3Stub.requests.value.first)
        #expect(request.value(forHTTPHeaderField: "X-Encryption-Version") == "3")
        #expect(request.value(forHTTPHeaderField: "X-Encrypt-All-Fields") == "true")
        #expect(request.value(forHTTPHeaderField: "X-No-Aliasing") == "true")
        #expect(request.value(forHTTPHeaderField: "X-Signing-Algo") == "ed25519")
        #expect(request.value(forHTTPHeaderField: "X-Client-Pub-Key") == rig.peer.clientPubKeyHex)
        #expect(request.value(forHTTPHeaderField: "X-Model-Pub-Key") == rig.peer.modelPubKeyHex)
    }

    /// The content on the wire opens only under the v3 AAD for `messages[].content` and this request's reply key.
    @Test func theWiresContentIsBoundToItsLabelAndReplyKey() async throws {
        let model = Curve25519.Signing.PrivateKey()
        V3Stub.reset()
        let provider = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1", model: "z-ai/glm-5.3-flash")
        let peer = try E2EEPeer(modelEd25519PubKey: model.publicKey.rawRepresentation)
        let record = AttestationRecord(
            composeHash: "t", mrtd: "t", osImageHash: "t", intelQuote: "", composeManifest: nil, gpuArch: nil,
            gpuNodeComposeHash: nil, modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil,
            modelEd25519PubKey: model.publicKey.rawRepresentation, quoteVerification: nil, gpuQuoteVerification: nil,
            modelQuoteVerification: nil, fetchedAt: Date(), providerID: UUID())
        let context = TEEContext(baseURL: try #require(provider.openAIBaseURL), model: provider.model, apiKey: "k",
                                 attestation: record, gpuNodeURL: nil, e2eePeer: peer)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [V3Stub.self]
        let transport = HTTPTransport(provider: provider, apiKey: "k", teeContext: context, tools: [],
                                      urlSession: URLSession(configuration: config), e2eeVersions: .v3Only())
        V3Stub.answer = .init(status: 503, contentType: "application/json", body: Data())
        _ = try? await transport.runTurn(messages: [["role": "user", "content": "the secret prompt"]], includeTools: false,
                                         onPartialContent: { _ in })
        let request = try #require(V3Stub.requests.value.first)
        let wireBody = try #require(V3Stub.body(of: request))
        let body = try #require(try JSONSerialization.jsonObject(with: wireBody) as? [String: Any])
        let hex = try #require(((body["messages"] as? [[String: Any]])?.first)?["content"] as? String)
        let wire = try Data(hexString: hex)
        let secret = try Ed25519ToX25519.privateKey(seed: model.rawRepresentation)
        let opened = try E2EEEnvelope.open(wireFormat: wire, privateKey: secret, authenticating: peer.requestAAD.field(.messagesContent))
        #expect(String(decoding: opened, as: UTF8.self) == "the secret prompt")
        #expect(throws: (any Error).self, "the v2 open") { _ = try E2EEEnvelope.open(wireFormat: wire, privateKey: secret) }
        #expect(throws: (any Error).self, "another label") {
            _ = try E2EEEnvelope.open(wireFormat: wire, privateKey: secret, authenticating: peer.requestAAD.field(.messagesName))
        }
    }

    // MARK: - No downgrade

    /// near.ai defines no "v3 unsupported" answer (docs/E2EE_V3.md "Downgrade rule"). Every answer in the kit, the
    /// pre-v3 proxy's 400 included: exactly one request leaves, as v3, and the turn fails. Nothing is re-sent.
    @Test func noAnswerEverSendsTheRequestAgain() async throws {
        guard let kit = try E2EEV3ConformanceTests.kit() else { return }
        let answers = try #require((kit["downgrade"] as? [String: Any])?["answers"] as? [[String: Any]])
        #expect(answers.count == 8)
        for answer in answers {
            let rig = try Self.rig()
            let status = try #require(answer["status"] as? Int)
            V3Stub.answer = .init(status: status, contentType: "application/json",
                                  body: Data(try #require(answer["body"] as? String).utf8))
            await #expect(throws: LLMError.self, "\(status)") { _ = try await Self.run(rig) }
            #expect(V3Stub.requests.value.count == 1, "\(status) \(answer["body"] ?? ""): re-sent")
            for request in V3Stub.requests.value {
                #expect(request.value(forHTTPHeaderField: "X-Encryption-Version") == "3", "\(status)")
                #expect(request.value(forHTTPHeaderField: "X-Encrypt-All-Fields") == "true", "\(status): sealed")
            }
        }
    }

    /// A timeout and a dropped connection fail the turn; neither re-sends.
    @Test func aTransportErrorNeverSendsTheRequestAgain() async throws {
        for error in [URLError(.timedOut), URLError(.networkConnectionLost), URLError(.secureConnectionFailed)] {
            let rig = try Self.rig()
            V3Stub.failure = error
            await #expect(throws: (any Error).self, "\(error.code)") { _ = try await Self.run(rig) }
            #expect(V3Stub.requests.value.count == 1, "\(error.code): re-sent")
            #expect(V3Stub.requests.value.first?.value(forHTTPHeaderField: "X-Encryption-Version") == "3")
        }
    }

    /// A reply that does not open fails the turn: never shown, never re-sent.
    @Test func anUndecryptableReplyNeverSendsTheRequestAgain() async throws {
        let rig = try Self.rig()
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: try Self.sse([Self.chunk(["content": "68656c6c6f"], finish: "stop")]))
        await #expect(throws: LLMError.self) { _ = try await Self.run(rig) }
        #expect(V3Stub.requests.value.count == 1)
    }

    // MARK: - Strict replies

    @Test func aStreamedReplyOpensEveryProtectedField() async throws {
        let rig = try Self.rig(tools: true)
        let p = rig.peer
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream", body: try Self.sse([
            Self.chunk(["role": "assistant", "content": ""]),
            Self.chunk(["reasoning_content": try Self.seal("thinking", for: p)]),
            Self.chunk(["content": try Self.seal("Hel", for: p)],
                       extra: ["logprobs": ["content": [["token": try Self.seal("Hel", for: p), "bytes": try Self.seal("[72,101,108]", for: p)]]]]),
            Self.chunk(["content": try Self.seal("lo", for: p)]),
            Self.chunk(["nearai_tool_result": ["tool_call_id": "c", "output": try Self.seal("tool output", for: p)]]),
            Self.chunk([:], finish: "stop"),
        ]))
        let out = try await Self.run(rig, tools: true)
        #expect(out.content == "Hello")
        #expect(out.reasoning == "thinking")
    }

    @Test func partialToolCallDeltasOpenPerFragment() async throws {
        let rig = try Self.rig(tools: true)
        let p = rig.peer
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream", body: try Self.sse([
            Self.chunk(["tool_calls": [["index": 0, "id": "call_1", "type": "function",
                                        "function": ["name": try Self.seal("web_search", for: p), "arguments": ""]]]]),
            Self.chunk(["tool_calls": [["index": 0, "function": ["arguments": try Self.seal("{\"query\":", for: p)]]]]),
            Self.chunk(["tool_calls": [["index": 0, "function": ["arguments": try Self.seal("\"x\"}", for: p)]]]]),
            Self.chunk([:], finish: "tool_calls"),
        ]))
        let out = try await Self.run(rig, tools: true)
        #expect(out.toolCalls[0]?.name == "web_search")
        #expect(out.toolCalls[0]?.arguments == "{\"query\":\"x\"}")
    }

    /// v3 strictness: fields the parser never shows still have to open. A v2 client let each of these through.
    @Test func aStreamedReplyWithAnyUnopenableProtectedFieldFails() async throws {
        let cases: [(String, (E2EEPeer) throws -> [String: Any])] = [
            ("tool result output in the clear", { _ in Self.chunk(["nearai_tool_result": ["output": "tool output"]]) }),
            ("logprob token in the clear", { p in Self.chunk(["content": try Self.seal("a", for: p)],
                                                              extra: ["logprobs": ["content": [["token": "a"]]]]) }),
            ("logprob bytes in the clear", { p in Self.chunk(["content": try Self.seal("a", for: p)],
                                                              extra: ["logprobs": ["content": [["token": try Self.seal("a", for: p), "bytes": [97]]]]]) }),
            ("refusal in the clear", { _ in Self.chunk(["refusal": "no"]) }),
            ("audio data in the clear", { _ in Self.chunk(["audio": ["data": "UklGRg=="]]) }),
            ("delta is a string", { _ in ["id": "x", "choices": [["index": 0, "delta": "oops"]]] }),
            ("tool_calls is an object", { _ in Self.chunk(["tool_calls": ["0": ["function": ["name": "x"]]]]) }),
            ("tool-call argument fragment in the clear", { _ in
                Self.chunk(["tool_calls": [["index": 0, "function": ["arguments": "{\"q\":1}"]]]]) }),
        ]
        for (name, make) in cases {
            let rig = try Self.rig(tools: true)
            V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                                  body: try Self.sse([try make(rig.peer), Self.chunk([:], finish: "stop")]))
            await #expect(throws: LLMError.self, "\(name)") { _ = try await Self.run(rig, tools: true) }
        }
    }

    @Test func aJSONReplyWithAnUnopenableProtectedFieldFails() async throws {
        let rig = try Self.rig()
        let message: [String: Any] = ["role": "assistant", "content": try Self.seal("fine", for: rig.peer)]
        let body: [String: Any] = ["id": "chatcmpl-j", "choices": [["index": 0, "finish_reason": "stop", "message": message,
                                                                    "logprobs": ["content": [["token": "fine"]]]]]]
        V3Stub.answer = .init(status: 200, contentType: "application/json", body: try JSONSerialization.data(withJSONObject: body))
        await #expect(throws: LLMError.self) { _ = try await Self.run(rig) }
    }

    @Test func aJSONReplyOpens() async throws {
        let rig = try Self.rig()
        let message: [String: Any] = ["role": "assistant", "content": try Self.seal("fine", for: rig.peer),
                                      "reasoning_content": try Self.seal("why", for: rig.peer), "refusal": NSNull()]
        let body: [String: Any] = ["id": "chatcmpl-j", "choices": [["index": 0, "finish_reason": "stop", "message": message]],
                                   "usage": ["completion_tokens": 3]]
        V3Stub.answer = .init(status: 200, contentType: "application/json", body: try JSONSerialization.data(withJSONObject: body))
        let out = try await Self.run(rig)
        #expect(out.content == "fine")
        #expect(out.reasoning == "why")
    }

    /// inference-sdk #169 (58152a4): the stream ends at the [DONE] event; what follows is neither opened nor parsed.
    @Test func nothingAfterDoneIsOpened() async throws {
        let rig = try Self.rig()
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: try Self.sse([Self.chunk(["content": try Self.seal("done", for: rig.peer)])],
                                                 after: "data: {not json\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"zz\"}}]}\n\n"))
        let out = try await Self.run(rig)
        #expect(out.content == "done")
        // The same with the garbage on the line right after [DONE], no blank line between (android 78673356).
        let rig2 = try Self.rig()
        let chunk = try JSONSerialization.data(withJSONObject: Self.chunk(["content": try Self.seal("done", for: rig2.peer)]))
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: Data("data: ".utf8) + chunk + Data("\n\ndata: [DONE]\ndata: {not json\n\n".utf8))
        #expect(try await Self.run(rig2).content == "done")
    }

    /// #169: EOF without [DONE] is not an E2EE failure; the last record without its blank line is still opened.
    @Test func aStreamThatEndsAtEOFStillOpensItsLastRecord() async throws {
        let rig = try Self.rig()
        let first = try JSONSerialization.data(withJSONObject: Self.chunk(["content": try Self.seal("a", for: rig.peer)]))
        let last = try JSONSerialization.data(withJSONObject: Self.chunk(["content": try Self.seal("b", for: rig.peer)], finish: "stop"))
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: Data("data: ".utf8) + first + Data("\n\ndata: ".utf8) + last)
        let out = try await Self.run(rig)
        #expect(out.content == "ab")
        let bad = try JSONSerialization.data(withJSONObject: Self.chunk(["content": "6869"], finish: "stop"))
        let rig2 = try Self.rig()
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: Data("data: ".utf8) + first + Data("\n\ndata: ".utf8) + bad)
        await #expect(throws: LLMError.self, "the unterminated last record is opened, so it can fail") { _ = try await Self.run(rig2) }
    }

    // MARK: - The expert line

    @Test func theTurnReportCarriesTheVersionThatWentOut() async throws {
        let rig = try Self.rig()
        V3Stub.answer = .init(status: 200, contentType: "text/event-stream",
                              body: try Self.sse([Self.chunk(["content": try Self.seal("hi", for: rig.peer)], finish: "stop")]))
        let out = try await Self.run(rig)
        #expect(out.report.isE2EEActive)
        #expect(E2EEVersionCopy.version(sentWith: out.report.requestHeaders) == "3")
        #expect(E2EEVersionCopy.version(sentWith: ["x-encryption-version": "3"]) == "3", "header names are case-blind")
        #expect(E2EEVersionCopy.version(sentWith: [:]) == nil)
        #expect(E2EEVersionCopy.version(sentWith: nil) == nil)
    }

    @Test @MainActor func theSessionRemembersTheVersionOfTheLastSealedRequest() {
        let session = ConfidentialSession(providers: ProviderStore(inMemory: true))
        #expect(session.lastSealedE2EEVersion == nil)
        let sealed = LastRequestDebugInfo(providerName: "p", url: nil, requestHeaders: ["X-Encryption-Version": "3"],
                                          requestBodyJSON: nil, responseBody: nil, toolCalls: [], threadID: UUID(),
                                          totalDuration: nil, timeToFirstToken: nil, outputTokens: nil, isE2EEActive: true)
        session.recordRequestOutcome(debugInfo: sealed, error: nil)
        #expect(session.lastSealedE2EEVersion == "3")
        let plain = LastRequestDebugInfo(providerName: "p", url: nil, requestHeaders: ["X-Encryption-Version": "3"],
                                         requestBodyJSON: nil, responseBody: nil, toolCalls: [], threadID: UUID(),
                                         totalDuration: nil, timeToFirstToken: nil, outputTokens: nil, isE2EEActive: false)
        session.recordRequestOutcome(debugInfo: plain, error: nil)
        #expect(session.lastSealedE2EEVersion == nil, "a request that went out unsealed used no E2EE version")
        #expect(E2EEVersionCopy.expertLine(version: "3") == "encryption · near.ai E2EE v3", "approved wording, pm 2026-11-29")
        #expect(E2EEVersionCopy.expertLine(version: nil) == nil)
        #expect(E2EEVersionCopy.expertLine(version: "4") == "encryption · near.ai E2EE v4", "follows the send (pm 905f2da)")
    }
}

final class V3Stub: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable { var status: Int; var contentType: String; var body: Data }
    static let requests = LockedBox<[URLRequest]>([])
    nonisolated(unsafe) static var answer = Answer(status: 503, contentType: "application/json", body: Data())
    nonisolated(unsafe) static var failure: URLError?

    static func reset() {
        requests.value = []
        answer = Answer(status: 503, contentType: "application/json", body: Data())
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
        Self.requests.value.append(copy)
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let answer = Self.answer
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil,
                                                              headerFields: ["Content-Type": answer.contentType])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
