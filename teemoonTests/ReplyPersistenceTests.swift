//
//  ReplyPersistenceTests.swift
//  teemoonTests
//
//  reply-machine.json G3/G4/G5 through ChatViewModel: a reply row is written (statusRaw=interrupted) before the
//  request goes out and rewritten once with how the turn ended. Stopped, cut-short, failed and undecryptable turns
//  never read as complete replies, and the next request never carries an empty reply row.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("A reply row says how its turn ended", .serialized)
@MainActor struct ReplyPersistenceTests {

    final class Scripted: GenerationTransport, @unchecked Sendable {
        let script: @Sendable (@escaping @Sendable (String) -> Void) async throws -> TurnOutput
        let seen = LockedBox<[[[String: Any]]]>([])
        init(_ script: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> TurnOutput) {
            self.script = script
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            seen.value = seen.value + [messages]
            return try await script(onPartialContent)
        }
    }

    struct Run {
        let vm: ChatViewModel
        let llm: ChatGeneration
        let container: ModelContainer
        var thread: ChatThread?
        let store: ProviderStore
        let session: ConfidentialSession
        var replies: [Message] { thread?.sortedMessages.filter { $0.role == .assistant } ?? [] }
    }

    private func start(_ transport: any GenerationTransport, endpoint: String = "http://127.0.0.1:9/v1",
                       prompt: String = "question", grounds: Bool = false, stored: URL? = nil,
                       onEvents: @escaping @Sendable (StreamCallbacks) -> Void = { _ in }) throws -> Run {
        let container = try TestStore.keep(ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                                          configurations: stored.map { ModelConfiguration(url: $0) }
                                                              ?? ModelConfiguration(isStoredInMemoryOnly: true)))
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: endpoint, model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            onEvents(events)
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events, groundsItsOwnAnswers: grounds)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = prompt
        var thread: ChatThread?
        let session = ConfidentialSession(providers: store)
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        return Run(vm: vm, llm: llm, container: container, thread: thread, store: store, session: session)
    }

    private func settle(_ run: Run) async throws {
        for _ in 0..<250 where run.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(run.vm.generatingThreadID == nil, "the turn is still running; reading its rows now would race it")
    }

    /// G3: the row exists, reading interrupted, while the answer streams; a kill now leaves it for launch recovery.
    @Test func theReplyRowIsWrittenBeforeTheRequestAndReadsInterruptedWhileLive() async throws {
        let transport = Scripted { partial in
            partial("Half an ans")
            try await Task.sleep(for: .seconds(30))
            return TurnOutput(content: "Half an ans")
        }
        let run = try start(transport)
        for _ in 0..<250 where run.llm.output != "Half an ans" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(run.replies.map(\.statusRaw) == ["interrupted"], "no reply row while the turn was live")
        #expect(run.replies.first?.content == "")
        run.llm.stop()
        try await settle(run)
    }

    /// G3: a stop keeps what was shown, as stopped.
    @Test func aStoppedPartialIsSavedAsStopped() async throws {
        let transport = Scripted { partial in
            partial("Partial")
            try await Task.sleep(for: .seconds(30))
            return TurnOutput(content: "Partial")
        }
        let run = try start(transport)
        for _ in 0..<250 where run.llm.output != "Partial" { try await Task.sleep(for: .milliseconds(20)) }
        run.llm.stop()
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["stopped"])
        #expect(run.replies.map(\.content) == ["Partial"])
    }

    /// Text reaches the chat through a publish gate on the turn's link, as from HTTPTransport: "Hel" is shown,
    /// "lo" arrived inside the current frame and is still pending when the stop comes.
    final class Gated: GenerationTransport, @unchecked Sendable {
        let link = LockedBox<StreamGateLink?>(nil)
        let holding = LockedBox(false)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            let timer = StreamPublishGateTests.ManualTimer()
            let link = self.link.value
            let gate = StreamPublishGate(schedule: timer.schedule, link: link, publish: onPartialContent)
            link?.attach(gate)
            defer {
                gate.cancel()
                link?.detach(gate)
            }
            gate.append("Hel")
            timer.fireAll()
            gate.append("lo")
            holding.value = true
            try await Task.sleep(for: .seconds(30))
            return TurnOutput(content: "Hello")
        }
    }

    /// G3 with the publish gate: a stop keeps the text that arrived but was not shown yet, exactly once.
    @Test func aStopKeepsTextPendingInThePublishGateExactlyOnce() async throws {
        let transport = Gated()
        let run = try start(transport, onEvents: { transport.link.value = $0.gateLink })
        for _ in 0..<250 where !(transport.holding.value && run.llm.output == "Hel") {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(transport.link.value != nil, "the turn handed its link to the language model")
        try #require(run.llm.output == "Hel", "only the published frame shows before the stop")
        run.llm.stop()
        #expect(run.llm.output == "Hello")
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["stopped"])
        #expect(run.replies.map(\.content) == ["Hello"])
    }

    /// protects: a Brave reply stopped while a tail is held back keeps it, on screen and saved, unless it is a block.
    @Test(arguments: [("<", "<"), ("<usage>", "<usage>"), (#"<usage>{"X-Request-To"#, ""),
                      (#"<citation>{"start_index": 5, "url": "https://a.example/x"}</cita"#, "")])
    func aReplyStoppedOnAHeldTailKeepsItUnlessItIsABlock(tail: String, kept: String) async throws {
        let held = LockedBox(false)
        let transport = Scripted { partial in
            partial("The tag is:")
            partial("The tag is:" + tail)
            held.value = true
            try await Task.sleep(for: .seconds(30))
            return TurnOutput(content: "The tag is:" + tail)
        }
        let run = try start(transport, grounds: true)
        for _ in 0..<250 where !(held.value && run.llm.output == "The tag is:") { try await Task.sleep(for: .milliseconds(20)) }
        try #require(held.value && run.llm.output == "The tag is:", "the tail is held back while it streams")
        run.llm.stop()
        #expect(run.llm.output == "The tag is:" + kept)
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["stopped"])
        #expect(run.replies.map(\.content) == ["The tag is:" + kept])
    }

    @Test func aCompleteReplyReadsComplete() async throws {
        let run = try start(Scripted { partial in partial("Done."); return TurnOutput(content: "Done.", finish: .stop) })
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["complete"])
        #expect(run.replies.map(\.content) == ["Done."])
    }

    /// G4: finish_reason length keeps the text, marked cut short.
    @Test func aLengthFinishIsCutShort() async throws {
        let run = try start(Scripted { partial in
            partial("An essay that"); return TurnOutput(content: "An essay that", finish: .length)
        })
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["cutOff"])
        #expect(run.replies.map(\.content) == ["An essay that"])
    }

    /// G4: a stream that closed with neither [DONE] nor a finish_reason is cut short.
    @Test func anEndWithoutDoneIsCutShort() async throws {
        let run = try start(Scripted { partial in
            partial("The answer is"); return TurnOutput(content: "The answer is", finish: .endedWithoutDone)
        })
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["cutOff"])
    }

    static let brokenConnections: [any Error] = [
        URLError(.timedOut), URLError(.networkConnectionLost), URLError(.notConnectedToInternet), URLError(.secureConnectionFailed),
        URLError(.cannotConnectToHost), POSIXError(.ECONNRESET), POSIXError(.ENOTCONN), POSIXError(.ETIMEDOUT),
    ]

    /// protects: a reply that starts and then goes silent, or whose connection breaks (Wi-Fi lost, a reset, TLS closed), keeps its
    /// text and ends as one cut short, with its retry (2026-12-27: the text was replaced by an error card). One that never showed a
    /// word still fails.
    @Test(arguments: brokenConnections.indices)
    func aReplyWhoseConnectionBreaksKeepsItsText(kind: Int) async throws {
        let run = try start(Scripted { partial in partial("The answer is"); throw Self.brokenConnections[kind] })
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["cutOff"])
        #expect(run.replies.map(\.content) == ["The answer is"])
        #expect(run.llm.lastError == nil)

        let mute = try start(Scripted { _ in throw Self.brokenConnections[kind] })
        try await settle(mute)
        #expect(mute.replies.map(\.statusRaw) == ["failed"])
        #expect(mute.llm.lastError != nil)
    }

    /// protects: only a broken connection ends a reply as cut short with no card.
    @Test func whatKeepsNoText() {
        for error in Self.brokenConnections {
            #expect(ChatGeneration.keepsShownText(after: error, shown: "The answer is"), "\(error)")
            #expect(!ChatGeneration.keepsShownText(after: error, shown: ""), "\(error)")
        }
        for error in [URLError(.cancelled), CancellationError(), E2EEError.decryptionFailed] as [any Error] {
            #expect(!ChatGeneration.keepsShownText(after: error, shown: "The answer is"), "\(error)")
        }
    }

    private struct Failures: Decodable {
        struct Case: Decodable { let name, error: String, text, thinkHarder: Bool, saved: String, shown, card: Bool }
        struct Part: Decodable { let cases: [Case] }
        let failureAfterText: Part
    }

    private struct OtherFailure: Error {}

    private static func failure(_ kind: String) throws -> any Error {
        func llm(_ status: Int?, _ cause: (any Error)?) -> LLMError {
            LLMError(source: .provider(name: "p"), userMessage: "it failed", httpStatus: status, url: nil, requestHeaders: nil,
                     requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: cause)
        }
        switch kind {
        case "http": return llm(500, nil)
        case "streamError": return llm(529, nil)
        case "undecryptable": return llm(nil, E2EEError.decryptionFailed)
        case "other": return OtherFailure()
        default: throw CocoaError(.featureUnsupported)
        }
    }

    /// protects: a turn that fails after words were shown has them on disk, with the card (2026-12-27: they were cleared and the row saved
    /// as failed, so they were gone at the next start). The store is opened a second time and read there.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func aTurnThatFailsAfterWordsKeepsThemAcrossARelaunch() async throws {
        let cases = try JSONDecoder().decode(Failures.self, from: TestFixture.conformance("turnends.json")).failureAfterText.cases
        #expect(cases.count >= 6)
        for c in cases {
            let error = try Self.failure(c.error), fails = LockedBox(!c.thinkHarder)
            let dir = FileManager.default.temporaryDirectory.appending(component: "failedturn-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appending(component: "chats.store")
            var run = try start(Scripted { partial in
                guard fails.value else { partial("The old reply."); return TurnOutput(content: "The old reply.", finish: .stop) }
                if c.text { partial("The answer is") }
                throw error
            }, stored: url)
            Self.keep.append(run.container)
            try await settle(run)
            if c.thinkHarder {
                fails.value = true
                let question = try #require(run.thread?.sortedMessages.first { $0.role == .user })
                run.vm.retry(from: question, currentThread: &run.thread, modelContext: run.container.mainContext, settings: AppSettings(),
                             providers: run.store, session: run.session, llm: run.llm, effort: .thinkHarder)
                try await settle(run)
            }
            let id = try #require(run.thread).id
            #expect((run.vm.lastError(in: id) != nil) == c.card, "\(c.name): the card")
            #expect(run.session.verifiedResponseCount == 0, "\(c.name): a failed turn's text counts as verified")

            let again = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self, configurations: ModelConfiguration(url: url))
            Self.keep.append(again)
            let rows = try ModelContext(again).fetch(FetchDescriptor<Message>()).filter { $0.role == .assistant }
            #expect(rows.map(\.statusRaw) == [c.saved == "oldReply" ? "complete" : c.saved], "\(c.name)")
            #expect(rows.map(\.content) == [c.saved == "oldReply" ? "The old reply." : c.shown ? "The answer is" : ""], "\(c.name)")
        }
    }
    /// A container that goes while its store is still read traps: kept for the process.
    private static var keep: [ModelContainer] = []

    /// G5: an undecryptable sealed reply keeps no text and says so.
    @Test func aDecryptFailureKeepsNoText() async throws {
        let run = try start(Scripted { partial in
            partial("Sealed start")
            throw LLMError(source: .provider(name: "p"), userMessage: "couldn't decrypt", httpStatus: nil, url: nil,
                           requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil, responseBody: nil,
                           underlyingError: E2EEError.decryptionFailed)
        })
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["decryptFailed"])
        #expect(run.replies.map(\.content) == [""])
    }

    /// G3: an invalid server address was saved as the reply's text.
    @Test func aConfigErrorIsAFailedTurnNotAReply() async throws {
        // Schemeless: no base URL (ProviderTests.openAIBaseURL_schemelessFails). URL(string:) accepts spaces now.
        let run = try start(Scripted { _ in TurnOutput(content: "unused") }, endpoint: "192.168.1.1:8080/v1")
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["failed"])
        #expect(run.replies.map(\.content) == [""], "the error string was saved as the reply")
    }

    /// G3: an empty answer is a failed turn, kept as a row (with retry), never a blank reply.
    @Test func anEmptyAnswerIsAFailedRow() async throws {
        let run = try start(Scripted { _ in TurnOutput(content: "", finish: .stop) })
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["failed"])
    }

    /// The next request never carries an empty reply row (a failed turn's, or the live one).
    @Test func theNextRequestSkipsEmptyReplyRows() async throws {
        let answers = LockedBox(0)
        let transport = Scripted { partial in
            answers.value += 1
            if answers.value == 1 { return TurnOutput(content: "", finish: .stop) }
            partial("Second"); return TurnOutput(content: "Second", finish: .stop)
        }
        var run = try start(transport)
        try await settle(run)
        run.vm.prompt = "again"
        run.vm.generate(currentThread: &run.thread, modelContext: run.container.mainContext, settings: AppSettings(),
                        providers: run.store, session: run.session, llm: run.llm)
        try await settle(run)
        let second = try #require(transport.seen.value.last)
        let emptyAssistant = second.filter {
            $0["role"] as? String == "assistant" && (($0["content"] as? String) ?? "x").isEmpty
        }
        #expect(emptyAssistant.isEmpty, "an empty reply row went out as history")
        #expect(second.last?["role"] as? String == "user")
    }
}
