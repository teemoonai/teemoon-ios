//
//  RoundGateTests.swift
//  teemoonTests
//
//  protects: after a web search or another tool, the follow-up request reads the gate again. A hard failure of
//  near.ai's checks since the turn began stops the turn there: no further request, the text so far kept as cut short,
//  the hard block's own message, sealed marks kept, nothing booked against the session. A pending or soft state, or
//  another place picked meanwhile, does not stop a running turn.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("Between the rounds of one turn", .serialized)
@MainActor struct RoundGateTests {
    init() { NearAIModelCatalog.seeTierListForTests() }

    /// Web search off, whatever an earlier UI test left on this simulator: with a stored key the tool call here asks Brave.
    private static let settings = AppSettings(defaults: UserDefaults(suiteName: "RoundGateTests")!)

    /// Request 1 says a few words and asks for a search; `betweenRounds` runs before it returns. Request 2 answers.
    final class ToolThenAnswer: GenerationTransport, @unchecked Sendable {
        let calls = LockedBox<Int>(0)
        let secondFails: (any Error)?
        let betweenRounds: @MainActor @Sendable () -> Void
        init(secondFails: (any Error)? = nil, betweenRounds: @escaping @MainActor @Sendable () -> Void) {
            self.secondFails = secondFails
            self.betweenRounds = betweenRounds
        }

        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.value += 1
            if calls.value == 1 {
                var call = ToolCallState(); call.id = "c1"; call.name = "web_search"
                call.arguments = #"{"query":"q"}"#
                onPartialContent("looking it up. ")
                var out = TurnOutput(content: "looking it up. ", toolCalls: [0: call])
                out.report.isE2EEActive = true
                await betweenRounds()
                return out
            }
            if let secondFails { throw secondFails }
            onPartialContent("an answer")
            var out = TurnOutput(content: "an answer")
            out.report.isE2EEActive = true
            return out
        }
    }

    struct Rig {
        let vm: ChatViewModel; let store: ProviderStore; let session: ConfidentialSession; let llm: ChatGeneration
        let container: ModelContainer; let other: Provider
    }

    /// near.ai's preview record with every verdict in: the send goes sealed with nothing asked.
    func rig() throws -> Rig {
        var provider = Provider.nearAI
        provider.model = AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        let other = Provider(name: "elsewhere", endpoint: "https://llm.example.com/v1", model: "m", requiresAPIKey: false)
        _ = store.addProvider(other)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.attestationTask?.cancel()
        session.attestation = .preview
        session.attestation?.askedAtBoot = .zero
        session.bootNow = { .zero }
        session.lastRequestUsedE2EE = true
        session.imageProvenance = .allVerified(verified: [], thirdParty: [])
        session.provenanceSettled = true
        let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        var dcap = RecordDCAPVerification()
        dcap.gateway = ok; dcap.model = ok
        session.dcapVerification = dcap
        session.gpuAttestation = .verified
        session.trustScope = TrustScope(binding: .bound, boot: .matches)
        session.tlsTask = nil
        session.tlsAttestation = .verified
        let container = try TestStore.inMemory()
        return Rig(vm: ChatViewModel.offline(), store: store, session: session, llm: ChatGeneration(),
                   container: container, other: other)
    }

    private func send(_ r: Rig, _ transport: ToolThenAnswer,
                      afterTheGate: (@MainActor @Sendable () -> Void)? = nil) async throws -> UUID {
        try #require(r.session.sendPolicy == .allow && !r.session.verdictsPending, "precondition: the send is clear")
        try #require(r.session.currentTEEContext()?.e2eePeer != nil, "precondition: the send would be sealed")
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            // Built after the chat's gate was read and its marks saved, before any request.
            if let afterTheGate { MainActor.assumeIsolated { afterTheGate() } }
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        r.vm.prompt = "QUESTION"
        r.vm.generate(currentThread: &thread, modelContext: r.container.mainContext, settings: Self.settings,
                      providers: r.store, session: r.session, llm: r.llm)
        try await Task.sleep(for: .milliseconds(40))
        for _ in 0..<250 where r.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(r.vm.generatingThreadID == nil, "the turn is still running")
        return try #require(thread).id
    }

    private func rows(_ r: Rig, in id: UUID) throws -> [Message] {
        try ModelContext(r.container).fetch(FetchDescriptor<Message>()).filter { $0.thread?.id == id }
    }

    @Test func aHardFailureBetweenTwoRoundsStopsTheTurn() async throws {
        let r = try rig()
        let session = r.session
        let transport = ToolThenAnswer { session.tlsAttestation = .failed("the certificate changed") }
        let id = try await send(r, transport)
        try #require(session.degradeIsHardFailure, "precondition: the check failed hard during the turn")
        #expect(transport.calls.value == 1, "a follow-up request left after the hard failure")
        let all = try rows(r, in: id)
        let reply = try #require(all.first(where: { $0.role == .assistant }), "the reply row is gone")
        #expect(reply.content.hasPrefix("looking it up") && !reply.content.contains("an answer"),
                "the text so far was not kept as it stood: \(reply.content)")
        #expect(reply.statusRaw == ReplyStatus.cutOff.rawValue, "the reply is not marked cut short: \(reply.statusRaw ?? "nil")")
        let card = r.vm.lastError(in: id)?.userMessage
        #expect(card == session.e2eeAsk(pendingAsk: nil).message, "the card is not the hard block's message: \(card ?? "none")")
        #expect(card?.contains("nothing was sent") != true, "a turn whose first request left says nothing was sent")
        #expect(all.allSatisfy { $0.isE2EE }, "what left sealed lost its mark")
        #expect(session.lastRequestUsedE2EE == true, "the stop was booked against the session as an unsealed request")
        #expect(session.lastE2EEFailReason == nil, "the stop was booked against the session as an error")
    }

    /// protects: the request after a search answered with an HTTP error leaves the words before it on the row, with the card, and asks no more.
    @Test func anHTTPErrorOnTheRequestAfterASearchKeepsTheWordsBeforeIt() async throws {
        let r = try rig()
        let error = LLMError(source: .provider(name: "near.ai"), userMessage: "server error", httpStatus: 500, url: nil, requestHeaders: nil,
                             requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: nil)
        let transport = ToolThenAnswer(secondFails: error) {}
        let id = try await send(r, transport)
        #expect(transport.calls.value == 2, "something was asked after the error")
        let reply = try #require(try rows(r, in: id).first(where: { $0.role == .assistant }), "the reply row is gone")
        #expect(reply.content.hasPrefix("looking it up"), "the words before the search are gone: \(reply.content)")
        #expect(reply.statusRaw == ReplyStatus.cutOff.rawValue, "not marked cut short: \(reply.statusRaw ?? "nil")")
        #expect(r.vm.lastError(in: id)?.userMessage == "server error")
        #expect(r.session.verifiedResponseCount == 0)
    }

    @Test func aSoftStateBetweenTwoRoundsDoesNotStopTheTurn() async throws {
        let r = try rig()
        let session = r.session
        let transport = ToolThenAnswer { session.tlsAttestation = .inconclusive("the probe timed out") }
        let id = try await send(r, transport)
        try #require(!session.degradeIsHardFailure, "precondition: a soft state")
        #expect(transport.calls.value == 2, "a soft state stopped a running turn")
        let reply = try #require(try rows(r, in: id).first(where: { $0.role == .assistant }))
        #expect(reply.content.contains("an answer") && reply.statusRaw == ReplyStatus.complete.rawValue)
    }

    @Test func aPendingCheckBetweenTwoRoundsDoesNotStopTheTurn() async throws {
        let r = try rig()
        let session = r.session
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { never.cancel() }
        let transport = ToolThenAnswer { session.tlsAttestation = nil; session.tlsTask = never }
        let id = try await send(r, transport)
        try #require(session.verdictsPending, "precondition: a check is pending")
        #expect(transport.calls.value == 2, "a pending check stopped a running turn")
        let reply = try #require(try rows(r, in: id).first(where: { $0.role == .assistant }))
        #expect(reply.statusRaw == ReplyStatus.complete.rawValue)
    }

    /// The turn's own words: an earlier request of it went out, so never the ask's "couldn't lock this message".
    private static let stoppedMidTurn = "end-to-end encryption unavailable"

    /// The preview record as a check just now made it: the same key service unless named, another moment.
    private static func newer(keyService: String? = nil) -> AttestationRecord {
        var record = AttestationRecord.preview
        if let keyService {
            record.modelCandidates = ModelCandidates.Listed(enclaves: [.init(instanceID: "i", composeHash: "", appID: "", keyProviderID: keyService,
                                                                             mrKMS: nil, result: .clean)], nonce: "n")
        }
        return record
    }

    /// protects: the maintainer's call, 2026-12-22: between two tool rounds the next round seals to the newer passing
    /// record, never to the one the turn began with; a rejected key, a refused pin or a record past its hour ends the turn,
    /// and never says "nothing was sent".
    @Test(arguments: ["a newer record", "a newer record with another key service", "a rejected key", "a refused pin", "past its hour", "past its hour asleep",
                      "the place edited"])
    func whatChangedBetweenTwoRoundsIsReadBeforeTheNext(change: String) async throws {
        let r = try rig()
        let session = r.session, store = r.store
        let first = try #require(session.attestation)
        var seals: TurnSeal?
        let transport = ToolThenAnswer {
            switch change {
            case "a newer record": session.attestation = Self.newer()
            case "a newer record with another key service": session.attestation = Self.newer(keyService: "another")
            case "a rejected key": session.attestationKeyRejected = true
            case "a refused pin": session.gatewayPinRefused()
            case "past its hour": session.now = { first.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
            case "past its hour asleep":
                session.bootNow = { .seconds(ConfidentialSession.attestationMaxAge + 1) }
            default:
                guard var edited = store.activeProvider else { return }
                edited.model = "another-model"
                store.updateProvider(edited)
            }
        }
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            seals = events.seal
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        r.vm.prompt = "QUESTION"
        r.vm.generate(currentThread: &thread, modelContext: r.container.mainContext, settings: Self.settings,
                      providers: r.store, session: r.session, llm: r.llm)
        try await Task.sleep(for: .milliseconds(40))
        for _ in 0..<250 where r.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        let id = try #require(thread).id
        let sealedTo = try #require(seals?.context).attestation.fetchedAt
        let card = r.vm.lastError(in: id)?.userMessage
        if change == "a newer record" {
            #expect(transport.calls.value == 2, "the turn stopped on a newer passing record: \(card ?? "")")
            #expect(sealedTo == session.attestation?.fetchedAt && sealedTo != first.fetchedAt, "the second request is sealed to the first record")
        } else {
            #expect(transport.calls.value == 1, "a follow-up request left after \(change)")
            #expect(sealedTo == first.fetchedAt)
            #expect(card == (change == "the place edited" ? TurnGates.placeChangedMidTurn : Self.stoppedMidTurn), "the card: \(card ?? "none")")
            #expect(card?.contains("nothing was sent") != true)
        }
    }

    /// protects: the maintainer's call, 2026-12-22: a check counts for one hour. One that passes it between the chat's gate and the
    /// request sends nothing and a new one is asked for. A record another check replaced there is no longer what the message was marked under.
    @Test(arguments: ["the hour", "the hour, a wall clock set back", "another record"])
    func aRecordThatNoLongerCountsAtTheLastLookSendsNothing(change: String) async throws {
        let r = try rig()
        let session = r.session
        let first = try #require(session.attestation)
        let asked = LockedBox(0)
        session.refreshDirectory = {}
        session.fetchRecord = { _, _, _ in asked.value += 1; try await Task.sleep(for: .seconds(60)); return nil }
        let transport = ToolThenAnswer {}
        let id = try await send(r, transport) {
            switch change {
            case "the hour": session.now = { first.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
            case "another record": session.attestation = Self.newer()
            default:
                session.now = { first.fetchedAt.addingTimeInterval(-7200) }
                session.bootNow = { .seconds(ConfidentialSession.attestationMaxAge + 1) }
            }
        }
        defer { session.attestationTask?.cancel() }
        #expect(transport.calls.value == 0, "a request left: \(change)")
        #expect(r.vm.lastError(in: id)?.userMessage.contains("nothing was sent") == true)
        #expect(try rows(r, in: id).allSatisfy { !$0.isE2EE }, "a question that was not sent is marked as sent sealed")
        if change != "another record" {
            for _ in 0..<100 where asked.value == 0 { try await Task.sleep(for: .milliseconds(20)) }
            #expect(asked.value == 1, "no new check was asked for")
        }
    }

    /// The session is another place's by the second request: it says nothing about this turn.
    @Test func anotherPlacePickedBetweenTwoRoundsDoesNotStopTheTurn() async throws {
        let r = try rig()
        let session = r.session, store = r.store, other = r.other
        let transport = ToolThenAnswer {
            store.currentProviderID = other.id.uuidString
            session.tlsAttestation = .failed("the certificate changed")
        }
        let id = try await send(r, transport)
        #expect(transport.calls.value == 2, "another place's session stopped this turn")
        let reply = try #require(try rows(r, in: id).first(where: { $0.role == .assistant }))
        #expect(reply.content.contains("an answer"))
    }

    /// protects: the send path's rule for the last step (2026-12-22). A hard failure that lands after the chat's gate
    /// was read and before the request is handed over stops the send: no request, the hard block's "nothing was
    /// sent", and the sealed marks this gate wrote come off again.
    @Test func aHardFailureAfterTheGateAndBeforeTheFirstRequestSendsNothing() async throws {
        let r = try rig()
        let session = r.session
        let transport = ToolThenAnswer {}
        let id = try await send(r, transport) { session.tlsAttestation = .failed("the certificate changed") }
        try #require(session.degradeIsHardFailure, "precondition: the check failed hard after the gate")
        #expect(transport.calls.value == 0, "a request left after the hard failure")
        let all = try rows(r, in: id)
        #expect(all.allSatisfy { !$0.isE2EE }, "a question that was not sent is marked as sent sealed")
        #expect(!all.contains { $0.role == .assistant && !$0.content.isEmpty }, "a reply was written")
        let card = r.vm.lastError(in: id)?.userMessage
        #expect(card?.contains("nothing was sent") == true, "the card does not say nothing was sent: \(card ?? "none")")
    }

    /// protects: 3d (the 1.2.2 review, 2026-12-22). The last look read only a block: a check that became "couldn't
    /// confirm" after the gate and before the request still sent, with nobody asked. It sends nothing now, and the card
    /// says to send again, which asks.
    @Test func aSoftChangeAfterTheGateAndBeforeTheFirstRequestSendsNothing() async throws {
        let r = try rig()
        let session = r.session
        let transport = ToolThenAnswer {}
        let fetched = AttestationRecord.preview.fetchedAt
        let id = try await send(r, transport) {
            session.attestationFetchFailed = true
            session.now = { fetched.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
        }
        try #require(!session.degradeIsHardFailure && session.sendPolicy == .confirm, "precondition: a soft change")
        #expect(transport.calls.value == 0, "a request left after the soft change, with nobody asked")
        let all = try rows(r, in: id)
        #expect(all.allSatisfy { !$0.isE2EE }, "a question that was not sent is marked as sent sealed")
        let card = r.vm.lastError(in: id)?.userMessage
        #expect(card?.contains("nothing was sent") == true, "the card does not say nothing was sent: \(card ?? "none")")
    }

    /// protects: 3d. The place a turn was tapped for, edited after the gate and before the request (here its model),
    /// gets nothing: the request would go somewhere the tap never named.
    @Test func aPlaceEditedAfterTheGateAndBeforeTheFirstRequestGetsNothing() async throws {
        let r = try rig()
        let store = r.store
        let transport = ToolThenAnswer {}
        let id = try await send(r, transport) {
            guard var edited = store.activeProvider else { return }
            edited.model = "another-model"
            store.updateProvider(edited)
        }
        #expect(transport.calls.value == 0, "a request left for a place edited since the tap")
        let card = r.vm.lastError(in: id)?.userMessage
        #expect(card == TurnGates.placeChangedRefusal, "the card: \(card ?? "none")")
    }

    /// protects: item 2, generateResponse's first re-read (the 1.2.2 review, 2026-12-22). The key edited while
    /// prepareTurn waits for the checks: the turn kept the key it read before the wait. It is refused right after the
    /// wait, before the gate, so nothing leaves and the last look never has to catch it.
    @Test func aKeyEditedDuringTheChecksWaitGetsNothing() async throws {
        let r = try rig()
        let session = r.session, store = r.store
        let provider = try #require(store.activeProvider)
        // The key below is filed under near.ai's address in the simulator's keychain: it must not outlive the test.
        defer { try? store.setCredential("", forProviderID: provider.id) }
        let poll = ConfidentialSession.verifierSettlePoll
        ConfidentialSession.verifierSettlePoll = .milliseconds(10)
        defer { ConfidentialSession.verifierSettlePoll = poll }
        session.tlsTask = Task {}
        session.tlsAttestation = nil
        try #require(session.verdictsPending, "precondition: the send waits for a check")
        let transport = ToolThenAnswer {}
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        // The turn cannot leave prepareTurn before the check lands, so 300 ms puts the edit inside the wait.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            var keyed = provider
            keyed.requiresAPIKey = true
            store.updateProvider(keyed)
            try? store.setCredential("a-key-typed-during-the-wait", forProviderID: provider.id)
            session.tlsAttestation = .verified
        }
        var thread: ChatThread?
        r.vm.prompt = "QUESTION"
        r.vm.generate(currentThread: &thread, modelContext: r.container.mainContext, settings: Self.settings,
                      providers: store, session: session, llm: r.llm)
        try await Task.sleep(for: .milliseconds(400))
        for _ in 0..<250 where r.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        let id = try #require(thread).id
        #expect(transport.calls.value == 0, "a request left with the key read before the wait")
        #expect(r.vm.lastError(in: id)?.userMessage != TurnGates.placeChangedRefusal,
                "only the last look caught it: the gate ran on a place that was gone")
        #expect(try rows(r, in: id).allSatisfy { !$0.isE2EE }, "an unsent question is marked as sent sealed")
    }

    /// protects: item 2, generateResponse's second re-read. A home server's kind probe can take two seconds; a
    /// model picked for that place meanwhile got the request under the old model. It is refused right after the probe.
    @Test func aHomePlaceEditedDuringItsKindProbeGetsNothing() async throws {
        let r = try rig()
        let store = r.store
        let box = Provider(name: "box", endpoint: "http://192.168.1.5:8000/v1/chat/completions", model: "m",
                           requiresAPIKey: false)
        let boxID = store.addProvider(box)
        store.currentProviderID = boxID.uuidString
        try #require(store.activeProvider?.isSelfHosted == true, "precondition: a home server")
        ReasoningControl.forgetProbesForTesting()
        let probe = ReasoningControl.ollamaProbe
        defer { ReasoningControl.ollamaProbe = probe; ReasoningControl.forgetProbesForTesting() }
        ReasoningControl.ollamaProbe = { _ in
            if var edited = store.providers.first(where: { $0.id == boxID }) {
                edited.model = "another-model"
                store.updateProvider(edited)
            }
            return false
        }
        let transport = ToolThenAnswer {}
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        r.vm.prompt = "QUESTION"
        r.vm.generate(currentThread: &thread, modelContext: r.container.mainContext, settings: Self.settings,
                      providers: store, session: r.session, llm: r.llm)
        try await Task.sleep(for: .milliseconds(40))
        for _ in 0..<250 where r.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        let id = try #require(thread).id
        #expect(transport.calls.value == 0, "a request left for the model read before the probe")
        #expect(r.vm.lastError(in: id)?.userMessage != TurnGates.placeChangedRefusal,
                "only the last look caught it: the gate ran on a place that was gone")
    }

    /// protects: item 2, the Shortcuts turn itself (RequestLLMIntent.answer, which perform() runs). A hard failure
    /// between two rounds stops it after the first request with the block's own words; one that lands after its gate and
    /// before its first request sends nothing. Before an earlier commit the turn ran with neither gate.
    @Test func aShortcutsTurnStopsOnAHardFailureBetweenRoundsAndBeforeItsFirstRequest() async throws {
        for beforeFirst in [false, true] {
            let r = try rig()
            let session = r.session
            let transport = ToolThenAnswer { if !beforeFirst { session.tlsAttestation = .failed("the certificate changed") } }
            r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
                if beforeFirst { MainActor.assumeIsolated { session.tlsAttestation = .failed("the certificate changed") } }
                return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
            }
            let said = await RequestLLMIntent.answer(prompt: "QUESTION", in: ChatThread(), systemPrompt: "",
                                                     maxCharacters: nil, llm: r.llm, settings: Self.settings,
                                                     providers: r.store, saved: r.store, session: session)
            try #require(session.degradeIsHardFailure, "precondition: the check failed hard")
            guard case .refusal(let words) = said else {
                Issue.record("before first: \(beforeFirst): the turn's reply was read out: \(said)"); continue
            }
            if beforeFirst {
                #expect(transport.calls.value == 0, "a request left after the hard failure")
                #expect(words.contains("nothing was sent"), "the words: \(words)")
            } else {
                #expect(transport.calls.value == 1, "a follow-up request left after the hard failure")
                #expect(words == session.e2eeAsk(pendingAsk: nil).message, "the words: \(words)")
            }
        }
    }

    /// protects: the review of 2026-12-23. A Shortcuts turn read its key only after prepareTurn's wait, for the request
    /// and for the last look alike: a key replaced during the wait went out, compared with itself. It reads the key
    /// with the address before the wait, as the chat does, and the last look refuses the change.
    @Test func aShortcutsTurnWhoseKeyWasReplacedDuringTheChecksWaitGetsNothing() async throws {
        let r = try rig()
        let session = r.session, store = r.store
        var keyed = try #require(store.activeProvider)
        keyed.requiresAPIKey = true
        store.updateProvider(keyed)
        try store.setCredential("the-key-at-the-start", forProviderID: keyed.id)
        defer { try? store.setCredential("", forProviderID: keyed.id) }
        let poll = ConfidentialSession.verifierSettlePoll
        ConfidentialSession.verifierSettlePoll = .milliseconds(10)
        defer { ConfidentialSession.verifierSettlePoll = poll }
        session.tlsTask = Task {}
        session.tlsAttestation = nil
        try #require(session.verdictsPending, "precondition: the turn waits for a check")
        let transport = ToolThenAnswer {}
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        // The turn cannot leave prepareTurn before the check lands, so 300 ms puts the new key inside the wait.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            try? store.setCredential("a-key-typed-during-the-wait", forProviderID: keyed.id)
            session.tlsAttestation = .verified
        }
        let said = await RequestLLMIntent.answer(prompt: "QUESTION", in: ChatThread(), systemPrompt: "",
                                                 maxCharacters: nil, llm: r.llm, settings: Self.settings,
                                                 providers: store, saved: store, session: session)
        #expect(transport.calls.value == 0, "a request left with a key typed after the turn began")
        guard case .refusal(let words) = said else { Issue.record("the turn's reply was read out: \(said)"); return }
        #expect(words.contains("nothing was sent"), "the words: \(words)")
    }

    /// protects: the review of 2026-12-23. A Shortcuts turn checked its place against its own copy of the places, made
    /// when it began: one edited or deleted in the app during the turn still got the message. The last look reads the
    /// app's own store and refuses with the composer's words; an untouched place still gets its one turn (the control).
    @Test(arguments: ["edited", "deleted", "untouched"])
    func aShortcutsTurnSeesAPlaceChangedInTheAppDuringTheTurn(change: String) async throws {
        let r = try rig()
        let provider = try #require(r.store.activeProvider)
        let app = ProviderStore(inMemory: true)
        app.addProvider(provider)
        app.currentProviderID = provider.id.uuidString
        let transport = ToolThenAnswer {}
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            // After the intent's gate, before its first request.
            MainActor.assumeIsolated {
                switch change {
                case "edited":
                    var edited = provider
                    edited.model = "another-model"
                    app.updateProvider(edited)
                case "deleted": app.providers.removeAll()
                default: break
                }
            }
            return TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let said = await RequestLLMIntent.answer(prompt: "QUESTION", in: ChatThread(), systemPrompt: "",
                                                 maxCharacters: nil, llm: r.llm, settings: Self.settings,
                                                 providers: r.store, saved: app, session: r.session)
        if change == "untouched" {
            #expect(transport.calls.value > 0, "control: the turn did not run")
        } else {
            #expect(transport.calls.value == 0, "a request left for a place \(change) in the app")
            guard case .refusal(let words) = said else { Issue.record("the turn's reply was read out: \(said)"); return }
            #expect(words.contains(TurnGates.placeChangedRefusal), "not the composer's words: \(words)")
        }
    }

    /// `perform()` hands the last look the app's store: the host app's init set it.
    @Test func theAppsStoreIsThereForAShortcutsTurn() {
        #expect(ProviderStore.app != nil, "a Shortcuts turn would check its place against its own copy")
    }

    /// protects: Shortcuts runs its turn under the same two gates as the chat (RequestLLMIntent passes these to
    /// generateTurn). Before it, a Shortcuts turn with a web search sent its follow-up request under a hard failure.
    @Test func theTwoGatesShortcutsSharesStopOnlyOnThisPlacesOwnHardFailure() async throws {
        let r = try rig()
        let place = ConfidentialSession.TurnPlace(try #require(r.store.activeProvider))
        let gates = TurnGates(session: r.session, place: place)
        let round = gates.beforeNext, handOver = gates.beforeFirst
        #expect(await round() == nil && handOver() == nil, "a clear session stopped a turn")
        r.session.tlsAttestation = .failed("the certificate changed")
        try #require(r.session.degradeIsHardFailure && r.session.sendPolicy == .block)
        #expect(await round() == r.session.e2eeAsk(pendingAsk: nil).message)
        #expect(handOver()?.contains("nothing was sent") == true)
        r.store.currentProviderID = r.other.id.uuidString
        #expect(await round() == nil && handOver() == nil, "another place's session spoke for this turn")
    }

    /// protects: a check counts for one hour (the maintainer's call, 2026-12-22). Security review, 2026-12-23: a turn whose
    /// place was switched away after its gate was not held to its own record's hour before its first request.
    @Test func aTurnOffTheSessionStillReadsItsOwnRecordsHourBeforeItsFirstRequest() throws {
        let r = try rig()
        let place = ConfidentialSession.TurnPlace(try #require(r.store.activeProvider))
        let context = try #require(r.session.currentTEEContext())
        try #require(context.e2eePeer != nil, "precondition: the turn is sealed")
        let gates = TurnGates(session: r.session, place: place, seal: TurnSeal(context))
        r.store.currentProviderID = r.other.id.uuidString
        #expect(gates.beforeFirst() == nil)
        r.session.now = { context.attestation.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
        #expect(gates.beforeFirst()?.contains("nothing was sent") == true)
        var answered = gates
        answered.ageAccepted = true
        #expect(answered.beforeFirst() == nil)
    }

    /// protects: a check counts for one hour, and "send anyway" about one record's age is about that record (Android's review,
    /// 2026-12-23). The answer also covered the record that took over between two requests, past its own hour.
    @Test func anAgeAnsweredDoesNotCoverTheRecordThatTakesOver() async throws {
        let r = try rig()
        let session = r.session, hour = ConfidentialSession.attestationMaxAge
        let place = ConfidentialSession.TurnPlace(try #require(r.store.activeProvider))
        let context = try #require(session.currentTEEContext())
        let first = context.attestation.fetchedAt
        let gates = TurnGates(session: session, place: place, seal: TurnSeal(context), ageAccepted: true)
        session.now = { first.addingTimeInterval(hour + 1) }
        #expect(await gates.beforeNext() == nil, "the record the answer was about")
        let newer = Self.newer()
        session.attestation = newer
        session.now = { newer.fetchedAt.addingTimeInterval(1) }
        #expect(await gates.beforeNext() == nil)
        try #require(gates.seal.context?.attestation.fetchedAt == newer.fetchedAt, "precondition: the newer record took over")
        session.now = { newer.fetchedAt.addingTimeInterval(hour + 1) }
        #expect(await gates.beforeNext() == Self.stoppedMidTurn)
    }
}
