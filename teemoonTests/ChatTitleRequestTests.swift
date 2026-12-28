//
//  ChatTitleRequestTests.swift
//  teemoonTests
//
//  Generated chat titles through ChatViewModel (docs/CHAT_TITLES.md): one request after the first complete reply,
//  the prompt's shape and body, sealed for an attested provider, the stored title and its source, and everything that
//  must not produce one. The rules themselves are pinned by ConformanceChatTitleTests.
//

import CryptoKit
import Foundation
import NearAITrust
import SwiftData
import Testing
@testable import teemoon

@Suite("A chat's generated title", .serialized)
@MainActor struct ChatTitleRequestTests {

    final class Scripted: GenerationTransport, @unchecked Sendable {
        let script: @Sendable (@escaping @Sendable (String) -> Void) async throws -> TurnOutput
        let seen = LockedBox<[(messages: [[String: Any]], includeTools: Bool)]>([])
        init(_ script: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> TurnOutput) {
            self.script = script
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            seen.value = seen.value + [(messages, includeTools)]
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
        let settings: AppSettings
    }

    private static func answer(_ text: String) -> Scripted {
        Scripted { partial in partial(text); return TurnOutput(content: text, finish: .stop) }
    }

    private func start(turn: Scripted, title: Scripted, titlesOn: Bool = true,
                       prompt: String = "what should i see in paris?", local: Bool = false) throws -> Run {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                                localModelID: local ? "gemma-4-e2b" : nil)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: turn, priorMessages: prior, events: events)
        }
        let suite = "ChatTitleRequestTests.\(UUID().uuidString)"
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.generatedTitlesEnabled = titlesOn
        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, _ in title }
        vm.prompt = prompt
        var thread: ChatThread?
        let session = ConfidentialSession(providers: store)
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: settings,
                    providers: store, session: session, llm: llm)
        return Run(vm: vm, llm: llm, container: container, thread: thread, store: store, session: session,
                   settings: settings)
    }

    private func send(_ run: inout Run, _ prompt: String) {
        run.vm.prompt = prompt
        run.vm.generate(currentThread: &run.thread, modelContext: run.container.mainContext, settings: run.settings,
                        providers: run.store, session: run.session, llm: run.llm)
    }

    private func settle(_ run: Run) async throws {
        for _ in 0..<250 where run.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(run.vm.generatingThreadID == nil, "the turn is still running")
        await run.vm.titleTask?.value
    }

    // MARK: The request

    /// protects: Brave writes its cost block into a title too; the title never reads it, the developer card keeps it.
    @Test func aBraveTitleIsReadWithoutItsBlocks() async {
        let raw = #"Weekend in Paris<usage>{"X-Request-Requests": 1}</usage>"#
        let out = await ChatTitleRequest.run(Self.answer(raw), provider: .braveAnswers, threadID: UUID(), sealed: false,
                                             firstUserText: "q", firstReply: "a")
        #expect(out.reply == "Weekend in Paris")
        #expect(out.debugInfo.responseBody == raw)
    }

    @Test func theFirstCompleteReplyAsksOnceAndStoresTheSanitisedTitle() async throws {
        let title = Self.answer("Title: \"Things To See In Paris!\"\nmore text")
        let run = try start(turn: Self.answer("The Louvre, then the Seine."), title: title)
        try await settle(run)

        #expect(title.seen.value.count == 1, "exactly one title request")
        let sent = try #require(title.seen.value.first)
        #expect(sent.includeTools == false)
        let expected = ChatTitleRequest.messages(firstUserText: "what should i see in paris?",
                                                 firstReply: "The Louvre, then the Seine.")
        #expect(sent.messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(sent.messages.map { $0["content"] as? String } == expected.map { $0["content"] as? String })
        #expect(sent.messages.first?["content"] as? String == ChatTitlePrompt.system,
                "no system prompt from the user's settings")
        #expect(sent.messages.allSatisfy { $0["content"] is String }, "no images")

        let thread = try #require(run.thread)
        #expect(thread.title == "things to see in paris")
        #expect(thread.titleSource == .generated)
    }

    /// 1.2.0 (the maintainer 2026-12-10, "lets go with your rec"): an on-device chat asks for no generated title. Every way of
    /// running one on the shared LiteRT engine cost a turn (a send queued behind the title's drain: short turn 2.5 s vs
    /// 1.1.1's 1.4 s) or memory (+90 MB per title in a second conversation); it keeps its first-words title.
    @Test func anOnDeviceChatAsksNoTitle() async throws {
        let title = Self.answer("Paris highlights")
        let run = try start(turn: Self.answer("The Louvre, then the Seine."), title: title, local: true)
        try await settle(run)
        let thread = try #require(run.thread)
        try await Task.sleep(for: .milliseconds(500))
        await run.vm.titleTask?.value
        #expect(title.seen.value.isEmpty, "no title request on the device")
        #expect(thread.title == nil)
    }

    /// The body as HTTPTransport builds it: the title's cap, no tools, the lowest level, nothing else added.
    @Test func theHTTPBodyCarriesMaxTokensAndNoTools() async throws {
        TitleBodyCapture.bodies.value = []
        let provider = Provider(name: "p", endpoint: "https://title-body.invalid/v1", model: "m")
        let transport = try #require(ChatTitleRequest.liveTransport(
            provider: provider, apiKey: "k", teeContext: nil, urlSession: TitleBodyCapture.session()))
        let outcome = await ChatTitleRequest.run(transport, provider: provider, threadID: UUID(), sealed: false,
                                                 firstUserText: "hi", firstReply: "hello")
        let body = try #require(TitleBodyCapture.bodies.value.first)
        #expect(body["max_tokens"] as? Int == ChatTitlePrompt.maxTokens)
        #expect(body["tools"] == nil)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["content"] as? String } == [ChatTitlePrompt.system, "hi" + ChatTitlePrompt.separator + "hello"])
        #expect(outcome.reply == nil, "a failed request has no reply")
        #expect(outcome.debugInfo.responseBody?.isEmpty == false, "its card says why")
    }

    /// A model that thinks first (2026-12-26): 34 tokens of reasoning, then the title. The stand-in stops at the
    /// request's own `max_tokens`, so a cap of 24 ends on reasoning alone and the chat keeps no title.
    @Test func aReplyThatThinksPast24TokensStillTitlesTheChat() async throws {
        TitleBodyCapture.bodies.value = []
        TitleBodyCapture.thinksFor.value = 34
        defer { TitleBodyCapture.thinksFor.value = nil }
        let run = try start(turn: Self.answer("A red bicycle."), title: Self.answer("unused"))
        run.vm.makeTitleTransport = { provider, key, tee in
            ChatTitleRequest.liveTransport(provider: provider, apiKey: key, teeContext: tee,
                                           urlSession: TitleBodyCapture.session())
        }
        try await settle(run)
        #expect(TitleBodyCapture.bodies.value.count == 1, "exactly one title request")
        #expect(run.thread?.title == "red bicycle")
        #expect(run.thread?.titleSource == .generated)
    }

    /// near.ai-style: with a peer the body goes out as a v4 envelope (the default), the text never in clear.
    @Test func anAttestedProvidersTitleGoesSealed() async throws {
        TitleBodyCapture.bodies.value = []
        let provider = Provider(name: "p", endpoint: "https://title-sealed.invalid/v1", model: "m")
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let record = AttestationRecord(
            composeHash: "test", mrtd: "test", osImageHash: "test", intelQuote: "",
            composeManifest: nil, gpuArch: nil, gpuNodeComposeHash: nil, modelFileHash: nil,
            signingAddress: nil, gpuSigningAddress: nil, modelEd25519PubKey: key,
            quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
            fetchedAt: Date(), providerID: UUID())
        let context = TEEContext(baseURL: try #require(provider.openAIBaseURL), model: provider.model, apiKey: "k",
                                 attestation: record, gpuNodeURL: nil, e2eePeer: try E2EEPeer.sealing(to: key))
        let transport = try #require(ChatTitleRequest.liveTransport(
            provider: provider, apiKey: "k", teeContext: context, urlSession: TitleBodyCapture.session(),
            wire: .stubbed(TitleBodyCapture.session())))
        let outcome = await ChatTitleRequest.run(transport, provider: provider, threadID: UUID(), sealed: true,
                                                 firstUserText: "a private question", firstReply: "a private answer")
        let body = try #require(TitleBodyCapture.bodies.value.first)
        #expect(Set(body.keys) == ["model", "encrypted_request", "stream"], "\(body.keys.sorted())")
        #expect((body["encrypted_request"] as? String)?.isEmpty == false)
        let wire = String(data: try JSONSerialization.data(withJSONObject: body), encoding: .utf8) ?? ""
        #expect(!wire.contains("a private question"), "the title prompt went out in clear")
        #expect(!wire.contains("Write a title"), "the title prompt went out in clear")
        #expect(outcome.debugInfo.isE2EEActive)
    }

    // MARK: No title

    @Test func aSecondReplyAsksNothingAndAFailedTitleIsNotRetried() async throws {
        let title = Scripted { _ in throw URLError(.notConnectedToInternet) }
        var run = try start(turn: Self.answer("First."), title: title)
        try await settle(run)
        #expect(title.seen.value.count == 1)
        #expect(run.thread?.title == nil, "a failed title stores nothing")
        #expect(run.llm.lastError == nil, "a failed title is silent")

        send(&run, "and then?")
        try await settle(run)
        #expect(title.seen.value.count == 1, "the second reply asked for a title")
        #expect(run.thread?.title == nil)
        #expect(run.thread?.titleSource == nil)
    }

    // MARK: The title when the app is in the background (the maintainer 2026-12-08, the maintainer's evidence captures:
    // the reply finished in the background, the title request after it had no background time, iOS suspended the app
    // and the request died after 284 s with -1005; a failed title was never asked again that launch)

    @Test func theTitleHoldsBackgroundTimeWhileItRuns() async throws {
        let title = Self.answer("paris")
        let run = try start(turn: Self.answer("First."), title: title)
        let log = LockedBox<[String]>([])
        run.vm.titleBackgroundTime = { name in
            log.value = log.value + ["begin \(name) asked=\(title.seen.value.count)"]
            return { log.value = log.value + ["end asked=\(title.seen.value.count)"] }
        }
        try await settle(run)
        #expect(log.value == ["begin chat title asked=0", "end asked=1"], "\(log.value)")
        #expect(run.thread?.title != nil)
    }

    @Test func aTitleLostToTheNetworkIsAskedOnceMoreWhenTheAppIsActiveAgain() async throws {
        let calls = LockedBox(0)
        let title = Scripted { partial in
            calls.value += 1
            if calls.value == 1 { throw URLError(.networkConnectionLost) }
            partial("Paris"); return TurnOutput(content: "Paris", finish: .stop)
        }
        let run = try start(turn: Self.answer("First."), title: title)
        try await settle(run)
        #expect(title.seen.value.count == 1)
        #expect(run.thread?.title == nil, "precondition: the lost title stored nothing")
        run.vm.appBecameActive()
        await run.vm.titleTask?.value
        #expect(title.seen.value.count == 2, "the lost title was not asked again on activate")
        #expect(run.thread?.title == ChatTitleSanitiser.title(from: "Paris"), "the retried title was not stored")
        run.vm.appBecameActive()
        await run.vm.titleTask?.value
        #expect(title.seen.value.count == 2, "asked a third time: the retry is once")
    }

    @Test func aTitleThatFailedForAnotherReasonIsNotAskedAgainOnActivate() async throws {
        let title = Scripted { _ in throw NSError(domain: "near.ai", code: 400) }
        let run = try start(turn: Self.answer("First."), title: title)
        try await settle(run)
        run.vm.appBecameActive()
        await run.vm.titleTask?.value
        #expect(title.seen.value.count == 1, "a refused title is not a lost one")
    }

    @Test func aFailedTurnAsksNothing() async throws {
        let title = Self.answer("paris")
        let run = try start(turn: Scripted { _ in throw URLError(.timedOut) }, title: title)
        try await settle(run)
        #expect(title.seen.value.isEmpty)
        #expect(run.thread?.title == nil)
    }

    @Test func aStoppedTurnAsksNothing() async throws {
        let title = Self.answer("paris")
        let turn = Scripted { partial in
            partial("Partial")
            try await Task.sleep(for: .seconds(30))
            return TurnOutput(content: "Partial")
        }
        let run = try start(turn: turn, title: title)
        for _ in 0..<250 where run.llm.output != "Partial" { try await Task.sleep(for: .milliseconds(20)) }
        run.llm.stop()
        try await settle(run)
        #expect(title.seen.value.isEmpty)
        #expect(run.thread?.title == nil)
    }

    @Test func theSettingOffAsksNothing() async throws {
        let title = Self.answer("paris")
        let run = try start(turn: Self.answer("The Louvre."), title: title, titlesOn: false)
        try await settle(run)
        #expect(title.seen.value.isEmpty)
        #expect(run.thread?.title == nil)
    }

    @Test func theSettingDefaultsOn() {
        let defaults = UserDefaults(suiteName: "ChatTitleRequestTests.default.\(UUID().uuidString)")!
        #expect(AppSettings(defaults: defaults).generatedTitlesEnabled)
    }

    @Test func aRenameWhileTheRequestRunsWins() async throws {
        let release = LockedBox(false)
        let title = Scripted { _ in
            for _ in 0..<500 where !release.value { try await Task.sleep(for: .milliseconds(10)) }
            return TurnOutput(content: "trip to paris", finish: .stop)
        }
        let run = try start(turn: Self.answer("The Louvre."), title: title)
        for _ in 0..<250 where title.seen.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try #require(title.seen.value.count == 1, "the title request never started")
        let thread = try #require(run.thread)
        thread.title = "my paris notes"
        thread.titleSource = .manual
        try run.container.mainContext.save()
        release.value = true
        try await settle(run)
        #expect(thread.title == "my paris notes")
        #expect(thread.titleSource == .manual)
    }

    // MARK: Honesty

    @Test func theTitleRequestHasItsOwnCardAndLeavesTheTurnsAlone() async throws {
        let release = LockedBox(false)
        let title = Scripted { _ in
            for _ in 0..<500 where !release.value { try await Task.sleep(for: .milliseconds(10)) }
            return TurnOutput(content: "louvre visit", finish: .stop)
        }
        let run = try start(turn: Self.answer("The Louvre."), title: title)
        for _ in 0..<250 where title.seen.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        for _ in 0..<100 where run.llm.lastRequestDebugInfo?.responseBody == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let turnCard = try #require(run.llm.lastRequestDebugInfo)
        release.value = true
        try await settle(run)
        let threadID = try #require(run.thread?.id)
        let after = try #require(run.llm.lastRequestDebugInfo)
        #expect(after.threadID == turnCard.threadID)
        #expect(after.responseBody == turnCard.responseBody)
        #expect(after.requestBodyJSON == turnCard.requestBodyJSON)
        #expect(run.llm.lastError == nil)
        let titleCard = try #require(run.llm.titleRequestDebugInfo[threadID]?.info)
        #expect(titleCard.responseBody == "louvre visit")
        #expect(titleCard.threadID == threadID)
    }

    // MARK: The send gate at an attested place (formal/ RequestTitle; Android's requestTitleIfDue re-checks)

    /// What the title request was made with: the TEE context its transport got, per call.
    final class TitleCalls: @unchecked Sendable { let tees = LockedBox<[TEEContext?]>([]) }

    struct Attested {
        let vm: ChatViewModel
        let session: ConfidentialSession
        let store: ProviderStore
        let thread: ChatThread?
        let calls: TitleCalls
        let title: Scripted
        /// Kept alive: the thread is a model of this container, and a released container resets it.
        let container: ModelContainer
    }

    /// A near.ai turn with every verdict in, so it goes sealed and its title is due. `midTurn` runs on the main actor
    /// while the turn streams, after the gate passed: the state the title request must re-read.
    private func attestedTurn(sentHeaders: [String: String]? = nil,
                              midTurn: @escaping @MainActor (ConfidentialSession, ProviderStore) -> Void = { _, _ in },
                              beforeTheTask: @escaping @MainActor (ConfidentialSession) -> Void = { _ in })
        async throws -> Attested {
        var provider = Provider.nearAI
        provider.model = AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        // The tier list is process-wide: alone, this suite saw none and the gate stayed "verifying" (2026-12-10).
        NearAIModelCatalog.recordTiers([provider.model: .teeOwn])
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.attestationTask?.cancel()
        session.attestation = AttestationRecord.preview
        session.imageProvenance = .allVerified(verified: [], thirdParty: [])
        session.provenanceSettled = true
        let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        var dcap = RecordDCAPVerification()
        dcap.gateway = ok; dcap.model = ok
        session.dcapVerification = dcap
        session.gpuAttestation = .verified
        session.trustScope = TrustScope(binding: .bound, boot: .matches)
        session.tlsAttestation = .verified
        try #require(session.sendPolicy == .allow && !session.sendPending, "precondition: the gate allows")

        let container = try TestStore.inMemory()
        let turn = Scripted { partial in
            await MainActor.run { midTurn(session, store) }
            partial("The Louvre.")
            var out = TurnOutput(content: "The Louvre.", finish: .stop)
            out.report.isE2EEActive = true
            if let sentHeaders { out.report.requestHeaders = sentHeaders }
            return out
        }
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: turn, priorMessages: prior, events: events)
        }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ChatTitleRequestTests.\(UUID().uuidString)")!)
        settings.generatedTitlesEnabled = true
        let title = Self.answer("paris")
        let calls = TitleCalls()
        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, tee in
            calls.tees.value.append(tee)
            beforeTheTask(session)
            return title
        }
        vm.prompt = "a private question"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: settings,
                    providers: store, session: session, llm: llm)
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil, "the turn is still running")
        await vm.titleTask?.value
        try #require(thread?.sortedMessages.last { $0.role == .assistant }?.content == "The Louvre.",
                     "precondition: the turn went out and was answered")
        return Attested(vm: vm, session: session, store: store, thread: thread, calls: calls, title: title,
                        container: container)
    }

    /// The control: with the gate still clear the title goes, sealed, once.
    @Test func anAttestedChatsTitleGoesSealed() async throws {
        let run = try await attestedTurn()
        #expect(run.calls.tees.value.count == 1)
        #expect(run.calls.tees.value.first??.e2eePeer != nil, "the title went to an attested place without a sealed context")
        #expect(run.title.seen.value.count == 1)
    }

    /// The maintainer 2026-12-08 ("Near ai ios doesnt seem to generate title"): the turn went out as near.ai's E2EE v4, as every
    /// sealed turn has since a dev commit; its title must still go, sealed, once.
    @Test func anAttestedChatsTitleGoesAfterAV4Turn() async throws {
        let run = try await attestedTurn(sentHeaders: ["X-Encryption-Version": "4", "X-Signing-Algo": "ed25519"])
        #expect(run.session.lastSealedE2EEVersion == "4", "precondition: the session recorded a v4 turn")
        #expect(run.calls.tees.value.count == 1, "no title request after a v4 turn")
        #expect(run.title.seen.value.count == 1)
        #expect(run.thread?.title != nil, "the title never reached the chat")
    }

    /// The model's key can't be used by the time the title goes: nothing, never the title in clear.
    @Test func anAttestedChatsTitleIsNeverPlain() async throws {
        let run = try await attestedTurn { session, _ in
            session.makePeer = { _ in nil }
        }
        #expect(run.session.sendPolicy == .allow, "precondition: only the sealed context is gone")
        #expect(run.calls.tees.value.allSatisfy { $0?.e2eePeer != nil },
                "the title request was made plain to an attested place: \(run.calls.tees.value.map { $0?.e2eePeer != nil })")
        #expect(run.title.seen.value.isEmpty, "a title went out with no sealed context")
    }

    /// A verdict that fails while the reply streams: the send policy now blocks, so the title does not go.
    @Test func noTitleWhenTheSendPolicyNoLongerAllows() async throws {
        let run = try await attestedTurn { session, _ in
            session.tlsAttestation = .failed("fingerprint mismatch")
        }
        #expect(run.session.sendPolicy != .allow, "precondition: the policy forbids a send")
        #expect(run.title.seen.value.isEmpty, "the title went out while the send policy forbids sending")
    }

    /// A re-check started while the reply streams: a send would wait, so the title does not go.
    @Test func noTitleWhileASendWouldWait() async throws {
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { never.cancel() }
        let run = try await attestedTurn { session, _ in
            session.tlsAttestation = nil
            session.tlsTask = never
        }
        #expect(run.session.sendPending, "precondition: a send would wait")
        #expect(run.title.seen.value.isEmpty, "the title went out while a send would be pending")
    }

    /// protects: item 2 (an earlier commit, the 1.2.2 review): the title request read the address and key the turn started
    /// with. A place edited while its reply streamed is asked for no title: it would go to an address nobody tapped.
    @Test func noTitleForAPlaceEditedWhileItsReplyStreamed() async throws {
        let box = LockedBox<ProviderStore?>(nil)
        let turn = Scripted { partial in
            await MainActor.run {
                guard let store = box.value, var edited = store.activeProvider else { return }
                edited.endpoint = "http://127.0.0.1:10/v1"
                store.updateProvider(edited)
            }
            partial("The Louvre, then the Seine.")
            return TurnOutput(content: "The Louvre, then the Seine.", finish: .stop)
        }
        let title = Self.answer("Paris")
        let run = try start(turn: turn, title: title)
        box.value = run.store
        try await settle(run)
        try #require(run.store.activeProvider?.endpoint == "http://127.0.0.1:10/v1", "precondition: the place was edited")
        #expect(title.seen.value.isEmpty, "the title went to a place edited since the tap")
    }

    /// protects: the review of 2026-12-23. The gate was read before the title's task was made, not as its first step: a
    /// place edited in between still got the chat's first words. `makeTitleTransport` runs exactly in between.
    @Test func noTitleForAPlaceEditedBeforeItsTaskStarts() async throws {
        let title = Self.answer("Paris")
        let run = try start(turn: Self.answer("The Louvre, then the Seine."), title: title)
        let asked = LockedBox(false)
        run.vm.makeTitleTransport = { _, _, _ in
            asked.value = true
            if var edited = run.store.activeProvider {
                edited.endpoint = "http://127.0.0.1:10/v1"
                run.store.updateProvider(edited)
            }
            return title
        }
        try await settle(run)
        try #require(asked.value, "precondition: the first read let the title through")
        #expect(title.seen.value.isEmpty, "the title went to a place edited since the gate was read")
    }

    /// The same, for the checks: a hard failure and a re-check that land in between.
    @Test(arguments: [true, false])
    func noTitleWhenTheChecksChangeBeforeItsTaskStarts(hard: Bool) async throws {
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { never.cancel() }
        let run = try await attestedTurn(beforeTheTask: { session in
            session.tlsAttestation = hard ? .failed("fingerprint mismatch") : nil
            session.tlsTask = hard ? nil : never
        })
        #expect(run.calls.tees.value.count == 1, "precondition: the first read let the title through")
        #expect(run.title.seen.value.isEmpty, "the title went out after the checks changed")
    }

    /// protects: a check counts for one hour, and nothing more is sealed to a record whose gateway key a send refused (the
    /// maintainer's calls, 2026-12-22). A title asks nobody, so it waits for the next record. Android's security review found
    /// its title going out on both (2026-12-23); here the reads were there and no test held them.
    @Test(arguments: [true, false])
    func noTitleOnARecordPastItsHourOrWhosePinWasRefused(pastItsHour: Bool) async throws {
        let run = try await attestedTurn { session, _ in
            if pastItsHour {
                session.now = { Date().addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
            } else {
                session.pinRefusedRecordKey = session.attestation.map(SentBeforeConfirmed.recordKey(for:))
            }
        }
        #expect(run.session.sendPolicy == .allow && !run.session.sendPending, "precondition: only the record's age or its pin holds the title")
        #expect(run.title.seen.value.isEmpty, "a title was sealed to a record nothing more may be sealed to")
    }

    /// protects: a request is sealed to the record its gate read. Security review, 2026-12-23: the title's context was made
    /// before its task started, and the task's gate read the session's record, which may be a newer one by then.
    @Test func noTitleSealedToTheRecordBeforeANewerOne() async throws {
        let run = try await attestedTurn(beforeTheTask: { session in
            let newer = AttestationRecord.preview
            #expect(session.attestation.map(SentBeforeConfirmed.recordKey(for:)) != SentBeforeConfirmed.recordKey(for: newer), "precondition: another record")
            session.attestation = newer
        })
        #expect(run.calls.tees.value.count == 1, "precondition: the first read let the title through")
        #expect(run.session.sendPolicy == .allow && !run.session.sendPending, "precondition: the newer record passes")
        #expect(run.title.seen.value.isEmpty, "the title went out sealed to the record before")
    }

    /// The model was switched while the reply streamed: the turn no longer owns the session, so no title.
    @Test func noTitleWhenTheTurnNoLongerOwnsTheSession() async throws {
        let run = try await attestedTurn { _, store in
            let other = Provider(name: "other", endpoint: "http://127.0.0.1:9/v1", model: "x", requiresAPIKey: false)
            store.addProvider(other)
            store.currentProviderID = other.id.uuidString
        }
        #expect(run.title.seen.value.isEmpty, "the title went out for a place the session no longer serves")
    }

    // MARK: A first reply whose send was not clear (the maintainer 2026-12-12, a near.ai chat stuck on "What is":
    // the first send went out on "send anyway" while a check still ran, so its title was not due, and from the second
    // reply on `completedReplies == 1` never held again)

    /// The first send is confirmed while TLS is still checking: no title then. Once the check passes, the next complete
    /// reply asks for it, sealed, once, from the first exchange; a third reply asks nothing.
    @Test func aTitleNotClearAtTheFirstReplyIsAskedAtTheNextClearOne() async throws {
        var provider = Provider.nearAI
        provider.model = AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        NearAIModelCatalog.recordTiers([provider.model: .teeOwn])
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.attestationTask?.cancel()
        session.attestation = AttestationRecord.preview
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
        defer { never.cancel() }
        session.tlsTask = never
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }

        let container = try TestStore.inMemory()
        let answers = ["The Louvre.", "Then the Seine.", "Then Montmartre."]
        let turns = LockedBox(0)
        let turn = Scripted { partial in
            let text = answers[min(turns.value, answers.count - 1)]
            turns.value += 1
            partial(text)
            var out = TurnOutput(content: text, finish: .stop)
            out.report.isE2EEActive = true
            return out
        }
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: turn, priorMessages: prior, events: events)
        }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ChatTitleRequestTests.\(UUID().uuidString)")!)
        settings.generatedTitlesEnabled = true
        let title = Self.answer("Paris Highlights")
        let calls = TitleCalls()
        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, tee in calls.tees.value.append(tee); return title }
        var thread: ChatThread?
        func settled() async throws {
            for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
            try #require(vm.generatingThreadID == nil, "the turn is still running")
            await vm.titleTask?.value
        }
        func lastReply() -> String? { thread?.sortedMessages.last { $0.role == .assistant }?.content }

        // 1. Sent on "send anyway" while TLS checks: the reply completes, the send was not clear.
        vm.prompt = "what should i see in paris?"
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: settings,
                    providers: store, session: session, llm: llm)
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the gate asked while TLS was checking")
        session.rememberConfirmation(pending: true, answering: .verification)
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: settings,
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        try await settled()
        try #require(lastReply() == "The Louvre.", "precondition: the first reply came back")
        #expect(title.seen.value.isEmpty, "a title went out while the send was not clear")
        #expect(thread?.title == nil)

        // 2. TLS passes; the next reply is sent with the gate clear.
        never.cancel()
        session.tlsTask = nil
        session.tlsAttestation = .verified
        try #require(session.sendPolicy == .allow && !session.sendPending, "precondition: the gate is clear now")
        vm.prompt = "and then?"
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: settings,
                    providers: store, session: session, llm: llm)
        try await settled()
        try #require(lastReply() == "Then the Seine.", "precondition: the second reply came back")
        #expect(title.seen.value.count == 1, "the title never came once the send was clear")
        #expect(!calls.tees.value.isEmpty && calls.tees.value.allSatisfy { $0?.e2eePeer != nil },
                "the late title went to near.ai without a sealed context")
        let expected = ChatTitleRequest.messages(firstUserText: "what should i see in paris?", firstReply: "The Louvre.")
        #expect(title.seen.value.first?.messages.map { $0["content"] as? String } == expected.map { $0["content"] as? String },
                "the late title is made from the first exchange")
        #expect(thread?.title == "paris highlights")
        #expect(thread?.titleSource == .generated)

        // 3. Titled: a third clear reply asks nothing.
        vm.prompt = "and after that?"
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: settings,
                    providers: store, session: session, llm: llm)
        try await settled()
        try #require(lastReply() == "Then Montmartre.", "precondition: the third reply came back")
        #expect(title.seen.value.count == 1, "asked for a title again after the chat had one")
    }
}

private final class TitleBodyCapture: URLProtocol {
    static let bodies = LockedBox<[[String: Any]]>([])
    /// nil: every request fails offline. Else a reply of this many reasoning tokens, then "Red Bicycle", cut at `max_tokens`.
    static let thinksFor = LockedBox<Int?>(nil)
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TitleBodyCapture.self]
        return URLSession(configuration: config)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let body { Self.bodies.value.append(body) }
        if let thinking = Self.thinksFor.value {
            let cap = body?["max_tokens"] as? Int ?? .max
            var events = (0..<min(thinking, cap)).map { _ in #"{"choices":[{"delta":{"reasoning_content":"hm "}}]}"# }
            let whole = cap >= thinking + 2
            if whole { events.append(#"{"choices":[{"delta":{"content":"Red Bicycle"}}]}"#) }
            events.append(#"{"choices":[{"delta":{},"finish_reason":"\#(whole ? "stop" : "length")"}]}"#)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((events + ["[DONE]"]).map { "data: \($0)\n\n" }.joined().utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
