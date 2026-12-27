//
//  HeldSendTests.swift
//  teemoonTests
//
//   4a with the held send (round 3): sending while gemma downloads holds the message in the chat ("sends when gemma
//  is ready · 37%") and it goes by itself when the file lands ("gemma is ready — sending"). The hold is persisted, so a
//  relaunch mid-download keeps it: the message is an ordinary saved user Message, and HeldSendStore (UserDefaults)
//  remembers which messages wait for which model. Release goes through the ordinary retry, so the gate applies then.
//  Formal-model check pending (formal/TeemoonTrust.tla + MAPPING): asked for separately.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite(.serialized)
@MainActor struct HeldSendTests {
    private let gemma = LocalModelCatalog.all[0].id

    final class Answering: GenerationTransport, @unchecked Sendable {
        let calls = LockedBox<Int>(0)
        let lastUser = LockedBox<String?>(nil)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.value += 1
            lastUser.value = WireQuestion.text(messages.last(where: { $0["role"] as? String == "user" })?["content"] as? String)
            onPartialContent("an answer")
            return TurnOutput(content: "an answer")
        }
    }

    private func freshDefaults(_ name: String = "held-send-tests") -> UserDefaults {
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func container() throws -> ModelContainer {
        try TestStore.inMemory()
    }

    // MARK: The gate

    @Test func aDownloadingPhoneModelHoldsInsteadOfRefusing() {
        let vm = ChatViewModel.offline()
        vm.prompt = "hello"
        #expect(vm.prepareSend(hasProvider: true, hasKey: true, isDownloading: true, trust: .allow,
                               canHold: true) == .holdUntilDownloaded)
        #expect(vm.prepareSend(hasProvider: true, hasKey: true, isDownloading: true, trust: .allow) == .blockedDownloading,
                "a home pull or a stopped download still refuses as before")
        #expect(vm.prepareSend(hasProvider: true, hasKey: true, isDownloading: false, trust: .allow, canHold: true) == .ready)
    }

    /// Only a phone download that is running holds: a stopped one would hold forever.
    @Test func onlyARunningPhoneDownloadCanHold() {
        // Bound first: #expect mis-expands a leading-dot `.init(...)` argument.
        let running = ChatViewModel.Arrival(name: "gemma 4 e2b", fraction: 0.37, kind: .phone)
        let stopped = ChatViewModel.Arrival(name: "gemma 4 e2b", fraction: nil, kind: .phone)
        let home = ChatViewModel.Arrival(name: "qwen", fraction: 0.5, kind: .home)
        #expect(HeldSendStore.canHold(running, offered: true))
        #expect(!HeldSendStore.canHold(running), "protects: A, no new message is held while the redesign is off")
        #expect(!HeldSendStore.canHold(stopped, offered: true))
        #expect(!HeldSendStore.canHold(home, offered: true))
        #expect(!HeldSendStore.canHold(nil, offered: true))
    }

    // MARK: Holding

    @Test func holdingSavesTheQuestionAndClearsTheComposer() throws {
        let c = try container()
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: freshDefaults())
        vm.prompt = "what's the tallest tree?"
        var thread: ChatThread?
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        let t = try #require(thread)
        #expect(vm.prompt.isEmpty)
        #expect(t.sortedMessages.map(\.role) == [.user], "the question sits in the chat; no reply row until it sends")
        #expect(t.sortedMessages.first?.content == "what's the tallest tree?")
        #expect(vm.heldLine(in: t.id, fraction: 0.37) == "sends when gemma is ready · 37%")
        #expect(vm.heldLine(in: t.id, fraction: nil) == "sends when gemma is ready")
        #expect(vm.heldLine(in: UUID(), fraction: 0.37) == nil)
    }

    @Test func aSecondSendWhileDownloadingJoinsTheHold() throws {
        let c = try container()
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: freshDefaults())
        var thread: ChatThread?
        vm.prompt = "first"
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        vm.prompt = "second"
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        let t = try #require(thread)
        let held = try #require(vm.heldSends.held(in: t.id))
        #expect(held.messageIDs.count == 2)
    }

    // MARK: Release

    @Test func nothingIsReleasedUntilTheFileLands() throws {
        let c = try container()
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: freshDefaults())
        vm.prompt = "hi"
        var thread: ChatThread?
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        #expect(vm.takeHeldRelease(activeModelID: gemma, installed: { _ in false }, in: c.mainContext) == nil)
        #expect(vm.takeHeldRelease(activeModelID: "another", installed: { _ in true }, in: c.mainContext) == nil,
                "the user moved to something else: the hold waits for gemma")
        #expect(vm.heldSends.held(in: try #require(thread).id) != nil)
    }

    @Test func whenTheFileLandsTheLastHeldQuestionIsReleasedOnce() throws {
        let c = try container()
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: freshDefaults())
        var thread: ChatThread?
        vm.prompt = "first"
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        vm.prompt = "second"
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        let t = try #require(thread)
        let released = try #require(vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: c.mainContext))
        #expect(released.question.content == "second", "one turn answers both; the first is context")
        // "sending" starts with the turn (retry), not here: prepareSend may still stop it (HeldSendReleaseAuditTests).
        #expect(vm.heldLine(in: t.id, fraction: nil) == nil)
        #expect(vm.heldSends.held(in: t.id) == nil)
        #expect(vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: c.mainContext) == nil, "once")
    }

    /// The whole path: hold, the file lands, the release goes out through the ordinary retry and is answered.
    @Test func theReleasedQuestionIsAnswered() async throws {
        let c = try container()
        let store = ProviderStore(inMemory: true)
        // The release is pinned to the held model: the active provider is that phone model.
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                                localModelID: gemma)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let transport = Answering()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: freshDefaults())
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.prompt = "held question"
        var thread: ChatThread?
        vm.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        #expect(transport.calls.value == 0, "nothing goes out while held")
        let released = try #require(vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: c.mainContext))
        vm.retry(from: released.question, currentThread: &thread, modelContext: c.mainContext, settings: AppSettings(),
                 providers: store, session: ConfidentialSession(providers: store), llm: llm, release: released)
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(transport.calls.value == 1)
        #expect(transport.lastUser.value == "held question")
        #expect(try #require(thread).sortedMessages.map(\.role) == [.user, .assistant])
    }

    // MARK: Relaunch

    /// The app is killed mid-download: the question is in the store and the hold in UserDefaults; a new process's
    /// view model sees the hold and releases it when the file lands.
    @Test func theHoldSurvivesARelaunch() throws {
        let c = try container()
        let defaults = freshDefaults("held-send-relaunch")
        let before = ChatViewModel.offline()
        before.heldSends = HeldSendStore(testDefaults: defaults)
        before.prompt = "asked before the relaunch"
        var thread: ChatThread?
        before.hold(currentThread: &thread, modelContext: c.mainContext, modelID: gemma)
        let t = try #require(thread)

        let after = ChatViewModel.offline()
        after.heldSends = HeldSendStore(testDefaults: defaults)
        #expect(after.heldLine(in: t.id, fraction: 0.5) == "sends when gemma is ready · 50%")
        let released = try #require(after.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: c.mainContext))
        #expect(released.question.content == "asked before the relaunch")
    }

    /// A held message whose chat was deleted is dropped, not sent into nowhere.
    @Test func aHoldWhoseMessageIsGoneIsDropped() throws {
        let c = try container()
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: freshDefaults())
        vm.heldSends.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        #expect(vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: c.mainContext) == nil)
        #expect(vm.heldSends.all.isEmpty)
    }

    /// A turn on the held model answers its hold; a hold for another model in the same chat still waits (the
    /// maintainer's call, 2026-12-18: a send elsewhere never ends a hold "as answered").
    @Test func aSendOnTheHeldModelEndsOnlyItsHold() {
        let store = HeldSendStore(testDefaults: freshDefaults())
        let thread = UUID()
        store.hold(messageID: UUID(), threadID: thread, modelID: gemma)
        store.hold(messageID: UUID(), threadID: thread, modelID: "another-model")
        store.clear(threadID: thread, modelID: gemma)
        #expect(store.held(in: thread, modelID: gemma) == nil)
        #expect(store.held(in: thread, modelID: "another-model") != nil)
    }

    @Test func theCopy() {
        #expect(HeldSendStore.Copy.waiting(name: "gemma", fraction: 0.37) == "sends when gemma is ready · 37%")
        #expect(HeldSendStore.Copy.sending(name: "gemma") == "gemma is ready — sending")
        #expect(HeldSendStore.shortName(of: LocalModelCatalog.all[0]) == "gemma")
    }
}
