import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct EphemeralModelKeyTests {
    @Test func anEphemeralKeyIsAskedForBoundToTheModelAndNamedOnTheRequest() async throws {
        let other = TestCloud.Signer(seed: [UInt8](repeating: 4, count: 32))
        let world = ClientWorld(.init(tee: true, extraSigners: [other]))
        let model = E2EEModel(signer: world.cloud.options.signer)
        world.cloud.respond("chat/completions") { seen in
            model.replyV4(#"{"id":"chat-1","choices":[]}"#, to: try model.openV4(seen), id: "chat-1")
        }
        let client = InferenceClient(
            engine: try world.engine(
                choose: { count in count - 1 },
                change: {
                    $0.e2ee = true
                    $0.modelKeyMode = .ephemeral
                }))
        _ = try await client.send(inferenceRequest("chat/completions", plainRequest))
        let report = world.cloud.requests.first { $0.query["model"] != nil }!
        #expect(report.query["key_mode"] == "ephemeral" && report.query["signing_algo"] == "ed25519")
        let seen = world.cloud.requests(to: "/chat/completions")[0]
        #expect(seen.headers["X-Key-Mode"] == "ephemeral" && seen.headers["X-Model-Pub-Key"] == world.cloud.options.signer.address)
        #expect(try await client.verifyResponse(id: "chat-1").signatureKind == .providerTEE)
        client.clearResponseCache()
        var options = world.cloud.options
        options.signatureKind = "gateway"
        world.cloud.options = options
        _ = try await client.send(inferenceRequest("chat/completions", plainRequest))
        await expectCodeAsync(.signatureKindMismatch) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
    }

    @Test func aStaleKeyIsRetiredAndTheRetryGoesToAnotherVerifiedKeyThenToANewVerification() async throws {
        let first = TestCloud.Signer(seed: [UInt8](repeating: 4, count: 32))
        let world = ClientWorld(.init(tee: true, extraSigners: [first]))
        let second = world.cloud.options.signer
        let stale = TestCloud.Reply.json(#"{"error":{"code":"stale_model_key"}}"#, status: 409, headers: [("Retry-After", "0")])
        let unavailable = TestCloud.Reply.json(#"{"error":{"code":"ephemeral_replica_unavailable"}}"#, status: 503, headers: [("Retry-After", "0")])
        let busy = TestCloud.Reply.json(#"{"error":{"code":"rate_limited"}}"#, status: 429, headers: [("Retry-After", "0")])
        world.cloud.script("chat/completions", [busy, stale, unavailable, .json("{}", status: 400)])
        let client = try world.client {
            $0.e2ee = true
            $0.modelKeyMode = .ephemeral
            $0.maxRetries = 3
        }
        let reply = try await client.send(inferenceRequest("chat/completions", plainRequest))
        #expect(reply.status == 400)
        let keys = world.cloud.requests(to: "/chat/completions").map { $0.headers["X-Model-Pub-Key"] ?? "" }
        #expect(keys == [first.address, first.address, second.address, first.address])
        #expect(world.cloud.gatewayReports == 2 && world.cloud.modelReports == 2)
        for seen in world.cloud.requests(to: "/chat/completions") { InferenceEngineE2EETests().expectSealed(seen) }
        await closed(client)
    }

    @Test func outsideEphemeralModeAStaleKeyAnswerChangesNothing() async throws {
        let first = TestCloud.Signer(seed: [UInt8](repeating: 4, count: 32))
        let world = ClientWorld(.init(tee: true, extraSigners: [first]))
        world.cloud.script("chat/completions", [.json(#"{"error":{"code":"stale_model_key"}}"#, status: 409, headers: [("Retry-After", "0")])])
        let client = try world.client { $0.maxRetries = 1 }
        _ = try await client.send(inferenceRequest("chat/completions", plainRequest))
        #expect(world.cloud.requests(to: "/chat/completions").map { $0.headers["X-Model-Pub-Key"] ?? "" } == [first.address, first.address])
        #expect(world.cloud.gatewayReports == 1)
        await closed(client)
    }

    @Test func aStaleAnswerFromAnOlderSessionRetiresNoKeyOfTheNewerOne() async throws {
        let first = TestCloud.Signer(seed: [UInt8](repeating: 4, count: 32))
        let world = ClientWorld(.init(tee: true, extraSigners: [first]))
        let gate = TestGate()
        var stale = TestCloud.Reply.json(#"{"error":{"code":"stale_model_key"}}"#, status: 409, headers: [("Retry-After", "0")])
        stale.gate = gate
        world.cloud.script("chat/completions", [stale, .json("{}", status: 400)])
        let client = try world.client {
            $0.e2ee = true
            $0.modelKeyMode = .ephemeral
            $0.maxRetries = 1
        }
        let sending = Task { try await client.send(inferenceRequest("chat/completions", ephemeralRequest)) }
        await eventually("the request is held at the gateway") { world.cloud.requests(to: "/chat/completions").count == 1 }
        world.clock.advance(by: .seconds(3601))
        await eventually("the session expired") { client.engine.snapshot.sessions.isEmpty }
        _ = try await client.verify(model: TestCloud.model)
        #expect(world.cloud.gatewayReports == 2)
        gate.open()
        #expect(try await within("sending ended") { try await sending.value }.status == 400)
        let keys = world.cloud.requests(to: "/chat/completions").map { $0.headers["X-Model-Pub-Key"] ?? "" }
        #expect(keys == [first.address, first.address])
        #expect(world.cloud.gatewayReports == 2)
        await closed(client)
    }
}
