//
//  ReaskPlaceTests.swift
//  teemoonTests
//
//  protects: the send gate's rule that nothing leaves without a tap. A phone model's answer cut off when the app left
//  the foreground is asked again on return, and that re-ask is a send nobody tapped: it goes to the phone model that
//  was answering, or nowhere. The model is pinned at the cut-off, never read from the place active on return.
//  Before, the re-ask followed the active place: switch the chat to a cloud model while the phone answers, leave, come
//  back, and the question and the chat went to the cloud model without a tap.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite(.serialized)
@MainActor struct ReaskPlaceTests {
    private let gemma = LocalModelCatalog.all[0].id
    private let second = LocalModelCatalog.all[1].id

    /// Records every request by place. While `cut` is set, a phone turn waits for `leave` and then ends as the
    /// on-device transport does when iOS revokes the GPU: cancelled from below.
    final class Wire: GenerationTransport, @unchecked Sendable {
        let place: String
        let calls: LockedBox<[String]>
        let cut: LockedBox<Bool>
        let leave: LockedBox<Bool>
        init(place: String, calls: LockedBox<[String]>, cut: LockedBox<Bool>, leave: LockedBox<Bool>) {
            self.place = place
            self.calls = calls
            self.cut = cut
            self.leave = leave
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.withValue { $0.append(place) }
            if cut.value {
                while !leave.value { try await Task.sleep(for: .milliseconds(5)) }
                cut.value = false
                throw CancellationError()
            }
            onPartialContent("an answer")
            return TurnOutput(content: "an answer", finish: .stop, report: TurnReport(historyKept: 0))
        }
    }

    private struct Rig {
        let container: ModelContainer
        let store: ProviderStore
        let phone: Provider
        let phoneB: Provider
        let cloud: Provider
        let llm: ChatGeneration
        let calls: LockedBox<[String]>
        let cut: LockedBox<Bool>
        let leave: LockedBox<Bool>
        let vm: ChatViewModel
        let settings: AppSettings
        let session: ConfidentialSession
        @MainActor var context: ModelContext { container.mainContext }
    }

    private func window(_ name: String) -> ChatViewModel {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        vm.phoneModelArriving = { _ in false }
        return vm
    }

    private func rig(_ name: String) throws -> Rig {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let phone = Provider(name: "phone", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                             localModelID: gemma)
        let phoneB = Provider(name: "phoneB", endpoint: "http://127.0.0.1:11/v1", model: "m", requiresAPIKey: false,
                              localModelID: second)
        let cloud = Provider(name: "cloud", endpoint: "http://127.0.0.1:10/v1", model: "m", requiresAPIKey: false)
        _ = store.addProvider(phone)
        _ = store.addProvider(phoneB)
        _ = store.addProvider(cloud)
        store.currentProviderID = phone.id.uuidString
        let calls = LockedBox<[String]>([])
        let cut = LockedBox<Bool>(false)
        let leave = LockedBox<Bool>(false)
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: Wire(place: provider.name, calls: calls, cut: cut, leave: leave),
                                   priorMessages: prior, events: events)
        }
        let settingsSuite = "\(name).settings"
        UserDefaults(suiteName: settingsSuite)!.removePersistentDomain(forName: settingsSuite)
        return Rig(container: container, store: store, phone: phone, phoneB: phoneB, cloud: cloud, llm: llm,
                   calls: calls, cut: cut, leave: leave, vm: window(name),
                   settings: AppSettings(defaults: UserDefaults(suiteName: settingsSuite)!),
                   session: ConfidentialSession(providers: store))
    }

    private func settle(_ vm: ChatViewModel) async throws {
        try await Task.sleep(for: .milliseconds(20))
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil, "the turn is still running")
    }

    /// Asks the phone model, lets `whileAnswering` run with the request on the wire, then cuts the answer off as
    /// leaving the app does. Returns the chat with its question waiting for the return.
    private func cutOff(_ r: Rig, _ text: String, whileAnswering: () -> Void = {}) async throws -> ChatThread {
        r.cut.value = true
        var thread: ChatThread?
        r.vm.prompt = text
        r.vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                      session: r.session, llm: r.llm)
        for _ in 0..<250 where r.calls.value.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try #require(r.calls.value == ["phone"], "the question never reached the phone model")
        whileAnswering()
        r.leave.value = true
        try await settle(r.vm)
        let t = try #require(thread)
        try #require(r.llm.interruptedThreadID == t.id, "the cut-off was not remembered")
        return t
    }

    /// As ChatView when the scene becomes active: the view-model's answer, then the retry it would start.
    @discardableResult
    private func comeBack(_ r: Rig, to thread: ChatThread?, in vm: ChatViewModel? = nil) -> Bool {
        let vm = vm ?? r.vm
        let phoneModel = r.store.activeProvider?.localModelID
        guard let question = vm.interruptedUserMessage(in: thread, llm: r.llm, activeModelID: phoneModel)
        else { return false }
        var open = thread
        vm.retry(from: question, currentThread: &open, modelContext: r.context, settings: r.settings,
                 providers: r.store, session: r.session, llm: r.llm, reaskOn: phoneModel)
        return true
    }

    /// The reported fault: the chat was switched to a cloud model while the phone answered.
    @Test func aSwitchToACloudModelWhileAnsweringSendsNothingOnReturn() async throws {
        let r = try rig("reask-cloud")
        let t = try await cutOff(r, "PRIVATE-QUESTION") { r.store.currentProviderID = r.cloud.id.uuidString }
        #expect(r.llm.interruptedModelID == gemma, "the pin is the model that was answering, not the active place")
        comeBack(r, to: t)
        try await settle(r.vm)
        #expect(r.calls.value == ["phone"], "the question went out again without a tap: \(r.calls.value)")
        #expect(t.sortedMessages.filter { $0.role == .user }.map(\.content) == ["PRIVATE-QUESTION"])
        // Nothing is left armed for a later return.
        comeBack(r, to: t)
        try await settle(r.vm)
        #expect(r.calls.value == ["phone"])
        // The retry the user can tap is the ordinary one: it goes where they are now.
        let question = try #require(t.sortedMessages.last { $0.role == .user })
        #expect(ChatViewModel.ordinaryRetryAllowed(question, in: t), "the normal retry is not offered")
    }

    @Test func aSwitchToAnotherPhoneModelSendsNothingOnReturn() async throws {
        let r = try rig("reask-other-phone")
        let t = try await cutOff(r, "for the first model")
        r.store.currentProviderID = r.phoneB.id.uuidString
        comeBack(r, to: t)
        try await settle(r.vm)
        #expect(r.calls.value == ["phone"], "the question went to another model without a tap: \(r.calls.value)")
    }

    /// The feature itself: the same model still active is asked again, once.
    @Test func theSameModelIsAskedAgainOnce() async throws {
        let r = try rig("reask-same")
        let t = try await cutOff(r, "write an essay")
        #expect(comeBack(r, to: t))
        try await settle(r.vm)
        #expect(r.calls.value == ["phone", "phone"])
        #expect(t.sortedMessages.last?.content == "an answer")
        #expect(!comeBack(r, to: t), "asked a second time")
    }

    @Test func aModelDeletedMeanwhileSendsNothingOnReturn() async throws {
        let r = try rig("reask-deleted")
        let t = try await cutOff(r, "for a model that goes")
        r.vm.phoneModelInstalled = { _ in false }
        comeBack(r, to: t)
        try await settle(r.vm)
        #expect(r.calls.value == ["phone"])
        // Its place removed too: the app falls to whatever is left, and still asks nothing.
        let r2 = try rig("reask-removed")
        let t2 = try await cutOff(r2, "for a place that goes")
        r2.store.removeProvider(r2.phone)
        comeBack(r2, to: t2)
        try await settle(r2.vm)
        #expect(r2.calls.value == ["phone"], "asked of \(r2.calls.value.last ?? "") after its model's place was removed")
    }

    /// Two windows share the engine and the places. A window showing another chat asks nothing and leaves the
    /// re-ask for the chat's own window; two windows on the same chat ask once between them.
    @Test func aSecondWindowNeverAsksTwiceOrElsewhere() async throws {
        let r = try rig("reask-windows")
        let other = window("reask-windows-2")
        let t = try await cutOff(r, "asked in the first window")
        let elsewhere = ChatThread()
        r.context.insert(elsewhere)
        r.context.insert(Message(role: .user, content: "another chat", thread: elsewhere))
        #expect(!comeBack(r, to: elsewhere, in: other), "a window on another chat asked")
        #expect(r.llm.interruptedThreadID == t.id, "another chat's window used up the re-ask")
        #expect(comeBack(r, to: t, in: other))
        #expect(!comeBack(r, to: t), "both windows asked")
        try await settle(other)
        try await settle(r.vm)
        #expect(r.calls.value == ["phone", "phone"])
    }

    /// A second window on the chat, after the place moved to a cloud model in the first: nothing from either.
    @Test func aSecondWindowAfterASwitchSendsNothing() async throws {
        let r = try rig("reask-windows-switch")
        let other = window("reask-windows-switch-2")
        let t = try await cutOff(r, "PRIVATE-QUESTION")
        r.store.currentProviderID = r.cloud.id.uuidString
        #expect(!comeBack(r, to: t, in: other))
        #expect(!comeBack(r, to: t))
        try await settle(other)
        try await settle(r.vm)
        #expect(r.calls.value == ["phone"])
    }

    /// The retry waits for the stopped turn before it asks. A place that moves in that wait gets nothing.
    @Test func aPlaceThatMovesBeforeTheReaskStartsGetsNothing() async throws {
        let r = try rig("reask-moves")
        let t = try await cutOff(r, "PRIVATE-QUESTION")
        #expect(comeBack(r, to: t))
        r.store.currentProviderID = r.cloud.id.uuidString   // before the retry's task has run
        try await settle(r.vm)
        #expect(r.calls.value == ["phone"], "the re-ask followed the place: \(r.calls.value)")
        #expect(t.sortedMessages.filter { $0.role == .user }.map(\.content) == ["PRIVATE-QUESTION"])
        #expect(r.llm.waitingForVerification == false)
    }

    /// A user stop is not a cut-off, and a cloud turn cancelled from below is not asked again by itself.
    @Test func onlyAPhoneTurnIsPinned() async throws {
        let r = try rig("reask-cloud-turn")
        r.store.currentProviderID = r.cloud.id.uuidString
        r.cut.value = true
        var thread: ChatThread?
        r.vm.prompt = "asked of the cloud"
        r.vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                      session: r.session, llm: r.llm)
        for _ in 0..<250 where r.calls.value.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        r.leave.value = true
        try await settle(r.vm)
        #expect(!comeBack(r, to: thread))
        try await settle(r.vm)
        #expect(r.calls.value == ["cloud"])
    }
}
