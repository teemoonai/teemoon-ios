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

    /// A plain send after a Think Harder: the chip reads `thinkHarderLevel` while a turn runs, so the plain turn must
    /// not keep the Think Harder's level.
    @Test func aPlainSendDropsTheThinkHarderLevel() async throws {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: Answers(), priorMessages: prior, events: events)
        }
        let vm = ChatViewModel()
        vm.thinkHarderLevel = "high"   // left by an earlier Think Harder
        vm.prompt = "plain"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: ConfidentialSession(providers: store), llm: llm)
        #expect(vm.thinkHarderLevel == nil, "the plain turn's chip would read the Think Harder's level")
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
    }
}
