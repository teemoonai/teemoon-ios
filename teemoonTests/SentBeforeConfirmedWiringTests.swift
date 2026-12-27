//
//  SentBeforeConfirmedWiringTests.swift
//  teemoonTests
//
//  A sealed send that went out while its record was still being checked: the question and its reply carry
//  "pending|<recordKey>", the session does not count it as end-to-end encrypted, and when the record's verdict
//  settles the mark clears (pass) or turns into "failed|" (hard fail).
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("sentBeforeConfirmed is written at send and settled per record", .serialized)
@MainActor struct SentBeforeConfirmedWiringTests {

    final class SealedAnswer: GenerationTransport, @unchecked Sendable {
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            onPartialContent("sealed answer")
            var out = TurnOutput(content: "sealed answer", finish: .stop)
            out.report.isE2EEActive = true
            return out
        }
    }

    /// What happens between a sealed reply's first word and its end.
    final class MidReply: GenerationTransport, @unchecked Sendable {
        @MainActor var lands: () -> Void = {}
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            onPartialContent("sealed")
            await MainActor.run { lands() }
            return try await SealedAnswer().runTurn(messages: messages, includeTools: includeTools, onPartialContent: onPartialContent)
        }
    }

    /// A turn whose request failed with `error`, before a word.
    final class Failing: GenerationTransport, @unchecked Sendable {
        let error: any Error
        init(_ error: any Error) { self.error = error }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput { throw error }
    }

    struct Rig {
        let container: ModelContainer
        let store: ProviderStore
        let session: ConfidentialSession
        let vm: ChatViewModel
        let thread: ChatThread?
        let never: Task<Void, Never>
        /// The record the send went out on: its key is the mark's (never a fresh `.preview`, stamped when read).
        let record: AttestationRecord
        var question: Message? { thread?.sortedMessages.first { $0.role == .user } }
        var reply: Message? { thread?.sortedMessages.last { $0.role == .assistant } }
    }

    /// How the message goes: each way makes its reply's row at another moment.
    enum Way: CaseIterable, Sendable { case send, retry, thinkHarder }

    /// The near.ai preview record with TLS still checking (`tls` nil) or ended so; the user confirms at the gate's question.
    /// `model`: stamp the record for a model id no other test uses, so its near.ai tier can be changed safely.
    private func sentWhileChecking(model: String? = nil, transport: any GenerationTransport = SealedAnswer(), way: Way = .send, tls: TLSAttestation? = nil,
                                   midReply: ((ConfidentialSession, ChatViewModel, ModelContext) -> Void)? = nil) async throws -> Rig {
        var provider = Provider.nearAI
        provider.model = model ?? AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        var record = AttestationRecord.preview
        if let model { record.model = model }
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.attestationTask?.cancel()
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
        session.tlsAttestation = tls
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        if tls == nil { session.tlsTask = never }
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(200)
        defer { ConfidentialSession.verifierSettleTimeout = previous }

        let container = try TestStore.inMemory()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel()
        if let midReply, let transport = transport as? MidReply { transport.lands = { midReply(session, vm, container.mainContext) } }
        vm.makeTitleTransport = { _, _, _ in nil }   // the title after a first reply has its own transport: nil sends nothing
        vm.prompt = "private question"
        var thread: ChatThread?
        if way == .send {
            vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                        providers: store, session: session, llm: llm)
        } else {
            // Under an old plain answer, which the new one replaces.
            vm.prompt = ""
            let chat = ChatThread(), question = Message(role: .user, content: "private question", thread: chat)
            for row in [question, Message(role: .assistant, content: "old answer", thread: chat)] { container.mainContext.insert(row) }
            try container.mainContext.save()
            thread = chat
            vm.retry(from: question, currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                     providers: store, session: session, llm: llm, effort: way == .thinkHarder ? .thinkHarder : .chatDefault)
        }
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!vm.raisedAsks.isEmpty, "precondition: the gate asked")
        session.rememberConfirmation(pending: session.sendPending, answering: .verification)
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm, acceptedDegrade: true)
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil)
        return Rig(container: container, store: store, session: session, vm: vm, thread: thread, never: never, record: record)
    }

    private func pendingKey(_ rig: Rig) -> String {
        SentBeforeConfirmed.pending(SentBeforeConfirmed.recordKey(for: rig.record))
    }

    @Test func aSendConfirmedWhileCheckingIsMarkedAndNotCounted() async throws {
        let rig = try await sentWhileChecking()
        defer { rig.never.cancel() }
        #expect(rig.reply?.content == "sealed answer")
        #expect(rig.reply?.sentBeforeConfirmed == pendingKey(rig))
        #expect(rig.question?.sentBeforeConfirmed == pendingKey(rig))
        #expect(rig.session.e2eeMessageCount == 0, "a reply sent before its record was confirmed counted as E2EE")
    }

    /// protects: a message that never left carries no line that says it was sent (2026-12-24: the card said "it wasn't sent" right under "sent while
    /// near.ai's hardware was still being checked"). One that may have left keeps it.
    @Test func aSendThatNeverLeftIsNotMarkedAsSent() async throws {
        let notSealed = LLMError(source: .provider(name: "near.ai"), userMessage: "the request couldn't be encrypted, so it wasn't sent.", httpStatus: nil, url: nil,
                                 requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: E2EEError.encryptionFailed)
        let refused = LLMError(source: .provider(name: "near.ai"), userMessage: GatewayPinRefused.userMessage, httpStatus: nil, url: nil,
                               requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: GatewayPinRefused())
        for error in [notSealed, refused, URLError(.secureConnectionFailed)] as [any Error] {
            let rig = try await sentWhileChecking(transport: Failing(error))
            defer { rig.never.cancel() }
            let thread = try #require(rig.thread)
            #expect(rig.vm.lastError(in: thread.id)?.userMessage.contains("sent") == true, "precondition: the card says it wasn't sent")
            #expect(thread.messages.allSatisfy { $0.sentBeforeConfirmed == nil }, "\(error)")
        }
        let cut = try await sentWhileChecking(transport: Failing(URLError(.networkConnectionLost)))
        defer { cut.never.cancel() }
        #expect(cut.question?.sentBeforeConfirmed == pendingKey(cut) && cut.reply?.sentBeforeConfirmed == pendingKey(cut), "it may have left")
    }

    /// Audit 1.2.0 LOW (narrowed, 2026-12-09): the question's sealed flag was `session.canSeal` at the tap. A send tapped
    /// before the first record landed stored false though it went out sealed, and a later Think Harder then restamped
    /// it out of an incident window. The row is made at the tap; the record lands before the send's gates run.
    @Test func aQuestionTappedBeforeTheRecordLandedIsStoredSealed() async throws {
        var provider = Provider.nearAI
        provider.model = AttestationRecord.preview.model ?? provider.model
        provider.requiresAPIKey = false
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let session = ConfidentialSession(providers: store)
        session.attestationTask?.cancel()
        session.attestation = nil
        try #require(!session.canSeal, "precondition: no record at the tap")
        let container = try TestStore.inMemory()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: SealedAnswer(), priorMessages: prior, events: events)
        }
        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, _ in nil }   // the title after a first reply has its own transport: nil sends nothing
        vm.prompt = "private question"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: session, llm: llm)
        // the record lands, fully verified, before the gates run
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
        session.tlsAttestation = .verified
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        if !vm.raisedAsks.isEmpty || vm.generatingThreadID != nil {
            Issue.record("the send did not go out sealed without an ask; the scenario needs another setup"); return
        }
        let question = thread?.sortedMessages.first { $0.role == .user }
        let reply = thread?.sortedMessages.last { $0.role == .assistant }
        try #require(reply?.isE2EE == true, "precondition: the turn went out sealed")
        #expect(question?.isE2EE == true, "the question's flag is the tap's canSeal, not what was sent")
    }

    @Test func aPassClearsTheMark() async throws {
        let rig = try await sentWhileChecking()
        rig.never.cancel()
        rig.session.tlsTask = nil
        rig.session.tlsAttestation = .verified
        for _ in 0..<2 { rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: rig.container.mainContext) }
        #expect(rig.reply?.sentBeforeConfirmed == nil)
        #expect(rig.question?.sentBeforeConfirmed == nil)
        #expect(rig.session.e2eeMessageCount == 2, "confirmed, and still not counted as encrypted, or counted twice")
    }

    /// protects: the record's end may come while the reply is written (2026-12-25: the reply's own end put the old mark back). A pass clears both rows and counts
    /// them, a failure stays, and a newer record that is green says nothing of a reply that went out on the one before.
    @Test(arguments: ["pass", "fail", "new record"], Way.allCases)
    func aRecordSettlesWhileTheReplyIsWritten(_ end: String, _ way: Way) async throws {
        let rig = try await sentWhileChecking(transport: MidReply(), way: way) { session, vm, context in
            if end == "new record" {
                var next = AttestationRecord.preview   // stamped when read
                next.model = session.attestation?.model
                next.gatewayNonce = "another"
                session.attestation = next
            }
            session.tlsAttestation = end == "fail" ? .failed("fingerprint mismatch") : .verified
            vm.settleSentBeforeConfirmed(session: session, modelContext: context)
        }
        defer { rig.never.cancel() }
        #expect(rig.reply?.content == "sealed answer")
        let key = SentBeforeConfirmed.recordKey(for: rig.record)
        let want: String? = switch end { case "pass": nil; case "fail": SentBeforeConfirmed.failed(key); default: SentBeforeConfirmed.pending(key) }
        #expect(rig.reply?.sentBeforeConfirmed == want && rig.question?.sentBeforeConfirmed == want, "\(end): \(rig.reply?.sentBeforeConfirmed ?? "nil")")
        #expect(rig.session.e2eeMessageCount == (end == "pass" ? 2 : 0), "\(end)")
    }

    /// protects: every way a message goes out marks its reply and counts it only once its record passes (2026-12-25: a Think Harder's row is made after the gate's
    /// mark, so it carried none, showed no line and counted as encrypted at once, also when the check then failed).
    @Test(arguments: Way.allCases, [true, false])
    func eachWayASealedReplyIsMadeCarriesItsMark(_ way: Way, _ isStillChecking: Bool) async throws {
        for passes in [true, false] {
            let rig = try await sentWhileChecking(way: way, tls: isStillChecking ? nil : .inconclusive("the node didn't answer"))
            defer { rig.never.cancel() }
            let key = SentBeforeConfirmed.recordKey(for: rig.record), context = rig.container.mainContext
            let mark = isStillChecking ? SentBeforeConfirmed.pending(key) : SentBeforeConfirmed.unconfirmed(key)
            #expect(rig.thread?.sortedMessages.map(\.content) == ["private question", "sealed answer"])
            #expect(rig.reply?.sentBeforeConfirmed == mark && rig.question?.sentBeforeConfirmed == mark, "\(way): \(rig.reply?.sentBeforeConfirmed ?? "nil")")
            #expect(rig.reply?.isE2EE == true && rig.session.e2eeMessageCount == 0, "\(way): counted before its record was confirmed")
            rig.session.tlsTask = nil
            rig.session.tlsAttestation = passes ? .verified : .failed("fingerprint mismatch")
            rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: context)
            #expect(rig.reply?.sentBeforeConfirmed == (passes ? nil : SentBeforeConfirmed.failed(key)), "\(way), passes \(passes)")
            #expect(rig.session.e2eeMessageCount == (passes ? 2 : 0), "\(way), passes \(passes)")
        }
    }

    @Test func aHardFailMarksTheReply() async throws {
        let rig = try await sentWhileChecking()
        rig.never.cancel()
        rig.session.tlsTask = nil
        rig.session.tlsAttestation = .failed("fingerprint mismatch")
        rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: rig.container.mainContext)
        let failed = SentBeforeConfirmed.failed(SentBeforeConfirmed.recordKey(for: rig.record))
        #expect(rig.reply?.sentBeforeConfirmed == failed)
        #expect(rig.question?.sentBeforeConfirmed == failed)
    }

    /// protects: "send anyway" over a check that ended without an answer is never told as a failure (2026-12-24: 1.2.1 showed the red line under it).
    /// A failure found later still turns it red; a later green end clears it.
    @Test func sentAnywayUnconfirmedIsNoFailureUntilOneIsFound() async throws {
        let rig = try await sentWhileChecking()
        rig.never.cancel()
        let context = rig.container.mainContext, key = SentBeforeConfirmed.recordKey(for: rig.record)
        rig.session.tlsTask = nil
        rig.session.tlsAttestation = .inconclusive("the node didn't answer")
        try #require(rig.session.sendPolicy == .confirm, "precondition: the check ended, not confirmed")
        let atSend = SentBeforeConfirmed.atSend(sealed: true, pending: rig.session.sendPending, policy: rig.session.sendPolicy, record: rig.session.attestation)
        #expect(atSend == SentBeforeConfirmed.unconfirmed(key))
        rig.reply?.sentBeforeConfirmed = atSend
        rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: context)
        #expect(SentBeforeConfirmed.mark(rig.reply?.sentBeforeConfirmed) == .sentUnconfirmed)
        rig.session.tlsAttestation = .failed("fingerprint mismatch")
        rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: context)
        #expect(SentBeforeConfirmed.mark(rig.reply?.sentBeforeConfirmed) == .checkFailedAfterSend)
        rig.reply?.sentBeforeConfirmed = atSend
        rig.session.tlsAttestation = .verified
        rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: context)
        #expect(rig.reply?.sentBeforeConfirmed == nil)
    }

    /// protects: a running file that differs from a log no hardware confirms blocks the next send, but it is not "failed its check".
    @Test func aBlockWithoutAFailureLeavesTheMark() async throws {
        let rig = try await sentWhileChecking()
        rig.never.cancel()
        rig.session.tlsTask = nil
        rig.session.tlsAttestation = .verified
        var scope = TrustScope(binding: .notBound, boot: .matches)
        scope.running = [.init(service: .init(service: "proxy", source: .init(commit: String(repeating: "a1", count: 20), file: "prod/a.yaml", fileSHA256: "s"),
                                              tag: nil, since: nil), outcome: .mismatch)]
        rig.session.trustScope = scope
        try #require(rig.session.degradeIsHardFailure && rig.session.blockFraming == .unconfirmed, "precondition: blocked, not failed")
        rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: rig.container.mainContext)
        #expect(rig.reply?.sentBeforeConfirmed == pendingKey(rig))
    }

    /// F5 (formal model): the model's tier was unknown at send (so it was attested and sealed); the tier list then
    /// resolves it to third-party, the attestation capability goes away and nothing reads as pending while the record's
    /// checks still run. That is not a verdict: the reply stays pending and is not counted.
    @Test func anUnknownTierResolvingToThirdPartyIsNotAPass() async throws {
        let model = "zai-org/S1-F5-TIER-PROBE"
        let rig = try await sentWhileChecking(model: model)
        defer { rig.never.cancel() }
        try #require(rig.reply?.sentBeforeConfirmed == pendingKey(rig), "precondition: sent while checking")
        NearAIModelCatalog.recordTiers([model: .teeThirdParty])
        #expect(!(rig.store.activeProvider?.capabilities.contains(.attestation) ?? true), "precondition: the tier moved")
        #expect(!rig.session.verdictsPending, "precondition: nothing reads as pending without the capability")
        rig.vm.settleSentBeforeConfirmed(session: rig.session, modelContext: rig.container.mainContext)
        #expect(rig.reply?.sentBeforeConfirmed == pendingKey(rig), "the pending mark was cleared without a verdict")
        #expect(rig.question?.sentBeforeConfirmed == pendingKey(rig))
        #expect(rig.session.e2eeMessageCount == 0)
    }
}
