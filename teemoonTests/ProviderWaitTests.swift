//
//  ProviderWaitTests.swift
//  teemoonTests
//
//  Fireworks held requests 2–69 s before headers and NVIDIA's free tier
//  4–5 min (2026-10-19), with "thinking..." on screen the whole time. The
//  chip says the request waits on the provider until its model has written
//  something, whatever the headers do (2026-12-26), and only that.
//

import Foundation
import Testing
import ModelBackend
@testable import teemoon

@Suite("Provider wait", .serialized)
struct ProviderWaitTests {

    @Test func theLabelClaimsNoQueueAndCountsFromASecond() {
        #expect(ProviderWait.label(providerName: "nvidia", elapsed: nil) == "waiting for nvidia…")
        #expect(ProviderWait.label(providerName: "nvidia", elapsed: 0.9) == "waiting for nvidia…")
        #expect(ProviderWait.label(providerName: "nvidia", elapsed: 1) == "waiting for nvidia… 1s")
        let label = ProviderWait.label(providerName: "nvidia", elapsed: 42.7)
        #expect(label == "waiting for nvidia… 42s")
        #expect(!label.contains("queue") && !label.contains("busy"))
    }

    /// protects: "thinking…" only once the model has written (the maintainer, 2026-12-26). It was what the chip said when it knew
    /// nothing: for a request's first 5 s, and again once the headers came, in turn with "waiting for".
    @MainActor @Test func theChipSaysThinkingOnlyOnceTheModelHasWritten() async throws {
        final class Walk: GenerationTransport, @unchecked Sendable {
            let look: @Sendable (String) async -> Void
            let calls = LockedBox(0)
            init(look: @escaping @Sendable (String) async -> Void) { self.look = look }
            func runTurn(messages: [[String: Any]], includeTools: Bool,
                         onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
                Issue.record("the engine must call the headers-aware entry point")
                return TurnOutput(content: "")
            }
            func runTurn(messages: [[String: Any]], includeTools: Bool,
                         onResponse: @escaping @Sendable () -> Void,
                         onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
                calls.withValue { $0 += 1 }
                let first = calls.value == 1
                await look(first ? "sent" : "sent again")
                onResponse()
                await look(first ? "headers" : "headers again")
                onPartialContent(first ? "<think>let me" : "Done.")
                await look(first ? "reasoning" : "answer")
                guard first else { return TurnOutput(content: "Done.") }
                onPartialContent("<think>let me look.</think>")
                await look("stalled")
                var call = ToolCallState(); call.id = "c1"; call.name = "web_search"
                call.arguments = #"{"query":"q"}"#
                return TurnOutput(content: "", toolCalls: [0: call])
            }
        }
        let llm = ChatGeneration(), waiting = "waiting for fireworks…"
        llm.chipProvider = "fireworks"
        llm.waitingForVerification = true
        func pending() -> String {
            GenerationActivityChipView.label(for: .init(llm.pendingReplyPhase(at: Date())), elapsed: nil)
        }
        #expect(pending() == "waiting for verification…")
        llm.waitingForVerification = false
        #expect(pending() == waiting, "the gate's end went through \(pending())")

        let seen = LockedBox<[String]>([])
        let look: @Sendable (String) async -> Void = { step in
            try? await Task.sleep(for: .milliseconds(20))   // the callbacks hop to the main actor
            await MainActor.run {
                let state = GenerationActivityChipView.ActivityState.live(llm, at: Date(), leading: false, thinkingHarder: false)
                seen.withValue { $0.append("\(step): \(GenerationActivityChipView.label(for: state, elapsed: nil))") }
            }
        }
        var callbacks = llm.makeStreamCallbacks(providerName: "fireworks", modelID: "m", threadID: UUID(),
                                                toolCallsBag: LockedBox([]), resultBag: LockedBox(nil))
        callbacks.stopsBeforeNextRound = { await look("between"); return false }
        try await GenerationEngine(events: callbacks, tools: [LookingSearch(look: look)], initialMessages: [],
                                   prompt: "hi", transport: Walk(look: look)).run { _ in }
        #expect(seen.value == [
            "sent: \(waiting)", "headers: \(waiting)", "reasoning: thinking…", "stalled: thinking…", "tool: searching…",
            "between: \(waiting)", "sent again: \(waiting)", "headers again: \(waiting)", "answer: \(waiting)",
        ])
        // An answer's first words, not yet drawn, end the wait and no thought: the leading chip goes from "waiting" to the text.
        #expect(llm.modelText == .answer)
        #expect(llm.livePhase(at: Date(), leading: true) == .waitingForProvider("fireworks"))
        // A busy near.ai's line wins, and the next try waits again.
        llm.modelText = nil
        llm.busyWaiting = true
        #expect(llm.livePhase(at: Date(), leading: true) == .loadingModel("near.ai is busy. trying again."))
        llm.busyWaiting = false
        #expect(llm.livePhase(at: Date(), leading: true) == .waitingForProvider("fireworks"))
        // The phone's own model has no provider to wait for.
        llm.chipProvider = ChatGeneration.chipName(Provider(name: "gemma", endpoint: "on-device", model: "m", localModelID: "m"))
        #expect(llm.livePhase(at: Date(), leading: true) == .thinking)
    }

    /// Reasoning on its own channel is text the chat never draws: it ends the wait all the same. An empty delta and a tool
    /// call do not. The Messages API's thinking block reads the same.
    @Test func reasoningOnItsOwnChannelIsTheModelsFirstText() async throws {
        func told(_ deltas: [String]) async throws -> [ModelText] {
            OneLineSSEProtocol.deltas.value = deltas
            defer { OneLineSSEProtocol.deltas.value = [#"{"content":"Hi"}"#] }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [OneLineSSEProtocol.self]
            var transport = HTTPTransport(
                provider: Provider(name: "Wait", endpoint: "https://wait.invalid/v1", model: "m"),
                apiKey: "k", teeContext: nil, tools: [NoopSearch()], urlSession: URLSession(configuration: config))
            let told = LockedBox<[ModelText]>([])
            transport.onModelText = { text in told.withValue { $0.append(text) } }
            _ = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                            onPartialContent: { _ in })
            return told.value
        }
        let empty = #"{"role":"assistant","content":""}"#
        #expect(try await told([empty, #"{"reasoning_content":"hmm"}"#, #"{"content":"Hi"}"#]) == [.reasoning, .answer])
        #expect(try await told([empty, #"{"reasoning":"hmm"}"#]) == [.reasoning])
        #expect(try await told([empty, #"{"content":"Hi"}"#]) == [.answer])
        #expect(try await told([#"{"content":"<th"}"#, #"{"content":"ink>hmm"}"#]) == [.answer, .reasoning])
        let call = #"{"tool_calls":[{"index":0,"id":"c","function":{"name":"web_search","arguments":"{}"}}]}"#
        #expect(try await told([empty, call]) == [])
        #expect(try await told([#"{"content":"<tool_call>{\"name\":\"web_search\"}</tool_call>"}"#]) == [])

        let messages = SSEStreamParser(hasTools: false, wire: .anthropicMessages)
        func take(_ json: String) -> ModelText? {
            _ = messages.consume(Data("data: \(json)\n\n".utf8))
            return ModelText.of(reasoning: messages.accumulatedReasoning, content: messages.visibleContent)
        }
        #expect(take(#"{"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","content":[]}}"#) == nil)
        #expect(take(#"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#) == nil)
        #expect(take(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}"#) == .reasoning)
    }

    /// Each request of a search turn gets its own wait, cleared by its own headers.
    @Test func everyRequestOfAToolTurnWaitsAfresh() async throws {
        final class TwoRequests: GenerationTransport, @unchecked Sendable {
            let calls = LockedBox(0)
            func runTurn(messages: [[String: Any]], includeTools: Bool,
                         onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
                Issue.record("the engine must call the headers-aware entry point")
                return TurnOutput(content: "")
            }
            func runTurn(messages: [[String: Any]], includeTools: Bool,
                         onResponse: @escaping @Sendable () -> Void,
                         onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
                calls.value += 1
                try await Task.sleep(for: .milliseconds(30))
                onResponse()
                if calls.value == 1 {
                    var call = ToolCallState(); call.id = "c1"; call.name = "web_search"
                    call.arguments = #"{"query":"q"}"#
                    return TurnOutput(content: "", toolCalls: [0: call])
                }
                onPartialContent("Done.")
                return TurnOutput(content: "Done.")
            }
        }
        let edges = LockedBox<[(Int, Bool)]>([])
        var callbacks = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in },
                                        onToolExecutionEnded: {}, onSuccess: { _ in })
        callbacks.onAwaitingResponse = { turn, sentAt in edges.value = edges.value + [(turn, sentAt != nil)] }
        try await GenerationEngine(events: callbacks, tools: [NoopSearch()], initialMessages: [],
                                   prompt: "hi", transport: TwoRequests()).run { _ in }
        let opened = edges.value.filter(\.1).map(\.0)
        #expect(opened == [1, 2], "got \(edges.value)")
        for turn in [1, 2] {
            let open = try #require(edges.value.firstIndex { $0 == (turn, true) })
            let close = try #require(edges.value.firstIndex { $0 == (turn, false) })
            #expect(open < close)
        }
    }

    /// On-device has no network wait: the default entry point clears it at once.
    @Test func aTransportWithoutHeadersNeverWaits() async throws {
        final class Local: GenerationTransport, @unchecked Sendable {
            let edgesAtStart: @Sendable () -> Int
            init(edgesAtStart: @escaping @Sendable () -> Int) { self.edgesAtStart = edgesAtStart }
            let seen = LockedBox(-1)
            func runTurn(messages: [[String: Any]], includeTools: Bool,
                         onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
                seen.value = edgesAtStart()
                onPartialContent("Hi.")
                return TurnOutput(content: "Hi.")
            }
        }
        let edges = LockedBox<[(Int, Bool)]>([])
        var callbacks = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in },
                                        onToolExecutionEnded: {}, onSuccess: { _ in })
        callbacks.onAwaitingResponse = { turn, sentAt in edges.value = edges.value + [(turn, sentAt != nil)] }
        let local = Local { edges.value.count }
        try await GenerationEngine(events: callbacks, tools: [], initialMessages: [],
                                   prompt: "hi", transport: local).run { _ in }
        #expect(local.seen.value == 2, "opened and cleared before any work: \(edges.value)")
    }

    @Test func httpReportsHeadersBeforeTheFirstText() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OneLineSSEProtocol.self]
        let transport = HTTPTransport(
            provider: Provider(name: "Wait", endpoint: "https://wait.invalid/v1", model: "m"),
            apiKey: "k", teeContext: nil, tools: [], urlSession: URLSession(configuration: config))
        let order = LockedBox<[String]>([])
        _ = try await transport.runTurn(
            messages: [["role": "user", "content": "hi"]], includeTools: false,
            onResponse: { order.value = order.value + ["headers"] },
            onPartialContent: { _ in if !order.value.contains("text") { order.value = order.value + ["text"] } })
        #expect(order.value == ["headers", "text"])
    }
}

private struct NoopSearch: Tool {
    let name = "web_search"
    let description = "Search the web."
    @Generable struct Arguments: Sendable {
        @Guide(description: "The search query.")
        var query: String
    }
    func call(arguments: Arguments) async throws -> String { "nothing" }
}

/// A search that lets the test look while it runs.
private struct LookingSearch: Tool {
    let name = "web_search"
    let description = "Search the web."
    let look: @Sendable (String) async -> Void
    @Generable struct Arguments: Sendable {
        @Guide(description: "The search query.")
        var query: String
    }
    func call(arguments: Arguments) async throws -> String { await look("tool"); return "nothing" }
}

private final class OneLineSSEProtocol: URLProtocol {
    static let deltas = LockedBox<[String]>([#"{"content":"Hi"}"#])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let line = Self.deltas.value.map { #"data: {"choices":[{"delta":"# + $0 + "}]}\n\n" }.joined() + "data: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data(line.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
