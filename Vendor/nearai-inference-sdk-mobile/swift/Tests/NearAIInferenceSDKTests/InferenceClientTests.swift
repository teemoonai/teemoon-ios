import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct InferenceClientTests {
    static let completion = #"{"id":"chat-1","object":"chat.completion","created":1700000000,"model":"canonical/model","choices":[{"index":0,"message":{"role":"assistant","content":"answer","reasoning_content":"because","tool_calls":[{"id":"call_1","type":"function","function":{"name":"weather","arguments":"{\"city\":\"Oslo\"}"}}]},"finish_reason":"stop","future":1}],"usage":{"prompt_tokens":3,"completion_tokens":5,"total_tokens":8},"future_field":{"kept":9007199254740993}}"#

    @Test func aChatCompletionIsBuiltSentReadAndVerified() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("chat/completions", [.json(Self.completion)])
        let client = try world.client()
        let reply = try await client.chat.completions.create(
            model: TestCloud.model, messages: [.system("Be brief."), .user("review")], temperature: 0.2, maxTokens: 64, stop: ["\n"],
            extraBody: ["top_k": 40, "temperature": 0.5], extraHeaders: ["X-Trace": "t-1"])
        let sent = world.cloud.requests(to: "/chat/completions")[0]
        #expect(
            text(sent.body)
                == #"{"max_tokens":64,"messages":[{"content":"Be brief.","role":"system"},{"content":"review","role":"user"}],"model":"canonical/model","stop":["\n"],"temperature":0.5,"top_k":40}"#)
        #expect(sent.headers["X-Trace"] == "t-1" && sent.headers["Authorization"] == "Bearer test")
        #expect(reply.id == "chat-1" && reply.model == "canonical/model" && reply.created == 1_700_000_000 && reply.object == "chat.completion")
        #expect(reply.choices.count == 1 && reply.choices[0].message.content == "answer" && reply.choices[0].finishReason == "stop")
        #expect(reply.choices[0].message.reasoningContent == "because" && reply.choices[0].message.role == "assistant")
        #expect(reply.choices[0].message.toolCalls.first?.name == "weather" && reply.choices[0].message.toolCalls.first?.arguments == #"{"city":"Oslo"}"#)
        #expect(reply.usage?.totalTokens == 8 && reply.usage?.promptTokens == 3)
        #expect(reply.json["future_field"]?["kept"] == .number(JSONNumber(text: "9007199254740993")!) && reply.choices[0].json["future"]?.intValue == 1)
        #expect(String(decoding: reply.data, as: UTF8.self) == Self.completion)
        let receipt = try await client.verifyResponse(reply)
        #expect(receipt.id == "chat-1" && receipt.signatureKind == .providerTEE)
        await closed(client)
    }

    @Test func rawJSONGoesInAsItIsAndComesOutAsItCame() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(Self.completion)])
        let client = try world.client()
        let body = #"{ "model":"canonical/model",  "messages":[], "x": 1.50 }"#
        let reply = try await client.chat.completions.create(json: Data(body.utf8))
        #expect(text(world.cloud.requests(to: "/chat/completions")[0].body) == body)
        #expect(reply.data == Data(Self.completion.utf8))
        _ = try await client.verifyResponse(id: reply.id)
        await closed(client)
    }

    @Test func aStatusOutside2xxThrowsWithTheStatusAndTheBody() async throws {
        let world = ClientWorld()
        let refusal = TestCloud.Reply.json(#"{"error":{"message":"no such model"}}"#, status: 404)
        let busy = TestCloud.Reply.json(#"{"error":"slow down"}"#, status: 429, headers: [("Retry-After", "7")])
        world.cloud.script("chat/completions", [refusal, busy, busy])
        world.cloud.script("responses", [refusal])
        world.cloud.script("messages", [refusal])
        let client = try world.client()
        let error = await expectCodeAsync(.apiHTTPStatus) { _ = try await client.chat.completions.create(model: TestCloud.model, messages: [.user("x")]) }
        #expect(error?.details["status"] == .int(404) && error?.details["body"] == .string(#"{"error":{"message":"no such model"}}"#))
        let limited = await expectCodeAsync(.apiHTTPStatus) { _ = try await client.chat.completions.create(model: TestCloud.model, messages: [.user("x")]) }
        #expect(limited?.details["status"] == .int(429) && limited?.details["retryAfterMs"] == .int(7000) && limited?.isRetryable == false)
        let stream = client.chat.completions.stream(model: TestCloud.model, messages: [.user("x")])
        await expectCodeAsync(.apiHTTPStatus) { for try await _ in stream {} }
        #expect(stream.receiptID == nil)
        await expectCodeAsync(.apiHTTPStatus) { _ = try await client.responses.create(model: TestCloud.model, input: "x") }
        await expectCodeAsync(.apiHTTPStatus) { _ = try await client.messages.create(model: TestCloud.model, maxTokens: 8, messages: [.user("x")]) }
        #expect(world.cloud.requests(to: "/chat/completions").count == 3)
        await closed(client)
    }

    @Test func aChatStreamYieldsTypedChunksAndVerifiesOnlyOnceItEnded() async throws {
        let world = ClientWorld(.init(tee: true))
        let wire =
            ": keep-alive\n\ndata: {\"id\":\"chat-1\",\"model\":\"canonical/model\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"ans\"}}]}\n\n"
            + "data: {\"id\":\"chat-1\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"wer\"},\"finish_reason\":\"stop\"}],\"x\":true}\n\n"
            + "data: {\"id\":\"chat-1\",\"choices\":[],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":2,\"total_tokens\":3}}\n\ndata: [DONE]\n\n"
        world.cloud.script("chat/completions", [.events(wire, chunk: 11)])
        let client = try world.client()
        let stream = client.chat.completions.stream(model: TestCloud.model, messages: [.user("review")], extraBody: ["stream_options": ["include_usage": true]])
        #expect(world.cloud.requests.isEmpty && stream.receiptID == nil)
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(stream) }
        var chunks: [ChatCompletionChunk] = []
        for try await chunk in stream { chunks.append(chunk) }
        #expect(chunks.map(\.text).joined() == "answer" && chunks.count == 3)
        #expect(chunks[0].choices[0].delta.role == "assistant" && chunks[1].choices[0].finishReason == "stop" && chunks[1].json["x"] == true)
        #expect(chunks[2].usage?.totalTokens == 3 && chunks[0].id == "chat-1" && chunks[0].model == "canonical/model")
        let sent = world.cloud.requests(to: "/chat/completions")
        #expect(sent.count == 1 && text(sent[0].body).contains(#""stream":true"#) && text(sent[0].body).contains(#""stream_options":{"include_usage":true}"#))
        #expect(stream.receiptID == "chat-1")
        #expect(try await client.verifyResponse(stream).signatureKind == .providerTEE)
        for try await _ in stream { Issue.record("a finished stream yielded again") }
        #expect(world.cloud.requests(to: "/chat/completions").count == 1)
        await closed(client)
    }

    @Test func cancellingTheConsumerCancelsTheRequestAndIsNotAQuietEnd() async throws {
        let gate = TestGate()
        let world = ClientWorld()
        var stalled = TestCloud.Reply.events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: [DONE]\n\n", chunk: 40)
        stalled.bodyGate = gate
        world.cloud.script("chat/completions", [stalled])
        let client = try world.client()
        let stream = client.chat.completions.stream(model: TestCloud.model, messages: [.user("review")])
        let seen = Mutex(0)
        let consumer = Task {
            for try await _ in stream { seen.withLock { $0 += 1 } }
        }
        await eventually("the first event arrived") { seen.withLock { $0 } == 1 }
        consumer.cancel()
        await #expect(throws: CancellationError.self) { try await within("consumer ended") { try await consumer.value } }
        await eventually("the connection is closed and forgotten") { client.engine.snapshot.streams == 0 && client.engine.snapshot.active == 0 }
        #expect(stream.receiptID == nil)
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(stream) }
        gate.open()
        let head = TestGate()
        var held = TestCloud.Reply.json(Self.completion)
        held.gate = head
        world.cloud.script("chat/completions", [held])
        let waiting = Task { try await client.chat.completions.create(model: TestCloud.model, messages: [.user("review")]) }
        await eventually("the request is at the gateway") { world.cloud.requests(to: "/chat/completions").count == 2 }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("waiting ended") { try await waiting.value } }
        #expect(client.engine.snapshot.active == 0 && client.engine.snapshot.responses.isEmpty)
        head.open()
        await closed(client)
    }

    @Test func aStreamDroppedBeforeItsEndClosesItsConnection() async throws {
        let gate = TestGate()
        let world = ClientWorld()
        var stalled = TestCloud.Reply.events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: [DONE]\n\n", chunk: 40)
        stalled.bodyGate = gate
        world.cloud.script("chat/completions", [stalled])
        let client = try world.client()
        do {
            let stream = client.chat.completions.stream(model: TestCloud.model, messages: [.user("review")])
            var iterator = stream.makeAsyncIterator()
            _ = try await iterator.next()
            #expect(client.engine.snapshot.streams == 1)
        }
        await eventually("the dropped stream is closed") { client.engine.snapshot.streams == 0 }
        await closed(client)
    }

    @Test func theErrorEventOfAStreamIsHandedOnAndThenTheStreamFails() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\nevent: error\ndata: {\"error\":{\"message\":\"overloaded\"}}\n\n")])
        let client = try world.client()
        let stream = client.chat.completions.stream(model: TestCloud.model, messages: [.user("review")])
        var events: [ChatCompletionChunk] = []
        let error = await expectCodeAsync(.apiInvalidResponse) { for try await chunk in stream { events.append(chunk) } }
        #expect(error != nil && events.count == 2 && events[1].json["error"]?["message"] == "overloaded")
        await expectCodeAsync(.apiInvalidResponse) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
    }

    @Test func createRefusesAStreamedReplyAndStreamRefusesACompleteOne() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: [DONE]\n\n"), .json(Self.completion)])
        let client = try world.client()
        await expectCodeAsync(.apiInvalidInput) { _ = try await client.chat.completions.create(json: Data(#"{"model":"canonical/model","stream":true}"#.utf8)) }
        let stream = client.chat.completions.stream(json: Data(#"{"model":"canonical/model"}"#.utf8))
        await expectCodeAsync(.apiInvalidResponse) { for try await _ in stream {} }
        await closed(client)
    }

    @Test func theDeepestReplyAJSONNodeHoldsIsBuiltComparedWrittenAndReleasedOnASmallStack() {
        func documents(_ depth: Int) -> [String] {
            [
                String(repeating: "[", count: depth) + String(repeating: "]", count: depth),
                String(repeating: "{\"a\":", count: depth - 1) + "[1,\"x\"]" + String(repeating: "}", count: depth - 1),
                String(repeating: "[{\"k\":", count: depth / 2) + "null" + String(repeating: "}]", count: depth / 2),
            ]
        }
        for document in documents(JSONNode.maxDepth) {
            let written = GoJSONTests.onASmallStack(256 * 1024) { () -> String? in
                guard let node = try? JSONNode(data: Data(document.utf8)) else { return nil }
                let copy = node
                guard copy == node, copy.hashValue == node.hashValue else { return "a copy is not equal to its original" }
                return String(decoding: node.data(), as: UTF8.self)
            }
            #expect(written == document)
        }
        for document in documents(JSONNode.maxDepth + 2) + documents(GoJSON.maxDepth) {
            let refused = GoJSONTests.onASmallStack(256 * 1024) { (try? JSONNode(data: Data(document.utf8))) == nil }
            #expect(refused)
        }
        #expect(throws: NearAIError.self) { try JSONNode(data: Data(documents(GoJSON.maxDepth)[0].utf8)) }
    }

    @Test func aJSONNodeHoldsSixtyFourLevelsAndNotOneMore() async throws {
        func arrays(_ depth: Int) -> String { String(repeating: "[", count: depth) + String(repeating: "]", count: depth) }
        func objects(_ depth: Int) -> String { String(repeating: "{\"a\":", count: depth - 1) + "[1,\"x\"]" + String(repeating: "}", count: depth - 1) }
        #expect(JSONNode.maxDepth == 64)
        for document in [arrays(64), objects(64)] {
            #expect(String(decoding: try JSONNode(data: Data(document.utf8)).data(), as: UTF8.self) == document)
        }
        for document in [arrays(65), objects(65), arrays(512)] {
            let error = #expect(throws: NearAIError.self) { try JSONNode(data: Data(document.utf8)) }
            #expect(error?.code == .apiInvalidJSON && error?.details["reason"] == .string("nested deeper than 64"), "\(document.prefix(8))")
        }
        let world = ClientWorld()
        let deep = "{\"id\":\"chat-1\",\"choices\":[],\"x\":\(arrays(64))}"
        world.cloud.script("chat/completions", [.json(deep), .events("data: \(deep)\n\ndata: [DONE]\n\n"), .json("{\"id\":\"chat-2\",\"x\":\(arrays(63))}")])
        let client = try world.client()
        await expectCodeAsync(.apiInvalidJSON) { _ = try await client.chat.completions.create(json: Data(#"{"model":"canonical/model"}"#.utf8)) }
        let stream = client.chat.completions.stream(json: Data(#"{"model":"canonical/model","stream":true}"#.utf8))
        await expectCodeAsync(.apiInvalidResponse) { for try await _ in stream {} }
        #expect(try await client.chat.completions.create(json: Data(#"{"model":"canonical/model"}"#.utf8)).id == "chat-2")
        await closed(client)
    }

    @Test func jsonNodesReadWriteAndKeepNumbers() throws {
        let node = try JSONNode(data: Data(#"{"b":[1,2.50,1e3,null,true,"é"],"a":{"n":9007199254740993}}"#.utf8))
        #expect(String(decoding: node.data(), as: UTF8.self) == #"{"a":{"n":9007199254740993},"b":[1,2.50,1e3,null,true,"é"]}"#)
        #expect(node["b"]?[0]?.intValue == 1 && node["b"]?[1]?.doubleValue == 2.5 && node["b"]?[3]?.isNull == true && node["b"]?[9] == nil)
        #expect(node["a"]?["n"]?.intValue == 9_007_199_254_740_993 && node["missing"] == nil)
        let literal: JSONNode = ["s": "x", "i": 3, "d": 0.25, "t": true, "n": nil, "l": [1, "two"]]
        #expect(String(decoding: literal.data(), as: UTF8.self) == #"{"d":0.25,"i":3,"l":[1,"two"],"n":null,"s":"x","t":true}"#)
        #expect(JSONNumber(text: "01") == nil && JSONNumber(text: "1e5")?.doubleValue == 100_000 && JSONNumber(.infinity).text == "0" && JSONNumber(2.0).text == "2")
        #expect(expectCode(.apiInvalidJSON) { _ = try JSONNode(data: Data("{".utf8)) } != nil)
    }
}

@Suite struct InferenceEngineTests {
    @Test func aRequestLeavesOnlyAfterTheGatewayAndTheModelVerified() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        let reply = try await client.send(inferenceRequest())
        #expect(reply.status == 200 && reply.text == chatJSON)
        let paths = world.cloud.requests.map { $0.path + ($0.query["model"] == nil ? "" : "?model") }
        #expect(paths.count == 4 && paths.first == "/v1/attestation/report" && paths.last == "/v1/chat/completions", "\(paths)")
        #expect(Set(paths.dropFirst().dropLast()) == ["/v1/model/canonical%2Fmodel", "/v1/attestation/report?model"])
        #expect(world.cloud.requests[0].pin == nil)
        #expect(world.cloud.requests.dropFirst().allSatisfy { $0.pin == Data(world.cloud.options.spki!) })
        let chat = world.cloud.requests.last!
        #expect(chat.headers["X-Model-Pub-Key"] == world.cloud.options.signer.address)
        #expect(chat.headers["Authorization"] == "Bearer test" && chat.headers["Content-Type"] == "application/json")
        #expect(chat.headers["X-Signing-Algo"] == nil && chat.headers["X-Client-Pub-Key"] == nil)
        #expect(world.cloud.problems == [])
        let receipt = try await client.verifyResponse(id: "chat-1")
        #expect(receipt.id == "chat-1" && receipt.signatureKind == .providerTEE && receipt.attestations.count == 1)
        #expect(receipt.attestation.signingPublicKey == world.cloud.options.signer.address)
        await closed(client)
    }

    @Test func aModelWithoutNearAttestationIsVerifiedByTheGatewayAlone() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        let verified = try await client.verify(model: TestCloud.model)
        #expect(verified.models.isEmpty && verified.gateway.spkiFingerprint == hex(world.cloud.options.spki!))
        _ = try await client.send(inferenceRequest())
        #expect(world.cloud.requests.last!.headers["X-Model-Pub-Key"] == nil)
        let receipt = try await client.verifyResponse(id: "chat-1")
        #expect(receipt.signatureKind == .gateway && receipt.attestations.isEmpty && receipt.attestation.spkiFingerprint != nil)
        #expect(world.cloud.gatewayReports == 1 && world.cloud.modelReports <= 1)
        await closed(client)
    }

    @Test func aRejectedGatewayFetchesNoModelReportAndSendsNothing() async throws {
        let world = ClientWorld(.init(tee: true, debugGateway: true))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        await expectCodeAsync(.policyDebugEnabled) { _ = try await client.send(inferenceRequest()) }
        #expect(world.cloud.requests.map(\.path) == ["/v1/attestation/report"])
        #expect(client.engine.snapshot.sessions.isEmpty)
        await closed(client)
    }

    @Test func whatOnlyAModelReportCanGiveIsRefusedWithoutOne() async throws {
        let changes: [(inout InferenceConfig) -> Void] = [
            { (c: inout InferenceConfig) in c.e2ee = true }, { (c: inout InferenceConfig) in c.requireGPUEvidence = true },
            { (c: inout InferenceConfig) in c.modelAcceptedTCBStatuses = [.upToDate] },
            { (c: inout InferenceConfig) in c.deploymentPolicy = { _, _ in } }, { (c: inout InferenceConfig) in c.modelDeploymentVerifier = { _ in } },
        ]
        for change in changes {
            let world = ClientWorld()
            world.cloud.script("chat/completions", [.json(chatJSON)])
            let client = try world.client { change(&$0) }
            await expectCodeAsync(.policyModelAttestationRequired) { _ = try await client.send(inferenceRequest()) }
            #expect(world.cloud.requests(to: "/chat/completions").isEmpty)
            await closed(client)
        }
        let world = ClientWorld(.init(tee: true, missingModelKey: true))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        await expectCodeAsync(.e2eeModelPublicKeyRequired) { _ = try await client.send(inferenceRequest()) }
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty)
        await closed(client)
    }

    @Test func theDeploymentPolicyIsAskedWithTheModelAndCanRefuse() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let asked = Mutex<[String]>([])
        struct No: Error {}
        let client = try world.client {
            $0.modelDeploymentVerifier = { _ in asked.withLock { $0.append("verifier") } }
            $0.deploymentPolicy = { model, deployment in
                asked.withLock { $0.append(model + ":" + deployment.appCompose) }
                throw No()
            }
        }
        await expectCodeAsync(.provenanceVerificationFailed) { _ = try await client.send(inferenceRequest()) }
        #expect(asked.withLock { $0 } == ["verifier", "canonical/model:" + TestCloud.appCompose])
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty)
        await closed(client)
    }

    @Test func optionsThatCannotBeHonouredAreRefusedWhenTheClientIsMade() throws {
        let world = ClientWorld()
        let changes: [(inout InferenceConfig) -> Void] = [
            { (c: inout InferenceConfig) in c.maxRetries = -1 },
            { (c: inout InferenceConfig) in
                c.ohttp = true
                c.signingAlgorithm = .ecdsa
            },
            { (c: inout InferenceConfig) in c.modelKeyMode = .ephemeral },
            { (c: inout InferenceConfig) in
                c.modelKeyMode = .ephemeral
                c.e2ee = true
                c.e2eeVersion = .v3
            },
            { (c: inout InferenceConfig) in c.attestationTTL = .seconds(-1) }, { (c: inout InferenceConfig) in c.responseTTL = .seconds(-1) },
        ]
        for change in changes {
            #expect(expectCode(.apiInvalidInput) { _ = try world.engine(change: { change(&$0) }) } != nil)
        }
    }

    @Test func onlyPostsToTheThreeEndpointsWithAModelAreTaken() async throws {
        let world = ClientWorld()
        let client = try world.client()
        var get = inferenceRequest()
        get.method = "GET"
        var noBody = inferenceRequest()
        noBody.body = nil
        for request in [
            get, noBody, inferenceRequest("embeddings"), inferenceRequest("chat/completions", "{}"), inferenceRequest("chat/completions", #"{"model":7}"#),
            try TransportRequest(method: "POST", url: URL(string: "https://other.test/v1/chat/completions")!, body: Data("{}".utf8), purpose: .inference),
        ] {
            await expectCodeAsync(.apiInvalidInput) { _ = try await client.send(request) }
        }
        await expectCodeAsync(.apiInvalidResponse) { _ = try await client.send(inferenceRequest("chat/completions", "[]")) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await client.send(inferenceRequest(), maxRetries: -1) }
        #expect(world.cloud.requests.isEmpty)
        let sealed = try world.client { $0.e2ee = true }
        for endpoint in ["responses", "messages"] {
            let error = await expectCodeAsync(.apiInvalidInput) { _ = try await sealed.send(inferenceRequest(endpoint)) }
            #expect(error?.details["expected"] == "Gateway Responses or Messages with field-level E2EE disabled")
        }
        #expect(world.cloud.requests.isEmpty)
        await closed(client)
        await closed(sealed)
    }

    @Test func theClientsCredentialsWinAndNothingDescribesAnotherBody() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        world.cloud.script("messages", [.json(#"{"id":"msg_1","type":"message"}"#), .json(#"{"id":"msg_2","type":"message"}"#)])
        let client = try world.client { $0.headers = ["X-Org": "acme", "X-Api-Key": "client-key", "Api-Key": "dropped"] }
        let headers: HTTPHeaders = [
            "authorization": "Bearer stolen", "Api-Key": "caller", "x-org": "caller", "X-Trace": "1", "Content-Length": "999", "Content-Encoding": "gzip",
            "X-Signing-Algo": "ecdsa", "X-Model-Pub-Key": "00", "X-Client-Pub-Key": "00", "X-Key-Mode": "ephemeral", "Accept-Encoding": "br",
            "Content-Type": "text/plain", "X-Api-Key": "caller-key", "Host": "evil.test",
        ]
        _ = try await client.send(inferenceRequest(headers: headers))
        let chat = world.cloud.requests(to: "/chat/completions")[0].headers
        #expect(chat["Authorization"] == "Bearer test" && chat.values("Authorization").count == 1)
        #expect(chat["Api-Key"] == nil && chat["X-Org"] == "caller" && chat["X-Trace"] == "1")
        #expect(chat["Content-Length"] == nil && chat["Content-Encoding"] == nil && chat["Host"] == nil)
        #expect(chat["X-Signing-Algo"] == nil && chat["X-Model-Pub-Key"] == nil && chat["X-Client-Pub-Key"] == nil && chat["X-Key-Mode"] == nil)
        #expect(chat["Accept-Encoding"] == "identity" && chat["Content-Type"] == "application/json" && chat["X-No-Aliasing"] == "true")
        #expect(chat["X-Api-Key"] == "caller-key" && chat["Anthropic-Version"] == nil)
        _ = try await client.send(inferenceRequest("messages", headers: headers))
        let messages = world.cloud.requests(to: "/messages")[0].headers
        #expect(messages["X-Api-Key"] == "client-key" && messages["Anthropic-Version"] == "2023-06-01" && messages["X-Model-Pub-Key"] == nil)
        _ = try await client.send(inferenceRequest("messages", #"{"model":"canonical/model","n":2}"#, headers: ["anthropic-version": "2024-01-01"]))
        #expect(world.cloud.requests(to: "/messages")[1].headers["Anthropic-Version"] == "2024-01-01")
        await closed(client)
    }

    static var retryFixture: [String: Any] { fixture("test-fixtures/inference-retry.json") as! [String: Any] }

    static func body(_ endpoint: String, stream: Bool) -> String {
        switch endpoint {
        case "responses": #"{"model":"canonical/model","store":false,"stream":\#(stream),"input":"hello"}"#
        case "messages": #"{"model":"canonical/model","max_tokens":16,"stream":\#(stream),"messages":[{"role":"user","content":"hi"}]}"#
        default: #"{"model":"canonical/model","stream":\#(stream),"messages":[{"role":"user","content":"review"}]}"#
        }
    }

    @Test func aChangedTLSKeyStopsARequestBeforeItIsWritten() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        _ = try await client.verify(model: TestCloud.model)
        var options = world.cloud.options
        options.spki = [UInt8](repeating: 0x11, count: 32)
        world.cloud.options = options
        await expectCodeAsync(.bindingSPKIFingerprintMismatch) { _ = try await client.send(inferenceRequest(), maxRetries: 3) }
        let attempts = world.cloud.requests(to: "/chat/completions")
        #expect(attempts.count == 1 && attempts[0].pin == Data([UInt8](repeating: 0x5a, count: 32)))
        await closed(client)
    }

    @Test func aVerificationIsReusedUntilItsTimeIsUpAndThenRunsAgain() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("chat/completions", [.json(chatJSON), .json(#"{"id":"chat-2"}"#), .json(#"{"id":"chat-3"}"#), .json(#"{"id":"chat-4"}"#)])
        let client = try world.client { $0.attestationTTL = .seconds(60) }
        _ = try await client.send(inferenceRequest())
        _ = try await client.send(inferenceRequest())
        #expect(world.cloud.gatewayReports == 1 && world.cloud.modelReports == 1)
        world.clock.advance(by: .seconds(59))
        _ = try await client.send(inferenceRequest())
        #expect(world.cloud.gatewayReports == 1)
        world.clock.advance(by: .seconds(1))
        await eventually("the session is forgotten at its expiry") { client.engine.snapshot.sessions.isEmpty }
        _ = try await client.send(inferenceRequest())
        #expect(world.cloud.gatewayReports == 2 && world.cloud.modelReports == 2)
        let first = try await client.verify(model: TestCloud.model)
        #expect(world.cloud.gatewayReports == 2)
        let again = try await client.verify(model: TestCloud.model, forceRefresh: true)
        #expect(world.cloud.gatewayReports == 3 && first.models.count == 1 && again.models.count == 1)
        await closed(client)
    }

    @Test func withAZeroTTLEveryRequestVerifiesAndNothingIsKept() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON), .json(#"{"id":"chat-2"}"#)])
        let client = try world.client {
            $0.attestationTTL = .zero
            $0.responseTTL = .zero
        }
        _ = try await client.send(inferenceRequest())
        _ = try await client.send(inferenceRequest())
        #expect(world.cloud.gatewayReports == 2)
        let held = client.engine.snapshot
        #expect(held.sessions.isEmpty && held.responses.isEmpty && !held.pruning)
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
    }

    @Test func oneVerificationPerModelRunsAtATimeAndTheOthersWaitForIt() async throws {
        let gate = TestGate()
        let world = ClientWorld(.init(tee: true, attestationGate: gate))
        world.cloud.script("chat/completions", [.json(chatJSON), .json(#"{"id":"chat-2"}"#), .json(#"{"id":"chat-3"}"#), .json(#"{"id":"chat-4"}"#)])
        let client = try world.client()
        let sends = (0..<4).map { _ in Task { try await client.send(inferenceRequest()).status } }
        await eventually("all four wait for one verification") { client.engine.snapshot.active == 4 && world.cloud.gatewayReports == 1 }
        #expect(client.engine.snapshot.pending == 1 && world.cloud.requests(to: "/chat/completions").isEmpty)
        gate.open()
        for send in sends { #expect(try await within("send ended") { try await send.value } == 200) }
        #expect(world.cloud.gatewayReports == 1 && world.cloud.modelReports == 1 && world.cloud.maxInFlight("gateway-report") == 1)
        #expect(world.cloud.requests(to: "/chat/completions").count == 4)
        await closed(client)
    }

    @Test func aCancelledWaiterLeavesAtOnceAndTheVerificationGoesOnForTheOthers() async throws {
        let gate = TestGate()
        let world = ClientWorld(.init(attestationGate: gate))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        let first = Task { try await client.send(inferenceRequest()) }
        let second = Task { try await client.send(inferenceRequest()) }
        await eventually("both wait") { client.engine.snapshot.active == 2 && world.cloud.gatewayReports == 1 }
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("first ended") { try await first.value } }
        #expect(client.engine.snapshot.pending == 1)
        gate.open()
        #expect(try await within("second ended") { try await second.value }.status == 200)
        #expect(world.cloud.gatewayReports == 1)
        await closed(client)
    }

    @Test func aVerificationNobodyWaitsForIsCancelledAndKeepsNothing() async throws {
        let gate = TestGate()
        let world = ClientWorld(.init(attestationGate: gate))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        let only = Task { try await client.send(inferenceRequest()) }
        await eventually("it waits") { world.cloud.gatewayReports == 1 }
        only.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("only ended") { try await only.value } }
        gate.open()
        await eventually("the abandoned verification has ended") { client.engine.snapshot.flights == 0 }
        let held = client.engine.snapshot
        #expect(held.sessions.isEmpty && held.pending == 0 && held.active == 0)
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty)
        #expect(try await client.send(inferenceRequest()).status == 200)
        #expect(world.cloud.gatewayReports == 2)
        await closed(client)
    }

    @Test func aFailedVerificationIsNotRememberedAndTheNextRequestVerifiesAgain() async throws {
        let world = ClientWorld(.init(gatewayReportFailures: 1))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client { $0.maxRetries = 3 }
        await expectCodeAsync(.apiHTTPStatus) { _ = try await client.send(inferenceRequest()) }
        #expect(world.cloud.gatewayReports == 1 && client.engine.snapshot.sessions.isEmpty && client.engine.snapshot.pending == 0)
        #expect(try await client.send(inferenceRequest()).status == 200)
        await closed(client)
    }

    @Test func aVerificationPastItsBudgetFailsAndKeepsNothing() async throws {
        let gate = TestGate()
        let world = ClientWorld(.init(attestationGate: gate))
        let client = try world.client()
        let send = Task { try await client.send(inferenceRequest()) }
        await eventually("the budget's watchdog is waiting") { world.cloud.gatewayReports == 1 && world.clock.pendingWaits == 1 }
        world.clock.advance(by: .seconds(120))
        let error = await expectCodeAsync(.apiTransportFailed) { _ = try await within("send ended") { try await send.value } }
        #expect(error?.details["reason"] == "timeout" && error?.isRetryable == true)
        gate.open()
        #expect(client.engine.snapshot.sessions.isEmpty)
        await closed(client)
    }

    @Test func closeEndsEverythingThatRunsAndForgetsEverything() async throws {
        let attestation = TestGate()
        let world = ClientWorld(.init(attestationGate: attestation))
        let client = try world.client()
        let waiting = Task { try await client.send(inferenceRequest()) }
        await eventually("a verification is running") { world.cloud.gatewayReports == 1 }
        async let returned = closed(client)
        async let ended = expectCodeAsync(.apiClientClosed) { _ = try await within("waiting ended") { try await waiting.value } }
        _ = await ended
        guard await returned else { return attestation.open() }
        let held = client.engine.snapshot
        #expect(held.sessions.isEmpty && held.pending == 0 && held.responses.isEmpty && held.active == 0 && held.flights == 0 && !held.pruning)
        #expect(world.clock.pendingWaits == 0)
        await expectCodeAsync(.apiClientClosed) { _ = try await client.send(inferenceRequest()) }
        await expectCodeAsync(.apiClientClosed) { _ = try await client.verify(model: TestCloud.model) }
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
        attestation.open()
    }

    @Test func aReplyThatArrivesAfterCloseIsNotKept() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        _ = try await client.send(inferenceRequest())
        let session = try #require(client.engine.snapshot.sessions.values.first)
        await closed(client)
        await expectCodeAsync(.apiClientClosed) {
            try client.engine.register(id: "late", request: [1], response: [2], session: session, gatewayOnly: false, generation: client.engine.responseCacheGeneration)
        }
        #expect(client.engine.snapshot.responses.isEmpty)
    }

    @Test func anEventReadWhileTheClientClosesIsNotHandedOn() async throws {
        let reading = Mutex<InferenceEventReader?>(nil)
        let body = HTTPBodyStream(unfolding: {
            reading.withLock { $0 }?.abort(NearAIError(.apiClientClosed))
            return Data(chatEvents.utf8)
        })
        let reader = InferenceEventReader(
            response: TransportStreamingResponse(status: 200, headers: [:], body: body, peerSPKISHA256: nil),
            rules: InferenceStreamRules(endpoint: .chatCompletions, prepared: nil), finished: { _, _ in Issue.record("registered") }, invalid: { _ in })
        reading.withLock { $0 = reader }
        await expectCodeAsync(.apiClientClosed) { _ = try await reader.next() }
        reading.withLock { $0 = nil }
    }

    @Test func closeDuringARetryDelayOrAStreamOrAReceiptCheckEndsEach() async throws {
        let second = TestGate()
        let body = TestGate()
        let signature = TestGate()
        let world = ClientWorld(.init(signatureGate: signature))
        var held = TestCloud.Reply.json(chatJSON)
        held.gate = second
        var stalled = TestCloud.Reply.events(chatEvents, chunk: 9)
        stalled.bodyGate = body
        world.cloud.script("chat/completions", [.json(#"{"id":"chat-0"}"#), .json("{}", status: 503, headers: [("Retry-After", "0")]), held])
        world.cloud.script("responses", [stalled])
        let client = try world.client { $0.maxRetries = 1 }
        _ = try await client.send(inferenceRequest())
        let retrying = Task { try await client.send(inferenceRequest()) }
        let streaming = try await client.stream(inferenceRequest("responses", Self.body("responses", stream: true)))
        let reading = Task {
            var pieces = 0
            for try await _ in streaming.body { pieces += 1 }
            return pieces
        }
        let checking = Task { try await client.verifyResponse(id: "chat-0") }
        await eventually("all three are in flight") {
            world.cloud.requests(to: "/chat/completions").count == 3 && world.cloud.signatureCalls == 1 && client.engine.snapshot.streams == 1
        }
        async let returned = closed(client)
        async let first = expectCodeAsync(.apiClientClosed) { _ = try await within("retrying ended") { try await retrying.value } }
        async let next = expectCodeAsync(.apiClientClosed) { _ = try await within("checking ended") { try await checking.value } }
        async let last = expectCodeAsync(.apiClientClosed) { _ = try await within("reading ended") { try await reading.value } }
        _ = await (returned, first, next, last)
        let after = client.engine.snapshot
        #expect(after.active == 0 && after.flights == 0 && after.streams == 0 && after.responses.isEmpty)
        second.open()
        body.open()
        signature.open()
    }

    static var streamFixture: [String: Any] { fixture("test-fixtures/stream-receipts.json") as! [String: Any] }

    static func readAll(_ client: InferenceClient, _ request: TransportRequest) async throws -> (body: String, error: (any Error)?) {
        let response = try await client.stream(request)
        var body = Data()
        do {
            for try await piece in response.body { body.append(piece) }
        } catch {
            return (String(decoding: body, as: UTF8.self), error)
        }
        return (String(decoding: body, as: UTF8.self), nil)
    }

    @Test func aReceiptIsCheckedOnceAndItsOutcomeIsKeptWithoutTheBytes() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        _ = try await client.send(inferenceRequest())
        async let a = client.verifyResponse(id: "chat-1")
        async let b = client.verifyResponse(id: "chat-1")
        let (first, second) = try await (a, b)
        #expect(first.id == second.id)
        _ = try await client.verifyResponse(id: "chat-1")
        #expect(world.cloud.signatureCalls == 1)
        await closed(client)
    }

    @Test func aReceiptThatDoesNotMatchIsRefusedAndThatIsKeptToo() async throws {
        let cases: [(@Sendable (inout TestCloud.Options) -> Void, ErrorCode)] = [
            ({ $0.tamperReceipt = true }, .signaturePayloadMismatch),
            ({ $0.receiptSigner = TestCloud.Signer(seed: [UInt8](repeating: 3, count: 32)) }, .signatureSignerMismatch),
            ({ $0.signatureKind = "provider_tee" }, .signatureKindMismatch),
        ]
        for (change, code) in cases {
            let world = ClientWorld()
            world.cloud.script("chat/completions", [.json(chatJSON)])
            let client = try world.client()
            _ = try await client.send(inferenceRequest())
            var options = world.cloud.options
            change(&options)
            world.cloud.options = options
            await expectCodeAsync(code) { _ = try await client.verifyResponse(id: "chat-1") }
            world.cloud.options = TestCloud.Options()
            await expectCodeAsync(code) { _ = try await client.verifyResponse(id: "chat-1") }
            #expect(world.cloud.signatureCalls == 1)
            await closed(client)
        }
    }

    @Test func aGatewayOnlyEndpointRefusesAModelsReceiptAndAModelsRequestRefusesAnotherVerifiedSigner() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("responses", [.json(#"{"id":"resp_1"}"#)])
        let client = try world.client()
        _ = try await client.send(inferenceRequest("responses", Self.body("responses", stream: false)))
        await expectCodeAsync(.signatureKindMismatch) { _ = try await client.verifyResponse(id: "resp_1") }
        await closed(client)
        let other = TestCloud.Signer(seed: [UInt8](repeating: 4, count: 32))
        let two = ClientWorld(.init(tee: true, extraSigners: [other]))
        two.cloud.script("chat/completions", [.json(chatJSON)])
        let second = try two.client()
        _ = try await second.send(inferenceRequest())
        #expect(two.cloud.requests.last!.headers["X-Model-Pub-Key"] == other.address)
        await expectCodeAsync(.signatureSignerMismatch) { _ = try await second.verifyResponse(id: "chat-1") }
        await closed(second)
    }

    @Test func aReceiptThatIsNotReadyCanBeAskedForAgain() async throws {
        let world = ClientWorld(.init(signaturePending: true))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        _ = try await client.send(inferenceRequest())
        await expectCodeAsync(.apiCompletionSignatureUnavailable) { _ = try await client.verifyResponse(id: "chat-1") }
        var options = world.cloud.options
        options.signaturePending = false
        options.signatureStatus = 503
        world.cloud.options = options
        let error = await expectCodeAsync(.apiHTTPStatus) { _ = try await client.verifyResponse(id: "chat-1") }
        #expect(error?.isRetryable == true)
        options.signatureStatus = 0
        world.cloud.options = options
        #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
        #expect(world.cloud.signatureCalls == 3)
        await closed(client)
    }

    @Test func aCancelledReceiptCheckLeavesTheOthersWaitingAndAnAbandonedOneCanRunAgain() async throws {
        let gate = TestGate()
        let world = ClientWorld(.init(signatureGate: gate))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        _ = try await client.send(inferenceRequest())
        let only = Task { try await client.verifyResponse(id: "chat-1") }
        await eventually("the signature is being fetched") { world.cloud.signatureCalls == 1 }
        only.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("only ended") { try await only.value } }
        await eventually("the abandoned check has ended") { client.engine.snapshot.flights == 0 }
        var options = world.cloud.options
        options.signatureGate = nil
        world.cloud.options = options
        #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
        #expect(world.cloud.signatureCalls == 2)
        gate.open()
        await closed(client)
    }

    @Test func anIdIsHeldOnceAndFreedByItsExpiryOrByClearing() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client { $0.responseTTL = .seconds(10) }
        _ = try await client.send(inferenceRequest())
        await expectCodeAsync(.apiDuplicateCompletionID) { _ = try await client.send(inferenceRequest()) }
        #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
        world.clock.advance(by: .seconds(10))
        await eventually("the captured reply is released at its expiry") { client.engine.snapshot.responses.isEmpty }
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        _ = try await client.send(inferenceRequest())
        client.clearResponseCache()
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        #expect(client.engine.snapshot.sessions.count == 1 && world.cloud.gatewayReports == 1)
        await closed(client)
    }

    @Test func clearingTheCacheWhileAStreamIsReadKeepsThatStreamOutOfIt() async throws {
        let gate = TestGate()
        let world = ClientWorld()
        var stalled = TestCloud.Reply.events(chatEvents, chunk: 9)
        stalled.bodyGate = gate
        world.cloud.script("chat/completions", [stalled])
        let client = try world.client()
        let response = try await client.stream(inferenceRequest())
        client.clearResponseCache()
        gate.open()
        for try await _ in response.body {}
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
    }

    @Test func aCompressedReplyIsDecodedAndTheReceiptIsOverTheDecodedBytes() async throws {
        let gz = unhex("1f8b08000000000002ffab56ca4c51b2524ace482cd13554d20132f23393538b95aca2ab9572538b8b13d35395acaa9592f3f34a52f34a802a13f38acb538b946a6b636b011e4b69123c000000")
        for stream in [false, true] {
            let world = ClientWorld()
            var reply = TestCloud.Reply(headers: [("Content-Type", "application/json"), ("Content-Encoding", " GZIP ")], body: gz)
            reply.plain = Array(chatJSON.utf8)
            world.cloud.script("chat/completions", [reply])
            let client = try world.client()
            let response = stream ? try await Self.readAll(client, inferenceRequest()).body : try await client.send(inferenceRequest()).text
            #expect(response == chatJSON)
            #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
            await closed(client)
        }
    }
}

let ephemeralRequest = #"{"model":"canonical/model","messages":[{"role":"user","content":"review"}]}"#

extension InferenceEngineTests {
    private func refusal(_ world: ClientWorld, _ client: InferenceClient, sourceLocation: SourceLocation = #_sourceLocation) async -> ErrorCode? {
        var code: ErrorCode?
        do {
            _ = try await client.send(inferenceRequest())
            Issue.record("the request was answered", sourceLocation: sourceLocation)
        } catch let error as NearAIError {
            code = error.code
        } catch {
            Issue.record("an untyped error: \(error)", sourceLocation: sourceLocation)
        }
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty, "an inference request left", sourceLocation: sourceLocation)
        return code
    }

    @Test func aReportThatFailsStopsTheSessionOutsideEphemeralModeAndInItWhenNoneIsLeft() async throws {
        let bad = TestCloud.Signer(seed: [UInt8](repeating: 4, count: 32), failsVerification: true)
        let world = ClientWorld(.init(tee: true, extraSigners: [bad]))
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        let code = await refusal(world, client)
        #expect(code == .policyDebugEnabled)
        await expectCodeAsync(.policyDebugEnabled) { _ = try await client.verify(model: TestCloud.model) }
        #expect(client.engine.snapshot.sessions.isEmpty)
        await closed(client)
        var none = TestCloud.Options(tee: true, extraSigners: [bad])
        none.signer = TestCloud.Signer(seed: [UInt8](repeating: 7, count: 32), failsVerification: true)
        let empty = ClientWorld(none)
        empty.cloud.script("chat/completions", [.json("{}", status: 400)])
        let second = try empty.client {
            $0.e2ee = true
            $0.modelKeyMode = .ephemeral
        }
        await expectCodeAsync(.policyDebugEnabled) { _ = try await second.send(inferenceRequest("chat/completions", ephemeralRequest)) }
        await expectCodeAsync(.policyDebugEnabled) { _ = try await second.verify(model: TestCloud.model) }
        #expect(empty.cloud.requests(to: "/chat/completions").isEmpty && second.engine.snapshot.sessions.isEmpty)
        await closed(second)
        let one = ClientWorld(.init(tee: true, extraSigners: [bad]))
        one.cloud.script("chat/completions", [.json("{}", status: 400)])
        let third = try one.client {
            $0.e2ee = true
            $0.modelKeyMode = .ephemeral
        }
        #expect(try await third.send(inferenceRequest("chat/completions", ephemeralRequest)).status == 400)
        #expect(one.cloud.requests(to: "/chat/completions").map { $0.headers["X-Model-Pub-Key"] } == [one.cloud.options.signer.address])
        #expect(try await third.verify(model: TestCloud.model).models.count == 1)
        await closed(third)
    }

    @Test func thePoliciesAndDeploymentVerifiersReachTheVerifier() async throws {
        struct No: Error {}
        let cases: [(String, @Sendable (inout InferenceConfig) -> Void, ErrorCode, Int)] = [
            ("gateway deployment verifier", { $0.gatewayDeploymentVerifier = { _ in throw No() } }, .provenanceVerificationFailed, 0),
            ("model deployment verifier", { $0.modelDeploymentVerifier = { _ in throw No() } }, .provenanceVerificationFailed, 1),
            ("gateway TCB statuses", { $0.gatewayAcceptedTCBStatuses = [.outOfDate] }, .policyTCBStatusNotAllowed, 0),
            ("model TCB statuses", { $0.modelAcceptedTCBStatuses = [.outOfDate] }, .policyTCBStatusNotAllowed, 1),
            ("GPU evidence", { $0.requireGPUEvidence = true }, .policyGPUEvidenceRequired, 1),
        ]
        for (name, change, expected, modelReports) in cases {
            let world = ClientWorld(.init(tee: true))
            world.cloud.script("chat/completions", [.json(chatJSON)])
            let client = try world.client(change)
            let code = await refusal(world, client)
            #expect(code == expected, "\(name): \(String(describing: code))")
            #expect(world.cloud.modelReports == modelReports && client.engine.snapshot.sessions.isEmpty, "\(name)")
            await closed(client)
        }
    }

    @Test func aGatewayReportWithoutItsTLSKeyIsRefusedWhileBindingIsOn() async throws {
        var options = TestCloud.Options()
        options.omitTLSFingerprint = true
        let world = ClientWorld(options)
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        let code = await refusal(world, client)
        #expect(code == .apiInvalidResponse)
        #expect(world.cloud.requests.map(\.path) == ["/v1/attestation/report"])
        await closed(client)
    }

    @Test func signersUnderAnotherAlgorithmAreRefused() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client { $0.signingAlgorithm = .ecdsa }
        let code = await refusal(world, client)
        #expect(code == .signatureSignerMismatch)
        #expect(client.engine.snapshot.sessions.isEmpty)
        await closed(client)
        var options = TestCloud.Options()
        options.receiptAlgorithm = "ecdsa"
        options.receiptAddress = String(repeating: "22", count: 20)
        let other = ClientWorld(options)
        other.cloud.script("chat/completions", [.json(chatJSON)])
        let second = try other.client()
        _ = try await second.send(inferenceRequest())
        await expectCodeAsync(.signatureSignerMismatch) { _ = try await second.verifyResponse(id: "chat-1") }
        await closed(second)
        options.receiptAddress = nil
        let malformed = ClientWorld(options)
        malformed.cloud.script("chat/completions", [.json(chatJSON)])
        let third = try malformed.client()
        _ = try await third.send(inferenceRequest())
        await expectCodeAsync(.apiInvalidResponse) { _ = try await third.verifyResponse(id: "chat-1") }
        await closed(third)
    }

    @Test func aModelNamedAsAPathStepIsRefused() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client()
        for name in [".", ".."] {
            await expectCodeAsync(.apiInvalidInput) { _ = try await client.send(inferenceRequest("chat/completions", #"{"model":"\#(name)","messages":[]}"#)) }
            await expectCodeAsync(.apiInvalidInput) { _ = try await client.verify(model: name) }
        }
        #expect(world.cloud.requests.isEmpty)
        await closed(client)
    }

    @Test func anExpiredSessionOrRecordIsNotUsedEvenIfNothingRemovedIt() async throws {
        let world = ClientWorld(clock: { StalledClock($0) })
        world.cloud.script("chat/completions", [.json(chatJSON), .json(#"{"id":"chat-2","choices":[]}"#)])
        let client = try world.client {
            $0.attestationTTL = .seconds(60)
            $0.responseTTL = .seconds(60)
        }
        _ = try await client.send(inferenceRequest())
        world.clock.advance(by: .seconds(61))
        #expect(client.engine.snapshot.sessions.count == 1 && client.engine.snapshot.responses == ["chat-1"])
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        #expect(world.cloud.signatureCalls == 0)
        _ = try await client.send(inferenceRequest())
        #expect(world.cloud.gatewayReports == 2)
        await closed(client)
    }

    @Test func aFlightNobodyWaitsForIsNotJoinedAgain() async throws {
        let gate = TestGate()
        let flight = SharedFlight<Int>()
        #expect(flight.join())
        flight.start({
            try await gate.wait()
            return 1
        }, completed: { _ in })
        let told = Mutex(false)
        let waiter = Task { try await flight.wait(onAbandon: { told.withLock { $0 = true } }) }
        waiter.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("waiter ended") { try await waiter.value } }
        #expect(flight.isAbandoned && told.withLock { $0 } && !flight.join())
        await flight.finished()
    }

    @Test func aWaiterThatLeavesWhileTheOutcomeIsBeingKeptDoesNotAbandonTheFlight() async throws {
        let gate = TestGate()
        let flight = SharedFlight<Int>()
        #expect(flight.join())
        let waiting = Mutex<Task<Int, any Error>?>(nil)
        let told = Mutex(false)
        let abandonedAtCompletion = Mutex<Bool?>(nil)
        let abandonedAfterTheWaiterLeft = Mutex<Bool?>(nil)
        flight.start({
            try await gate.wait()
            return 7
        }, completed: { _ in
            abandonedAtCompletion.withLock { $0 = flight.isAbandoned }
            waiting.withLock { $0 }?.cancel()
            abandonedAfterTheWaiterLeft.withLock { $0 = flight.isAbandoned }
        })
        let waiter = Task { try await flight.wait(onAbandon: { told.withLock { $0 = true } }) }
        waiting.withLock { $0 = waiter }
        await eventually("the waiter waits") { flight.waiterCount == 1 }
        gate.open()
        await #expect(throws: CancellationError.self) { _ = try await within("the cancelled waiter ended") { try await waiter.value } }
        await flight.finished()
        #expect(abandonedAtCompletion.withLock { $0 } == false)
        #expect(abandonedAfterTheWaiterLeft.withLock { $0 } == false && !flight.isAbandoned && !told.withLock { $0 })
        #expect(flight.join())
        #expect(try await flight.wait(onAbandon: {}) == 7)
    }

    @Test func aCallersAuthorizationIsTheClientsOrNothingAndItsApiKeysPassOnlyAsUpstreamLetsThem() async throws {
        let callers: HTTPHeaders = ["Authorization": "Bearer caller", "Api-Key": "caller-key", "X-Api-Key": "caller-x", "X-Trace": "1"]
        func exchange(_ world: ClientWorld, _ client: InferenceClient) async throws -> (chat: HTTPHeaders, responses: HTTPHeaders, messages: HTTPHeaders, decision: HTTPHeaders) {
            world.cloud.script("chat/completions", [.json(chatJSON)])
            world.cloud.script("responses", [.json(#"{"id":"resp-1","output":[]}"#)])
            world.cloud.script("messages", [.json(#"{"id":"msg-1","content":[]}"#)])
            world.cloud.script("systemone", [SystemOneTests.reply()])
            _ = try await client.send(inferenceRequest(headers: callers))
            _ = try await client.send(inferenceRequest("responses", Self.body("responses", stream: false), headers: callers))
            _ = try await client.send(inferenceRequest("messages", Self.body("messages", stream: false), headers: callers))
            _ = try await client.systemOne(model: TestCloud.model, state: ["text": "hello"], questions: SystemOneTests.questions, extraHeaders: callers)
            return (
                world.cloud.requests(to: "/chat/completions")[0].headers, world.cloud.requests(to: "/responses")[0].headers,
                world.cloud.requests(to: "/messages")[0].headers, world.cloud.requests(to: "/systemone")[0].headers
            )
        }
        var options = TestCloud.Options()
        options.authorization = nil
        let world = ClientWorld(options)
        let client = try world.client { $0.apiKey = nil }
        let none = try await exchange(world, client)
        #expect(none.chat["Authorization"] == nil && none.chat["Api-Key"] == "caller-key" && none.chat["X-Api-Key"] == "caller-x" && none.chat["X-Trace"] == "1")
        #expect(none.responses["Authorization"] == nil && none.responses["Api-Key"] == "caller-key" && none.responses["X-Api-Key"] == "caller-x")
        #expect(none.messages["Authorization"] == nil && none.messages["X-Api-Key"] == nil && none.messages["Api-Key"] == "caller-key" && none.messages["X-Trace"] == "1")
        #expect(none.decision["Authorization"] == nil && none.decision["Api-Key"] == nil && none.decision["X-Trace"] == "1")
        #expect(world.cloud.requests.allSatisfy { $0.headers["Authorization"] == nil })
        #expect(world.cloud.problems == [])
        await closed(client)
        let keyed = ClientWorld()
        let own = try keyed.client()
        let with = try await exchange(keyed, own)
        let authorization = keyed.cloud.options.authorization
        #expect(authorization != nil && authorization != "Bearer caller")
        #expect(with.chat["Authorization"] == authorization && with.chat["Api-Key"] == nil && with.chat["X-Api-Key"] == "caller-x")
        #expect(with.responses["Authorization"] == authorization && with.responses["Api-Key"] == nil && with.responses["X-Api-Key"] == "caller-x")
        #expect(with.messages["Authorization"] == authorization && with.messages["Api-Key"] == nil && with.messages["X-Api-Key"] == nil)
        #expect(with.decision["Authorization"] == authorization && with.decision["Api-Key"] == nil && with.decision["X-Trace"] == "1")
        #expect(keyed.cloud.requests.allSatisfy { $0.headers["Authorization"] != "Bearer caller" })
        #expect(keyed.cloud.problems == [])
        await closed(own)
    }

    @Test func aCompleteReplyWithoutAnIdIsRefusedAndNothingIsKept() async throws {
        for body in [#"{"choices":[]}"#, #"{"id":"","choices":[]}"#, #"{"id":7,"choices":[]}"#] {
            let world = ClientWorld()
            world.cloud.script("chat/completions", [.json(body)])
            let client = try world.client { $0.maxRetries = 2 }
            await expectCodeAsync(.apiInvalidResponse, body) { _ = try await client.send(inferenceRequest()) }
            #expect(world.cloud.requests(to: "/chat/completions").count == 1 && client.engine.snapshot.responses.isEmpty, "\(body)")
            await closed(client)
        }
    }

    @Test func aReplyLargerThanTheBoundIsRefused() async throws {
        let gz = unhex("1f8b08000000000002ff4b4c1c05a360148c8251300a46c1500700393e13a8d0070000")
        let long = String(repeating: "a", count: 300)
        var compressed = TestCloud.Reply(headers: [("Content-Type", "application/json"), ("Content-Encoding", "gzip")], body: gz)
        compressed.plain = [UInt8](repeating: UInt8(ascii: "a"), count: 2000)
        let cases: [(String, TestCloud.Reply)] = [
            ("chat/completions", .json(#"{"id":"chat-1","choices":[],"pad":"\#(long)"}"#)),
            ("chat/completions", .events("data: {\"id\":\"chat-1\",\"choices\":[],\"pad\":\"\(long)\"}\n\ndata: [DONE]\n\n", chunk: 50)),
            ("chat/completions", compressed),
            ("systemone", SystemOneTests.reply(#"{"model":"canonical/model","pad":"\#(long)"}"#)),
        ]
        for (index, (endpoint, reply)) in cases.enumerated() {
            let world = ClientWorld()
            world.cloud.script(endpoint, [reply])
            let client = try world.client {
                $0.maxResponseBytes = 100
                $0.maxRetries = 2
            }
            if endpoint == "systemone" {
                await expectCodeAsync(.apiBodyTooLarge) {
                    _ = try await client.systemOne(model: TestCloud.model, state: ["text": "hello"], questions: SystemOneTests.questions)
                }
            } else {
                var error: (any Error)?
                do { error = try await Self.readAll(client, inferenceRequest()).error } catch let thrown { error = thrown }
                #expect((error as? NearAIError)?.code == .apiBodyTooLarge, "case \(index): \(String(describing: error))")
            }
            #expect(world.cloud.requests(to: "/" + endpoint).count == 1 && client.engine.snapshot.responses.isEmpty, "case \(index)")
            await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
            await closed(client)
        }
    }

    @Test func nothingIsWrittenWhenTheClientClosedBetweenTheSessionAndTheSend() async throws {
        let hook = ClockHook()
        let world = ClientWorld(.init(tee: true), clock: { HookedClock($0, hook) })
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let client = try world.client { $0.e2ee = true }
        _ = try await client.verify(model: TestCloud.model)
        let engine = client.engine
        let fired = Mutex(false)
        hook.set { if fired.withLock({ f -> Bool in defer { f = true }; return !f }) { engine.shutDown() } }
        await expectCodeAsync(.apiClientClosed) { _ = try await within("the request ended") { try await client.send(inferenceRequest()) } }
        #expect(fired.withLock { $0 })
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty, "a request was handed to the transport after the client closed")
        hook.set(nil)
        await closed(client)
    }

    @Test func aCancellationThatIsNobodysIsAFailedTransportNotACancelledCaller() async throws {
        for inTheBody in [false, true] {
            let world = ClientWorld(transport: { SelfCancelling($0, inTheBody: inTheBody) })
            world.cloud.script("chat/completions", [.json(chatJSON), .events(chatEvents)])
            let client = try world.client()
            let error = await expectCodeAsync(.apiTransportFailed, "in the body: \(inTheBody)") { _ = try await client.send(inferenceRequest()) }
            #expect(error?.details["reason"] == "cancelled" && error?.isRetryable == true && error?.cause is CancellationError, "in the body: \(inTheBody)")
            if inTheBody {
                let streamed = await expectCodeAsync(.apiTransportFailed) { _ = try await client.send(inferenceRequest("chat/completions", Self.body("chat", stream: true))) }
                #expect(streamed?.details["reason"] == "cancelled")
            }
            #expect(client.engine.snapshot.responses.isEmpty)
            await closed(client)
        }
    }

    @Test func aBodyCancelledMidWayIsCancellationAndLeavesNoRecord() async throws {
        let quiet = Mutex<QuietBodies?>(nil)
        let world = ClientWorld(transport: { cloud in
            let bodies = QuietBodies(cloud)
            quiet.withLock { $0 = bodies }
            return bodies
        })
        let bodies = try #require(quiet.withLock { $0 })
        world.cloud.script("chat/completions", [.json(chatJSON), .events(chatEvents)])
        world.cloud.script("systemone", [SystemOneTests.reply()])
        let client = try world.client { $0.maxRetries = 2 }
        let whole = Task { try await client.send(inferenceRequest()) }
        await eventually("the reply's second half is waited for") { bodies.waiting == 1 }
        whole.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("whole ended") { try await whole.value } }
        let reply = try await client.engine.roundTrip(inferenceRequest("chat/completions", Self.body("chat", stream: true)))
        guard case .events(let reader) = reply.body else {
            Issue.record("not a stream")
            return
        }
        let reading = Task { while try await reader.next() != nil {} }
        await eventually("the stream's second half is waited for") { bodies.waiting == 2 }
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await within("reading ended") { try await reading.value } }
        let deciding = Task { try await client.systemOne(model: TestCloud.model, state: ["text": "hello"], questions: SystemOneTests.questions) }
        await eventually("the decision's second half is waited for") { bodies.waiting == 3 }
        deciding.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("deciding ended") { try await deciding.value } }
        #expect(client.engine.snapshot.responses.isEmpty)
        #expect(world.cloud.requests(to: "/chat/completions").count == 2 && world.cloud.requests(to: "/systemone").count == 1)
        for id in ["chat-1", "gen-1"] { await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: id) } }
        await eventually("nothing is left running") { client.engine.snapshot.active == 0 && client.engine.snapshot.streams == 0 }
        await closed(client)
    }

    @Test func aReaderThatFailedFailsAgainAndRefusesTwoReadersAtOnce() async throws {
        let world = ClientWorld()
        let gate = TestGate()
        var stalled = TestCloud.Reply.events(chatEvents, chunk: 9)
        stalled.bodyGate = gate
        world.cloud.script(
            "chat/completions", [.events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: not JSON\n\ndata: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: [DONE]\n\n", chunk: 200), stalled])
        let client = try world.client()
        guard case .events(let broken) = try await client.engine.roundTrip(inferenceRequest()).body else {
            Issue.record("not a stream")
            return
        }
        #expect(try await broken.next() != nil)
        for _ in 0..<3 { await expectCodeAsync(.apiInvalidResponse) { _ = try await broken.next() } }
        guard case .events(let reader) = try await client.engine.roundTrip(inferenceRequest()).body else {
            Issue.record("not a stream")
            return
        }
        let outcomes = Mutex<[String]>([])
        let readers = (0..<2).map { _ in
            Task {
                let outcome: String
                do {
                    _ = try await reader.next()
                    outcome = "read"
                } catch let error as NearAIError {
                    outcome = error.code.rawValue
                } catch {
                    outcome = "\(error)"
                }
                outcomes.withLock { $0.append(outcome) }
            }
        }
        await eventually("one reader was answered while the other waits") { !outcomes.withLock { $0 }.isEmpty }
        let whileGated = outcomes.withLock { $0 }
        #expect(whileGated.count == 1 && whileGated.first?.hasPrefix("api.invalid_input") == true, "\(whileGated)")
        gate.open()
        for reader in readers { await reader.value }
        #expect(outcomes.withLock { $0 }.last == "read", "\(outcomes.withLock { $0 })")
        reader.close()
        await closed(client)
    }

    @Test func aClientReleasedWithoutCloseLeavesNothingRunning() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(chatJSON)])
        let engine = try world.engine()
        func use() async throws {
            let client = InferenceClient(engine: engine)
            _ = try await client.send(inferenceRequest())
            #expect(engine.snapshot.pruning && !engine.isClosed)
        }
        try await use()
        #expect(engine.isClosed)
        await eventually("the pruner ended") { !engine.snapshot.pruning && world.clock.pendingWaits == 0 }
        let held = engine.snapshot
        #expect(held.sessions.isEmpty && held.responses.isEmpty && held.active == 0 && held.flights == 0 && held.streams == 0)
    }
}

extension InferenceClientTests {
    @Test func aTypedStreamIsStrictAboutItsOneLoopAndItsReceipt() async throws {
        let head = TestGate()
        let body = TestGate()
        func events(_ id: String) -> String { "data: {\"id\":\"\(id)\",\"choices\":[]}\n\ndata: {\"id\":\"\(id)\",\"choices\":[]}\n\ndata: [DONE]\n\n" }
        var starting = TestCloud.Reply.events(events("chat-2"), chunk: 40)
        starting.gate = head
        var reading = TestCloud.Reply.events(events("chat-3"), chunk: 40)
        reading.bodyGate = body
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(#"{"id":"chat-1","choices":[]}"#), starting, reading])
        let client = try world.client()
        _ = try await client.chat.completions.create(model: TestCloud.model, messages: [.user("x")])
        let stream = client.chat.completions.stream(model: TestCloud.model, messages: [.user("x")])
        #expect(stream.receiptID == nil)
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(stream) }
        let first = Task { for try await _ in stream {} }
        await eventually("the request is held") { world.cloud.requests(to: "/chat/completions").count == 2 }
        await expectCodeAsync(.apiInvalidInput) { for try await _ in stream {} }
        #expect(stream.receiptID == nil)
        head.open()
        try await within("first ended") { try await first.value }
        #expect(stream.receiptID == "chat-2")
        let next = client.chat.completions.stream(model: TestCloud.model, messages: [.user("x")])
        let seen = Mutex(0)
        let second = Task { for try await _ in next { seen.withLock { $0 += 1 } } }
        await eventually("the first event arrived") { seen.withLock { $0 } == 1 }
        #expect(next.receiptID == nil)
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(next) }
        body.open()
        try await within("second ended") { try await second.value }
        #expect(next.receiptID == "chat-3")
        #expect(try await client.verifyResponse(next).id == "chat-3")
        await closed(client)
    }
}
