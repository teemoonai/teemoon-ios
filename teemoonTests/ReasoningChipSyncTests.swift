//
//  ReasoningChipSyncTests.swift
//  teemoonTests
//
//  The where chip and the sheet's bar show `Row.value(stored:)`; the request sends `ReasoningLevel.usable`. They must
//  name the same level for the same pick (the maintainer 2026-11-19, "isn't synced").
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("Reasoning chip sync", .serialized)
@MainActor struct ReasoningChipSyncTests {

    /// OpenRouter with no saved list (or one that no longer lists the pick): the chip and bar read the default, the
    /// body carries the pick.
    @Test func openRouterShowsWhatItSends() throws {
        let provider = Provider(name: "p", endpoint: "https://openrouter.ai/api/v1/chat/completions",
                                model: "vendor/model", requiresAPIKey: true)
        let stored = "xhigh"
        let shown = try #require(ReasoningLevel.chipLevel(setup: provider, control: .openRouter, developerMode: true,
                                                          offered: [], stored: stored))
        let sent = ReasoningLevel.sent(.fast, chosen: ReasoningLevel.usable(stored, for: .openRouter))
        #expect(shown == sent, "chip/bar show \(shown), the request sends \(sent)")
    }

    final class Answers: GenerationTransport, @unchecked Sendable {
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            onPartialContent("an answer")
            return TurnOutput(content: "an answer")
        }
    }

    /// A plain send after a Think Harder: the chip reads its chat's Think Harder level while a turn runs, so the plain
    /// turn must not keep it. Per chat: a real turn in another chat neither reads nor clears this chat's level.
    @Test func aPlainSendDropsTheThinkHarderLevel() async throws {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: Answers(), priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        let session = ConfidentialSession(providers: store)
        func send(_ text: String, in thread: inout ChatThread?) async throws {
            vm.prompt = text
            vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                        providers: store, session: session, llm: llm)
            for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
            try #require(vm.generatingThreadID == nil, "a turn is still running")
        }
        var a: ChatThread?
        try await send("first", in: &a)
        let chatA = try #require(a)
        vm.noteThinkHarderLevel("high", in: chatA.id)   // left by an earlier Think Harder in A
        var b: ChatThread?
        try await send("in another chat", in: &b)
        let chatB = try #require(b)
        #expect(chatB.id != chatA.id, "precondition: a second chat")
        #expect(chatB.sortedMessages.last?.statusRaw == "complete", "control: B's turn ran")
        #expect(vm.thinkHarderLevel(in: chatB.id) == nil, "B's chip read A's level")
        #expect(vm.thinkHarderLevel(in: chatA.id) == "high", "B's plain turn cleared A's level")
        vm.prompt = "plain"
        vm.generate(currentThread: &a, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        #expect(vm.thinkHarderLevel(in: chatA.id) == nil, "the plain turn's chip would read the Think Harder's level")
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
    }
}
