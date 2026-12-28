import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct ResponsesTests {
    @Test func responsesAreBuiltReadAndStreamedFromUpstreamsRecordedReplies() async throws {
        let world = ClientWorld()
        world.cloud.script(
            "responses",
            [
                TestCloud.Reply(headers: [("Content-Type", "application/json")], body: Repo.bytes("test-fixtures/responses/response.json")),
                TestCloud.Reply(headers: [("Content-Type", "text/event-stream")], body: Repo.bytes("test-fixtures/responses/response.sse"), chunk: 13),
            ])
        let client = try world.client()
        let reply = try await client.responses.create(model: TestCloud.model, input: "Hello", instructions: "Be brief.", maxOutputTokens: 32, store: false)
        #expect(
            text(world.cloud.requests(to: "/responses")[0].body)
                == #"{"input":"Hello","instructions":"Be brief.","max_output_tokens":32,"model":"canonical/model","store":false}"#)
        #expect(reply.id == "resp_fixture" && reply.status == "completed" && reply.outputText == "Original UTF-8: A é € 🌍")
        #expect(reply.output.count == 3 && reply.usage?.totalTokens == 17 && reply.json["future_field"]?["preserved"] == true)
        #expect(try await client.verifyResponse(reply).signatureKind == .gateway)
        client.clearResponseCache()
        let stream = client.responses.stream(model: TestCloud.model, input: [["type": "message", "role": "user", "content": "Hello"]])
        var events: [ResponseStreamEvent] = []
        for try await event in stream { events.append(event) }
        #expect(events.map(\.type) == ["response.created", "response.output_item.added", "response.output_text.delta", "response.function_call_arguments.delta", "response.completed"])
        #expect(events[2].delta == "Original UTF-8: A é € 🌍" && events[2].sequenceNumber == 2)
        #expect(events[4].response?.status == "completed" && events[4].response?.outputText == "Original UTF-8: A é € 🌍" && events[0].response?.id == "resp_fixture")
        #expect(text(world.cloud.requests(to: "/responses")[1].body).contains(#""stream":true"#))
        #expect(stream.receiptID == "resp_fixture")
        _ = try await client.verifyResponse(stream)
        await closed(client)
    }

    @Test func responsesStreamsEndAsUpstreamsFixtureSays() async throws {
        let start = "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp_fixture\",\"status\":\"in_progress\"}}\n\n"
        for tc in InferenceEngineTests.streamFixture.list("responses") {
            let world = ClientWorld()
            let events = start + tc.str("ending")
            let ok = !(tc["error"] is String)
            let wire = Array(events.utf8) + (ok && !tc.str("ending").isEmpty ? Array("data: tail\n\n".utf8) + [0xff] : [])
            world.cloud.script("responses", [TestCloud.Reply(headers: [("Content-Type", "text/event-stream")], body: wire, chunk: 7)])
            let client = try world.client()
            let (visible, readError) = try await InferenceEngineTests.readAll(client, inferenceRequest("responses", InferenceEngineTests.body("responses", stream: true)))
            if ok {
                #expect(readError == nil && visible == events, "\(tc.str("name")): \(String(describing: readError))")
                let receipt = try await client.verifyResponse(id: "resp_fixture")
                #expect(receipt.id == "resp_fixture" && receipt.signatureKind == .gateway)
            } else {
                #expect((readError as? NearAIError)?.code.rawValue == tc.str("error"), "\(tc.str("name")): \(String(describing: readError))")
                await expectCodeAsync(ErrorCode(tc.str("error"))) { _ = try await client.verifyResponse(id: "resp_fixture") }
            }
            #expect(world.cloud.requests(to: "/responses").count == 1)
            for id in ["msg_1", "event_only", "other"] {
                await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: id) }
            }
            #expect(world.cloud.signatureCalls == (ok ? 1 : 0), "\(tc.str("name"))")
            await closed(client)
        }
    }

    @Test func upstreamsRecordedResponsesAndMessagesStreamsPassWholeAndVerify() async throws {
        for (endpoint, file, id) in [("responses", "test-fixtures/responses/response.sse", "resp_fixture"), ("messages", "test-fixtures/messages/message.sse", "msg_fixture")] {
            let wire = Repo.bytes(file)
            for chunk in [1, 7, wire.count] {
                let world = ClientWorld()
                world.cloud.script(endpoint, [TestCloud.Reply(headers: [("Content-Type", "text/event-stream; charset=utf-8")], body: wire, chunk: chunk)])
                let client = try world.client()
                let (visible, readError) = try await InferenceEngineTests.readAll(client, inferenceRequest(endpoint, InferenceEngineTests.body(endpoint, stream: true)))
                #expect(readError == nil, "\(endpoint): \(String(describing: readError))")
                #expect(Repo.text(file).hasPrefix(visible) && !visible.contains("ignored after"))
                #expect(try await client.verifyResponse(id: id).signatureKind == .gateway)
                await closed(client)
            }
        }
    }
}
