import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct MessagesTests {
    @Test func messagesAreBuiltReadAndStreamedFromUpstreamsRecordedReplies() async throws {
        let world = ClientWorld()
        world.cloud.script(
            "messages",
            [
                TestCloud.Reply(headers: [("Content-Type", "application/json")], body: Repo.bytes("test-fixtures/messages/message.json")),
                TestCloud.Reply(headers: [("Content-Type", "text/event-stream")], body: Repo.bytes("test-fixtures/messages/message.sse"), chunk: 13),
            ])
        let client = try world.client()
        let reply = try await client.messages.create(
            model: TestCloud.model, maxTokens: 64, messages: [.user("Hello")], system: "Be brief.", stopSequences: ["END"])
        let sent = world.cloud.requests(to: "/messages")[0]
        #expect(
            text(sent.body)
                == #"{"max_tokens":64,"messages":[{"content":"Hello","role":"user"}],"model":"canonical/model","stop_sequences":["END"],"system":"Be brief."}"#)
        #expect(sent.headers["Anthropic-Version"] == "2023-06-01")
        #expect(reply.id == "msg_fixture" && reply.role == "assistant" && !reply.content.isEmpty && reply.json["id"] == "msg_fixture")
        #expect(try await client.verifyResponse(reply).signatureKind == .gateway)
        client.clearResponseCache()
        let stream = client.messages.stream(model: TestCloud.model, maxTokens: 64, messages: [.user("Hello")])
        var events: [MessageStreamEvent] = []
        for try await event in stream { events.append(event) }
        #expect(events.first?.type == "message_start" && events.first?.message?.id == "msg_fixture" && events.last?.type == "message_stop")
        #expect(events.map(\.text).joined() == "Hello 🌍")
        #expect(events.first { $0.type == "content_block_start" && $0.index == 1 }?.contentBlock?.name == "weather")
        #expect(events.first { $0.type == "message_delta" }?.delta?["stop_reason"] == "tool_use")
        #expect(stream.receiptID == "msg_fixture")
        _ = try await client.verifyResponse(stream)
        await closed(client)
    }

    @Test func messagesStreamsEndAsUpstreamsFixtureSays() async throws {
        let start = "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_fixture\"}}\n\n"
        for tc in InferenceEngineTests.streamFixture.list("messages") {
            let world = ClientWorld()
            let events = start + tc.str("ending")
            let ok = !(tc["error"] is String)
            let wire = Array(events.utf8) + (ok ? Array("data: tail\n\n".utf8) + [0xff] : [])
            world.cloud.script("messages", [TestCloud.Reply(headers: [("Content-Type", "text/event-stream")], body: wire, chunk: 7)])
            let client = try world.client()
            let (visible, readError) = try await InferenceEngineTests.readAll(client, inferenceRequest("messages", InferenceEngineTests.body("messages", stream: true)))
            if ok {
                #expect(readError == nil && visible == events, "\(tc.str("name")): \(String(describing: readError))")
                let receipt = try await client.verifyResponse(id: "msg_fixture")
                #expect(receipt.id == "msg_fixture" && receipt.signatureKind == .gateway)
            } else {
                #expect((readError as? NearAIError)?.code.rawValue == tc.str("error"), "\(tc.str("name")): \(String(describing: readError))")
                await expectCodeAsync(ErrorCode(tc.str("error"))) { _ = try await client.verifyResponse(id: "msg_fixture") }
            }
            await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "other") }
            #expect(world.cloud.requests(to: "/messages").count == 1)
            #expect(world.cloud.signatureCalls == (ok ? 1 : 0), "\(tc.str("name"))")
            await closed(client)
        }
    }

    @Test func messagesStreamsRefuseAnEventNamedOtherThanItsTypeAndASecondStart() async throws {
        let start = "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_1\"}}\n\n"
        let stop = "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
        let endings = [
            "event: ping\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n" + stop,
            start + stop,
            "data: {\"index\":0}\n\n" + stop,
        ]
        for ending in endings {
            let world = ClientWorld()
            world.cloud.script("messages", [.events(start + ending, chunk: 11)])
            let client = try world.client { $0.maxRetries = 1 }
            let (_, error) = try await InferenceEngineTests.readAll(client, inferenceRequest("messages", InferenceEngineTests.body("messages", stream: true)))
            #expect((error as? NearAIError)?.code == .apiInvalidResponse, "\(ending): \(String(describing: error))")
            await expectCodeAsync(.apiInvalidResponse) { _ = try await client.verifyResponse(id: "msg_1") }
            #expect(world.cloud.requests(to: "/messages").count == 1 && world.cloud.signatureCalls == 0)
            await closed(client)
        }
    }
}
