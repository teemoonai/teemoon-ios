//
//  HeldSendReleaseAuditTests.swift
//  teemoonTests
//
//   held send, the formal audit of 2026-12-18 (formal/TeemoonTrust.tla, monitor "hs"; formal/MAPPING.md "Held send").
//  Each test is a sequence the model found against the play/65 code; the fix (fix/65-held-send) matches
//  Variant = "heldFixed", and the known/hs_*.cfg witnesses still fail under Variant = "none":
//    known/hs_offPhoneInTheHop.cfg           -> aSwitchRightAfterTheReleaseNeverCarriesTheHeldQuestionElsewhere
//    known/hs_retryThenReleaseAsksTwice.cfg  -> theUsersOwnRetryOfAHeldQuestionEndsItsHold
//    known/hs_stoppedDownloadSendsLater.cfg  -> aStoppedDownloadEndsItsHolds (+ LocalModelDownloaderTests' stop hook)
//    two chats holding (not modelled)        -> aSecondChatsReleaseWaitsForTheFirstToEnd
//    LOW                                     -> theSendingLineStartsWithTheTurn, deletingAHeldQuestionDropsItsHoldAtOnce
//  The security review of an earlier commit (Variant = "heldViewOnly", known/hs_stopNobodyHeard.cfg must fail; heldFixed passes):
//    N1 a stop no mounted ChatView hears     -> aStopNoScreenHearsStillEndsItsHolds (m_heldStopUnheard)
//       a kill, a failure saved before it    -> theLaunchDropsAHoldWaitingForNothing (m_heldNoSweep)
//    N2 a lingering release                  -> aReleaseNotTakenUpNeverSwallowsALaterRetry
//    N3 holdAgain after delete-weights       -> aReleaseTakenBeforeTheWeightsWentNeverHoldsAgain,
//                                               aStopDuringTheReleasesHopSendsNothing (m_heldHoldAgainStopped)
//  Written without Xcode: not compiled or run here.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite(.serialized)
@MainActor struct HeldSendReleaseAuditTests {
    private let gemma = LocalModelCatalog.all[0].id

    final class Answering: GenerationTransport, @unchecked Sendable {
        let calls = LockedBox<Int>(0)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.value += 1
            onPartialContent("an answer")
            return TurnOutput(content: "an answer")
        }
    }

    private struct Rig {
        let container: ModelContainer
        let store: ProviderStore
        let phone: Provider
        let cloud: Provider
        let llm: ChatGeneration
        let transport: Answering
        /// The name of the provider each request was built for, in order.
        let askedOf: LockedBox<[String]>
        let vm: ChatViewModel
    }

    private func rig(_ name: String) throws -> Rig {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let phone = Provider(name: "phone", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                             localModelID: gemma)
        let cloud = Provider(name: "cloud", endpoint: "http://127.0.0.1:10/v1", model: "m", requiresAPIKey: false)
        _ = store.addProvider(phone)
        _ = store.addProvider(cloud)
        store.currentProviderID = phone.id.uuidString
        let transport = Answering()
        let askedOf = LockedBox<[String]>([])
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            askedOf.withValue { $0.append(provider.name) }
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        return Rig(container: container, store: store, phone: phone, cloud: cloud, llm: llm, transport: transport,
                   askedOf: askedOf, vm: vm)
    }

    private func settle(_ vm: ChatViewModel) async throws {
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func installed(_ id: String) -> Bool { true }

    /// The release checks that the phone model is active; the turn reads its provider a main-actor hop later (and up
    /// to a second later when another reply had to stop first). A switch in between must not send the held question
    /// to the new place by itself: it stays held, or nothing goes.
    @Test func aSwitchRightAfterTheReleaseNeverCarriesTheHeldQuestionElsewhere() async throws {
        let r = try rig("held-audit-hop")
        let context = r.container.mainContext
        r.vm.prompt = "held for the phone"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: r.store.activeProvider?.localModelID,
                                                         installed: installed, in: context))
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm, release: released)
        // The user picks another place before the turn's Task has run.
        r.store.currentProviderID = r.cloud.id.uuidString
        try await settle(r.vm)
        #expect(!r.askedOf.value.contains("cloud"), "a held question went to a place it was not held for, with no tap")
        let t = try #require(thread)
        #expect(r.vm.heldSends.held(in: t.id)?.messageIDs == [released.question.id], "nothing went: it is held again")
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == "sends when gemma is ready")
        #expect(t.sortedMessages.map(\.role) == [.user], "no reply row for a turn that never left")
    }

    /// The user retries the held question themselves (the error card's retry, think harder). That turn answers it:
    /// the hold must end, or the same question goes out again by itself when gemma lands and replaces the answer the
    /// user already has. F3 (the maintainer's call, 2026-12-18): with the cloud active it still goes to gemma.
    @Test func theUsersOwnRetryOfAHeldQuestionEndsItsHold() async throws {
        let r = try rig("held-audit-retry")
        let context = r.container.mainContext
        r.vm.prompt = "held, then retried by hand"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.last)
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm)
        try await settle(r.vm)
        #expect(r.askedOf.value == ["phone"], "a phone-only question's retry goes to its phone model")
        #expect(r.vm.heldLine(in: t.id, fraction: 0.5) == nil, "answered: the chat must not still say it sends later")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context) == nil,
                "the question was asked once already; a release now asks it a second time")
    }

    /// Two chats each hold a question. One engine answers one turn at a time, and a retry stops the live one
    /// (ChatViewModel.retry: `if llm.running { llm.stop() }`), so the second release must wait for the first turn to
    /// end; today it is handed out at once and the first chat's question ends "stopped" with its hold already gone.
    @Test func aSecondChatsReleaseWaitsForTheFirstToEnd() async throws {
        let r = try rig("held-audit-two-chats")
        let context = r.container.mainContext
        var first: ChatThread?
        r.vm.prompt = "asked in the first chat"
        r.vm.hold(currentThread: &first, modelContext: context, modelID: gemma)
        var second: ChatThread?
        r.vm.prompt = "asked in the second chat"
        r.vm.hold(currentThread: &second, modelContext: context, modelID: gemma)
        #expect(r.vm.heldSends.all.count == 2)

        let one = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context))
        var open = one.question.thread
        r.vm.retry(from: one.question, currentThread: &open, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm, release: one)
        #expect(r.vm.generatingThreadID != nil)
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context) == nil,
                "the first release's turn is live: the other chat's question stays held until it ends")
        try await settle(r.vm)
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context) != nil,
                "and it is released once the first turn has ended")
    }

    /// The release runs while another chat is open: that chat stays open (no jump to the released one).
    @Test func aReleaseDoesNotMoveTheOpenChat() async throws {
        let r = try rig("held-audit-no-jump")
        let context = r.container.mainContext
        var held: ChatThread?
        r.vm.prompt = "held elsewhere"
        r.vm.hold(currentThread: &held, modelContext: context, modelID: gemma)
        let elsewhere = ChatThread()
        context.insert(elsewhere)
        var open: ChatThread? = elsewhere
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context))
        r.vm.retry(from: released.question, currentThread: &open, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm, release: released)
        #expect(open?.id == elsewhere.id)
        try await settle(r.vm)
        #expect(r.transport.calls.value == 1)
    }

    /// The maintainer's call (2026-12-18): a cancelled, failed or deleted download ends its holds, also if it is started again.
    /// The question stays in the chat, unsent, with the ordinary retry; a hold for another model is untouched.
    @Test func aStoppedDownloadEndsItsHolds() async throws {
        let r = try rig("held-audit-stopped")
        let context = r.container.mainContext
        r.vm.prompt = "held, then the download stopped"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.last)
        let other = UUID()
        r.vm.heldSends.hold(messageID: UUID(), threadID: other, modelID: "another-model")
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == nil, "held: no retry while it waits")

        r.vm.heldStops.stopped(modelID: gemma)   // LocalModelDownloader.onStopped, wired at the app entry
        #expect(r.vm.heldLine(in: t.id, fraction: 0.5) == nil, "no line promising a send that will not come")
        #expect(r.vm.heldSends.held(in: other) != nil)
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == question.id, "it shows unsent, with the ordinary retry")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context) == nil,
                "the download restarted and landed: the stopped hold does not come back")
        #expect(r.transport.calls.value == 0)
    }

    /// LOW: the "sending" line belongs to a turn that started; takeHeldRelease alone (prepareSend may still stop the
    /// retry) does not show it.
    @Test func theSendingLineStartsWithTheTurn() async throws {
        let r = try rig("held-audit-line")
        let context = r.container.mainContext
        r.vm.prompt = "held for the line"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context))
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == nil)
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm, release: released)
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == "gemma is ready — sending")
        try await settle(r.vm)
        r.vm.heldReleaseSettled()
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == nil)
    }

    /// LOW: deleting the held question (or its chat) ends the hold then, not at the next release.
    @Test func deletingAHeldQuestionDropsItsHoldAtOnce() throws {
        let r = try rig("held-audit-delete")
        let context = r.container.mainContext
        r.vm.prompt = "held, then deleted"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.last)
        try MessageDeletion.deleteAndSave([question], in: context, held: r.vm.heldSends)
        #expect(r.vm.heldSends.all.isEmpty)
    }

    // MARK: The security review of an earlier commit

    /// N1: the stop is heard where the app wires the downloader, not by ChatView's modifier. No view model or screen
    /// listens here: the hold still ends, and a later landing releases nothing.
    @Test func aStopNoScreenHearsStillEndsItsHolds() throws {
        let r = try rig("held-audit-unheard")
        let context = r.container.mainContext
        r.vm.prompt = "held, then cancelled with no chat on screen"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let model = try #require(LocalModelCatalog.model(id: gemma))
        let downloader = LocalModelDownloader.previewing([(model, 0.4)])
        let stops = r.vm.heldStops
        downloader.onStopped = { stops.stopped(modelID: $0) }   // as teemoonApp.init wires LocalModelDownloader.shared
        downloader.cancel(gemma)
        #expect(r.vm.heldSends.all.isEmpty, "the stop ended the hold with nothing on screen to hear it")
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == nil)
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context) == nil)
        #expect(r.transport.calls.value == 0)
    }

    /// N1: at launch, after reconnect(), a hold whose model is neither installed nor downloading is dropped: a failure
    /// saved before the kill, or a force-quit that took the transfer and left no result. A hold whose model is
    /// downloading or installed stays.
    @Test func theLaunchDropsAHoldWaitingForNothing() throws {
        let r = try rig("held-audit-sweep")
        let waitingForNothing = UUID(), downloading = UUID(), landed = UUID()
        r.vm.heldSends.hold(messageID: UUID(), threadID: waitingForNothing, modelID: gemma)
        r.vm.heldSends.hold(messageID: UUID(), threadID: downloading, modelID: "still-downloading")
        r.vm.heldSends.hold(messageID: UUID(), threadID: landed, modelID: "on-the-phone")
        r.vm.heldStops.sweep(offered: true, installed: { $0 == "on-the-phone" }, downloading: { $0 == "still-downloading" })
        #expect(r.vm.heldSends.held(in: waitingForNothing) == nil, "its download is gone: it would send on a later one")
        #expect(r.vm.heldSends.held(in: downloading) != nil)
        #expect(r.vm.heldSends.held(in: landed) != nil, "installed: the release takes it")
        #expect(r.vm.heldStops.count(for: gemma) == 1)
    }

    /// N2: a release prepareSend never let through is not looked up later by question id. The user's own retry of the
    /// same question opens its chat and goes to the phone model it was asked of, not the place now active (F3).
    @Test func aReleaseNotTakenUpNeverSwallowsALaterRetry() async throws {
        let r = try rig("held-audit-lingering")
        let context = r.container.mainContext
        r.vm.prompt = "released, refused, then retried by hand"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context))
        // The release's retry stopped at prepareSend: retry(release:) never ran. The user moves and retries.
        r.store.currentProviderID = r.cloud.id.uuidString
        var open: ChatThread?
        r.vm.retry(from: released.question, currentThread: &open, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm)
        #expect(open?.id == t.id, "an ordinary retry opens its chat")
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == nil, "no \"gemma is ready — sending\" on the user's own retry")
        try await settle(r.vm)
        #expect(r.askedOf.value == ["phone"], "a phone-only question's retry stays on its phone model")
        #expect(r.vm.heldSends.all.isEmpty)
    }

    /// N3: the weights are deleted (a cancel's stop, then the file goes) while the release's Task waits, and the user
    /// moved meanwhile. Nothing is sent, and the hold does not come back to go out after a later download.
    @Test func aReleaseTakenBeforeTheWeightsWentNeverHoldsAgain() async throws {
        let r = try rig("held-audit-delete-weights")
        let context = r.container.mainContext
        r.vm.prompt = "released, then the weights were deleted"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        var onPhone = true
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in onPhone }, in: context))
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm, release: released)
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.heldStops.stopped(modelID: gemma)
        onPhone = false
        try await settle(r.vm)
        #expect(r.askedOf.value.isEmpty)
        #expect(r.vm.heldSends.all.isEmpty, "a hold restored here would send after the download stopped")
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == released.question.id, "it shows unsent, with the ordinary retry")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context) == nil,
                "downloaded again and landed: nothing goes by itself")
    }

    /// N3, the Task's half: the phone model is still active when the Task reads its provider, but its download stopped
    /// (and came back) since the take. The question does not go by itself, and holds no more.
    @Test func aStopDuringTheReleasesHopSendsNothing() async throws {
        let r = try rig("held-audit-hop-stop")
        let context = r.container.mainContext
        r.vm.prompt = "released, then stopped and landed again in the hop"
        var thread: ChatThread?
        r.vm.hold(currentThread: &thread, modelContext: context, modelID: gemma)
        let t = try #require(thread)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: installed, in: context))
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                   providers: r.store, session: ConfidentialSession(providers: r.store), llm: r.llm, release: released)
        r.vm.heldStops.stopped(modelID: gemma)
        try await settle(r.vm)
        #expect(r.transport.calls.value == 0)
        #expect(r.vm.heldSends.all.isEmpty)
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == nil)
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == released.question.id)
    }
}
