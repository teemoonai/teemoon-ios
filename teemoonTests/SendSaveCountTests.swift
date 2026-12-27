//
//  SendSaveCountTests.swift
//  teemoonTests
//
//  2026-12-07 (send glide): the tap ran 2–3 synchronous ModelContext saves on the main thread inside the glide's
//  first frames (new thread, the question, the reply row), each a full SQLite transaction. One save carries all three.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("A send writes the store once on the tap", .serialized)
@MainActor struct SendSaveCountTests {

    final class Parked: GenerationTransport, @unchecked Sendable {
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            try await Task.sleep(for: .seconds(30))
            return TurnOutput(content: "")
        }
    }

    final class Quick: GenerationTransport, @unchecked Sendable {
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            TurnOutput(content: "an answer")
        }
    }

    private func saves(in context: ModelContext, during body: () -> Void) -> Int {
        var n = 0
        let token = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) { _ in
            MainActor.assumeIsolated { n += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        body()
        return n
    }

    @Test func aFirstAndAFollowUpSendEachSaveOnceOnTheTap() async throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        nonisolated(unsafe) var transport: GenerationTransport = Quick()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        let session = ConfidentialSession(providers: store)
        let settings = AppSettings()
        var thread: ChatThread?

        vm.prompt = "first"
        let first = saves(in: context) {
            vm.generate(currentThread: &thread, modelContext: context, settings: settings,
                        providers: store, session: session, llm: llm)
        }
        #expect(first == 1, "a first send saved \(first) times on the tap")
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)

        transport = Parked()
        vm.prompt = "second"
        let second = saves(in: context) {
            vm.generate(currentThread: &thread, modelContext: context, settings: settings,
                        providers: store, session: session, llm: llm)
        }
        #expect(second == 1, "a follow-up send saved \(second) times on the tap")
        let rows = thread?.sortedMessages.map { "\($0.role.rawValue):\($0.content)" } ?? []
        #expect(rows == ["user:first", "assistant:an answer", "user:second", "assistant:"], "\(rows)")
        #expect(!context.hasChanges, "the tap left unsaved rows")
        // The turn starts on its own task. A stop before it runs stops nothing, and the parked turn then ends 30 s
        // later, after this test's store is gone: that took the test process down once the suite outlasted it.
        for _ in 0..<250 where !llm.running { try await Task.sleep(for: .milliseconds(20)) }
        try #require(llm.running, "the follow-up turn never started")
        llm.stop()
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil, "the parked turn outlived its test")
    }
}
