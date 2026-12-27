//
//  ReadyNoticeTests.swift
//  teemoonTests
//
//  protects: a reply that finishes or fails while the app is in the background posts one content-free local
//  notification, with Android's words (TurnNotification.Ready / the failure notice); a foreground turn, a stopped turn,
//  denied permission or the Settings switch turned off post nothing. Permission is never asked at launch: the first
//  reply that ends while the user is away arms a one-line offer in that chat, and only "allow" raises the system
//  prompt. "not now" holds for the install. Before (2026-12-19): iOS gave no sign at all; the continued-processing
//  box just disappeared when the task completed.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@MainActor
final class FakeNoticePoster: ReadyNoticePosting {
    var answer: ReadyNotice.Permission
    var grants: Bool
    private(set) var posted: [ReadyNotice.Payload] = []
    private(set) var prompts = 0
    init(_ answer: ReadyNotice.Permission, grants: Bool = true) {
        self.answer = answer
        self.grants = grants
    }
    func permission() async -> ReadyNotice.Permission { answer }
    func requestPermission() async -> Bool {
        prompts += 1
        answer = grants ? .allowed : .denied
        return grants
    }
    func post(_ payload: ReadyNotice.Payload) { posted.append(payload) }
}

@Suite("Reply-ready notice")
@MainActor struct ReadyNoticeTests {

    private func defaults() -> UserDefaults {
        let name = "ReadyNoticeTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func center(_ poster: FakeNoticePoster, away: Bool, defaults d: UserDefaults? = nil) -> ReadyNoticeCenter {
        ReadyNoticeCenter(poster: poster, defaults: d ?? defaults(), isInBackground: { away })
    }

    private func end(_ c: ReadyNoticeCenter, _ state: ReplyState, in id: UUID) async {
        c.turnEnded(state, in: id)
        await c.lastSettle?.value
    }

    // MARK: Which endings speak

    @Test func onlyAFinishedOrFailedTurnSpeaks() {
        #expect(ReadyNotice.kind(for: .complete) == .ready)
        for failed in [ReplyState.failed, .decryptFailed, .cutOff, .interrupted] {
            #expect(ReadyNotice.kind(for: failed) == .didntFinish, "\(failed)")
        }
        // The user's own stop, a turn that never became a reply, and anything still live say nothing.
        for silent in [ReplyState.stopped, .restored, .discarded, .returned, .idle, .gating, .awaitingConfirm,
                       .requesting, .streaming, .toolRunning] {
            #expect(ReadyNotice.kind(for: silent) == nil, "\(silent)")
        }
    }

    // MARK: Post / no post

    @Test func aForegroundFinishPostsNothing() async {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: false)
        await end(c, .complete, in: UUID())
        await end(c, .failed, in: UUID())
        #expect(poster.posted.isEmpty)
        #expect(c.offerThreadID == nil, "the offer is for a reply that finished while away")
    }

    @Test func aBackgroundFinishPostsReady() async {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .complete, in: id)
        #expect(poster.posted == [ReadyNotice.payload(.ready, threadID: id)])
        #expect(poster.posted.first?.title == "your answer is ready")
    }

    @Test func aBackgroundFailurePostsTheFailureNotice() async {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .failed, in: id)
        #expect(poster.posted.map(\.title) == ["that turn didn't finish"])
        #expect(poster.posted.map(\.body) == ["open to see why"])
        #expect(poster.posted.first?.threadID == id)
    }

    @Test func deniedPermissionPostsNothingAndOffersNothing() async {
        let poster = FakeNoticePoster(.denied)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .complete, in: id)
        #expect(poster.posted.isEmpty)
        #expect(!c.offerShows(in: id, sceneActive: true))
    }

    @Test func theSettingsSwitchOffPostsNothing() async {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        _ = await c.setOn(false)
        await end(c, .complete, in: UUID())
        #expect(poster.posted.isEmpty)
        #expect(!c.isOn)
    }

    @Test func aStoppedTurnPostsNothing() async {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        await end(c, .stopped, in: UUID())
        #expect(poster.posted.isEmpty)
    }

    @Test func oneChatsNoticesReplaceRatherThanStack() async {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        let a = UUID(), b = UUID()
        await end(c, .complete, in: a)
        await end(c, .failed, in: a)
        await end(c, .complete, in: b)
        #expect(poster.posted.count == 3, "one notice per finished turn")
        #expect(poster.posted[0].identifier == poster.posted[1].identifier, "the same chat's notice replaces")
        #expect(poster.posted[0].identifier != poster.posted[2].identifier, "another chat's does not")
    }

    // MARK: Content-free

    @Test func thePayloadCarriesOnlyTheFixedWordsAndTheChatsID() {
        let id = UUID()
        let fixed: Set<String> = ["", ReadyNotice.Words.readyTitle, ReadyNotice.Words.failedTitle,
                                  ReadyNotice.Words.failedBody]
        for kind in [ReadyNotice.Kind.ready, .didntFinish] {
            let p = ReadyNotice.payload(kind, threadID: id)
            #expect(fixed.contains(p.title) && fixed.contains(p.body))
            #expect(p.identifier == ReadyNotice.identifier(threadID: id))
            #expect(Set(p.userInfo.keys) == [ReadyNotice.threadIDKey])
            #expect(ReadyNotice.threadID(fromUserInfo: p.userInfo) == id, "a tap must find the chat again")
        }
    }

    /// The real send path: the chat's title, the question, the reply and the model name never reach the notice.
    /// Sentinels, not words: the fixed copy ("your answer is ready") may share ordinary words with a chat.
    @Test func aRealTurnInTheBackgroundPostsAContentFreeNotice() async throws {
        let question = "QSENTINEL-7f3a91", reply = "RSENTINEL-c20e5d", title = "TSENTINEL-4b81aa",
            model = "MSENTINEL-e93f07"
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        let h = try harness(Answers(.success("\(reply) body")), model: model)
        let context = h.container.mainContext
        let chat = ChatThread(); chat.title = title
        context.insert(chat)
        try context.save()
        let vm = ChatViewModel()
        vm.readyNotices = c
        vm.makeTitleTransport = { _, _, _ in nil }
        var thread: ChatThread? = chat
        vm.prompt = question
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: h.store, session: h.session, llm: h.llm)
        try await waitFor { vm.generatingThreadID == nil && c.lastSettle != nil }
        await c.lastSettle?.value

        try #require(poster.posted.count == 1)
        let p = poster.posted[0]
        #expect(p == ReadyNotice.payload(.ready, threadID: chat.id))
        let everything = [p.title, p.body, p.identifier] + p.userInfo.flatMap { ["\($0.key)", "\($0.value)"] }
        for secret in [question, reply, title, model] {
            #expect(!everything.contains { $0.contains(secret) }, "the notice carries \(secret)")
        }
    }

    @Test func aRealTurnThatFailsInTheBackgroundPostsTheFailureNotice() async throws {
        let poster = FakeNoticePoster(.allowed)
        let c = center(poster, away: true)
        let h = try harness(Answers(.failure(URLError(.notConnectedToInternet))))
        let context = h.container.mainContext
        let vm = ChatViewModel()
        vm.readyNotices = c
        vm.makeTitleTransport = { _, _, _ in nil }
        var thread: ChatThread? = nil
        vm.prompt = "anything"
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: h.store, session: h.session, llm: h.llm)
        try await waitFor { vm.generatingThreadID == nil && c.lastSettle != nil }
        await c.lastSettle?.value
        let id = try #require(thread?.id)
        #expect(poster.posted == [ReadyNotice.payload(.didntFinish, threadID: id)])
    }

    // MARK: The offer

    @Test func theFirstReplyFinishedWhileAwayArmsTheOfferInThatChatOnly() async {
        let poster = FakeNoticePoster(.notAsked)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .complete, in: id)
        #expect(poster.posted.isEmpty, "nothing posts before permission")
        #expect(poster.prompts == 0, "never asked by itself")
        #expect(c.offerShows(in: id, sceneActive: true))
        #expect(!c.offerShows(in: id, sceneActive: false), "only once the user is back")
        #expect(!c.offerShows(in: UUID(), sceneActive: true), "not in another chat")
        #expect(!c.offerShows(in: nil, sceneActive: true))
    }

    @Test func noOfferForAForegroundReplyOrAStop() async {
        let poster = FakeNoticePoster(.notAsked)
        let id = UUID()
        let here = center(poster, away: false)
        await end(here, .complete, in: id)
        #expect(!here.offerShows(in: id, sceneActive: true))
        let stopped = center(poster, away: true)
        await end(stopped, .stopped, in: id)
        #expect(!stopped.offerShows(in: id, sceneActive: true))
    }

    @Test func notNowStaysQuietForTheInstall() async {
        let poster = FakeNoticePoster(.notAsked)
        let d = defaults()
        let c = center(poster, away: true, defaults: d)
        let id = UUID()
        await end(c, .complete, in: id)
        c.notNow()
        #expect(!c.offerShows(in: id, sceneActive: true))
        #expect(poster.prompts == 0, "\"not now\" never raises the system prompt")
        // A later launch (same defaults): still quiet.
        let later = center(poster, away: true, defaults: d)
        await end(later, .complete, in: id)
        #expect(!later.offerShows(in: id, sceneActive: true))
        #expect(poster.posted.isEmpty)
    }

    @Test func allowRaisesTheSystemPromptOnceAndThenNoticesPost() async {
        let poster = FakeNoticePoster(.notAsked, grants: true)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .complete, in: id)
        await c.allow()
        #expect(poster.prompts == 1)
        #expect(!c.offerShows(in: id, sceneActive: true))
        #expect(c.isOn)
        await end(c, .complete, in: id)
        #expect(poster.posted == [ReadyNotice.payload(.ready, threadID: id)])
    }

    @Test func allowThatTheSystemRefusesLeavesItOffAndAsksNoMore() async {
        let poster = FakeNoticePoster(.notAsked, grants: false)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .complete, in: id)
        await c.allow()
        #expect(!c.isOn)
        await end(c, .complete, in: id)
        #expect(!c.offerShows(in: id, sceneActive: true))
        #expect(poster.posted.isEmpty)
    }

    // MARK: Settings switch

    @Test func theSwitchReflectsTheSystemState() async {
        let poster = FakeNoticePoster(.denied)
        let c = center(poster, away: true)
        await c.refresh()
        #expect(!c.isOn, "denied in iOS Settings reads off")
        poster.answer = .allowed
        await c.refresh()
        #expect(c.isOn, "allowed in iOS Settings reads on")
    }

    @Test func turningTheSwitchOnAsksTheSystemOrSendsToSettings() async {
        let fresh = FakeNoticePoster(.notAsked)
        let a = center(fresh, away: true)
        await a.refresh()
        #expect(await a.setOn(true) == .done)
        #expect(fresh.prompts == 1 && a.isOn)

        let refused = FakeNoticePoster(.denied)
        let b = center(refused, away: true)
        await b.refresh()
        #expect(await b.setOn(true) == .openSystemSettings, "iOS asks once: after a no, only its Settings can say yes")
        #expect(refused.prompts == 0)
    }

    @Test func turningTheSwitchOnAfterNotNowWorks() async {
        let poster = FakeNoticePoster(.notAsked)
        let c = center(poster, away: true)
        let id = UUID()
        await end(c, .complete, in: id)
        c.notNow()
        #expect(await c.setOn(true) == .done)
        await end(c, .complete, in: id)
        #expect(poster.posted.count == 1)
    }

    // MARK: Tap

    @Test func aTapAsksToOpenThatChat() {
        let c = center(FakeNoticePoster(.allowed), away: false)
        let id = UUID()
        c.tapped(userInfo: ReadyNotice.payload(.ready, threadID: id).userInfo)
        #expect(c.openRequest == id)
        c.tapped(userInfo: ["threadID": "not a uuid"])
        #expect(c.openRequest == id, "a malformed tap changes nothing")
    }

    // MARK: Harness (as ThreadActivityTests)

    final class Answers: GenerationTransport, @unchecked Sendable {
        let result: Result<String, Error>
        init(_ result: Result<String, Error>) { self.result = result }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            try await Task.sleep(for: .milliseconds(50))
            let text = try result.get()
            onPartialContent(text)
            return TurnOutput(content: text)
        }
    }

    struct Harness {
        let container: ModelContainer
        let store: ProviderStore
        let session: ConfidentialSession
        let llm: ChatGeneration
    }

    private func harness(_ transport: any GenerationTransport, model: String = "m") throws -> Harness {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: model,
                                requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        return Harness(container: container, store: store, session: ConfidentialSession(providers: store), llm: llm)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }
}
