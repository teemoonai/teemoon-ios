//
//  BusyRetryTests.swift
//  teemoonTests
//
//  protects: when near.ai is overloaded teemoon waits and tries again (the maintainer's call, 2026-12-23): up to four more tries, never
//  more than 20 s of waiting, each asked at the gates and sealed afresh; a stop, or the place left or changed, ends it and nothing
//  more is sent; then one message, never a loop.
//

import CryptoKit
import Foundation
import NearAITrust
import Testing
@testable import teemoon

@Suite("near.ai is busy", .serialized)
@MainActor struct BusyRetryTests {
    // MARK: how long

    @Test func theWaitsDoubleAndANamedWaitWins() {
        var plain = BusyRetry()
        #expect((0..<4).map { _ in plain.next(named: .none, shortening: 0) } == [.seconds(1), .seconds(2), .seconds(4), .seconds(8)])
        #expect(plain.next(named: .none, shortening: 0) == nil && plain.waited == .seconds(15), "no fifth try")
        var short = BusyRetry()
        #expect((0..<4).map { _ in short.next(named: .none, shortening: 1) } == [.milliseconds(750), .milliseconds(1500), .seconds(3), .seconds(6)])
        var named = BusyRetry()
        #expect(named.next(named: .wait(.seconds(5)), shortening: 1) == .seconds(5), "a named wait is never shortened")
        #expect(named.next(named: .wait(.seconds(16)), shortening: 0) == nil, "5 s and 16 s are more than 20 s")
        #expect(named.next(named: .wait(.seconds(15)), shortening: 0) == .seconds(15))
        #expect(named.next(named: .none, shortening: 0) == nil, "nothing is left of the 20 s")
        var unread = BusyRetry()
        #expect(unread.next(named: .unreadable, shortening: 0) == nil, "it named a wait nobody can read: no guess")
        #expect(BusyRetry.statuses == [429, 503])
    }

    @Test func retryAfterMsComesFirst() {
        #expect(BusyRetry.named { ["retry-after-ms": "1500", "retry-after": "7"][$0] } == .wait(.milliseconds(1500)))
        #expect(BusyRetry.named { ["retry-after": "7"][$0] } == .wait(.seconds(7)))
        #expect(BusyRetry.named { _ in nil } == .none)
        #expect(BusyRetry.named { ["retry-after": "soon"][$0] } == .unreadable)
    }

    // MARK: one request, through the transport

    static let overloaded = #"{"error":{"message":"The service is temporarily overloaded. Please retry with exponential backoff.","type":"service_overloaded"}}"#
    static let key = Curve25519.Signing.PrivateKey()

    /// near.ai, sealed; the wait's clock only counts.
    private struct Rig {
        var transport: HTTPTransport
        let slept: LockedBox<[Duration]>, shown: LockedBox<[Bool]>
        let text = LockedBox<[String]>([])
        func run() async throws -> TurnOutput {
            try await transport.runTurn(messages: [["role": "user", "content": "hello"]], includeTools: false, onPartialContent: { [text] t in text.withValue { $0.append(t) } })
        }
    }

    private static func rig(_ answers: [BusyStub.Answer], endpoint: String = "https://cloud-api.near.ai/v1", sealed: Bool = true,
                            left: @escaping @Sendable () async -> Bool = { false }, stops: @escaping @Sendable () async -> Bool = { false },
                            onSleep: @escaping @Sendable () async throws -> Void = {}) throws -> Rig {
        BusyStub.answers.value = answers
        BusyStub.sent.value = []
        NearAIModelCatalog.seeTierListForTests()
        let provider = Provider(name: endpoint.contains("near.ai") ? "near.ai" : "place", endpoint: endpoint, model: "z-ai/glm-5.3-flash")
        let pub = key.publicKey.rawRepresentation
        let record = AttestationRecord(
            composeHash: "t", mrtd: "t", osImageHash: "t", intelQuote: "", composeManifest: nil, gpuArch: nil,
            gpuNodeComposeHash: nil, modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil,
            modelEd25519PubKey: pub, quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
            fetchedAt: Date(), providerID: UUID())
        let context = sealed ? TEEContext(baseURL: try #require(provider.openAIBaseURL), model: provider.model, apiKey: "k",
                                          attestation: record, gpuNodeURL: nil, e2eePeer: try .sealing(to: pub)) : nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BusyStub.self]
        let session = URLSession(configuration: config)
        var transport = HTTPTransport(provider: provider, apiKey: "k", teeContext: context, tools: [], urlSession: session, wire: .stubbed(session))
        let slept = LockedBox<[Duration]>([]), shown = LockedBox<[Bool]>([])
        transport.busy = BusyTurn(clock: BusyClock(sleep: { d in slept.withValue { $0.append(d) }; try await onSleep() }, shortening: { 0 }),
                                  waiting: { on in shown.withValue { $0.append(on) } }, left: left, stops: stops)
        return Rig(transport: transport, slept: slept, shown: shown)
    }

    private static func waited(_ rig: Rig) -> Duration { rig.slept.value.reduce(.zero, +) }

    @Test(arguments: [429, 503]) func aBusyAnswerThenAReplyIsOneAnswer(status: Int) async throws {
        var rig = try Self.rig([.busy(status), .reply("hi there")])
        let written = LockedBox<[ModelText]>([])
        rig.transport.onModelText = { text in written.withValue { $0.append(text) } }
        let out = try await rig.run()
        #expect(written.value == [.answer], "a sealed reply's first text is heard once opened, a busy answer never: \(written.value)")
        #expect(out.content == "hi there" && rig.text.value.last == "hi there")
        #expect(Self.waited(rig) == .seconds(1))
        #expect(rig.shown.value == [false, true, false], "the line shows during the wait alone: \(rig.shown.value)")
        let sealed = BusyStub.sent.value.compactMap { ($0["encrypted_request"] as? String) }
        #expect(sealed.count == 2 && Set(sealed).count == 2, "each try is its own envelope")
    }

    /// Every try counts as a request of the turn: a later refusal at the pin never reads as "nothing was sent". No other refusal is tried again.
    @Test func eachTryIsCountedAndOnlyTooBusyIsTriedAgain() async throws {
        let rig = try Self.rig([.busy(429), .busy(503), .reply("ok")]), counted = LockedBox(0)
        var transport = rig.transport
        transport.onRequestSent = { counted.withValue { $0 += 1 } }
        _ = try await transport.runTurn(messages: [["role": "user", "content": "hello"]], includeTools: false, onPartialContent: { _ in })
        #expect(counted.value == 3)
        for status in [500, 502, 408, 401] {
            let other = try Self.rig([.busy(status), .reply("ok")])
            await #expect(throws: LLMError.self) { try await other.run() }
            #expect(BusyStub.sent.value.count == 1 && other.slept.value.isEmpty, "\(status)")
        }
    }

    /// near.ai's plain models too; any other provider gets one request and its own words.
    @Test func onlyNearAIIsTriedAgain() async throws {
        let plain = try Self.rig([.busy(429), .plain("ok")], sealed: false)
        #expect(try await plain.run().content == "ok")
        #expect(BusyStub.sent.value.count == 2)
        let other = try Self.rig([.busy(429), .plain("ok")], endpoint: "https://api.example.com/v1", sealed: false)
        let error = await #expect(throws: LLMError.self) { try await other.run() }
        #expect(BusyStub.sent.value.count == 1 && other.slept.value.isEmpty)
        #expect(error?.userMessage == "place isn't taking more requests right now. try again in a minute." && error?.responseBody?.contains("exponential backoff") == true)
    }

    /// An account out of credit is not "busy": that sentence stays the provider's own. The rest reads in plain words, with the wait asked for.
    @Test func theCardSaysBusyInPlainWordsAndNeverForASpentAccount() {
        func line(_ status: Int, _ body: String = "", near: Bool = false, _ named: BusyRetry.Named = .none) -> String? {
            BusyCopy.line(status: status, body: body, provider: near ? "near.ai" : "openai", nearAI: near, named: named)
        }
        for spent in [#"{"error":{"message":"You exceeded your current quota.","code":"insufficient_quota"}}"#, "check your plan and Billing details", "no credits left", "balance too low"] {
            #expect(line(429, spent) == nil && line(429, spent, near: true) == nil, "\(spent)")
        }
        #expect(line(503) == "openai is busy right now. try again in a minute." && line(500) == nil && line(200) == nil)
        // After its own tries "in 2 seconds" is wrong (2026-12-25): near.ai's wait of a minute or less reads "a minute".
        for named in [2, 45, 60] { #expect(line(429, near: true, .wait(.seconds(named))) == Self.gaveUp, "\(named) s") }
        #expect(line(429, "", .wait(.seconds(45))) == "openai isn't taking more requests right now. try again in 45 seconds.", "other providers as they were")
        #expect(line(429, near: true, .wait(.seconds(90))) == "near.ai is busy right now. try again in 2 minutes.")
        #expect(line(429, near: true, .wait(.seconds(300))) == "near.ai is busy right now. try again in a few minutes.")
        #expect(line(429, near: true, .unreadable) == Self.gaveUp && line(429, near: true, .wait(.zero)) == Self.gaveUp)
    }
    static let gaveUp = "near.ai is busy right now. try again in a minute."

    /// Something of the reply is there (an earlier round's words): the turn ends as it always did. The tries are the whole message's.
    @Test func afterWordsOfTheReplyNothingIsTriedAgain() async throws {
        let rig = try Self.rig([.reply("some words. "), .busy(429), .reply("too late")])
        _ = try await rig.run()
        let error = await #expect(throws: LLMError.self) { try await rig.run() }
        #expect(BusyStub.sent.value.count == 2 && error?.userMessage == Self.gaveUp)
        let quiet = try Self.rig([.busy(429), .busy(429), .reply(""), .busy(429), .busy(429), .busy(429), .reply("too late")])
        _ = try? await quiet.run()   // a round that says nothing
        await #expect(throws: LLMError.self) { try await quiet.run() }
        #expect(BusyStub.sent.value.count == 6, "four tries for the message, not for each round: \(BusyStub.sent.value.count)")
    }

    /// One failure block (the maintainer's call, 2026-12-23): the card says it, so the empty reply's own "didn't finish. retry" goes.
    /// A reply with words, a mark the user must see, or no card keeps its line.
    @Test func aFailedTurnShowsOneBlock() throws {
        let vm = ChatViewModel.offline(), thread = ChatThread()
        let asked = Message(role: .user, content: "hi", thread: thread)
        let empty = Message(role: .assistant, content: "", thread: thread)
        empty.statusRaw = ReplyStatus.failed.rawValue
        let rows = [asked, empty]
        #expect(vm.replies.transcriptRows(rows).count == 2, "no card (after a relaunch): the row says it")
        vm.showCard(LLMError(source: .provider(name: "near.ai"), userMessage: Self.gaveUp, httpStatus: 429, url: nil, requestHeaders: nil,
                             requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: nil), in: thread.id)
        #expect(vm.replies.transcriptRows(rows).map(\.id) == [asked.id])
        empty.content = "half an ans"
        #expect(vm.replies.transcriptRows(rows).count == 2)
        empty.content = ""
        empty.sentBeforeConfirmed = "failed|x"
        #expect(vm.replies.transcriptRows(rows).count == 2)
    }

    @Test func fiveBusyAnswersEndInOneMessage() async throws {
        let rig = try Self.rig([BusyStub.Answer](repeating: .busy(429), count: 9))
        let error = try #require(await #expect(throws: LLMError.self) { try await rig.run() })
        #expect(BusyStub.sent.value.count == 5, "\(BusyStub.sent.value.count) requests")
        #expect(Self.waited(rig) == .seconds(15))
        #expect(error.userMessage == Self.gaveUp && error.httpStatus == 429)
        #expect(error.responseBody?.contains("temporarily overloaded") == true, "near.ai's own words stay in the details")
        #expect(rig.text.value.isEmpty)
    }

    @Test func aNamedWaitIsHeldAndOneTooLongIsNot() async throws {
        let named = try Self.rig([.busy(429, headers: ["Retry-After-Ms": "3000", "Retry-After": "9"]), .reply("ok")])
        _ = try await named.run()
        #expect(Self.waited(named) == .seconds(3))
        let long = try Self.rig([.busy(429, headers: ["Retry-After": "300"]), .reply("ok")])
        let error = try #require(await #expect(throws: LLMError.self) { try await long.run() })
        #expect(BusyStub.sent.value.count == 1 && long.slept.value.isEmpty, "it neither waits nor asks early")
        #expect(error.userMessage == "near.ai is busy right now. try again in a few minutes.")
    }

    @Test func twoBusyAnswersThenAStopSendNothingMore() async throws {
        let second = LockedBox(0)
        let rig = try Self.rig([.busy(429), .busy(429), .reply("too late")], onSleep: {
            // The second wait never ends by itself.
            if BusyStub.sent.value.count == 2 { second.withValue { $0 += 1 }; try await Task.sleep(for: .seconds(60)) }
        })
        let turn = Task { try await rig.run() }
        #expect(try await EnclaveListAskTests.until { second.value == 1 })
        turn.cancel()
        await #expect(throws: CancellationError.self) { try await turn.value }
        #expect(BusyStub.sent.value.count == 2, "a try left after the stop")
    }

    @Test func aPlaceLeftDuringTheWaitSendsNothingMore() async throws {
        let away = LockedBox(false)
        let rig = try Self.rig([.busy(429), .reply("too late")], left: { away.value }, onSleep: { away.value = true })
        await #expect(throws: SendStopped.self) { try await rig.run() }
        #expect(BusyStub.sent.value.count == 1)
        #expect(Self.waited(rig) < .seconds(1), "the wait went on without its place")
    }

    @Test func theGateIsAskedBeforeEachTry() async throws {
        let asked = LockedBox(0)
        let rig = try Self.rig([.busy(429), .busy(429), .reply("no")], stops: { asked.withValue { $0 += 1; return $0 == 2 } })
        await #expect(throws: SendStopped.self) { try await rig.run() }
        #expect(asked.value == 2 && BusyStub.sent.value.count == 2)
    }

    // MARK: what the gate asks

    private func gates(_ r: RoundGateTests.Rig) throws -> TurnGates {
        let provider = try #require(r.store.activeProvider)
        return TurnGates(session: r.session, place: .init(provider), sentTo: SendTap.Place(provider, key: r.store.credential(for: provider)), providers: r.store,
                         seal: TurnSeal(r.session.currentTEEContext()))
    }

    @Test func aPlaceChangedDuringTheWaitIsNotTriedAgain() async throws {
        let switched = try RoundGateTests().rig(), gate = try gates(switched)
        #expect(await gate.beforeRetry() == nil && !gate.placeLeft, "control: nothing changed")
        switched.store.currentProviderID = switched.other.id.uuidString
        #expect(gate.placeLeft)
        #expect(await gate.beforeRetry() == BusyCopy.placeChanged)
        let edited = try RoundGateTests().rig(), second = try gates(edited)
        var place = try #require(edited.store.activeProvider)
        place.model = "another-model"
        edited.store.updateProvider(place)
        #expect(await second.beforeRetry() == BusyCopy.placeChanged)
    }

    /// A check that ran out during the wait is asked for again before the next try, which is sealed to the new one.
    @Test func aCheckThatRunsOutDuringTheWaitIsAskedForAgain() async throws {
        let r = try RoundGateTests().rig(), session = r.session, gate = try gates(r)
        let first = try #require(session.attestation)
        let asked = LockedBox(0)
        let fresh = AttestationRecord.preview
        session.freezeAttestationFixtures = true
        session.refreshDirectory = {}
        session.fetchRecord = { _, _, _ in asked.value += 1; return fresh }
        session.now = { asked.value == 0 ? first.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) : fresh.fetchedAt }
        let why = await gate.beforeRetry()
        #expect(asked.value == 1, "the check was not asked for again")
        #expect(why == nil, "\(why ?? "")")
        #expect(gate.seal.context?.attestation.fetchedAt == fresh.fetchedAt, "the next try is sealed to the check that ran out")
        session.attestationTask?.cancel()
    }

    @Test func aHardFailureOrAnUnansweredAskDuringTheWaitStopsIt() async throws {
        let hard = try RoundGateTests().rig(), one = try gates(hard)
        hard.session.tlsAttestation = .failed("the certificate changed")
        #expect(await one.beforeRetry() == hard.session.e2eeAsk(pendingAsk: nil).message)
        let soft = try RoundGateTests().rig(), two = try gates(soft)
        soft.session.tlsAttestation = .inconclusive("the probe timed out")
        try #require(soft.session.sendPolicy == .confirm)
        #expect(await two.beforeRetry() == BusyCopy.checksChanged, "nobody said send anyway")
    }

    /// The chat shows one line while it waits, in the place the engine's load line has.
    @Test func theChipSaysNearAIIsBusy() {
        let llm = ChatGeneration()
        #expect(llm.engineLoadLine(at: Date()) == nil)
        llm.busyWaiting = true
        #expect(llm.engineLoadLine(at: Date()) == "near.ai is busy. trying again.")
    }
}

/// Answers the requests in order: a busy one, or a reply sealed to the request that asked.
final class BusyStub: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable {
        case busy(Int, headers: [String: String] = [:]), reply(String), plain(String)
    }
    static let answers = LockedBox<[Answer]>([])
    nonisolated(unsafe) static let sent = LockedBox<[[String: Any]]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var copy = request
        copy.httpBody = V4Stub.body(of: request)
        let body = copy.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        Self.sent.withValue { $0.append(body) }
        let next = Self.answers.withValue { $0.isEmpty ? Answer.busy(500) : $0.removeFirst() }
        var status = 200, headers = ["Content-Type": "text/event-stream"], data = Data()
        switch next {
        case .busy(let code, let more):
            status = code
            headers = ["Content-Type": "application/json"].merging(more) { $1 }
            data = Data(BusyRetryTests.overloaded.utf8)
        case .reply(let text):
            data = (try? E2EEV4SendTests.sse([E2EEV4SendTests.chunk(["content": text], finish: "stop")],
                                             session: E2EEV4SendTests.openWire(copy, modelKey: BusyRetryTests.key).session)) ?? Data()
        case .plain(let text):
            data = Data("data: {\"id\":\"x\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(text)\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
