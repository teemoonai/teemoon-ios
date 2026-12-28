//
//  ConfirmPendingSendAnywayTests.swift
//  teemoonTests
//
//  A fresh send whose verdicts are still pending at the settle timeout asks ("still checking"). The question is
//  already saved and the composer already cleared, so "send anyway" must still send that question.
//

import Foundation
import SwiftData
import ModelBackend
import Testing
@testable import teemoon
#if canImport(UIKit)
import UIKit
#endif

@Suite("Send anyway after a still-checking question", .serialized)
@MainActor struct ConfirmPendingSendAnywayTests {

    /// Without near.ai's tier list the tier itself is still being checked, so no ask here would ever be past "still checking".
    init() { NearAIModelCatalog.seeTierListForTests() }

    final class Counting: GenerationTransport, @unchecked Sendable {
        let calls = LockedBox<Int>(0)
        /// Whether it reports a sealed request, as the real transport does with a peer. One that left unsealed is evidence, and fails the record.
        let sealed: Bool
        init(sealed: Bool = false) { self.sealed = sealed }
        let lastUser = LockedBox<(text: String, images: Int)?>(nil)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.value += 1
            if let user = messages.last(where: { $0["role"] as? String == "user" }) {
                if let text = user["content"] as? String {
                    lastUser.value = (text, 0)
                } else {
                    let parts = user["content"] as? [[String: Any]] ?? []
                    let text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                    lastUser.value = (text, parts.filter { $0["type"] as? String == "image_url" }.count)
                }
            }
            onPartialContent("an answer")
            var out = TurnOutput(content: "an answer")
            out.report.isE2EEActive = sealed
            return out
        }
    }

    /// The near.ai preview record, every verdict in except TLS, which never answers.
    /// `model`: stamp the record for a model id no other test uses, so its near.ai tier can be moved safely.
    private func sessionWithTLSPending(model: String? = nil,
                                       vision: Bool = true) -> (ProviderStore, ConfidentialSession, Task<Void, Never>) {
        var provider = Provider.nearAI
        provider.model = model ?? AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        provider.modelCapabilities = vision ? [.vision] : []
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.attestationTask?.cancel()
        var record = AttestationRecord.preview
        if let model { record.model = model }
        session.attestation = record
        session.lastRequestUsedE2EE = true
        session.imageProvenance = .allVerified(verified: [], thirdParty: [])
        session.provenanceSettled = true
        let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        var dcap = RecordDCAPVerification()
        dcap.gateway = ok; dcap.model = ok
        session.dcapVerification = dcap
        session.gpuAttestation = .verified
        session.trustScope = TrustScope(binding: .bound, boot: .matches)
        session.tlsAttestation = nil
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        session.tlsTask = never
        return (store, session, never)
    }

    /// protects: a turn whose setup has no model sends nothing, whatever the tap asked (formal/NoModelSend.tla, `prepOnly`: a
    /// model that went while the gate's question was up). A new message stays in the chat and the card's
    /// retry asks it again, a retry leaves its reply, and no encryption failure is claimed.
    @Test(arguments: [false, true]) func aTurnWithNoModelSendsNothingAndLosesNothing(retry: Bool) async throws {
        let container = try TestStore.inMemory()
        let place = Provider(name: "openai", endpoint: "https://api.openai.com/v1/chat/completions", model: "", requiresAPIKey: false)
        let store = ProviderStore(inMemory: true)
        store.addProvider(place)
        store.currentProviderID = place.id.uuidString
        let session = ConfidentialSession(providers: store)
        let transport = Counting(), llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        var thread: ChatThread?
        if retry {
            let old = ChatThread(), question = Message(role: .user, content: "hello", thread: old)
            container.mainContext.insert(old)
            old.messages = [question, Message(role: .assistant, content: "an older answer", thread: old)]
            thread = old
            vm.retry(from: question, currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                     providers: store, session: session, llm: llm)
        } else {
            vm.prompt = "hello"
            vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                        providers: store, session: session, llm: llm)
        }
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(vm.generatingThreadID == nil && transport.calls.value == 0)
        if retry {
            #expect(thread?.sortedMessages.map(\.content).contains("an older answer") == true, "the reply went without a new one")
        } else {
            // The refused reply leaves its empty failed row under the question (reply-machine.json, gating + gateRefused), so the
            // retry is the card's.
            let chat = try #require(thread), question = try #require(chat.sortedMessages.first { $0.role == .user })
            let retried = vm.errorRetryQuestionID(in: chat, providers: store)
            #expect(question.content == "hello" && retried == question.id, "the message was lost")
        }
        #expect(session.lastE2EEFailReason == nil)
    }

    struct Run {
        let vm: ChatViewModel
        let transport: Counting
        let thread: ChatThread?
        /// Held so the thread's models outlive the helper (a released container destroys them).
        let container: ModelContainer
    }

    /// Sends `prompt` (with `images`), lets the gate ask, runs `between` (the user typing on), then "send anyway"
    /// through `ChatViewModel.sendAnyway`, the path ChatView's button calls.
    enum Answer { case sendAnyway, decline, reverify }

    private func gatedThenSendAnyway(prompt: String, images: [ImageIntake.Image] = [],
                                     between: (ChatViewModel) -> Void = { _ in },
                                     answer: Answer = .sendAnyway) async throws -> Run {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        #expect(session.currentTEEContext()?.e2eePeer != nil, "precondition: the send would be sealed")
        #expect(session.verdictsPending, "precondition: TLS is still checking")

        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = prompt
        vm.pendingImages = images
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil, "the turn is still running; reading its rows now would race it")

        #expect(!vm.raisedAsks.isEmpty, "precondition: the gate asked instead of sending")
        #expect(transport.calls.value == 0, "precondition: nothing went out before the user answered")
        #expect(thread?.sortedMessages.filter { $0.role == .user }.count == 1, "precondition: the question is saved")

        // What the user answers is the still-checking ask they saw, whatever the alert's flag reads afterwards.
        let askedWhilePending = !vm.raisedAsks.isEmpty
        between(vm)
        if answer == .decline {
            // ChatView's wait, don't send and dismiss all call this.
            vm.returnGatedQuestion(currentThread: thread, modelContext: container.mainContext)
            return Run(vm: vm, transport: transport, thread: thread, container: container)
        }
        if answer == .reverify {
            // ChatView's Re-verify: a fresh send keeps nothing pending.
            #expect(vm.reverifyHeldTurn(currentThread: thread, modelContext: container.mainContext) == nil)
            return Run(vm: vm, transport: transport, thread: thread, container: container)
        }
        #expect(askedWhilePending == (!vm.raisedAsks.isEmpty || session.verdictsPending), "the ask changed under the user")
        vm.sendAnyway(answering: .verification, currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                      providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil, "the turn is still running; reading its rows now would race it")
        return Run(vm: vm, transport: transport, thread: thread, container: container)
    }

    /// Case 0: the composer was cleared by the first send, so "send anyway" found nothing to send.
    @Test func sendAnywaySendsSomething() async throws {
        let run = try await gatedThenSendAnyway(prompt: "hello")
        #expect(run.transport.calls.value == 1, "send anyway sent nothing")
        #expect(run.thread?.sortedMessages.contains { $0.role == .assistant } == true, "the question got no answer")
    }

    /// Case 1: the user typed on while the question was up; "send anyway" answers the gated message, and the
    /// new draft stays in the composer.
    @Test func sendAnywaySendsTheGatedMessageNotTheNewDraft() async throws {
        let run = try await gatedThenSendAnyway(prompt: "hello") { $0.prompt = "and one more thing" }
        #expect(run.transport.calls.value == 1)
        // The wire text is the message plus a time note ("\n\n[Sent at …]").
        #expect(run.transport.lastUser.value?.text.hasPrefix("hello") == true, "sent \(run.transport.lastUser.value?.text ?? "nothing")")
        #expect(run.thread?.sortedMessages.filter { $0.role == .user }.map(\.content) == ["hello"])
        #expect(run.vm.prompt == "and one more thing", "the new draft was taken")
    }

    /// Case 2: the gated message's picked images go with it, on the wire and in the store.
    @Test func sendAnywaySendsTheGatedMessagesImages() async throws {
        let images = [ComposerImageTests.kept(1), ComposerImageTests.kept(2)]
        let run = try await gatedThenSendAnyway(prompt: "what is this", images: images)
        #expect(run.transport.calls.value == 1)
        #expect(run.transport.lastUser.value?.text.hasPrefix("what is this") == true)
        #expect(run.transport.lastUser.value?.images == 2, "send anyway sent the question without its images")
        let question = try #require(run.thread?.sortedMessages.last { $0.role == .user })
        #expect(question.content == "what is this")
        #expect(ImageAttachment.images(of: question).count == 2, "the gated question lost its images")
        #expect(run.vm.pendingImages.isEmpty, "the images went with the question, not back to the composer")
    }

    /// Wait, don't send and dismiss on the still-checking ask: the unsent question leaves the chat and comes back to
    /// the composer, its images byte for byte, ahead of what the user typed meanwhile. Nothing is sent or kept.
    @Test func declineReturnsTheQuestionToTheComposer() async throws {
        let question = [ComposerImageTests.kept(1), ComposerImageTests.kept(2)]
        let drafted = ComposerImageTests.kept(3)
        let run = try await gatedThenSendAnyway(prompt: "what is this", images: question, between: {
            $0.prompt = "and this one"
            $0.pendingImages = [drafted]
        }, answer: .decline)
        #expect(run.transport.calls.value == 0)
        #expect(run.thread?.sortedMessages.isEmpty == true, "the unsent question (or a reply row) stayed in the chat")
        let leftover = try run.container.mainContext.fetch(FetchDescriptor<ImageAttachment>())
        #expect(leftover.isEmpty, "the question's attachments stayed in the store")
        #expect(run.vm.prompt == "what is this\n\nand this one")
        #expect(run.vm.questionsReturned == 1, "the composer is not told to show the returned question from its start")
        #expect(run.vm.pendingImages.map(\.data) == (question + [drafted]).map(\.data), "image bytes changed or were dropped")
        #expect(run.vm.pendingImages.map(\.thumbnail) == (question + [drafted]).map(\.thumbnail))
        #expect(run.vm.pendingImages.map(\.mimeType) == (question + [drafted]).map(\.mimeType))
        #expect(run.vm.raisedAsks.isEmpty)
    }

    /// A returned question that pushes the composer over its limit keeps every image and refuses send.
    @Test func aReturnedQuestionOverTheLimitKeepsEveryImageAndRefusesSend() async throws {
        let question = (1...3).map { ComposerImageTests.kept($0) }
        let drafted = (4...6).map { ComposerImageTests.kept($0) }
        let run = try await gatedThenSendAnyway(prompt: "q", images: question, between: {
            $0.prompt = "d"
            $0.pendingImages = drafted
            $0.imageLimit = 4
        }, answer: .decline)
        #expect(run.vm.pendingImages.map(\.data) == (question + drafted).map(\.data), "an image was dropped")
        #expect(run.vm.imagesOverLimit)
        #expect(run.vm.overLimitNote == "up to 4 images per message")
        #expect(run.vm.prepareSend(hasProvider: true, hasKey: true, isDownloading: false, trust: .allow) == .blockedTooManyImages)
    }

    /// Think harder whose gate asks: "send anyway" confirms that think harder, and its answer replaces the old one.
    /// It used to send nothing, because the gated question is followed by the reply it supersedes.
    @Test func sendAnywayAfterAThinkHarderAskConfirmsIt() async throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        var thread: ChatThread? = ChatThread()
        context.insert(thread!)
        let question = Message(role: .user, content: "why", thread: thread)
        context.insert(question)
        context.insert(Message(role: .assistant, content: "old answer", thread: thread))
        try context.save()

        let transport = Counting(sealed: true)
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        vm.retry(from: question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                 providers: store, session: session, llm: llm, effort: .thinkHarder)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(!vm.raisedAsks.isEmpty, "precondition: the gate asked")
        #expect(transport.calls.value == 0)

        session.rememberConfirmation(pending: !vm.raisedAsks.isEmpty, answering: .verification)
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 1, "send anyway sent nothing")
        #expect(thread?.sortedMessages.filter { $0.role == .assistant }.map(\.content) == ["an answer"])
        #expect(thread?.sortedMessages.map(\.content) == ["why", "an answer"], "the reply is not under its own question")
        // Its row is made at the gate, after the gate's mark (2026-12-25: it carried none).
        let record = try #require(session.attestation)
        #expect(thread?.sortedMessages.map(\.sentBeforeConfirmed) == Array(repeating: SentBeforeConfirmed.pending(SentBeforeConfirmed.recordKey(for: record)), count: 2))
    }

    /// The round-7 review (the maintainer's call A, 2026-12-18): "send anyway" — on the held-back turn or a re-verify's
    /// pending retry — never asks a question that is no longer the chat's newest; no reply lands under a later row.
    @Test func sendAnywayNeverAnswersAnOlderQuestion() async throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        var thread: ChatThread? = ChatThread()
        context.insert(thread!)
        let question = Message(role: .user, content: "why", thread: thread)
        question.timestamp = Date().addingTimeInterval(-10)
        context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: thread)
        old.timestamp = Date().addingTimeInterval(-9)
        context.insert(old)
        try context.save()
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        vm.retry(from: question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                 providers: store, session: session, llm: llm, effort: .thinkHarder)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the still-checking ask")
        // A later row lands while the ask is up (a phone-only question, in the field).
        context.insert(Message(role: .user, content: "LATER", thread: thread))
        try context.save()
        thread?.invalidateSortedMessages()

        session.rememberConfirmation(pending: true, answering: .verification)
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(transport.calls.value == 0, "send anyway asked an older question")
        #expect(vm.heldBackTurn(in: try #require(thread)) == nil, "the held-back turn was left live")
        #expect(thread?.sortedMessages.map(\.content) == ["why", "old answer", "LATER"], "a row moved or went")

        // The re-verify path: its pending retry is not resent either.
        vm.retry(from: question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                 providers: store, session: session, llm: llm, acceptedDegrade: true, effort: .thinkHarder)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(transport.calls.value == 0)
        #expect(thread?.sortedMessages.map(\.content) == ["why", "old answer", "LATER"])
    }

    /// The round-8 review (item 4): "send anyway" on a held-back FRESH send whose question is no longer the newest is
    /// declined, and the decline returns that question to the composer; nothing is sent, the later row stays.
    @Test func sendAnywayOnAFreshSendUnderALaterRowReturnsItToTheComposer() async throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = "why"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the still-checking ask")
        #expect(vm.prompt.isEmpty, "precondition: the composer cleared on send")
        // A later row lands while the ask is up (a phone-only question, in the field).
        let later = Message(role: .user, content: "LATER", thread: thread)
        later.timestamp = Date().addingTimeInterval(5)
        context.insert(later)
        try context.save()
        thread?.invalidateSortedMessages()

        session.rememberConfirmation(pending: true, answering: .verification)
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(transport.calls.value == 0, "send anyway asked a question under a later row")
        #expect(vm.heldBackTurn(in: try #require(thread)) == nil, "the held-back turn was left live")
        #expect(vm.prompt == "why", "the declined fresh send did not come back to the composer")
        #expect(thread?.sortedMessages.map(\.content) == ["LATER"], "the question stayed, or the later row went")
    }

    /// F3 residual (formal model): Re-verify in the alert dismisses it, which clears the chat's raised ask. The
    /// held-back turn must still resolve: "send anyway" sends it ...
    @Test func sendAnywayStillWorksAfterTheAlertWasDismissed() async throws {
        let run = try await gatedThenSendAnyway(prompt: "hello") { vm in vm.raisedAsks.keys.forEach { vm.askDismissed(in: $0) } }
        #expect(run.transport.calls.value == 1, "the held-back turn wedged: send anyway sent nothing")
        #expect(run.thread?.sortedMessages.last?.statusRaw == "complete")
    }

    /// ... and declining (don't send, or Re-verify's own decline) returns the question to the composer.
    @Test func declineStillWorksAfterTheAlertWasDismissed() async throws {
        let run = try await gatedThenSendAnyway(prompt: "hello", between: { vm in vm.raisedAsks.keys.forEach { vm.askDismissed(in: $0) } },
                                                answer: .decline)
        #expect(run.vm.prompt == "hello", "the held-back question did not come back")
        #expect(run.thread?.sortedMessages.isEmpty == true, "the held-back turn is still in the chat")
    }

    /// F4 (formal model): a "send anyway" is for one (record, reason). The user answered the still-checking ask; before
    /// the turn ran, TLS came back inconclusive, a different reason with its own question. The earlier answer must not
    /// carry the send past it.
    @Test func aConfirmationDoesNotCarryOverToADifferentReason() async throws {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = "hello"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the still-checking ask")
        session.rememberConfirmation(pending: true, answering: .verification)

        never.cancel()
        session.tlsTask = nil
        session.tlsAttestation = .inconclusive("probe unreachable")
        #expect(!session.verdictsPending && session.sendPolicy == .confirm, "precondition: a different, soft reason")

        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 0, "the still-checking answer carried the send past an unconfirmed reason")
    }

    /// A hard verdict (TLS failed) lands while the still-checking ask is up, and the user taps "send anyway". Confirm
    /// re-reads the gate: .block sends nothing, and the held-back turn ends like a decline (the question comes back),
    /// with the existing hard refusal shown. It must not stay live.
    @Test func aHardVerdictWhileAwaitingConfirmSendsNothingAndReturnsTheQuestion() async throws {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = "hello"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the still-checking ask")
        session.rememberConfirmation(pending: true, answering: .verification)

        never.cancel()
        session.tlsTask = nil
        session.tlsAttestation = .failed("fingerprint mismatch")
        #expect(session.sendPolicy == .block, "precondition: a hard verdict")

        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 0, "sent to a host whose check failed")
        #expect(vm.lastError(in: thread?.id) != nil, "the hard refusal was not shown in its chat")
        let t = try #require(thread)
        #expect(vm.heldBackTurn(in: t) == nil, "the held-back turn stayed live")
        // A refusal keeps the question in its chat with its retry; only a tapped cancel returns it (2026-12-18).
        #expect(vm.prompt == "", "a refusal moved the question into the composer")
        #expect(t.sortedMessages.map(\.content) == ["hello"], "the refused question left its chat")
    }

    /// formal F3_AcceptedAskNeverDropped: Re-verify on a held RETRY used to drop it — later "send anyway" (after a model
    /// switch) found no held turn, no pending retry and an empty composer, and sent nothing. Re-verify now keeps the
    /// retry pending and leaves the reply the user had untouched until the resent retry's request goes out.
    @Test func reverifyOnAHeldRetryKeepsItPending() async throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        var thread: ChatThread? = ChatThread()
        context.insert(thread!)
        let question = Message(role: .user, content: "why", thread: thread)
        context.insert(question)
        context.insert(Message(role: .assistant, content: "old answer", thread: thread))
        try context.save()
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        vm.retry(from: question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                 providers: store, session: session, llm: llm, effort: .thinkHarder)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the still-checking ask")

        let kept = try #require(vm.reverifyHeldTurn(currentThread: thread, modelContext: context),
                                "Re-verify dropped the held retry")
        #expect(kept.question.id == question.id, "kept the wrong question")
        #expect(kept.effort == .thinkHarder)
        #expect(vm.heldBackTurn(in: try #require(thread)) == nil, "the chat is left with a live turn")
        #expect(thread?.sortedMessages.map(\.content) == ["why", "old answer"], "a reply was touched")
        #expect(transport.calls.value == 0)

        // Later, "send anyway": ChatView resends the pending retry.
        session.rememberConfirmation(pending: true, answering: .verification)
        vm.retry(from: kept.question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                 providers: store, session: session, llm: llm, acceptedDegrade: true, effort: kept.effort)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 1, "send anyway sent nothing")
    }

    /// formal S20 note: Re-verify keeps a held retry pending; a fresh send during the wait retires that re-verify
    /// (G6), and must retire the pending retry too, or a later "send anyway" with no held turn resends the old question.
    @Test func aFreshSendRetiresAPendingRetry() async throws {
        var c = try await heldFreshSend { vm, context, thread in
            let t = ChatThread()
            context.insert(t)
            let q = Message(role: .user, content: "an older question", thread: t)
            context.insert(q)
            context.insert(Message(role: .assistant, content: "its reply", thread: t))
            try context.save()
            thread = t
            vm.holdRetryForAlert(q, effort: .chatDefault)   // Re-verify kept it pending
        }
        defer { c.never.cancel(); ConfidentialSession.verifierSettleTimeout = .seconds(15) }
        #expect(c.vm.pendingRetry == nil, "a fresh send left an older retry pending")
        try await sendAnyway(&c)
        #expect(c.transport.lastUser.value?.text.hasPrefix("hello") == true,
                "sent \(c.transport.lastUser.value?.text ?? "nothing") instead of the fresh question")
        #expect(c.thread?.sortedMessages.map(\.content).contains("its reply") == true, "the older reply was replaced")
    }

    /// The fresh-send path is unchanged: Re-verify returns the question to the composer and keeps nothing pending.
    @Test func reverifyOnAHeldSendReturnsTheQuestion() async throws {
        let run = try await gatedThenSendAnyway(prompt: "hello", answer: .reverify)
        #expect(run.vm.prompt == "hello", "the question did not come back to the composer")
        #expect(run.thread?.sortedMessages.isEmpty == true)
    }

    /// F4 strict (formal F4_ConfirmScopedStrict): Intel's couldn't-check (DCAP unchecked) is already known while NRAS/TLS
    /// still run. The ask is the couldn't-check one, so the answer is recorded for that record's reason — one answer
    /// covers the record — and the send goes out.
    @Test func aKnownCouldntCheckWhileChecksRunAsksItsOwnQuestion() async throws {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        var dcap = session.dcapVerification ?? RecordDCAPVerification()
        dcap.model = .unchecked("collateral: pcs unreachable")
        session.dcapVerification = dcap
        #expect(session.sendPolicy == .confirm && session.verdictsPending, "precondition: couldn't-check known, checks running")
        #expect(session.confirmationKey(pending: true) == session.confirmationKey(pending: false),
                "the ask answers 'still checking', not the known couldn't-check")
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = "hello"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the gate asked")
        session.rememberConfirmation(pending: !vm.raisedAsks.isEmpty, answering: .verification)   // ChatView.generateBypassing
        #expect(session.sendPolicyAfterConfirmations == .allow, "the answer did not cover the record's couldn't-check")
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 1, "the answered send did not go out")
    }

    /// The user agreed to "send anyway" for a SEALED send; the near.ai tier then resolves to third-party and the
    /// attestation capability goes away. The re-gate must not send it plain: nothing goes out, the held turn ends like a
    /// decline and the question comes back; the next send meets the normal composer flow.
    @Test func aConfirmForASealedSendNeverGoesPlain() async throws {
        // A fresh id per run: recordTiers below outlives the test, and a repeat would start third-party.
        let model = "zai-org/S1-SEALED-CONFIRM-PROBE-\(UUID().uuidString.prefix(8))"
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending(model: model)
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let sealedAtSend = LockedBox<[Bool]>([])
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, tee, events, _ in
            sealedAtSend.value = sealedAtSend.value + [tee?.e2eePeer != nil]
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = "hello"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the still-checking ask for a sealed send")
        session.rememberConfirmation(pending: true, answering: .verification)

        NearAIModelCatalog.recordTiers([model: .teeThirdParty])
        #expect(!(store.activeProvider?.capabilities.contains(.attestation) ?? true), "precondition: the tier moved")

        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 0, "the confirmed sealed send went out (sealed: \(sealedAtSend.value))")
        let t = try #require(thread)
        #expect(vm.heldBackTurn(in: t) == nil, "the held turn stayed live")
        #expect(vm.prompt == "", "a refusal moved the question into the composer")
        #expect(t.sortedMessages.map(\.content) == ["hello"], "the refused question left its chat")
    }

    /// Window A: the turn starts attestable (unknown tier, sealed), and the tier resolves to third-party while
    /// prepareTurn waits, before the gate and with no ask. It must not leave unsealed: nothing is sent, the question
    /// comes back.
    @Test func aTurnStartedAttestableNeverGoesPlain() async throws {
        // A fresh id per run: recordTiers below outlives the test, and a repeat would start third-party.
        let model = "zai-org/S1-WINDOW-A-PROBE-\(UUID().uuidString.prefix(8))"
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending(model: model)
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(600)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        #expect(store.activeProvider?.capabilities.contains(.attestation) == true, "precondition: starts attestable")
        let vm = ChatViewModel.offline()
        vm.prompt = "hello"
        var thread: ChatThread?
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            NearAIModelCatalog.recordTiers([model: .teeThirdParty])   // the tier list lands mid-prepare
        }
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(!(store.activeProvider?.capabilities.contains(.attestation) ?? true), "precondition: the tier moved")
        #expect(transport.calls.value == 0, "a turn that started attestable went out unsealed")
        #expect(vm.prompt == "", "a refusal moved the question into the composer")
        #expect(thread?.sortedMessages.map(\.content) == ["hello"], "the refused question left its chat")
    }

    /// round 5, 2: the "started attestable" flag was one field on the view model. A phone-only retry tapped in chat B
    /// while chat A's attested turn waited in prepareTurn set it false, and A then went out plain when its tier resolved
    /// to third-party. Each turn carries its own flag now. Round 10: B's retry also overwrote `turnQuestion`, and A's
    /// refused question never came back to the composer; each turn returns its own question.
    @Test func aPhoneRetryInAnotherChatDoesNotLetATurnGoPlain() async throws {
        // A fresh id per run: recordTiers below outlives the test, and a repeat would start third-party.
        let model = "zai-org/S1-WINDOW-A-TWO-CHATS-\(UUID().uuidString.prefix(8))"
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending(model: model)
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(800)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let near = try #require(store.activeProvider)
        let gemma = LocalModelCatalog.all[0].id
        let phone = Provider(name: "phone", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                             localModelID: gemma)
        _ = store.addProvider(phone)
        store.currentProviderID = near.id.uuidString
        let places = LockedBox<[String]>([])
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            places.withValue { $0.append(provider.name) }
            return TransportLanguageModel(transport: Counting(), priorMessages: prior, events: events)
        }
        let suite = "r5-2-two-chats"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        let context = container.mainContext
        // Chat B: a phone-only question a gate ended "not sent".
        let chatB = ChatThread()
        context.insert(chatB)
        let phoneOnly = Message(role: .user, content: "PHONE-ONLY", thread: chatB)
        context.insert(phoneOnly)
        chatB.invalidateSortedMessages()
        try context.save()
        vm.heldSends.hold(messageID: phoneOnly.id, threadID: chatB.id, modelID: gemma)
        vm.heldSends.end([phoneOnly.id])
        #expect(store.activeProvider?.capabilities.contains(.attestation) == true, "precondition: A starts attestable")

        vm.prompt = "hello"
        var chatA: ChatThread?
        let settings = AppSettings()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            var b: ChatThread? = chatB
            vm.retry(from: phoneOnly, currentThread: &b, modelContext: context, settings: settings, providers: store,
                     session: session, llm: llm)   // chat B's retry, while A waits in prepareTurn
            try? await Task.sleep(for: .milliseconds(150))
            NearAIModelCatalog.recordTiers([model: .teeThirdParty])   // then A's tier lands
        }
        vm.generate(currentThread: &chatA, modelContext: context, settings: settings, providers: store,
                    session: session, llm: llm)
        let a = try #require(chatA)
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<250 where vm.generatingThreadID != nil || vm.replies.state(in: a.id).isLive {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!vm.replies.state(in: a.id).isLive, "chat A's turn is still running")
        #expect(!(store.activeProvider?.capabilities.contains(.attestation) ?? true), "precondition: the tier moved")
        #expect(places.value.contains("phone"), "control: chat B's retry ran on its phone model")
        #expect(!places.value.contains(near.name), "chat A's turn went out unsealed")
        #expect(vm.prompt == "", "a refusal moved chat A's question into the composer")
        #expect(a.sortedMessages.map(\.content) == ["hello"], "chat A's refused question left its chat")
    }

    /// round 6, B5: the held-back turn was one set of fields for every chat. With chats A and B both waiting on the
    /// still-checking ask, B's overwrote A's, and declining A returned nothing (B's question is not A's to return).
    @Test func eachChatsHeldBackTurnIsItsOwn() async throws {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        let context = container.mainContext
        let settings = AppSettings()
        var chatA: ChatThread?
        vm.prompt = "QUESTION-A"
        vm.generate(currentThread: &chatA, modelContext: context, settings: settings, providers: store,
                    session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        var chatB: ChatThread?
        vm.prompt = "QUESTION-B"
        vm.generate(currentThread: &chatB, modelContext: context, settings: settings, providers: store,
                    session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        let a = try #require(chatA)
        let b = try #require(chatB)
        try #require(vm.heldBackTurn(in: a) != nil && vm.heldBackTurn(in: b) != nil, "precondition: both chats wait")
        vm.returnGatedQuestion(currentThread: a, modelContext: context)
        #expect(vm.prompt == "QUESTION-A", "declining chat A did not return its question")
        #expect(a.sortedMessages.filter { $0.role == .user }.isEmpty)
        #expect(b.sortedMessages.filter { $0.role == .user }.map(\.content) == ["QUESTION-B"], "chat B lost its question")
        #expect(vm.heldBackTurn(in: b) != nil, "chat B still waits on its own ask")
        #expect(transport.calls.value == 0)
    }

    @MainActor struct Composer {
        let vm: ChatViewModel; let transport: Counting; let llm: ChatGeneration; let store: ProviderStore
        let session: ConfidentialSession; let container: ModelContainer; let never: Task<Void, Never>
        var thread: ChatThread?
        func settle() async throws {
            for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
            try #require(vm.generatingThreadID == nil)
        }
    }

    /// A fresh "hello" held by the still-checking ask; `before` runs first (e.g. a stale pending retry).
    private func heldFreshSend(_ before: (ChatViewModel, ModelContext, inout ChatThread?) throws -> Void = { _, _, _ in })
        async throws -> Composer {
        let c = try await freshSend(before)
        try #require(!c.vm.raisedAsks.isEmpty, "precondition: the still-checking ask")
        return c
    }

    /// A fresh "hello", run until its turn ends or is held. `landing`: how the check ends while the turn waits for it.
    private func freshSend(_ before: (ChatViewModel, ModelContext, inout ChatThread?) throws -> Void = { _, _, _ in },
                           sealed: Bool = false, landing: ((ConfidentialSession) -> Void)? = nil) async throws -> Composer {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        ConfidentialSession.verifierSettleTimeout = landing == nil ? .milliseconds(200) : .seconds(3)
        let transport = Counting(sealed: sealed)
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, images in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
        }
        let vm = ChatViewModel.offline()
        var thread: ChatThread?
        try before(vm, container.mainContext, &thread)
        vm.prompt = "hello"
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        if let landing {
            try await Task.sleep(for: .milliseconds(150))
            try #require(vm.generatingThreadID != nil && vm.raisedAsks.isEmpty, "precondition: the turn waits for the check")
            landing(session)
        }
        var c = Composer(vm: vm, transport: transport, llm: llm, store: store, session: session, container: container,
                         never: never, thread: thread)
        try await c.settle()
        c.thread = thread
        return c
    }

    private func sendAnyway(_ c: inout Composer) async throws {
        c.vm.sendAnyway(answering: .verification, currentThread: &c.thread, modelContext: c.container.mainContext, settings: AppSettings(),
                        providers: c.store, session: c.session, llm: c.llm)
        try await c.settle()
    }

    /// protects: a question on screen is about something that is still so (2026-12-24, conformance/sendgate-legs.json `question`): "still checking" goes
    /// down when the checks end GREEN, and the message is back in the composer. Any other end keeps it, in that end's words, with "send anyway" only
    /// where the gate allows it. Nothing is sent without a tap. The table's fifth row has no held message: RefetchRuleTests.
    @Test(arguments: ["passed", "nvidia no answer", "nvidia refused", "nothing yet"])
    func theStillCheckingQuestionEndsWithTheChecks(_ end: String) async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try await heldFreshSend()
        defer { c.never.cancel() }
        let id = try #require(c.thread?.id)
        if end != "nothing yet" { c.session.tlsAttestation = .verified }
        if end == "nvidia no answer" { c.session.gpuAttestation = .inconclusive("unreachable") }
        if end == "nvidia refused" { c.session.gpuAttestation = .failed("rejected") }
        let closes = end == "passed"
        #expect(c.vm.settleAsk(shown: true, session: c.session, thread: c.thread, modelContext: c.container.mainContext) == closes, "\(end)")
        #expect(c.vm.askRaised(in: id) == !closes, "\(end)")
        #expect(c.vm.prompt == (closes ? "hello" : ""), "\(end): \(c.vm.prompt)")
        #expect(c.transport.calls.value == 0, "\(end): sent without a tap")
        guard !closes else { return }
        let ask = c.vm.e2eeAsk(session: c.session, in: id)
        #expect(ask.offersSend == (end != "nvidia refused") && ask.title.contains("check failed") == (end == "nvidia refused"), "\(end): \(ask)")
    }

    /// protects: the question that stayed says how NVIDIA's check ended, survives the view being made anew, and its "send anyway" sends the held
    /// message once, sealed.
    @Test func theQuestionThatStaysSaysTheEndAndSends() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        var c = try await heldFreshSend()
        defer { c.never.cancel() }
        let id = try #require(c.thread?.id)
        c.session.tlsAttestation = .verified
        c.session.gpuAttestation = .inconclusive("unreachable")
        c.vm.chatOpened(c.thread, session: c.session, modelContext: c.container.mainContext)
        #expect(c.vm.askRaised(in: id), "the view made anew took the question down")
        let ask = c.vm.e2eeAsk(session: c.session, in: id)
        #expect(ask.title == "couldn't check near.ai's hardware")
        #expect(ask.message == "teemoon couldn't finish NVIDIA's GPU check. if you send now, your message is locked to the model's key, but the hardware behind that key isn't confirmed.")
        #expect(ask.choices.map(\.label) == ["send anyway", "don't send"])
        #expect(c.transport.calls.value == 0)
        try await sendAnyway(&c)
        #expect(c.transport.calls.value == 1)
        // The question's own mark, set at its gate: the stand-in transport seals nothing, so the session's flag says only that.
        #expect(c.thread?.sortedMessages.first { $0.content == "hello" }?.isE2EE == true, "it went out unsealed")
        #expect(c.session.openChat == id && c.session.openChatSignatures == .pending, "the reply has no signature: the trust page's last step is grey")
        c.vm.chatOpened(nil, session: c.session, modelContext: c.container.mainContext)
        #expect(c.session.openChat == nil && c.session.openChatSignatures == nil)
    }

    /// protects: a check that ends without an answer while the message is prepared raises its question at once, over the held message (2026-12-24: an
    /// error card, and only its retry asked; also in 1.2.1). Nothing goes without the tap, a refusal is still a refusal, and a green end just sends.
    @Test(arguments: ["no answer", "refused", "green"])
    func aCheckThatEndsWhileTheMessageIsPrepared(_ end: String) async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        var c = try await freshSend(sealed: true, landing: { session in
            session.gpuAttestation = switch end { case "no answer": .inconclusive("unreachable"); case "refused": .failed("rejected"); default: .verified }
            session.tlsAttestation = .verified
        })
        defer { c.never.cancel() }
        let id = try #require(c.thread?.id)
        #expect(c.transport.calls.value == (end == "green" ? 1 : 0), "\(end)")
        #expect(c.vm.askRaised(in: id) == (end == "no answer"), "\(end)")
        #expect((c.vm.lastError(in: id) != nil) == (end == "refused"), "\(end): \(c.vm.lastError(in: id)?.userMessage ?? "no card")")
        guard end == "no answer" else { return }
        #expect(c.vm.heldBackTurn(in: try #require(c.thread)) != nil && c.vm.prompt.isEmpty, "the message isn't held")
        let ask = c.vm.e2eeAsk(session: c.session, in: id)
        #expect(ask.title == "couldn't check near.ai's hardware" && ask.choices.map(\.label) == ["send anyway", "don't send"])
        #expect(c.session.confirmedDegrades.isEmpty)
        try await sendAnyway(&c)
        #expect(c.transport.calls.value == 1)
        // And the send says what was known: not confirmed, never "failed its check".
        let question = try #require(c.thread?.sortedMessages.first { $0.content == "hello" })
        #expect(question.isE2EE == true, "it went out unsealed")
        #expect(SentBeforeConfirmed.mark(question.sentBeforeConfirmed) == .sentUnconfirmed)
    }

    /// protects: "send anyway" tapped as the check moved (2026-12-24): a tap on words no longer asked is no answer. Nothing is sent or remembered, and
    /// what is asked now comes up, over the message still held. Green by then: no question, the message in the composer.
    @Test(arguments: ["blocked", "ended", "green", "same"])
    func aTapOnOldWordsIsNoConsent(_ end: String) async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try await heldFreshSend()
        defer { c.never.cancel() }
        let id = try #require(c.thread?.id), context = c.container.mainContext
        c.vm.chatOpened(c.thread, session: c.session, modelContext: context)
        let read = c.vm.e2eeAsk(session: c.session, in: id)
        if end != "same" { c.session.tlsAttestation = .verified }
        if end == "blocked" { c.session.gpuAttestation = .noSend(NVIDIADraftCopy.clock) }
        if end == "ended" { c.session.gpuAttestation = .inconclusive("unreachable") }
        c.vm.askDismissed(in: id)   // the tap took the alert down
        #expect(c.vm.stillAsks(read, session: c.session, in: id) == (end == "same"), "\(end)")
        guard end != "same" else { return }
        let again = c.vm.askAgain(in: c.thread, session: c.session, modelContext: context)
        #expect(again == (end != "green") && c.vm.askRaised(in: id) == again)
        #expect(c.vm.prompt == (end == "green" ? "hello" : ""), "the message was lost or left its turn")
        #expect(c.transport.calls.value == 0 && c.session.confirmedDegrades.isEmpty)
        if again { #expect(c.vm.e2eeAsk(session: c.session, in: id).offersSend == (end == "ended")) }
        // Another chat is open by then: nothing is asked there.
        #expect(!c.vm.askAgain(in: ChatThread(), session: c.session, modelContext: context))
    }

    /// protects: a question raised by a block (Intel refused, a tap on send) closes when the check ends green (2026-12-24): it stood over a green chat.
    /// The message never left the composer. Still running, or ended without confirming, it stays.
    @Test func aBlocksQuestionClosesOverAGreenChat() throws {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending()
        defer { never.cancel() }
        let vm = ChatViewModel.offline(), context = container.mainContext
        vm.prompt = "hello"
        func closes(shown: Bool = true) -> Bool { vm.settleAsk(shown: shown, session: session, thread: nil, modelContext: context) }
        session.dcapVerification?.gateway = .notCheckedHere("no")
        #expect(session.sendPolicy == .block && !closes(), "blocked")
        session.dcapVerification?.gateway = .verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        #expect(session.sendPending && !closes(), "a check is still out")
        session.tlsAttestation = .inconclusive("unreachable")
        #expect(session.sendPolicy == .confirm && !closes(), "ended without confirming")
        session.tlsAttestation = .verified
        #expect(!closes(shown: false), "nothing is up")
        #expect(closes(), "the question stayed over a green chat")
        #expect(vm.prompt == "hello")
        // "retry check" on that block, and the check comes back green: no question, and nothing goes by itself.
        let tapped = ChatViewModel.ReverifyTap(capture: vm.reverifyCapture(in: nil), tap: vm.sendTap(providers: store), hardAtTap: true)
        #expect(vm.afterReverify(tapped, in: nil, providers: store, session: session) == .drop)
        #expect(vm.prompt == "hello")
    }

    /// (a) Re-verify returns the fresh question to the composer; the alert comes back; "send anyway" sends the
    /// composer's question exactly once and clears the composer.
    @Test func reverifyThenSendAnywaySendsTheComposer() async throws {
        var c = try await heldFreshSend()
        defer { c.never.cancel(); ConfidentialSession.verifierSettleTimeout = .seconds(15) }
        c.vm.reverify(currentThread: c.thread, modelContext: c.container.mainContext)
        #expect(c.vm.prompt == "hello" && c.vm.pendingRetry == nil)
        try await sendAnyway(&c)
        #expect(c.transport.calls.value == 1)
        #expect(c.transport.lastUser.value?.text.hasPrefix("hello") == true)
        #expect(c.vm.prompt.isEmpty, "the composer did not clear")
        #expect(c.thread?.sortedMessages.filter { $0.role == .user }.map(\.content) == ["hello"])
    }

    /// (b) An older retry left pending (an alert the system dismissed) never goes out in place of the held send,
    /// with or without Re-verify.
    @Test(arguments: [true, false])
    func aStalePendingRetryNeverLeaks(reverifyFirst: Bool) async throws {
        var old: Message?
        var c = try await heldFreshSend { vm, context, thread in
            let t = ChatThread()
            context.insert(t)
            let q = Message(role: .user, content: "an older question", thread: t)
            context.insert(q)
            context.insert(Message(role: .assistant, content: "its reply", thread: t))
            try context.save()
            thread = t
            old = q
            vm.holdRetryForAlert(q, effort: .chatDefault)   // asked, then dismissed by the system
        }
        defer { c.never.cancel(); ConfidentialSession.verifierSettleTimeout = .seconds(15) }
        _ = try #require(old)
        if reverifyFirst {
            c.vm.reverify(currentThread: c.thread, modelContext: c.container.mainContext)
            #expect(c.vm.pendingRetry == nil, "the stale retry survived the fresh send's return")
        }
        try await sendAnyway(&c)
        #expect(c.transport.calls.value == 1)
        #expect(c.transport.lastUser.value?.text.hasPrefix("hello") == true,
                "sent \(c.transport.lastUser.value?.text ?? "nothing") instead of the held question")
        #expect(c.thread?.sortedMessages.map(\.content).contains("its reply") == true, "the older reply was replaced")
    }

    /// (c) Edited after it came back: what goes is what is in the composer now, text and images.
    @Test func anEditedReturnedQuestionSendsWhatIsOnScreen() async throws {
        var c = try await heldFreshSend()
        defer { c.never.cancel(); ConfidentialSession.verifierSettleTimeout = .seconds(15) }
        c.vm.reverify(currentThread: c.thread, modelContext: c.container.mainContext)
        c.vm.prompt = "hello, edited"
        c.vm.pendingImages = [ComposerImageTests.kept(7)]
        try await sendAnyway(&c)
        #expect(c.transport.calls.value == 1)
        #expect(c.transport.lastUser.value?.text.hasPrefix("hello, edited") == true)
        let sent = try #require(c.thread?.sortedMessages.last { $0.role == .user })
        #expect(sent.content == "hello, edited")
        #expect(ImageAttachment.images(of: sent).map(\.data) == [ComposerImageTests.kept(7).data])
        #expect(c.vm.prompt.isEmpty && c.vm.pendingImages.isEmpty)
    }

    /// Re-verify acts only for the alert it was tapped on (android 917d1cfc). The user sends again during the wait and
    /// the gate asks anew; a clean verdict must not then run the earlier send as well.
    @Test func aGatedSendDuringReverifyRetiresIt() async throws {
        var c = try await heldFreshSend()
        defer { c.never.cancel(); ConfidentialSession.verifierSettleTimeout = .seconds(15) }
        c.vm.reverify(currentThread: c.thread, modelContext: c.container.mainContext)
        let captured = c.vm.reverifyCapture(in: c.thread)
        #expect(c.vm.reverifyStillCurrent(captured, in: c.thread), "nothing newer yet")
        c.vm.generate(currentThread: &c.thread, modelContext: c.container.mainContext, settings: AppSettings(),
                      providers: c.store, session: c.session, llm: c.llm)
        try await c.settle()
        #expect(!c.vm.raisedAsks.isEmpty, "precondition: the newer send is asked about")
        #expect(!c.vm.reverifyStillCurrent(captured, in: c.thread), "the re-verify would send a second time")
        #expect(c.transport.calls.value == 0)
    }

    /// ... nor in another chat whose newest turn happens to carry the same number, nor in a new, empty chat.
    @Test func aReverifyNeverActsInAnotherChat() async throws {
        var c = try await heldFreshSend()
        defer { c.never.cancel(); ConfidentialSession.verifierSettleTimeout = .seconds(15) }
        c.vm.reverify(currentThread: c.thread, modelContext: c.container.mainContext)
        let captured = c.vm.reverifyCapture(in: c.thread)
        let first = c.thread
        #expect(!c.vm.reverifyStillCurrent(captured, in: nil), "a new chat ran the other chat's re-verify")
        var other: ChatThread?
        c.vm.prompt = "elsewhere"
        c.vm.generate(currentThread: &other, modelContext: c.container.mainContext, settings: AppSettings(),
                      providers: c.store, session: c.session, llm: c.llm)
        try await c.settle()
        #expect(other != nil && other?.id != first?.id)
        #expect(!c.vm.reverifyStillCurrent(captured, in: other), "another chat ran this chat's re-verify")
    }

    /// reply-machine.json composerReturn: every vector, letters standing for distinct image bytes.
    @Test func composerReturnFollowsTheKit() throws {
        guard let kit = try ReplyMachineVectorsTests.kit() else { return }
        let rule = try #require(kit["composerReturn"] as? [String: Any])
        func images(_ any: Any?) -> [ImageIntake.Image] {
            (any as? [String] ?? []).map { ComposerImageTests.kept(Int($0.unicodeScalars.first!.value)) }
        }
        for vector in rule["vectors"] as? [[String: Any]] ?? [] {
            let name = vector["name"] as? String ?? "?"
            let q = try #require(vector["question"] as? [String: Any])
            let d = try #require(vector["draft"] as? [String: Any])
            let want = try #require(vector["expect"] as? [String: Any])
            let got = ChatViewModel.composerAfterReturn(
                question: (q["text"] as? String ?? "", images(q["images"])),
                draft: (d["text"] as? String ?? "", images(d["images"])),
                limit: vector["limit"] as? Int ?? 0)
            #expect(got.text == want["text"] as? String, "\(name)")
            #expect(got.images.map(\.data) == images(want["images"]).map(\.data), "\(name): images")
            #expect(got.overLimit == (want["overLimit"] as? Bool ?? false), "\(name): overLimit")
            #expect((want["sendDisabled"] as? Bool ?? false) == got.overLimit, "\(name): over the limit disables send")
        }
    }

    // MARK: Round 11: every per-turn value is its chat's (the maintainer's call, 2026-12-18)

    /// Two chats on one view model: A will ask near.ai (TLS never answers), B holds a phone-only question "not sent".
    @MainActor struct TwoChats {
        let vm: ChatViewModel; let store: ProviderStore; let session: ConfidentialSession; let llm: ChatGeneration
        let container: ModelContainer; let never: Task<Void, Never>; let places: LockedBox<[String]>
        let settings: AppSettings; let b: ChatThread; let phoneOnly: Message; let gemma: String
        var context: ModelContext { container.mainContext }

        /// B's retry: it goes to its phone model, whatever place is active.
        func retryB() {
            var thread: ChatThread? = b
            vm.retry(from: phoneOnly, currentThread: &thread, modelContext: context, settings: settings,
                     providers: store, session: session, llm: llm)
        }

        func idle() async throws {
            try await Task.sleep(for: .milliseconds(40))
            for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
            try #require(vm.generatingThreadID == nil, "a turn is still running")
        }

        /// `open`: ChatView opens the new chat at once, as a send from its composer does.
        func ask(_ text: String, open: Bool = false) async throws -> ChatThread {
            var thread: ChatThread?
            vm.prompt = text
            vm.generate(currentThread: &thread, modelContext: context, settings: settings, providers: store,
                        session: session, llm: llm)
            if open { vm.chatOpened(thread, session: session, modelContext: context) }
            try await idle()
            let asked = try #require(thread)
            try #require(vm.heldBackTurn(in: asked) != nil, "precondition: the still-checking ask holds the turn back")
            return asked
        }
    }

    /// `model`: a test that changes a model's live tier names its own, so no other test reads the change.
    private func twoChats(_ suite: String, model: String? = nil) throws -> TwoChats {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending(model: model)
        let near = try #require(store.activeProvider)
        let gemma = LocalModelCatalog.all[0].id
        let phone = Provider(name: "phone", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                             localModelID: gemma)
        _ = store.addProvider(phone)
        store.currentProviderID = near.id.uuidString
        let places = LockedBox<[String]>([])
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            places.withValue { $0.append(provider.name) }
            return TransportLanguageModel(transport: Counting(), priorMessages: prior, events: events)
        }
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let vm = ChatViewModel.offline()
        vm.heldSends = HeldSendStore(testDefaults: defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        let context = container.mainContext
        let b = ChatThread()
        context.insert(b)
        let phoneOnly = Message(role: .user, content: "PHONE-ONLY", thread: b)
        context.insert(phoneOnly)
        b.invalidateSortedMessages()
        try context.save()
        vm.heldSends.hold(messageID: phoneOnly.id, threadID: b.id, modelID: gemma)
        vm.heldSends.end([phoneOnly.id])
        return TwoChats(vm: vm, store: store, session: session, llm: llm, container: container, never: never,
                        places: places, settings: AppSettings(), b: b, phoneOnly: phoneOnly, gemma: gemma)
    }

    /// Round 11, item 1: the ask was one flag on the view model and the alert answered whichever chat was open. Chat
    /// A's ask while B is open: B shows nothing and B's "don't send" leaves A alone; A's ask comes back when A opens, and
    /// answered there it answers A.
    @Test func anAskLandsOnlyInItsOwnChat() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r11-1-ask-per-chat")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        #expect(Array(c.vm.raisedAsks.keys) == [a.id])
        #expect(c.vm.askRaised(in: a.id))
        #expect(!c.vm.askRaised(in: c.b.id), "A's ask was raised in chat B")
        c.vm.prompt = "DRAFT-B"
        c.vm.returnGatedQuestion(currentThread: c.b, modelContext: c.context)
        #expect(c.vm.heldBackTurn(in: a) != nil, "a decline in B answered A's ask")
        #expect(c.vm.prompt == "DRAFT-B")
        // The alert went down; A opens: the held-back turn asks again there.
        c.vm.askDismissed(in: a.id)
        c.vm.chatOpened(a, session: c.session, modelContext: c.context)
        #expect(c.vm.askRaised(in: a.id), "opening A did not raise its held-back ask again")
        c.vm.prompt = ""
        c.vm.returnGatedQuestion(currentThread: a, modelContext: c.context)
        #expect(c.vm.prompt == "QUESTION-A", "A's decline did not return A's question")
        #expect(c.vm.heldBackTurn(in: a) == nil, "A is stuck awaiting confirm")
        #expect(c.vm.raisedAsks.isEmpty)
        #expect(c.b.sortedMessages.map(\.content) == ["PHONE-ONLY"])
        #expect(c.places.value.isEmpty, "something was sent")
    }

    /// Round 11, item 2: the Think Harder supersession was one field on the engine. A phone retry in B, run while A's
    /// Think Harder waited in prepareTurn, took A's value: B's first text swapped A's old reply out of A's transcript.
    @Test func aPhoneRetryInAnotherChatTakesNoThinkHarder() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(1_500)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r11-2-supersession")
        defer { c.never.cancel() }
        let a = ChatThread()
        c.context.insert(a)
        let question = Message(role: .user, content: "why", thread: a)
        question.timestamp = Date().addingTimeInterval(-10)
        c.context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: a)
        old.timestamp = Date().addingTimeInterval(-9)
        c.context.insert(old)
        try c.context.save()
        a.invalidateSortedMessages()
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var chatA: ChatThread? = a
        c.vm.retry(from: question, currentThread: &chatA, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm, effort: .thinkHarder)
        #expect(c.vm.supersession(in: a.id).replyIDs == [old.id], "precondition: A's Think Harder supersedes its reply")
        // A's turn takes its background time, then runs straight on into prepareTurn's wait.
        await started.turnsStarted(1)
        c.retryB()   // while A waits in prepareTurn
        for _ in 0..<100 where !c.places.value.contains("phone") || c.vm.replies.state(in: c.b.id).isLive {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(c.places.value == ["phone"], "control: B ran on its phone model and A has not gone out")
        #expect(!c.vm.supersession(in: c.b.id).isActive, "B's phone retry took A's Think Harder")
        let kept = c.vm.supersession(in: a.id)
        #expect(kept.replyIDs == [old.id] && !kept.swapped, "B's reply swapped A's old reply out of A's transcript")
        #expect(kept.visible(a.sortedMessages).contains { $0.id == old.id })
        // A is older than B's ended turn: wait for A itself, not for the newest turn.
        for _ in 0..<150 where c.vm.heldBackTurn(in: a) == nil && c.vm.replies.state(in: a.id).isLive {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(c.vm.raisedAsks[a.id] != nil, "control: A's own turn reached its ask")
    }

    /// Round 11, item 3: returnToComposer fell back to the shared `turnQuestion`. A decline while B's phone retry runs
    /// returns A's own question, and B's stays in B.
    @Test func aDeclineDuringAPhoneRetryReturnsItsOwnQuestion() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r11-3-decline-window")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        c.retryB()   // B's phone retry is under way when A's ask is declined
        c.vm.returnGatedQuestion(currentThread: a, modelContext: c.context)
        #expect(c.vm.prompt == "QUESTION-A", "A's decline returned another question")
        #expect(c.b.messages.contains { $0.id == c.phoneOnly.id }, "B's question left B")
        try await c.idle()
        #expect(c.places.value == ["phone"], "control: B's retry ran")
        #expect(a.sortedMessages.isEmpty, "A's question stayed in A")
        #expect(c.b.sortedMessages.first?.content == "PHONE-ONLY")
    }

    /// Round 11, item 5, as changed in round 13 (the maintainer's call, 2026-12-18): a release waits while an older
    /// turn runs (B's phone turn, streaming after the newest turn, A's, ended at its ask), then for A's ask, which lives
    /// only while A is open.
    @Test func aReleaseWaitsForAnOlderLiveTurn() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r11-5-release-any-live")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = Self.models(places: c.places, phone: latch)
        let heldChat = ChatThread()
        c.context.insert(heldChat)
        let held = Message(role: .user, content: "HELD", thread: heldChat)
        c.context.insert(held)
        try c.context.save()
        c.vm.heldSends.hold(messageID: held.id, threadID: heldChat.id, modelID: c.gemma)
        // A asks before B takes the engine: since round 14 a send while another chat streams is refused busy at once.
        let a = try await c.ask("QUESTION-A")
        c.retryB()
        await latch.entered()
        // A newer turn (C's send, refused busy) ends while B, older, still streams.
        c.vm.prompt = "QUESTION-C"
        var chatC: ChatThread?
        c.vm.generate(currentThread: &chatC, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        try #require(c.vm.generatingThreadID == nil && c.vm.replies.state(in: c.b.id).isEngineLive,
                     "precondition: the newest turn ended, the older one streams")
        #expect(c.vm.takeHeldRelease(activeModelID: c.gemma, installed: { _ in true }, in: c.context) == nil,
                "a release went out while an older turn was streaming")
        latch.open()
        for _ in 0..<150 where c.vm.replies.state(in: c.b.id).isLive { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!c.vm.replies.state(in: c.b.id).isLive, "control: B's turn ended")
        try #require(c.vm.heldBackTurn(in: a) != nil, "precondition: A's ask is still unanswered")
        #expect(c.vm.takeHeldRelease(activeModelID: c.gemma, installed: { _ in true }, in: c.context) == nil,
                "a release went out under the open chat's unanswered ask")
        c.vm.chatOpened(heldChat, session: c.session, modelContext: c.context)
        let release = c.vm.takeHeldRelease(activeModelID: c.gemma, installed: { _ in true }, in: c.context)
        #expect(release?.question.id == held.id, "an ask in a chat the user left blocked the release")
    }

    // MARK: Round 12

    /// One engine turn held open until the test opens it; ignores cancellation, as a slow phone decode does.
    final class Latched: GenerationTransport, @unchecked Sendable {
        private enum Gate { case closed, waiting(CheckedContinuation<Void, Never>), open }
        private let gate = LockedBox<Gate>(.closed)
        private let arrived = LockedBox<CheckedContinuation<Void, Never>?>(nil)
        private let hasArrived = LockedBox<Bool>(false)
        /// Thrown once the latch opens, in place of the answer.
        let failure = LockedBox<(any Error)?>(nil)
        /// Streamed before the latch: bytes came back, then the turn holds.
        let partialFirst = LockedBox<String?>(nil)
        /// Requests that reached the transport.
        let entries = LockedBox(0)

        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            entries.withValue { $0 += 1 }
            let waiter = hasArrived.withValue { (arrivedNow: inout Bool) -> CheckedContinuation<Void, Never>? in
                arrivedNow = true
                return arrived.withValue { (w: inout CheckedContinuation<Void, Never>?) in defer { w = nil }; return w }
            }
            if let partial = partialFirst.value { onPartialContent(partial) }
            waiter?.resume()
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let now = gate.withValue { (g: inout Gate) -> Bool in
                    if case .open = g { return true }
                    g = .waiting(cont)
                    return false
                }
                if now { cont.resume() }
            }
            if let failure = failure.value { throw failure }
            onPartialContent("phone answer")
            return TurnOutput(content: "phone answer")
        }

        /// Returns once a turn is inside the transport.
        func entered() async {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let now = hasArrived.withValue { (arrivedNow: inout Bool) -> Bool in
                    if !arrivedNow { arrived.value = cont }
                    return arrivedNow
                }
                if now { cont.resume() }
            }
        }

        func open() {
            let waiting = gate.withValue { (g: inout Gate) -> CheckedContinuation<Void, Never>? in
                defer { g = .open }
                if case .waiting(let cont) = g { return cont }
                return nil
            }
            waiting?.resume()
        }
    }

    /// The engine's background-time hook: each turn takes it just before prepareTurn, so it marks a turn as started.
    @MainActor final class TurnStartLatch: ReplyBackgroundScheduling {
        let continuedProcessingAvailable = false
        let bundleID = "ai.teemoon.tests"
        private(set) var begun = 0
        private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

        func submitContinued(identifier: String, title: StaticString, subtitle: StaticString,
                             launched: @escaping @MainActor (any ContinuedReplyTask) -> Void,
                             refused: @escaping @MainActor (Error?) -> Void) { refused(nil) }
        func beginGrace(name: String, onExpire: @escaping @MainActor () -> Void) -> Int? {
            begun += 1
            let ready = waiters.filter { $0.0 <= begun }
            waiters.removeAll { $0.0 <= begun }
            ready.forEach { $0.1.resume() }
            return begun
        }
        func endGrace(_ ticket: Int) {}
        func observeResignActive(_ handler: @escaping @MainActor () -> Void) -> Int? { nil }
        func stopObservingResignActive(_ token: Int) {}

        /// Returns once `n` turns have started.
        func turnsStarted(_ n: Int) async {
            guard begun < n else { return }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in waiters.append((n, cont)) }
        }
    }

    /// TwoChats' engine, with the phone model's turns going through `phone`.
    static func models(places: LockedBox<[String]>,
                       phone: Latched) -> (Provider, String, [WireMessage], TEEContext?, StreamCallbacks, [WireImage]) -> any LanguageModel {
        { provider, _, prior, _, events, _ in
            places.withValue { $0.append(provider.name) }
            let transport: any GenerationTransport = provider.isLocal ? phone : Counting()
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
    }

    /// Round 12, F1: a retry's ask in A refetched while the user opened B; the alert came up in B and "send anyway"
    /// dropped A's retry, then fell through and sent B's draft. The refetch now drops the ask when the open chat
    /// changed, and a "send anyway" for another chat's retry sends nothing.
    @Test func anAskForAnotherChatsRetrySendsNothingHere() async throws {
        let c = try twoChats("r12-f1-retry-ask")
        defer { c.never.cancel() }
        let a = ChatThread()
        c.context.insert(a)
        let question = Message(role: .user, content: "QUESTION-A", thread: a)
        question.timestamp = Date().addingTimeInterval(-10)
        c.context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: a)
        old.timestamp = Date().addingTimeInterval(-9)
        c.context.insert(old)
        try c.context.save()
        a.invalidateSortedMessages()
        // A's retry met the confirm gate (ChatView.retry holds it), and the refetch ran while B was opened.
        c.vm.holdRetryForAlert(question, effort: .chatDefault)
        try #require(c.vm.pendingRetry?.question.id == question.id, "precondition: A's retry waits for the alert")
        #expect(await c.vm.refetchBeforeAsk(session: c.session, tappedIn: a.id, openNow: { c.b.id }) == .drop,
                "A's ask would come up in B")
        #expect(c.vm.pendingRetry == nil)
        // Had it come up in B anyway: "send anyway" there sends neither A's retry nor B's draft.
        c.vm.holdRetryForAlert(question, effort: .chatDefault)
        c.vm.prompt = "DRAFT-B"
        var open: ChatThread? = c.b
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        try await c.idle()
        #expect(c.places.value.isEmpty, "something was sent from B")
        #expect(c.vm.prompt == "DRAFT-B", "B's draft was taken")
        #expect(c.b.sortedMessages.map(\.content) == ["PHONE-ONLY"])
        #expect(a.sortedMessages.map(\.content) == ["QUESTION-A", "old answer"])
        #expect(c.vm.pendingRetry == nil)
        // Opening another chat drops A's kept retry too; in A itself the same tap asks.
        c.vm.holdRetryForAlert(question, effort: .chatDefault)
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        #expect(c.vm.pendingRetry == nil, "B opened with A's retry still waiting for an alert")
        c.vm.holdRetryForAlert(question, effort: .chatDefault)
        #expect(await c.vm.refetchBeforeAsk(session: c.session, tappedIn: a.id, openNow: { a.id }) == .askNow,
                "control: the ask in its own chat")
        #expect(c.vm.pendingRetry?.question.id == question.id)
    }

    /// Round 12, F3 and the busy/ran split: two chats past prepareTurn at once; the second found the engine taken and
    /// failed silently after its gate. It now ends with a "nothing was sent" card, before the gate, and reads none of the
    /// other turn's engine state (its stop, its interrupted chat).
    @Test func aBusyEngineFailsTheTurnWithACard() async throws {
        let container = try TestStore.inMemory()
        let (store, session, llm, transport) = plainPlace()
        let vm = ChatViewModel.offline()
        let otherChat = UUID()
        llm.running = true            // another chat's turn
        llm.cancelled = true          // ... which its user stopped
        llm.interruptedThreadID = otherChat
        vm.prompt = "hello"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        let t = try #require(thread)
        #expect(transport.calls.value == 0)
        #expect(vm.lastError(in: t.id)?.userMessage.contains("nothing was sent") == true, "the busy turn failed silently")
        #expect(t.sortedMessages.map(\.content).first == "hello", "the question left the chat")
        #expect(t.sortedMessages.last?.statusRaw == "failed", "the busy turn read the other turn's stop")
        #expect(llm.interruptedThreadID == otherChat, "the busy turn cleared the other turn's resume")
        llm.running = false
    }

    /// Round 12, F3: a retry that found the engine taken replaced the reply before it knew; the reply stays.
    @Test func aBusyEngineKeepsTheReplyARetryReplaces() async throws {
        let container = try TestStore.inMemory()
        let (store, session, llm, transport) = plainPlace()
        let context = container.mainContext
        let t = ChatThread()
        context.insert(t)
        let question = Message(role: .user, content: "Q", thread: t)
        question.timestamp = Date().addingTimeInterval(-10)
        context.insert(question)
        let old = Message(role: .assistant, content: "OLD", thread: t)
        old.timestamp = Date().addingTimeInterval(-9)
        context.insert(old)
        try context.save()
        t.invalidateSortedMessages()
        let vm = ChatViewModel.offline()
        llm.running = true   // a turn that does not end on stop (its 1 s wait runs out)
        var thread: ChatThread? = t
        vm.retry(from: question, currentThread: &thread, modelContext: context, settings: AppSettings(),
                 providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 0)
        #expect(t.sortedMessages.map(\.content) == ["Q", "OLD"], "the busy retry deleted the reply it replaces")
        #expect(vm.lastError(in: t.id) != nil, "the busy retry failed silently")
        llm.running = false
    }

    /// The engine half: a turn on a busy engine is refused and marked busy, and sends nothing.
    @Test func aTurnOnABusyEngineIsMarkedBusy() async throws {
        let container = try TestStore.inMemory()
        let (store, _, llm, transport) = plainPlace()
        let t = ChatThread()
        container.mainContext.insert(t)
        container.mainContext.insert(Message(role: .user, content: "hi", thread: t))
        try container.mainContext.save()
        let provider = try #require(store.activeProvider)
        llm.running = true
        let busy = await llm.generateTurn(provider: provider, thread: t, systemPrompt: "",
                                          groundingAPIKey: nil, apiKey: "")
        #expect(busy.busy && busy.refused)
        #expect(transport.calls.value == 0)
        llm.running = false
        let ran = await llm.generateTurn(provider: provider, thread: t, systemPrompt: "",
                                         groundingAPIKey: nil, apiKey: "")
        #expect(!ran.busy && !ran.refused, "control: a free engine runs")
        #expect(transport.calls.value == 1)
    }

    /// A plain (non-attested) place with a counting transport.
    private func plainPlace() -> (ProviderStore, ConfidentialSession, ChatGeneration, Counting) {
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        return (store, ConfidentialSession(providers: store), llm, transport)
    }

    /// Round 12, F4: a turn retired while it waited in prepareTurn refused late, and its card landed on the chat whose
    /// newer turn had succeeded.
    @Test func aRetiredTurnsLateRefusalLeavesNoCard() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(20)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r12-f4-late-refusal")
        defer { c.never.cancel() }
        // Both in the past (round 15b): a question timed in the future sorted after the phone reply written now.
        c.phoneOnly.timestamp = Date().addingTimeInterval(-10)
        let cloud = Message(role: .user, content: "CLOUD-Q", thread: c.b)
        cloud.timestamp = Date().addingTimeInterval(-5)
        c.context.insert(cloud)
        try c.context.save()
        c.b.invalidateSortedMessages()
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var open: ChatThread? = c.b
        c.vm.retry(from: cloud, currentThread: &open, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm)
        await started.turnsStarted(1)   // the cloud turn waits in prepareTurn (TLS never answers)
        c.retryB()                      // the phone retry retires it
        try await c.idle()
        try #require(c.places.value == ["phone"] && c.b.sortedMessages.last?.statusRaw == "complete",
                     "control: the newer phone turn answered")
        try #require(c.vm.lastError(in: c.b.id) == nil, "precondition: no card yet")
        // The retired turn's wait ends on a hard verdict: it refuses.
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .failed("fingerprint mismatch")
        for _ in 0..<150 where c.session.lastE2EEFailReason == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(c.session.lastE2EEFailReason != nil, "precondition: the retired turn refused")
        #expect(c.vm.lastError(in: c.b.id) == nil, "a retired turn's refusal put its card on the chat")
        #expect(c.places.value == ["phone"])
    }

    /// Round 12, F5: opening a chat re-raised the kind stored when it asked. Nothing pending any more: the ask is
    /// dropped and the held-back question comes back, never a stale "still checking".
    @Test func anAskWithNothingPendingIsDroppedWhenItsChatOpens() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r12-f5-reread-kind")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        c.vm.askDismissed(in: a.id)
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        try #require(c.session.pendingKind == nil, "precondition: nothing is pending")
        c.vm.chatOpened(a, session: c.session, modelContext: c.context)
        #expect(!c.vm.askRaised(in: a.id), "a stale still-checking ask came back")
        #expect(c.vm.heldBackTurn(in: a) == nil, "A stays held back with no ask")
        // Round 14, M2: nobody tapped, so the question stays in A as an unsent question with its retry.
        #expect(c.vm.prompt == "", "an untapped decline moved the question into the composer")
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" }, "the question was lost")
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id)
        #expect(c.places.value.isEmpty, "opening the chat sent it")
    }

    /// Round 12, F6: `turns` kept every chat's state for good; a deleted chat's goes, then delete all's.
    @Test func deletedChatsLeaveNoTurnState() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r12-f6-prune")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        c.vm.returnGatedQuestion(currentThread: a, modelContext: c.context)
        c.retryB()
        try await c.idle()
        try #require(c.vm.turnChatIDs.isSuperset(of: [a.id, c.b.id]), "precondition: both chats have turn state")
        let aID = a.id, bID = c.b.id
        ThreadDeletion.delete(a, in: c.context)
        c.vm.chatOpened(nil, session: c.session, modelContext: c.context)   // the open chat went
        #expect(!c.vm.turnChatIDs.contains(aID), "a deleted chat kept its turn state")
        #expect(c.vm.turnChatIDs.contains(bID), "a chat that still exists lost its turn state")
        try ThreadDeletion.deleteAll(in: c.context, held: c.vm.heldSends)
        c.vm.chatOpened(nil, session: c.session, modelContext: c.context)
        #expect(c.vm.turnChatIDs.isEmpty, "delete all kept turn state")
    }

    /// Round 12, F7: a turn refused before any request read the session's optimistic "sealed" flag and marked its reply
    /// end-to-end encrypted.
    @Test func aTurnRefusedBeforeItsRequestIsNotMarkedSealed() async throws {
        let container = try TestStore.inMemory()
        let (store, session, never) = sessionWithTLSPending(vision: false)
        defer { never.cancel() }
        never.cancel()
        session.tlsTask = nil
        session.tlsAttestation = .verified
        try #require(!session.sendPending && session.sendPolicy == .allow, "precondition: the send goes straight out")
        try #require(session.currentTEEContext()?.e2eePeer != nil, "precondition: it would be sealed")
        let transport = Counting()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel.offline()
        vm.prompt = "what is this"
        vm.pendingImages = [ComposerImageTests.kept(1)]   // a model that can't see it: refused before any request
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        for _ in 0..<200 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        #expect(transport.calls.value == 0, "precondition: nothing went out")
        let reply = try #require(thread?.sortedMessages.last { $0.role == .assistant })
        #expect(reply.statusRaw == "failed")
        #expect(!reply.isE2EE, "a reply nothing was sent for is marked end-to-end encrypted")
    }

    /// Round 12: the engine's verdict sink is the turn's own. A's verdict that lands after B's turn started reaches A's
    /// sink, never B's.
    @Test func aLateVerdictReachesItsOwnTurn() async throws {
        let container = try TestStore.inMemory()
        let (store, _, llm, _) = plainPlace()
        let callbacks = LockedBox<[StreamCallbacks]>([])
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            callbacks.withValue { $0.append(events) }
            return TransportLanguageModel(transport: Counting(), priorMessages: prior, events: events)
        }
        let provider = try #require(store.activeProvider)
        let sinkA = LockedBox<Int>(0), sinkB = LockedBox<Int>(0)
        for (text, sink) in [("A", sinkA), ("B", sinkB)] {
            let t = ChatThread()
            container.mainContext.insert(t)
            container.mainContext.insert(Message(role: .user, content: text, thread: t))
            try container.mainContext.save()
            let turn = ChatGeneration.TurnContext(onReplyVerified: { _ in sink.withValue { $0 += 1 } })
            _ = await llm.generateTurn(provider: provider, thread: t, systemPrompt: "", groundingAPIKey: nil,
                                       apiKey: "", turn: turn)
        }
        try #require(callbacks.value.count == 2, "precondition: both turns ran")
        callbacks.value[0].onVerified?(.unverified(.gatewayTrustOnly(signingAddress: "0x0")))   // A's verdict, after B's turn
        for _ in 0..<100 where sinkA.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sinkA.value == 1, "A's late verdict did not reach A")
        #expect(sinkB.value == 0, "A's late verdict reached B's turn")
    }

    /// Round 12: ChatView's alert wiring reads only the view model: `askRaised(in:)` of the open chat raises it,
    /// opening a chat calls `chatOpened`, the alert going down calls `askDismissed(in:)`, and `e2eeAsk(in:)` draws it.
    @Test func theAlertFollowsTheOpenChat() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r12-alert-wiring")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        // A's ask is not B's alert: only askRaised(in:) puts it on screen. The drawn words are the session's (a
        // still-checking session reads the same in every chat), so they are not compared across chats (round 15b).
        #expect(!c.vm.askRaised(in: c.b.id), "A's ask came up in B")
        // A opens: its ask comes up, drawn as the still-checking ask.
        c.vm.askDismissed(in: a.id)
        c.vm.chatOpened(a, session: c.session, modelContext: c.context)
        #expect(c.vm.askRaised(in: a.id), "A's ask did not come up when A opened")
        #expect(c.vm.e2eeAsk(session: c.session, in: a.id).title == E2EESendChoice.stillCheckingTitle)
        // The alert goes down: the ask is not raised, and the turn stays held back for its answer.
        c.vm.askDismissed(in: a.id)
        #expect(!c.vm.askRaised(in: a.id))
        #expect(c.vm.heldBackTurn(in: a) != nil)
        // B opens: A's ask is declined, so nothing is raised there and ChatView drops its alert.
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        #expect(c.vm.heldBackTurn(in: a) == nil && !c.vm.askRaised(in: c.b.id))
    }

    // MARK: Round 13: an ask lives only while its chat is open; "send anyway" never waits (the maintainer's call,
    // 2026-12-18). Round 12's engine wait showed the other chat's reply in the waiting chat, stopped the wrong turn on
    // Stop, was no queue, never re-checked a chat deleted meanwhile, and a release retired an ask in its own chat.

    /// Leaving A declines its ask; an ask that lands while another chat is open never stands. Round 14, M2: nobody
    /// tapped either, so each question stays in its own chat as an unsent question with retry, and no composer changes.
    @Test func leavingAChatDeclinesItsAsk() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r13-leave-declines")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)
        #expect(c.vm.askRaised(in: a.id))
        c.vm.prompt = "DRAFT"
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        #expect(c.vm.heldBackTurn(in: a) == nil, "A's ask outlived leaving A")
        #expect(c.vm.raisedAsks.isEmpty)
        #expect(c.vm.prompt == "DRAFT", "A's question landed in B's composer")
        #expect(a.sortedMessages.map(\.content) == ["QUESTION-A"], "A's question left A")
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == a.sortedMessages.first?.id, "no retry on A's question")
        c.vm.chatOpened(a, session: c.session, modelContext: c.context)
        #expect(!c.vm.askRaised(in: a.id), "the declined ask came back")
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        c.vm.prompt = "QUESTION-C"
        var elsewhere: ChatThread?
        c.vm.generate(currentThread: &elsewhere, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        let chatC = try #require(elsewhere)
        #expect(c.vm.heldBackTurn(in: chatC) == nil, "an ask stood in a chat that is not open")
        #expect(c.vm.prompt == "", "C's question landed in B's composer")
        #expect(chatC.sortedMessages.map(\.content) == ["QUESTION-C"])
        #expect(c.vm.unsentQuestionID(in: chatC, providers: c.store) == chatC.sortedMessages.first?.id)
        #expect(c.places.value.isEmpty, "something was sent")
    }

    /// Round 14, M2: leave A while its send is still checking, the ask lands late, then a share replaces the draft.
    /// The question is still in A with its retry; it was never in a composer to lose.
    @Test func aLateAskAfterLeavingThenAShareLosesNothing() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r14-m2-late-ask-share")
        defer { c.never.cancel() }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        c.vm.chatOpened(thread, session: c.session, modelContext: c.context)
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)   // left before the gate settled
        try await c.idle()
        let a = try #require(thread)
        c.vm.prompt = "SHARED TEXT"   // takeShare replaces the draft
        #expect(c.vm.heldBackTurn(in: a) == nil && c.vm.raisedAsks.isEmpty)
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" }, "the question was lost")
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id, "no retry on A's question")
        #expect(c.places.value.isEmpty)
    }

    /// Round 14, M4: an ask that lands while a sheet covers the chat could never present. It is declined to the unsent
    /// row, never left pending: nothing refused silently, no release blocked.
    @Test func anAskUnderASheetIsDeclinedToAnUnsentRow() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r14-m4-covered")
        defer { c.never.cancel() }
        c.vm.askCovered = { true }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        c.vm.chatOpened(thread, session: c.session, modelContext: c.context)
        try await c.idle()
        let a = try #require(thread)
        #expect(c.vm.heldBackTurn(in: a) == nil, "a hidden ask stayed pending")
        #expect(!c.vm.askRaised(in: a.id) && !c.vm.replies.isLiveAnywhere)
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" })
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id)
        #expect(c.vm.prompt == "")
        #expect(c.places.value.isEmpty)
    }

    /// A hold in the open chat and an ask there: no release until the ask is answered.
    @Test func aHoldAndAnAskInOneChatReleaseOnlyAfterTheAnswer() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r13-hold-and-ask")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)
        let held = Message(role: .user, content: "HELD", thread: a)
        held.timestamp = Date().addingTimeInterval(-10)
        c.context.insert(held)
        try c.context.save()
        a.invalidateSortedMessages()
        c.vm.heldSends.hold(messageID: held.id, threadID: a.id, modelID: c.gemma)
        #expect(c.vm.takeHeldRelease(activeModelID: c.gemma, installed: { _ in true }, in: c.context) == nil,
                "A's hold went out under A's unanswered ask")
        c.vm.returnGatedQuestion(currentThread: a, modelContext: c.context)
        let release = c.vm.takeHeldRelease(activeModelID: c.gemma, installed: { _ in true }, in: c.context)
        #expect(release?.question.id == held.id, "the answered ask still held A's release")
    }

    /// "send anyway" while another chat streams: the busy card, nothing sent or deleted, and the other turn untouched.
    @Test func aConfirmedSendWhileAnotherChatStreamsIsRefusedBusy() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r13-confirm-busy")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = Self.models(places: c.places, phone: latch)
        // A asks before B takes the engine: since round 14 a send while another chat streams is refused busy at once.
        let a = try await c.ask("QUESTION-A")
        c.retryB()
        await latch.entered()
        let streaming = c.vm.replies.state(in: c.b.id)
        try #require(streaming.isEngineLive && c.llm.running, "precondition: B streams")
        c.vm.prompt = "DRAFT"
        let confirmed = c.session.confirmedDegrades
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        #expect(c.session.confirmedDegrades == confirmed, "round 14, L1: a refused tap was remembered as a confirmation")
        #expect(c.places.value == ["phone"], "A went out on a busy engine")
        let card = try #require(c.vm.lastError(in: a.id)?.userMessage, "the busy turn failed silently")
        #expect(card.contains("nothing was sent"), "\(card)")
        // Android parity (a): a refusal keeps the question in its chat with its retry; only a tapped cancel returns it.
        #expect(c.vm.prompt == "DRAFT", "a refusal moved the question into the composer")
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" }, "the question left its chat")
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id, "the retry is not the new question's")
        #expect(c.vm.heldBackTurn(in: a) == nil)
        // B's phone turn, started after A asked, holds the generating chat; the refused turn must not take it.
        #expect(c.vm.generatingThreadID != a.id, "a refused turn took the generating chat")
        #expect(c.vm.replies.state(in: c.b.id) == streaming && c.llm.running, "the refusal touched B's turn")
        #expect(c.vm.lastError(in: c.b.id) == nil)
        latch.open()
        for _ in 0..<150 where c.vm.replies.state(in: c.b.id).isLive { try await Task.sleep(for: .milliseconds(20)) }
        #expect(c.b.sortedMessages.last?.content == "phone answer", "B's reply was not its own")
        #expect(c.b.sortedMessages.last?.statusRaw == "complete")
        #expect(c.places.value == ["phone"])
    }

    /// Review item 6: a busy refusal cleared the session's last request, so B's sealed reply read as not sealed. Neither
    /// a confirmed send nor an ordinary one refused busy writes it.
    @Test func aBusyRefusalLeavesTheOtherTurnSealed() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r13-b-stays-sealed")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        c.session.beginRequest(expectingE2EE: true)   // B's sealed request is out on the engine
        c.llm.running = true
        defer { c.llm.running = false }
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        #expect(c.vm.lastError(in: a.id) != nil, "control: A was refused busy")
        #expect(c.session.lastRequestUsedE2EE == true, "A's busy refusal unsealed B's request")
        c.vm.prompt = "QUESTION-C"
        var other: ChatThread?
        c.vm.generate(currentThread: &other, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        #expect(other.flatMap { c.vm.lastError(in: $0.id) } != nil, "control: C was refused busy")
        #expect(c.session.lastRequestUsedE2EE == true, "C's busy refusal unsealed B's request")
        #expect(c.session.lastE2EEFailReason == nil)
        #expect(c.places.value.isEmpty)
    }

    /// The open chat is deleted with its ask up. Round 14, M1: its question came back in the composer. No request, no
    /// turn state, no live machine left to hold a release, nothing in the composer.
    @Test func deletingAChatWithAnOpenAskSendsNothing() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r13-delete-open-ask")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)
        let aID = a.id
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" })
        c.vm.prompt = "DRAFT"
        c.vm.holdRetryForAlert(question, effort: .chatDefault)
        // ChatsListView.deleteThread: chatWillDelete, the chat let go, the delete 1 s later.
        c.vm.chatDeleted(aID)
        #expect(!c.vm.turnChatIDs.contains(aID), "chatDeleted kept the chat's turn state")
        #expect(c.vm.pendingRetry == nil, "chatDeleted kept the chat's retry")
        c.vm.chatOpened(nil, session: c.session, modelContext: c.context)
        try await Task.sleep(for: .seconds(1))
        ThreadDeletion.delete(a, in: c.context)
        c.vm.chatOpened(nil, session: c.session, modelContext: c.context)
        #expect(c.vm.prompt == "DRAFT", "the deleted chat's question came into the composer")
        #expect(!c.vm.replies.isLiveAnywhere, "a deleted chat's ask stayed live")
        #expect(!c.vm.turnChatIDs.contains(aID))
        #expect(c.vm.raisedAsks.isEmpty)
        try await c.idle()
        #expect(c.places.value.isEmpty, "a deleted chat's question was sent")
    }

    /// Android review (a), checked on iOS (2026-12-18): a phone retry while near.ai is active, pending or refusing,
    /// reaches the phone, leaves near.ai's session as it was, and marks nothing end-to-end encrypted.
    @Test func aPhoneRetryLeavesTheActivePlacesSessionAlone() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        for refusing in [false, true] {
            let c = try twoChats("r13-phone-retry-session-\(refusing)")
            defer { c.never.cancel() }
            c.session.beginRequest(expectingE2EE: true)   // near.ai's own last request
            if refusing {
                c.never.cancel()
                c.session.tlsTask = nil
                c.session.tlsAttestation = .failed("fingerprint mismatch")
                try #require(c.session.sendPolicy != .allow, "precondition: near.ai refuses")
            } else {
                try #require(c.session.sendPending, "precondition: near.ai is still checking")
            }
            let policy = c.session.sendPolicy, count = c.session.e2eeMessageCount
            c.retryB()
            try await c.idle()
            #expect(c.places.value == ["phone"], "the retry did not reach the phone (refusing: \(refusing))")
            #expect(c.session.lastRequestUsedE2EE == true && c.session.lastE2EEFailReason == nil,
                    "the phone turn wrote near.ai's last request (refusing: \(refusing))")
            #expect(c.session.sendPolicy == policy && c.session.e2eeMessageCount == count)
            #expect(c.b.sortedMessages.allSatisfy { !$0.isE2EE }, "a phone row was marked end-to-end encrypted")
        }
    }

    // MARK: Round 14 (the maintainer's call, 2026-12-18)

    /// M3: two windows on one engine and session. A delete in one, then "send anyway" in the other for the ask in that
    /// chat: nothing is sent, nothing crashes, nothing is left live.
    @Test func aDeleteInOneWindowThenSendAnywayInAnotherSendsNothing() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r14-m3-two-windows")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)   // window 2 (c.vm) asks
        let aID = a.id
        // chatWillDelete reaches every window, the asking one included; the delete lands later.
        let window1 = ChatViewModel.offline()
        window1.chatDeleted(aID)
        c.vm.chatDeleted(aID)
        ThreadDeletion.delete(a, in: c.context)
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        try await c.idle()
        #expect(c.places.value.isEmpty, "a deleted chat's question was sent")
        c.vm.chatOpened(nil, session: c.session, modelContext: c.context)   // window 2's list lets the chat go
        #expect(!c.vm.replies.isLiveAnywhere && !c.vm.turnChatIDs.contains(aID), "the deleted chat's ask stayed")
    }

    /// L2: a turn past prepareTurn found the engine held by a phone turn (not the session's). near.ai's optimistic
    /// "sealed" was left set for a request that never went.
    @Test func aBusyRefusalPastPrepareDoesNotLeaveSealedSet() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(5)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r14-l2-optimistic")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = Self.models(places: c.places, phone: latch)
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        await started.turnsStarted(1)   // A waits in prepareTurn (TLS still checking)
        c.retryB()
        await latch.entered()           // B's phone turn holds the engine
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified   // A's gate settles: A goes on to the engine and finds it taken
        let a = try #require(thread)
        for _ in 0..<150 where c.vm.lastError(in: a.id) == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(c.vm.lastError(in: a.id)?.userMessage.contains("nothing was sent") == true,
                     "precondition: A was refused busy past its gate")
        #expect(c.session.lastRequestUsedE2EE == nil, "A's optimistic sealed flag outlived its refusal")
        latch.open()
        try await c.idle()
        #expect(c.places.value == ["phone"])
    }

    /// L4: a declined retry ask kept its held-back turn and drew no change (heldRevision): its row read stale.
    @Test func aDeclinedRetryAskClearsItsTurn() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r14-l4-retry-decline")
        defer { c.never.cancel() }
        let a = ChatThread()
        c.context.insert(a)
        let question = Message(role: .user, content: "QUESTION-A", thread: a)
        question.timestamp = Date().addingTimeInterval(-10)
        c.context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: a)
        old.timestamp = Date().addingTimeInterval(-9)
        c.context.insert(old)
        try c.context.save()
        a.invalidateSortedMessages()
        var open: ChatThread? = a
        c.vm.retry(from: question, currentThread: &open, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm)
        try await c.idle()
        try #require(c.vm.heldBackTurn(in: a) != nil, "precondition: the retry asks")
        let revision = c.vm.heldRevision
        c.vm.returnGatedQuestion(currentThread: a, modelContext: c.context)
        #expect(!c.vm.keepsAsk(in: a.id), "the declined retry kept its held-back turn")
        #expect(c.vm.heldRevision > revision, "the decline drew no change")
        #expect(a.sortedMessages.map(\.content) == ["QUESTION-A", "old answer"], "the decline touched the replies")
        #expect(c.places.value.isEmpty)
    }

    /// Round 14b, as changed in round 15: a question is marked only as it goes out sealed. Sent under near.ai, its ask
    /// declined with no tap: unsent, not sealed. Its retry, sent sealed, marks it; a busy-refused one is not marked.
    @Test func anUnsentQuestionIsNeverMarkedSealed() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r14b-unsent-not-sealed")
        defer { c.never.cancel() }
        var a: ChatThread? = try await c.ask("QUESTION-A", open: true)
        let chat = try #require(a)
        let question = try #require(chat.sortedMessages.first { $0.content == "QUESTION-A" })
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)   // no tap
        try #require(c.vm.unsentQuestionID(in: chat, providers: c.store) == question.id, "precondition: unsent")
        #expect(!question.isE2EE, "a question that was not sent reads as end-to-end encrypted")
        // Its retry goes out sealed: only that turn marks it.
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: SentBeforeConfirmedWiringTests.SealedAnswer(), priorMessages: prior,
                                   events: events)
        }
        c.vm.chatOpened(chat, session: c.session, modelContext: c.context)
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        try await c.idle()
        try #require(chat.sortedMessages.last?.isE2EE == true, "precondition: the retry went out sealed")
        #expect(question.isE2EE, "the sealed send did not mark its question")
        // A busy refusal leaves a fresh question unsent: not sealed either, though the session could seal.
        try #require(c.session.canSeal, "precondition: a tap now would once have marked the question sealed")
        c.llm.running = true
        defer { c.llm.running = false }
        var next: ChatThread? = chat
        c.vm.prompt = "QUESTION-BUSY"
        c.vm.generate(currentThread: &next, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        let busy = try #require(chat.sortedMessages.first { $0.content == "QUESTION-BUSY" })
        #expect(c.vm.lastError(in: chat.id) != nil, "control: refused busy")
        #expect(!busy.isE2EE, "a busy-refused question reads as end-to-end encrypted")
    }

    // MARK: Round 15 (the maintainer's call, 2026-12-18)

    /// M1: a confirmed turn in A refused at its gate after the user opened B put A's question in B's composer. It stays
    /// in A as an unsent question, and B's draft is untouched.
    @Test func aRefusedQuestionStaysInItsChatWhenAnotherIsOpen() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(600)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r15-m1-gate")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)   // confirmed: back in prepareTurn
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        c.vm.prompt = "DRAFT-B"
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .failed("fingerprint mismatch")   // the confirmed turn's gate now refuses
        try await c.idle()
        try #require(c.vm.heldBackTurn(in: a) == nil, "precondition: A's turn ended")
        #expect(c.vm.prompt == "DRAFT-B", "A's question landed in B's composer")
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" }, "A's question was lost")
        c.vm.chatOpened(a, session: c.session, modelContext: c.context)
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id, "A's question has no retry")
        #expect(c.places.value.isEmpty)
    }

    /// M1, busy: the confirmed turn in A finds B's phone turn on the engine after the user opened B. A's question stays
    /// in A and the card does not say it is in the composer.
    @Test func aBusyQuestionStaysInItsChatWhenAnotherIsOpen() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(600)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r15-m1-busy")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = Self.models(places: c.places, phone: latch)
        let a = try await c.ask("QUESTION-A", open: true)
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)   // confirmed: back in prepareTurn
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        c.vm.prompt = "DRAFT-B"
        c.retryB()
        await latch.entered()
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified   // A goes on to the engine and finds B's turn on it
        for _ in 0..<150 where c.vm.lastError(in: a.id) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let card = try #require(c.vm.lastError(in: a.id)?.userMessage, "precondition: A was refused busy")
        #expect(!card.contains("composer"), "the card says the question is in the composer: \(card)")
        #expect(c.vm.prompt == "DRAFT-B", "A's question landed in B's composer")
        #expect(a.sortedMessages.contains { $0.content == "QUESTION-A" }, "A's question was lost")
        latch.open()
        try await c.idle()
        #expect(c.places.value == ["phone"])
    }

    /// M2: 14b cleared the flag of a question that went out sealed if its turn was cut off. It is marked as it goes out
    /// (mid-stream here), and a question whose ask was never answered reads unsealed in a fresh read of the store.
    @Test func aSealedSendIsMarkedAsItGoesAndAnAskedOneIsNot() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let asked = try twoChats("r15-m2-asked")
        defer { asked.never.cancel() }
        let pending = try await asked.ask("QUESTION-ASKED")
        let askedID = try #require(pending.sortedMessages.first { $0.content == "QUESTION-ASKED" }).id
        let reread = ModelContext(asked.container)   // a fresh view of the store, as after a kill while asked
        let row = try #require(try reread.fetch(FetchDescriptor<Message>()).first { $0.id == askedID })
        #expect(!row.isE2EE, "a question still asked reads as sent sealed")

        let c = try twoChats("r15-m2-midstream")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat)
        question.timestamp = Date().addingTimeInterval(-10)
        c.context.insert(question)
        try c.context.save()
        chat.invalidateSortedMessages()
        let questionID = question.id
        let retried = Date()
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        await latch.entered()   // on the wire, sealed; a kill now leaves the store as it is
        let stored = try #require(try ModelContext(c.container).fetch(FetchDescriptor<Message>()).first { $0.id == questionID })
        #expect(stored.isE2EE, "a question that went out sealed is not stored marked until its turn ends")
        // Round 16, item 2: an incident window reads the time; the retry asked it now.
        #expect(stored.timestamp >= retried, "the sealed retry kept its first send's time")
        latch.open()
        try await c.idle()
        #expect(question.isE2EE)
    }

    /// L1: the engine's holder was per view model. Window 2 waits in prepareTurn; window 1 takes the engine with a sealed
    /// request; window 2 reaches its gate, is refused busy, and must leave window 1's request sealed.
    @Test func theEngineHolderIsTheEnginesNotAWindows() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(2)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        // Window 2 sleeps in its settle wait; window 1, with nothing pending, goes straight to the engine.
        let poll = ConfidentialSession.verifierSettlePoll
        ConfidentialSession.verifierSettlePoll = .seconds(1)
        defer { ConfidentialSession.verifierSettlePoll = poll }
        let c = try twoChats("r15-l1-holder")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        c.vm.prompt = "W2"
        var t2: ChatThread?
        c.vm.generate(currentThread: &t2, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        await started.turnsStarted(1)   // window 2 waits in prepareTurn
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let window1 = ChatViewModel.offline()
        window1.prompt = "W1"
        var t1: ChatThread?
        window1.generate(currentThread: &t1, modelContext: c.context, settings: c.settings, providers: c.store,
                         session: c.session, llm: c.llm)
        await latch.entered()
        #expect(c.llm.engineHolder?.ownsSession == true, "window 1's sealed turn is not visible on the engine")
        try await c.idle()
        let w2 = try #require(t2)
        try #require(c.vm.lastError(in: w2.id)?.userMessage.contains("nothing was sent") == true,
                     "precondition: window 2 reached its gate after window 1 took the engine")
        #expect(c.session.lastRequestUsedE2EE == true, "window 2's refusal unsealed window 1's request")
        latch.open()
        for _ in 0..<150 where window1.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(c.llm.engineHolder == nil)
    }

    /// L2: a delete tapped while the chat's turn was still checking: the delete lands a second later, and the turn went
    /// out in between. It never sends.
    @Test func aDeleteTappedWhileCheckingSendsNothing() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(2)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r15-l2-delete-tapped")
        defer { c.never.cancel() }
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        c.vm.chatOpened(thread, session: c.session, modelContext: c.context)
        await started.turnsStarted(1)   // waiting in prepareTurn
        let a = try #require(thread)
        c.vm.chatDeleted(a.id)          // tapped; ThreadDeletion lands later
        c.vm.chatOpened(nil, session: c.session, modelContext: c.context)
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        try await c.idle()
        #expect(c.places.value.isEmpty, "a chat whose delete was tapped sent its question")
    }

    // MARK: Round 16 (the maintainer's call, 2026-12-18)

    /// Item 1: a refused gateway pin read the optimistic "sealed" before finishTurn cleared it: the reply and question
    /// ended marked though nothing was sent.
    @Test func aRefusedPinEndsUnsealed() async throws {
        let c = try twoChats("r16-1-pin")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let pin = Latched()
        pin.failure.value = GatewayPinRefused()
        pin.open()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: pin, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        let id = try #require(thread).id
        let rows = try ModelContext(c.container).fetch(FetchDescriptor<Message>()).filter { $0.thread?.id == id }
        try #require(rows.contains { $0.role == .assistant }, "precondition: the refused turn left its reply row")
        #expect(rows.allSatisfy { !$0.isE2EE }, "a pin-refused turn is stored as sent sealed")
    }

    /// Item 5: on the stand-in store a release cleared the hold of a question it could not find.
    @Test func noReleaseOnTheStandInStore() async throws {
        let c = try twoChats("r16-5-stand-in-release")
        defer { c.never.cancel() }
        let heldChat = ChatThread()
        c.context.insert(heldChat)
        let held = Message(role: .user, content: "HELD", thread: heldChat)
        c.context.insert(held)
        try c.context.save()
        c.vm.heldSends.hold(messageID: held.id, threadID: heldChat.id, modelID: c.gemma)
        let before = TeemoonApp.storeOpenFailure
        TeemoonApp.storeOpenFailure = "the store did not open"
        defer { TeemoonApp.storeOpenFailure = before }
        let standIn = try TestStore.inMemory()
        #expect(c.vm.takeHeldRelease(activeModelID: c.gemma, installed: { _ in true }, in: standIn.mainContext) == nil)
        #expect(c.vm.heldSends.all.flatMap(\.messageIDs).contains(held.id), "the stand-in store cleared a hold")
    }

    /// M1, would-go-plain: A's tier resolves third-party while A checks and B is open. A's question stays in A.
    @Test func aQuestionThatWouldGoPlainStaysInItsChat() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(2)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        // Its own model id: the tier this test flips is read by no other test.
        let model = "z-ai/plain-\(UUID().uuidString.prefix(8).lowercased())"
        let c = try twoChats("r16-m1-plain", model: model)
        defer { c.never.cancel() }
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        c.vm.chatOpened(thread, session: c.session, modelContext: c.context)
        await started.turnsStarted(1)
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)
        c.vm.prompt = "DRAFT-B"
        NearAIModelCatalog.recordTiers([model: .teeThirdParty])   // the turn may no longer go sealed
        try await c.idle()
        let a = try #require(thread)
        #expect(c.vm.prompt == "DRAFT-B", "A's question landed in B's composer")
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" }, "A's question was lost")
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id)
        #expect(c.places.value.isEmpty, "it went out plain")
    }

    /// M2: a stale gate (a newer turn took the chat while this one checked) takes its mark back.
    @Test func aStaleGateTakesItsMarkBack() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(20)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        // The retired turn sleeps through the switch to the phone and back (a poll would see nothing pending on the
        // phone and let it go on without the session).
        let poll = ConfidentialSession.verifierSettlePoll
        ConfidentialSession.verifierSettlePoll = .seconds(2)
        defer { ConfidentialSession.verifierSettlePoll = poll }
        let c = try twoChats("r16-m2-stale")
        defer { c.never.cancel() }
        c.phoneOnly.timestamp = Date().addingTimeInterval(-10)
        let cloud = Message(role: .user, content: "CLOUD-Q", thread: c.b)
        cloud.timestamp = Date().addingTimeInterval(-5)
        c.context.insert(cloud)
        try c.context.save()
        c.b.invalidateSortedMessages()
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var open: ChatThread? = c.b
        c.vm.retry(from: cloud, currentThread: &open, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm)
        await started.turnsStarted(1)   // the cloud turn checks
        try await Task.sleep(for: .milliseconds(300))   // inside its settle wait, asleep for the poll
        // Round 21: retired by a retry of the SAME question on the phone, so CLOUD-Q stays the newest question on the
        // cloud's wire and the retired turn reaches its gate. (B's phone-only retry moved PHONE-ONLY after it, and the
        // retired turn was refused before its gate.) Back on near.ai, the retired turn owns the session again.
        let near = try #require(c.store.activeProvider)
        let phone = try #require(c.store.providers.first { $0.localModelID == c.gemma })
        c.store.currentProviderID = phone.id.uuidString
        c.vm.retry(from: cloud, currentThread: &open, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm)
        try await c.idle()
        try #require(c.places.value == ["phone"], "control: the phone retry answered")
        c.store.currentProviderID = near.id.uuidString
        // What the app's switch does (`clearDerivedState`), which this rig has no hook for: the phone's answer is no evidence about near.ai.
        c.session.lastRequestUsedE2EE = nil
        let stale = c.vm.replies.staleGates
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified   // the retired turn's gate passes sealed, and is stale
        for _ in 0..<400 where c.vm.replies.staleGates == stale { try await Task.sleep(for: .milliseconds(20)) }
        try #require(c.vm.replies.staleGates > stale, "control: the retired turn never reached its gate")
        #expect(!cloud.isE2EE, "a stale gate left its mark on a question it never sent")
        #expect(c.places.value == ["phone"])
    }

    /// M2, "send anyway": the confirmed turn is marked as it goes out (mid-stream), never at the tap.
    @Test func aConfirmedSendIsMarkedAsItGoes() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(400)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r16-m2-send-anyway")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        let a = try await c.ask("QUESTION-A", open: true)
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" })
        #expect(!question.isE2EE, "marked at the tap")
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        await latch.entered()
        #expect(question.isE2EE, "the confirmed send went out sealed unmarked")
        latch.open()
        try await c.idle()
    }

    /// M2, Think Harder: marked at its gate, it still takes its time from the end of the turn (the incident window).
    @Test func aSealedThinkHarderIsRestampedAtItsEnd() async throws {
        let c = try twoChats("r16-m2-think-harder")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: SentBeforeConfirmedWiringTests.SealedAnswer(), priorMessages: prior,
                                   events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat)
        question.timestamp = Date().addingTimeInterval(-10)
        c.context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: chat)
        old.timestamp = Date().addingTimeInterval(-9)
        c.context.insert(old)
        try c.context.save()
        chat.invalidateSortedMessages()
        let asked = Date()
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm, effort: .thinkHarder)
        try await c.idle()
        try #require(chat.sortedMessages.last?.statusRaw == "complete", "precondition: the Think Harder answered")
        #expect(question.isE2EE)
        #expect(question.timestamp >= asked, "the sealed Think Harder kept the old time")
        #expect(chat.sortedMessages.last?.role == .assistant, "the new reply sorts above its question")
    }

    /// Covered on open: a chat opened under a sheet declines its own held-back ask to the unsent row.
    @Test func anAskReopenedUnderASheetIsDeclined() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r16-covered-open")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A")
        c.vm.askDismissed(in: a.id)
        c.vm.askCovered = { true }
        c.vm.chatOpened(a, session: c.session, modelContext: c.context)
        #expect(!c.vm.askRaised(in: a.id) && c.vm.heldBackTurn(in: a) == nil, "a covered ask stayed pending")
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" })
        #expect(c.vm.unsentQuestionID(in: a, providers: c.store) == question.id)
        #expect(c.vm.prompt == "")
    }

    #if canImport(UIKit)
    /// The probe: nothing presented over the key window reads false; a presented controller reads true.
    @Test func theProbeSeesAPresentedController() async throws {
        let root = try #require(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController, "no key window in the test host")
        try #require(root.presentedViewController == nil, "precondition: nothing presented yet")
        #expect(!PresentationProbe.somethingPresented())
        root.present(UIViewController(), animated: false)
        defer { root.dismiss(animated: false) }
        #expect(PresentationProbe.somethingPresented(), "a presented controller was not seen")
    }
    #endif

    // MARK: Round 17: a sealed mark is taken back only when the turn provably sent nothing (the maintainer's call,
    // 2026-12-18): over-counting is safe for the incident filter, under-counting is not.

    /// Request 1 asks for a search; request 2 is pin-refused. Request 1 went out sealed: nothing is taken back.
    final class ToolThenPin: GenerationTransport, @unchecked Sendable {
        let calls = LockedBox<Int>(0)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.value += 1
            if calls.value == 1 {
                var call = ToolCallState(); call.id = "c1"; call.name = "web_search"
                call.arguments = #"{"query":"q"}"#
                var out = TurnOutput(content: "", toolCalls: [0: call])
                out.report.isE2EEActive = true   // request 1 went out sealed, as a real sealed transport reports
                return out
            }
            throw GatewayPinRefused()
        }
    }

    @Test func aPinRefusalAfterAToolRoundKeepsTheMark() async throws {
        let c = try twoChats("r17-f2-tool-then-pin")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let transport = ToolThenPin()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        try #require(transport.calls.value == 2, "precondition: a second request followed the tool round")
        let id = try #require(thread).id
        // Android parity (b): nor does it say nothing was sent, or clear the session's sealed state.
        #expect(c.vm.lastError(in: id)?.userMessage.contains("nothing was sent") == false, "the card says nothing was sent")
        #expect(c.session.lastRequestUsedE2EE == true, "a later request's refusal cleared the sealed state")
        let rows = try ModelContext(c.container).fetch(FetchDescriptor<Message>()).filter { $0.thread?.id == id }
        try #require(rows.contains { $0.role == .assistant }, "precondition: the reply row")
        #expect(rows.allSatisfy { $0.isE2EE }, "a turn whose first request went out sealed was unmarked")
    }

    /// Round 18, F1 (replaces round 17's re-timing): a question sealed at T1 keeps T1. Its retry, sealed now, is
    /// recorded by its own reply row, made, marked and timed at the gate: a fresh read mid-stream finds both.
    @Test func aResentSealedRetryKeepsItsTimeAndRecordsItsSendOnTheReply() async throws {
        let c = try twoChats("r18-f1-resent")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let latch = Latched()
        latch.partialFirst.value = "partial"
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let t1 = Date().addingTimeInterval(-3_600)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat, isE2EE: true)
        question.timestamp = t1
        c.context.insert(question)
        try c.context.save()
        chat.invalidateSortedMessages()
        let chatID = chat.id
        let sent = Date()
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        await latch.entered()
        let rows = try ModelContext(c.container).fetch(FetchDescriptor<Message>()).filter { $0.thread?.id == chatID }
        let stored = try #require(rows.first { $0.content == "QUESTION-A" })
        #expect(stored.isE2EE && stored.timestamp == t1, "the sealed question lost its first send's time")
        #expect(rows.contains { $0.role == .assistant && $0.isE2EE && $0.timestamp >= sent },
                "the retry's sealed send has no row of its own, timed at the send")
        latch.open()
        try await c.idle()
    }

    /// Days around now as an incident's window strings.
    private static func day(_ offset: Int) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date().addingTimeInterval(Double(offset) * 86_400))
    }

    private static func nearIncident(from: Int, to: Int?) -> AuditIndex.Incident {
        AuditIndex.Incident(status: to == nil ? "open" : "closed", summary: nil, scope: [.init(kind: "provider", id: "nearai")],
                            window: .init(from: day(from), to: to.map(day)), sources: nil)
    }

    /// Round 18, F1: a question sealed inside a closed window, retried now, still marks its chat.
    @Test func aRetriedQuestionSealedInAClosedWindowStillMarksItsChat() async throws {
        let c = try twoChats("r18-f1-closed-window")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: SentBeforeConfirmedWiringTests.SealedAnswer(), priorMessages: prior,
                                   events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat, isE2EE: true)
        question.timestamp = Date().addingTimeInterval(-30 * 86_400)   // inside the closed window below
        c.context.insert(question)
        try c.context.save()
        chat.invalidateSortedMessages()
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        try await c.idle()
        try #require(chat.sortedMessages.last?.statusRaw == "complete", "precondition: the retry answered")
        let incidents = ["incidents/closed.md": Self.nearIncident(from: -40, to: -20)]
        #expect(ExposureFilter.divider(chat.sortedMessages, incidents: incidents, now: Date()) != nil,
                "the retry moved the sealed question out of the window it was sent in")
    }

    /// Round 18, F1, the reverse: sealed at T1 before an open window, retried now and killed mid-stream: the chat is
    /// found through the retry's own reply row.
    @Test func aRetryKilledInAnOpenWindowIsFoundThroughItsReply() async throws {
        let c = try twoChats("r18-f1-open-window")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat, isE2EE: true)
        question.timestamp = Date().addingTimeInterval(-30 * 86_400)   // before the open window below
        c.context.insert(question)
        try c.context.save()
        chat.invalidateSortedMessages()
        let chatID = chat.id
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        await latch.entered()   // a kill now leaves the store as it is
        let rows = try ModelContext(c.container).fetch(FetchDescriptor<Message>()).filter { $0.thread?.id == chatID }
        let incidents = ["incidents/open.md": Self.nearIncident(from: -1, to: nil)]
        #expect(ExposureFilter.divider(rows, incidents: incidents, now: Date()) != nil,
                "a sealed retry killed mid-stream left no row in the open window")
        latch.open()
        try await c.idle()
    }

    /// F3: a sealed Think Harder killed after its first bytes: the question and the reply it supersedes are timed at the
    /// send, in order, in a fresh read.
    @Test func aSealedThinkHarderIsTimedAtItsGate() async throws {
        let c = try twoChats("r17-f3-think-harder")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let latch = Latched()
        latch.partialFirst.value = "partial"
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat)
        question.timestamp = Date().addingTimeInterval(-3_600)
        c.context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: chat)
        old.timestamp = Date().addingTimeInterval(-3_599)
        c.context.insert(old)
        try c.context.save()
        chat.invalidateSortedMessages()
        let questionID = question.id, oldID = old.id
        let sent = Date()
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm, effort: .thinkHarder)
        await latch.entered()   // a kill now leaves the store as it is
        let rows = try ModelContext(c.container).fetch(FetchDescriptor<Message>())
        let storedQuestion = try #require(rows.first { $0.id == questionID })
        #expect(storedQuestion.isE2EE && storedQuestion.timestamp >= sent, "the sealed Think Harder is not timed at its send")
        if let storedOld = rows.first(where: { $0.id == oldID }) {
            #expect(storedOld.timestamp > storedQuestion.timestamp, "the superseded reply sorts above its question")
        }
        latch.open()
        try await c.idle()
    }

    /// Round 18, F4 (round 17's, under the corrected rule): a question unsealed until its "send anyway" goes out
    /// sealed is timed at that send, not at the tap or the confirm; nothing moves at the confirm itself.
    @Test func sendAnywayTakesTheConfirmsTime() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(300)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r17-f4-confirm-time")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        let a = try await c.ask("QUESTION-A", open: true)
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" })
        let tapped = question.timestamp
        let confirmed = Date()
        try #require(tapped < confirmed, "precondition: tapped before the confirm")
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        #expect(question.timestamp == tapped, "the confirm moved the question before anything was sent")
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        await latch.entered()
        #expect(question.isE2EE && question.timestamp >= confirmed, "the sealed send kept the tap's time")
        latch.open()
        try await c.idle()
    }

    // MARK: Round 19

    /// A sealed thread with an old question and answer, for Think Harder.
    private func sealedChatWithAnAnswer(_ c: TwoChats) throws -> (ChatThread, Message) {
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let chat = ChatThread()
        c.context.insert(chat)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat)
        question.timestamp = Date().addingTimeInterval(-3_600)
        c.context.insert(question)
        let old = Message(role: .assistant, content: "old answer", thread: chat)
        old.timestamp = Date().addingTimeInterval(-3_599)
        c.context.insert(old)
        try c.context.save()
        chat.invalidateSortedMessages()
        return (chat, question)
    }

    /// 1: a produced sealed Think Harder had its reply restamped at the end, losing the gate time that records the send.
    @Test func aProducedSealedThinkHarderKeepsItsGateTime() async throws {
        let c = try twoChats("r19-1-th-gate-time")
        defer { c.never.cancel() }
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        let (chat, question) = try sealedChatWithAnAnswer(c)
        var a: ChatThread? = chat
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm, effort: .thinkHarder)
        await latch.entered()
        try await Task.sleep(for: .milliseconds(50))
        let opened = Date()
        latch.open()
        try await c.idle()
        let reply = try #require(chat.sortedMessages.last)
        try #require(reply.role == .assistant && reply.statusRaw == "complete", "precondition: the Think Harder answered")
        #expect(reply.isE2EE && reply.timestamp < opened, "the sealed reply lost its gate time")
        #expect(reply.timestamp > question.timestamp, "the reply sorts above its question")
    }

    /// 2: a retry's commit deleted a row the gate had kept by reference; reading it trapped. A fresh send refused by the
    /// pin, then its retry refused again: nothing traps and the question ends unmarked.
    @Test func aPinRefusedRetryAfterAPinRefusedSendDoesNotTrap() async throws {
        let c = try twoChats("r19-2-deleted-rows")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let pin = Latched()
        pin.failure.value = GatewayPinRefused()
        pin.open()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: pin, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        let chat = try #require(thread)
        let question = try #require(chat.sortedMessages.first { $0.content == "QUESTION-A" })
        try #require(pin.entries.value == 1, "precondition: the send reached the transport")
        c.session.pinRefusedRecordKey = nil   // the record refetched: the retry goes out sealed again
        c.vm.retry(from: question, currentThread: &thread, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm)
        try await c.idle()
        try #require(pin.entries.value == 2, "precondition: the retry reached the transport, past its commit")
        #expect(!question.isE2EE, "a question nothing was sent for is marked")
        #expect(chat.sortedMessages.allSatisfy { !$0.isE2EE })
    }

    /// 5: the gate's save failed open (the request went anyway). It fails closed: nothing goes, the question stays
    /// with its retry.
    @Test func aGateThatCannotSaveSendsNothing() async throws {
        let c = try twoChats("r19-5-save-fails")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        struct SaveFailed: Error {}
        c.vm.saveGate = { _ in throw SaveFailed() }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        try await c.idle()
        let chat = try #require(thread)
        let question = try #require(chat.sortedMessages.first { $0.content == "QUESTION-A" })
        #expect(c.places.value.isEmpty, "a send whose record could not be saved went out")
        #expect(!question.isE2EE)
        #expect(c.vm.lastError(in: chat.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
        #expect(c.vm.errorRetryQuestionID(in: chat, providers: c.store) == question.id, "no retry on the question")
    }

    /// Round 37, 2: a turn retired while its gate's save failed returned before putting its own seal and time back, so
    /// the newer turn's save wrote them: an unsent question read as sealed, its time moved. They go back first, and
    /// nothing of the newer turn is touched (no card, still live).
    @Test func aRetiredTurnsFailedGateSaveRestoresItsMarksAndLeavesTheNewerTurn() async throws {
        let c = try twoChats("r37-retired-gate-save")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        struct SaveFailed: Error {}
        let chatBox = LockedBox<ChatThread?>(nil)
        let newerBox = LockedBox<ReplyGeneration?>(nil)
        let vm = c.vm, context = c.context
        c.vm.saveGate = { _ in
            // A newer turn takes the chat while the gate saves: this turn is retired, then its save fails.
            if let chat = chatBox.value {
                let newer = vm.replies.newGeneration()
                vm.replies.handle(.retry(newer, place: .remote, replaces: [], restorable: false), in: chat, context: context)
                newerBox.value = newer
            }
            throw SaveFailed()
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        let chat = try #require(thread)
        let question = try #require(chat.messages.first { $0.content == "QUESTION-A" })
        let askedAt = question.timestamp
        chatBox.value = chat
        try await c.idle()
        let newer = try #require(newerBox.value, "precondition: the gate's save ran")
        #expect(c.vm.replies.live(in: chat.id) == newer, "the newer turn was ended")
        #expect(c.vm.lastError(in: chat.id) == nil, "a retired turn's failed save put its card on the chat")
        #expect(!question.isE2EE, "an unsent question kept the retired turn's seal")
        #expect(question.timestamp == askedAt, "an unsent question kept the retired turn's time")
        #expect(c.places.value.isEmpty)
    }

    /// Round 37, 7: the gate's save landed (the question sealed on disk), the send provably went nowhere, and the
    /// take-back's save failed and was rolled back: after a relaunch the unsent question read sealed. The take-back
    /// stays pending and the next save that lands writes it.
    @Test func aTakeBackWhoseSaveFailsLandsWithTheNextSave() async throws {
        let c = try twoChats("r37-take-back-pending")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        struct SaveFailed: Error {}
        let pin = Latched()
        pin.failure.value = GatewayPinRefused()
        pin.open()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: pin, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        let chat = try #require(thread)
        c.vm.replies.save = { _ in throw SaveFailed() }   // the gate's own save lands; every reply-row save after fails
        try await c.idle()
        try #require(pin.entries.value == 1, "precondition: the send reached the transport and was refused")
        c.vm.replies.save = { try $0.save() }
        try c.context.save()   // the store is back
        let chatID = chat.id
        let stored = try ModelContext(c.container).fetch(FetchDescriptor<Message>()).filter { $0.thread?.id == chatID }
        let question = try #require(stored.first { $0.content == "QUESTION-A" })
        #expect(!question.isE2EE, "an unsent question reads sealed after a relaunch")
        #expect(!stored.contains { $0.role == .assistant && $0.isE2EE && $0.content.isEmpty }, "an empty sealed row stayed")
    }

    /// 7: a sealed Think Harder stopped after its first text left its gate row reading "didn't finish"; it reads
    /// "stopped".
    @Test func aStoppedSealedThinkHarderRowReadsStopped() async throws {
        let c = try twoChats("r19-7-stopped-row")
        defer { c.never.cancel() }
        let latch = Latched()
        latch.partialFirst.value = "partial"
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        let (chat, question) = try sealedChatWithAnAnswer(c)
        let oldID = try #require(chat.sortedMessages.last).id
        var a: ChatThread? = chat
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm, effort: .thinkHarder)
        await latch.entered()
        for _ in 0..<100 where c.llm.output != "partial" { try await Task.sleep(for: .milliseconds(10)) }
        try #require(c.llm.output == "partial", "precondition: the text arrived before the stop")
        c.llm.stop()
        latch.open()
        try await c.idle()
        let made = try #require(chat.sortedMessages.first { $0.role == .assistant && $0.id != oldID },
                                "precondition: the gate's row")
        #expect(made.isE2EE)
        #expect(made.statusRaw == "stopped", "the stopped Think Harder's row reads \(made.statusRaw ?? "nil")")
    }

    // MARK: Round 20

    /// Background time that the test ends by hand.
    @MainActor final class ExpiringScheduler: ReplyBackgroundScheduling {
        let continuedProcessingAvailable = false
        let bundleID = "ai.teemoon.tests"
        private(set) var expire: (@MainActor () -> Void)?
        func submitContinued(identifier: String, title: StaticString, subtitle: StaticString,
                             launched: @escaping @MainActor (any ContinuedReplyTask) -> Void,
                             refused: @escaping @MainActor (Error?) -> Void) { refused(nil) }
        func beginGrace(name: String, onExpire: @escaping @MainActor () -> Void) -> Int? { expire = onExpire; return 1 }
        func endGrace(_ ticket: Int) {}
        func observeResignActive(_ handler: @escaping @MainActor () -> Void) -> Int? { nil }
        func stopObservingResignActive(_ token: Int) {}
    }

    /// F2: a sealed Think Harder cut off by iOS's background limit is not the user's stop: its row reads "didn't
    /// finish".
    @Test func aBackgroundExpiredSealedThinkHarderRowDidNotFinish() async throws {
        let c = try twoChats("r20-f2-expired")
        defer { c.never.cancel() }
        let latch = Latched()
        latch.partialFirst.value = "partial"
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        let background = ExpiringScheduler()
        c.llm.backgroundScheduler = background
        let (chat, question) = try sealedChatWithAnAnswer(c)
        let oldID = try #require(chat.sortedMessages.last).id
        var a: ChatThread? = chat
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm, effort: .thinkHarder)
        await latch.entered()
        for _ in 0..<100 where c.llm.output != "partial" { try await Task.sleep(for: .milliseconds(10)) }
        try #require(c.llm.output == "partial", "precondition: the text arrived before the expiry")
        let expire = try #require(background.expire, "precondition: the turn took background time")
        expire()
        latch.open()
        try await c.idle()
        let made = try #require(chat.sortedMessages.first { $0.role == .assistant && $0.id != oldID })
        #expect(made.statusRaw == "interrupted", "an expired turn's row reads \(made.statusRaw ?? "nil")")
    }

    /// F5: a retry's commit deleted the reply it replaces before its gate's save; the save failed and the reply was
    /// gone. The save comes first: a failing one keeps the reply.
    @Test func aFailedGateSaveKeepsTheReplyARetryReplaces() async throws {
        let c = try twoChats("r20-f5-keep-reply")
        defer { c.never.cancel() }
        let (chat, question) = try sealedChatWithAnAnswer(c)
        struct SaveFailed: Error {}
        c.vm.saveGate = { _ in throw SaveFailed() }
        var a: ChatThread? = chat
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        try await c.idle()
        #expect(c.places.value.isEmpty, "the retry went out")
        #expect(chat.sortedMessages.contains { $0.content == "old answer" }, "the reply the retry replaces is gone")
        #expect(!question.isE2EE)
        #expect(c.vm.lastError(in: chat.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
    }

    /// Round 35, 1: a sealed Think Harder whose second gate save fails, with the store refusing every save: its gate row
    /// was dropped through a pre-save that failed, so it stayed pending and unmapped while the failure wrote a second
    /// row. A Think Harder that produced nothing ends restored (ReplyMachine: only the last-request card), so it leaves
    /// no new row at all, also once the store recovers.
    @Test func aThinkHarderWhoseSecondGateSaveFailsLeavesNoNewRow() async throws {
        let c = try twoChats("r35-second-gate-save")
        defer { c.never.cancel() }
        let (chat, question) = try sealedChatWithAnAnswer(c)
        let oldID = try #require(chat.sortedMessages.last).id
        struct SaveFailed: Error {}
        var gateSaves = 0
        c.vm.saveGate = { context in
            gateSaves += 1
            if gateSaves > 1 { throw SaveFailed() }
            try context.save()
        }
        c.vm.replies.save = { _ in throw SaveFailed() }   // the store is down for the rest of the turn
        var a: ChatThread? = chat
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm, effort: .thinkHarder)
        try await c.idle()
        try #require(gateSaves == 2, "precondition: the second gate save failed")
        #expect(c.places.value.isEmpty, "a send whose record could not be saved went out")
        let replies = chat.messages.filter { $0.role == .assistant && $0.id != oldID }
        #expect(replies.isEmpty, "\(replies.count) new reply rows for a send that went nowhere")
        c.vm.replies.save = { try $0.save() }
        try c.context.save()
        let chatID = chat.id
        let stored = try ModelContext(c.container).fetch(FetchDescriptor<Message>())
            .filter { $0.thread?.id == chatID && $0.role == .assistant && $0.id != oldID }
        #expect(stored.isEmpty, "\(stored.count) stored new reply rows for a send that went nowhere")
    }

    /// F7: a plain retry over a sealed reply of an unmarked question, refused by the pin: the earlier sealed send
    /// stays findable through the question, at its own time.
    @Test func aRefusedRetryKeepsTheEarlierSealedSendFindable() async throws {
        let c = try twoChats("r20-f7-earlier-send")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let pin = Latched()
        pin.failure.value = GatewayPinRefused()
        pin.open()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: pin, priorMessages: prior, events: events)
        }
        var a: ChatThread? = ChatThread()
        let chat = try #require(a)
        c.context.insert(chat)
        let t1 = Date().addingTimeInterval(-3_600)
        let question = Message(role: .user, content: "QUESTION-A", thread: chat)
        question.timestamp = t1
        c.context.insert(question)
        let sealedReply = Message(role: .assistant, content: "sealed answer", thread: chat, isE2EE: true)
        sealedReply.timestamp = t1.addingTimeInterval(1)
        c.context.insert(sealedReply)
        try c.context.save()
        chat.invalidateSortedMessages()
        c.vm.retry(from: question, currentThread: &a, modelContext: c.context, settings: c.settings, providers: c.store,
                   session: c.session, llm: c.llm)
        try await c.idle()
        try #require(pin.entries.value == 1, "precondition: the retry reached the transport")
        #expect(question.isE2EE && question.timestamp == t1, "the earlier sealed send is no longer findable")
    }

    /// Round 19, item 6, as found on the Mac (round 21): a retiring retry stops the engine, so the waiting turn ends
    /// cancelled, not pin-refused. Its request may have left, so its sealed mark stays (over-counting is safe); the
    /// retry that then goes out and is pin-refused has nothing to take back. The save after a take-back stays,
    /// defensively, for a turn no longer live; this staging does not reach it.
    @Test func aStoppedSealedSendKeepsItsMarkThroughALaterPinRefusal() async throws {
        let c = try twoChats("r21-stopped-then-pin")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let pin = Latched()
        pin.failure.value = GatewayPinRefused()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: pin, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        await pin.entered()
        let chat = try #require(thread)
        let question = try #require(chat.sortedMessages.first { $0.content == "QUESTION-A" })
        let questionID = question.id
        c.vm.retry(from: question, currentThread: &thread, modelContext: c.context, settings: c.settings,
                   providers: c.store, session: c.session, llm: c.llm)
        try await Task.sleep(for: .milliseconds(1_200))
        pin.open()
        try await c.idle()
        try #require(pin.entries.value == 2, "precondition: the retry reached the transport too")
        let stored = try #require(try ModelContext(c.container).fetch(FetchDescriptor<Message>()).first { $0.id == questionID })
        #expect(stored.isE2EE, "a stopped sealed send, whose request may have left, lost its mark")
    }

    /// Round 20c (F6): a held-back fresh send confirmed with "send anyway", whose save before the commit fails, ended
    /// back in the composer with a "retry." card and no row. It ends as a failed row with its retry, and the ask is
    /// cleared.
    @Test func aConfirmedSendWhoseGateSaveFailsEndsFailedWithItsRetry() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(300)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("r20c-confirmed-save-fails")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)
        let question = try #require(a.sortedMessages.first { $0.content == "QUESTION-A" })
        struct SaveFailed: Error {}
        c.vm.saveGate = { _ in throw SaveFailed() }
        c.vm.prompt = "DRAFT"
        var open: ChatThread? = a
        c.vm.sendAnyway(answering: .verification, currentThread: &open, modelContext: c.context, settings: c.settings,
                        providers: c.store, session: c.session, llm: c.llm)
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified   // the confirmed turn goes on to its gate, whose save fails
        try await c.idle()
        #expect(c.places.value.isEmpty, "a send whose record could not be saved went out")
        #expect(c.vm.prompt == "DRAFT", "the question went back to the composer")
        #expect(a.sortedMessages.contains { $0.id == question.id }, "the question left its chat")
        #expect(a.sortedMessages.last?.statusRaw == "failed", "no failed row for the confirmed send")
        #expect(c.vm.errorRetryQuestionID(in: a, providers: c.store) == question.id, "no retry on the question")
        #expect(c.vm.lastError(in: a.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
        #expect(!c.vm.keepsAsk(in: a.id) && !c.vm.askRaised(in: a.id), "the ask outlived the failed save")
    }

    // MARK: Android parity (the maintainer's call, 2026-12-18)

    /// (a): a would-go-plain refusal in the open chat keeps the new question there with its retry, never the older
    /// one's, and the draft stays.
    @Test func aWouldGoPlainRefusalInTheOpenChatKeepsTheNewQuestion() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(2)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let model = "z-ai/parity-\(UUID().uuidString.prefix(8).lowercased())"
        let c = try twoChats("parity-a-plain-open", model: model)
        defer { c.never.cancel() }
        let chat = ChatThread()
        c.context.insert(chat)
        let older = Message(role: .user, content: "OLDER", thread: chat)
        older.timestamp = Date().addingTimeInterval(-20)
        c.context.insert(older)
        let answer = Message(role: .assistant, content: "older answer", thread: chat)
        answer.timestamp = Date().addingTimeInterval(-19)
        c.context.insert(answer)
        try c.context.save()
        chat.invalidateSortedMessages()
        let started = TurnStartLatch()
        c.llm.backgroundScheduler = started
        var thread: ChatThread? = chat
        c.vm.chatOpened(chat, session: c.session, modelContext: c.context)
        c.vm.prompt = "NEW-Q"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        await started.turnsStarted(1)
        c.vm.prompt = "DRAFT"
        NearAIModelCatalog.recordTiers([model: .teeThirdParty])   // the turn may no longer go sealed
        try await c.idle()
        #expect(c.vm.prompt == "DRAFT", "a refusal moved the question into the composer")
        let new = try #require(chat.sortedMessages.first { $0.content == "NEW-Q" }, "the new question left its chat")
        #expect(c.vm.unsentQuestionID(in: chat, providers: c.store) == new.id, "the retry is not the new question's")
        #expect(c.places.value.isEmpty, "it went out plain")
        // Round 22, 2: the row says why, in the existing words: the retry asks again before anything goes plain.
        let reason = ChatViewModel.postPrepareRefusal(policy: .confirm, acceptedDegrade: false, verdictsPending: false)
        #expect(reason != nil && c.vm.lastError(in: chat.id)?.userMessage == reason, "the refusal gave no reason")
    }

    /// (c): a plain sealed send's reply keeps its gate time when it completes (only Think Harder was checked).
    @Test func aSealedSendsReplyKeepsItsGateTime() async throws {
        let c = try twoChats("parity-c-gate-time")
        defer { c.never.cancel() }
        c.never.cancel()
        c.session.tlsTask = nil
        c.session.tlsAttestation = .verified
        let latch = Latched()
        c.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        c.vm.prompt = "QUESTION-A"
        c.vm.generate(currentThread: &thread, modelContext: c.context, settings: c.settings, providers: c.store,
                      session: c.session, llm: c.llm)
        await latch.entered()
        let chat = try #require(thread)
        let reply = try #require(chat.sortedMessages.last { $0.role == .assistant })
        let gateTime = reply.timestamp
        try await Task.sleep(for: .milliseconds(50))
        latch.open()
        try await c.idle()
        try #require(reply.statusRaw == "complete", "precondition: the send answered")
        #expect(reply.isE2EE && reply.timestamp == gateTime, "the sealed reply lost its gate time")
    }

    /// (g): an untapped decline's unsent row is in the store: after a kill, a new view model still offers its retry.
    @Test func anUntappedDeclinesUnsentRowSurvivesAKill() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let c = try twoChats("parity-g-survives")
        defer { c.never.cancel() }
        let a = try await c.ask("QUESTION-A", open: true)
        c.vm.chatOpened(c.b, session: c.session, modelContext: c.context)   // no tap
        let chatID = a.id
        let fresh = ModelContext(c.container)
        let chat = try #require(try fresh.fetch(FetchDescriptor<ChatThread>()).first { $0.id == chatID })
        #expect(chat.sortedMessages.map(\.content) == ["QUESTION-A"], "the unsent row did not survive")
        let relaunched = ChatViewModel.offline()
        relaunched.heldSends = c.vm.heldSends
        #expect(relaunched.unsentQuestionID(in: chat, providers: c.store) == chat.sortedMessages.first?.id,
                "after a kill the question offers no retry")
    }
}
