import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct SystemOneTests {
    static let decision = #"{"model":"canonical/model","answers":{"__proto__":{"type":"noul","noul":0.8}},"usage":{"input_tokens":null,"output_tokens":0}}"#
    static let questions: [String: SystemOneDecisionQuestion] = ["__proto__": .noul(instructions: "Is this a greeting?")]

    static func reply(_ body: String = decision, id: String? = "gen-1", status: Int = 200, headers: [(String, String)] = []) -> TestCloud.Reply {
        .json(body, status: status, headers: (id.map { [("X-Generation-Id", $0)] } ?? []) + headers)
    }

    func ask(_ client: InferenceClient, questions: [String: SystemOneDecisionQuestion] = questions, state: JSONNode = ["text": "hello"], headers: HTTPHeaders = [:], maxRetries: Int? = nil) async throws -> SystemOneDecision {
        try await client.systemOne(model: TestCloud.model, state: state, questions: questions, extraHeaders: headers, maxRetries: maxRetries)
    }

    @Test func repliesAreReadAsUpstreamsVectorsSay() throws {
        let vectors = goFixture("test-fixtures/systemone-responses.json")
        for valid in vectors["valid"]!.arrayOrNil!.items {
            let body = GoJSON.encode(valid)
            let decoded = try SystemOneDecoding.response(body)
            guard case .noul(let p)? = decoded.answers["__proto__"], p == 0.8 else {
                Issue.record("missing named noul answer")
                continue
            }
            guard case .box? = decoded.answers["region"] else {
                Issue.record("missing named box answer")
                continue
            }
            guard case .score(let score, let confidence, let probabilities, let legend)? = decoded.answers["score"] else {
                Issue.record("missing score")
                continue
            }
            #expect(score == 2.5 && confidence == 1 && probabilities == ["2.5": 1] && legend["2"]?["text"] == "high" && legend["3"] == ["yes"])
            guard case .choice(let choice, _, let p2)? = decoded.answers["choice"] else {
                Issue.record("missing choice")
                continue
            }
            #expect(choice == "" && p2["constructor"] == 0.7 && decoded.model == "vendor/model")
            for field in ["model", "answers", "top"] {
                let changed = text(body).replacingOccurrences(of: "\"\(field)\"", with: "\"\(field.uppercased())\"")
                expectCode(.apiInvalidResponse, field) { _ = try SystemOneDecoding.response(Array(changed.utf8)) }
            }
        }
        let first = try SystemOneDecoding.response(GoJSON.encode(vectors["valid"]!.arrayOrNil!.items[0]))
        #expect(first.inputTokens == nil && first.outputTokens == 0)
        if case .box(let box, let confidence)? = first.answers["region"] {
            #expect(box == SystemOneDecisionBoxCoordinates(top: 0.31, bottom: 0.69, left: 0.25, right: 0.75) && confidence == 0.82)
        }
        let invalid = vectors["invalid"]!.objectOrNil!.fields
        #expect(invalid.count == 30)
        for (name, value) in invalid {
            let error = expectCode(.apiInvalidResponse, text(name)) { _ = try SystemOneDecoding.response(GoJSON.encode(value)) }
            #expect(error?.details["resource"] == "systemone")
        }
        expectCode(.apiInvalidResponse) { _ = try SystemOneDecoding.response([UInt8(ascii: "{"), 0xff, UInt8(ascii: "}")]) }
    }

    @Test func aRequestIsWrittenAsUpstreamsGoWritesIt() async throws {
        let world = ClientWorld()
        world.cloud.script("systemone", [Self.reply(#"{"model":"m","answers":{"n":{"type":"noul","noul":1},"c":{"type":"choice","choice":"billing","confidence":1,"probabilities":{"billing":1}},"s":{"type":"score","score":1,"confidence":1,"probabilities":{"1":1},"legend":{}},"b":{"type":"box","box":{"top":0,"bottom":1,"left":0,"right":1}}},"usage":{"input_tokens":1,"output_tokens":1}}"#)])
        let client = try world.client()
        let state = try JSONNode(data: Data(#"{"n":9007199254740993}"#.utf8))
        _ = try await client.systemOne(
            model: TestCloud.model, state: state,
            questions: [
                "n": .noul(instructions: "Urgent?", yes: "Urgent"), "c": .choice(instructions: "Team?", criteria: ["billing": nil]),
                "s": .score(instructions: "Priority?", criteria: ["Low", "High"]), "b": .box(instructions: "Locate the logo"),
            ], assets: ["logo": SystemOneImageAsset(format: .png, data: Data([1, 2, 3]))])
        #expect(
            text(world.cloud.requests(to: "/systemone")[0].body)
                == #"{"model":"canonical/model","state":{"n":9007199254740993},"questions":{"b":{"type":"box","instructions":"Locate the logo"},"c":{"type":"choice","instructions":"Team?","criteria":{"billing":null}},"n":{"type":"noul","instructions":"Urgent?","criteria":{"true":"Urgent"}},"s":{"type":"score","instructions":"Priority?","criteria":["Low","High"]}},"assets":{"logo":{"format":"png","data_base64":"AQID"}}}"#)
        await closed(client)
    }

    @Test func aDecisionIsRoutedByTheVerifiedKeyAndItsReceiptComesFromTheHeader() async throws {
        for tee in [false, true] {
            let world = ClientWorld(.init(tee: tee))
            world.cloud.script("systemone", [Self.reply()])
            let client = try world.client()
            let headers: HTTPHeaders = [
                "Authorization": "Bearer bad", "Api-Key": "bad", "Accept-Encoding": "gzip", "Content-Encoding": "gzip", "X-Model-Pub-Key": "bad", "Digest": "bad",
                "X-Trace": "1",
            ]
            let result = try await ask(client, headers: headers)
            #expect(result.decisionID == "gen-1" && result.model == "canonical/model" && result.answers["__proto__"] == .noul(0.8))
            #expect(result.inputTokens == nil && result.outputTokens == 0)
            let sent = world.cloud.requests(to: "/systemone")[0].headers
            #expect(sent["Authorization"] == "Bearer test" && sent["Api-Key"] == nil && sent["Accept-Encoding"] == "identity" && sent["Content-Encoding"] == nil)
            #expect(sent["Digest"] == nil && sent["Accept"] == "application/json" && sent["X-No-Aliasing"] == "true" && sent["X-Trace"] == "1")
            #expect(sent["X-Model-Pub-Key"] == (tee ? world.cloud.options.signer.address : nil))
            let receipt = try await client.verifyResponse(result)
            #expect(receipt.id == "gen-1" && receipt.signatureKind == (tee ? .providerTEE : .gateway))
            _ = try await client.verifyResponse(result)
            #expect(world.cloud.signatureCalls == 1)
            client.clearResponseCache()
            await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(result) }
            await closed(client)
        }
    }

    @Test func aDecisionGivesItsJSONWithWhatTheTypedMembersLeaveOut() async throws {
        let body = #"""
            {"usage":{"output_tokens":0,"input_tokens":null,"cached":3},"model":"canonical/model","answers":{"__proto__":{"type":"noul","noul":0.80,"why":"greeting"}},"trace":["a"]}
            """#
        func deep(_ levels: Int) -> String {
            String(Self.decision.dropLast()) + ",\"x\":" + String(repeating: "[", count: levels - 1) + String(repeating: "]", count: levels - 1) + "}"
        }
        let world = ClientWorld()
        world.cloud.script("systemone", [Self.reply(body), Self.reply(deep(68), id: "gen-2"), Self.reply(deep(69), id: "gen-3")])
        let client = try world.client()
        let result = try await ask(client)
        #expect(result.data == Data(body.utf8))
        #expect(result.json == (try JSONNode(data: Data(body.utf8))))
        #expect(result.json["usage"]?["cached"] == 3 && result.json["answers"]?["__proto__"]?["why"] == "greeting" && result.json["trace"] == ["a"])
        #expect(try await ask(client).json["x"] != nil)
        let error = await expectCodeAsync(.apiInvalidResponse) { _ = try await ask(client) }
        #expect(error?.details["resource"] == "systemone")
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "gen-3") }
        await closed(client)
    }

    @Test func whatCannotBeSentIsRefusedBeforeAnythingLeaves() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("systemone", [Self.reply()])
        for sealed in [true, false] {
            let client = try world.client {
                $0.e2ee = sealed
                $0.ohttp = !sealed
            }
            let error = await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client) }
            #expect(error?.details["resource"] == "systemone")
            await closed(client)
        }
        let client = try world.client()
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, state: nil) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, state: 3) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, questions: [:]) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, questions: ["q": .choice(instructions: nil, criteria: ["keep": nil])]) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, headers: ["Bad Name": "x"]) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, headers: ["X-Ok": "line\nbreak"]) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await ask(client, maxRetries: -1) }
        await expectCodeAsync(.apiInvalidInput) { _ = try await client.systemOne(model: "", state: "x", questions: Self.questions) }
        #expect(world.cloud.requests.isEmpty)
        await closed(client)
    }

    @Test func aReplyThatIsNotADecisionHasNoReceipt() async throws {
        let cases: [(TestCloud.Reply, ErrorCode, String, String)] = [
            (Self.reply("{}"), .apiInvalidResponse, "resource", "systemone"),
            (Self.reply("not JSON"), .apiInvalidResponse, "resource", "systemone"),
            (Self.reply(#"{"model":"canonical/model","answers":{"__proto__":{"type":"noul","noul":1.2}},"usage":{"input_tokens":4,"output_tokens":2}}"#), .apiInvalidResponse, "resource", "systemone"),
            (Self.reply(#"{"model":"canonical/model","answers":{},"usage":{"input_tokens":1,"output_tokens":1}}"#), .apiInvalidResponse, "resource", "systemone.answers"),
            (Self.reply(#"{"model":"canonical/model","answers":{"__proto__":{"type":"choice","choice":"a","confidence":1,"probabilities":{}}},"usage":{"input_tokens":1,"output_tokens":1}}"#), .apiInvalidResponse, "resource", "systemone.answers"),
            (Self.reply(id: nil), .apiInvalidResponse, "resource", "systemone.x-generation-id"),
            (Self.reply(id: ""), .apiInvalidResponse, "resource", "systemone.x-generation-id"),
        ]
        for (reply, code, key, value) in cases {
            let world = ClientWorld(.init(tee: true))
            world.cloud.script("systemone", [reply])
            let client = try world.client { $0.maxRetries = 2 }
            let error = await expectCodeAsync(code) { _ = try await ask(client) }
            #expect(error?.details[key] == .string(value), "\(text(reply.body))")
            #expect(world.cloud.requests(to: "/systemone").count == 1)
            await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "gen-1") }
            #expect(world.cloud.signatureCalls == 0 && client.engine.snapshot.responses.isEmpty)
            await closed(client)
        }
    }

    @Test func aRefusalCarriesTheGatewaysBodyAndTheDelayItNames() async throws {
        let world = ClientWorld()
        let long = String(repeating: "x", count: (64 << 10) + 5)
        world.cloud.script("systemone", [
            Self.reply(#"{"error":{"message":"this key may not use System One"}}"#, status: 403),
            Self.reply(#"{"error":"slow down"}"#, status: 429, headers: [("Retry-After", "7")]),
            Self.reply(long, status: 400),
            Self.reply("", status: 500),
        ])
        let client = try world.client()
        let refused = await expectCodeAsync(.apiHTTPStatus) { _ = try await ask(client, maxRetries: 0) }
        #expect(refused?.details["status"] == .int(403) && refused?.details["resource"] == "systemone")
        #expect(refused?.details["body"] == .string(#"{"error":{"message":"this key may not use System One"}}"#))
        #expect(refused?.details["retryAfterMs"] == nil)
        let limited = await expectCodeAsync(.apiHTTPStatus) { _ = try await ask(client, maxRetries: 0) }
        #expect(limited?.details["body"] == .string(#"{"error":"slow down"}"#) && limited?.details["retryAfterMs"] == .int(7000) && limited?.isRetryable == false)
        let large = await expectCodeAsync(.apiHTTPStatus) { _ = try await ask(client, maxRetries: 0) }
        #expect(large?.details["body"] == .string(String(repeating: "x", count: 64 << 10)))
        let empty = await expectCodeAsync(.apiHTTPStatus) { _ = try await ask(client, maxRetries: 0) }
        #expect(empty?.details["status"] == .int(500) && empty?.details["body"] == nil)
        #expect(world.cloud.signatureCalls == 0 && client.engine.snapshot.responses.isEmpty)
        await closed(client)
    }

    @Test func aRefusalIsNotMarkedRetryableAndRetriesFollowUpstreamsFixture() async throws {
        for status in [429, 503] {
            let world = ClientWorld()
            world.cloud.script("systemone", [Self.reply(status: status)])
            let client = try world.client()
            let error = await expectCodeAsync(.apiHTTPStatus) { _ = try await ask(client) }
            #expect(error?.details["status"] == .int(status) && error?.details["resource"] == "systemone" && error?.isRetryable == false)
            #expect(world.cloud.requests(to: "/systemone").count == 1)
            await closed(client)
        }
        let fixture = fixture("test-fixtures/inference-retry.json") as! [String: Any]
        for count in fixture.list("send_counts") {
            let world = ClientWorld()
            world.cloud.script("systemone", [Self.reply(status: 503, headers: [("Retry-After-Ms", "1")])])
            let client = try world.client { if let n = count["client"] as? Int { $0.maxRetries = n } }
            await expectCodeAsync(.apiHTTPStatus) { _ = try await ask(client, maxRetries: count["request"] as? Int) }
            #expect(world.cloud.requests(to: "/systemone").count == count.int("sends"), "\(count)")
            await closed(client)
        }
    }

    @Test func aFailedSendIsRepeatedOnlyWhenTransientAndABrokenBodyNever() async throws {
        let cases: [(TestCloud.Failure, Int, Int)] = [(.reset, 0, 1), (.reset, 1, 2), (.other, 3, 1), (.certificate, 3, 1)]
        for (failure, retries, sends) in cases {
            let world = ClientWorld()
            world.cloud.script("systemone", [.failure(failure), Self.reply()])
            let client = try world.client { $0.maxRetries = retries }
            if sends == 2 {
                #expect(try await ask(client).decisionID == "gen-1")
            } else {
                let error = await expectCodeAsync(.apiTransportFailed) { _ = try await ask(client) }
                #expect(error?.details["reason"] == "request" && error?.details["resource"] == "systemone" && error?.isRetryable == false)
            }
            #expect(world.cloud.requests(to: "/systemone").count == sends)
            await closed(client)
        }
        let world = ClientWorld()
        var truncated = Self.reply()
        truncated.chunk = 10
        truncated.dropAfter = 20
        world.cloud.script("systemone", [truncated, Self.reply()])
        let client = try world.client { $0.maxRetries = 2 }
        let error = await expectCodeAsync(.apiTransportFailed) { _ = try await ask(client) }
        #expect(error?.details["reason"] == "response_body" && error?.isRetryable == false)
        #expect(world.cloud.requests(to: "/systemone").count == 1 && client.engine.snapshot.responses.isEmpty)
        await closed(client)
    }

    @Test func noDecisionIsWrittenWhenTheCallEndedBetweenTheSessionAndTheSend() async throws {
        let hook = ClockHook()
        let world = ClientWorld(.init(tee: true), clock: { HookedClock($0, ClockHook(), monotonic: hook) })
        world.cloud.script("systemone", [Self.reply()])
        let client = try world.client()
        _ = try await ask(client)
        #expect(world.cloud.requests(to: "/systemone").count == 1)
        let fired = Mutex(false)
        hook.set {
            if fired.withLock({ f -> Bool in defer { f = true }; return !f }) { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let error = await expectCodeAsync(.apiTransportFailed) { _ = try await within("the decision ended") { try await self.ask(client) } }
        #expect(error?.details["reason"] == "cancelled")
        #expect(fired.withLock { $0 }, "the clock was not read between the open check and the send")
        #expect(world.cloud.requests(to: "/systemone").count == 1, "a decision request was handed to the transport after its call ended")
        hook.set(nil)
        await closed(client)
    }

    @Test func aDecisionSharesTheChatSessionAndEndsOnCancelAndClose() async throws {
        let gate = TestGate()
        let world = ClientWorld(.init(tee: true))
        var held = Self.reply()
        held.gate = gate
        world.cloud.script("chat/completions", [.json(InferenceClientTests.completion)])
        world.cloud.script("systemone", [Self.reply(), held, held])
        let client = try world.client()
        _ = try await client.chat.completions.create(model: TestCloud.model, messages: [.user("x")])
        _ = try await ask(client)
        #expect(world.cloud.gatewayReports == 1 && world.cloud.modelReports == 1)
        let cancelled = Task { try await ask(client) }
        await eventually("the decision is at the gateway") { world.cloud.requests(to: "/systemone").count == 2 }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { _ = try await within("cancelled ended") { try await cancelled.value } }
        let closing = Task { try await ask(client) }
        await eventually("the next decision is at the gateway") { world.cloud.requests(to: "/systemone").count == 3 }
        async let returned = closed(client)
        async let ended = expectCodeAsync(.apiClientClosed) { _ = try await within("closing ended") { try await closing.value } }
        _ = await ended
        guard await returned else { return gate.open() }
        await expectCodeAsync(.apiClientClosed) { _ = try await ask(client) }
        gate.open()
    }
}
