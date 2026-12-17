//
//  BackgroundReplyTests.swift
//  teemoonTests
//
//  1.1.2: a cloud reply keeps running when the user switches apps (iOS 26 continued processing). Before it, every
//  turn ran on beginBackgroundTask alone and a cloud reply was stopped when its grace period ran out, mid-answer.
//  The scheduler is a fake: these tests never reach BGTaskScheduler or UIApplication.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@MainActor
final class FakeContinuedTask: ContinuedReplyTask {
    var expire: (@MainActor () -> Void)?
    var progress: [(Int64, Int64)] = []
    var completed: Bool?
    func setExpirationHandler(_ handler: @escaping @MainActor () -> Void) { expire = handler }
    func report(completed: Int64, total: Int64) { progress.append((completed, total)) }
    func complete(success: Bool) { completed = success }
}

@MainActor
final class FakeReplyScheduler: ReplyBackgroundScheduling {
    enum Answer { case launch, refuse, hold }
    var continuedProcessingAvailable: Bool
    var answer: Answer
    let bundleID = "ai.teemoon.app"
    var submitted: [(identifier: String, title: String, subtitle: String)] = []
    var tasks: [FakeContinuedTask] = []
    var pendingLaunch: [(any ContinuedReplyTask) -> Void] = []
    var graces: [Int: @MainActor () -> Void] = [:]
    var graceBegun = 0
    var resignHandlers: [Int: @MainActor () -> Void] = [:]
    private var next = 1

    init(continued: Bool = true, answer: Answer = .launch) {
        continuedProcessingAvailable = continued
        self.answer = answer
    }

    func submitContinued(identifier: String, title: StaticString, subtitle: StaticString,
                         launched: @escaping @MainActor (any ContinuedReplyTask) -> Void,
                         refused: @escaping @MainActor (Error?) -> Void) {
        submitted.append((identifier, "\(title)", "\(subtitle)"))
        switch answer {
        case .launch: let t = FakeContinuedTask(); tasks.append(t); launched(t)
        case .refuse: refused(nil)
        case .hold: pendingLaunch.append(launched)
        }
    }

    func beginGrace(name: String, onExpire: @escaping @MainActor () -> Void) -> Int? {
        graceBegun += 1
        defer { next += 1 }
        graces[next] = onExpire
        return next
    }

    func endGrace(_ ticket: Int) { graces[ticket] = nil }

    func observeResignActive(_ handler: @escaping @MainActor () -> Void) -> Int? {
        defer { next += 1 }
        resignHandlers[next] = handler
        return next
    }

    func stopObservingResignActive(_ token: Int) { resignHandlers[token] = nil }

    /// The user leaves the app (Home, a switch, Notification Centre): it resigns active while still in front.
    func resignActive() { for handler in Array(resignHandlers.values) { handler() } }

    /// The app is in the background and its grace period is over: every grace task still held expires.
    func graceRunsOut() { for expire in graces.values { expire() } }
}

@Suite("Background replies: policy")
struct BackgroundReplyPolicyTests {
    @Test func aCloudTurnOnIOS26UsesContinuedProcessing() {
        #expect(BackgroundReplyPolicy.mechanism(onDevice: false, continuedProcessingAvailable: true) == .continuedProcessing)
    }

    @Test func anOnDeviceTurnKeepsTheGraceTaskEvenOnIOS26() {
        #expect(BackgroundReplyPolicy.mechanism(onDevice: true, continuedProcessingAvailable: true) == .graceTask)
    }

    @Test func belowIOS26EveryTurnKeepsTheGraceTask() {
        #expect(BackgroundReplyPolicy.mechanism(onDevice: false, continuedProcessingAvailable: false) == .graceTask)
        #expect(BackgroundReplyPolicy.mechanism(onDevice: true, continuedProcessingAvailable: false) == .graceTask)
    }

    @Test func theGraceTaskIsHeldUntilAContinuedTaskLaunches() {
        #expect(BackgroundReplyPolicy.holdsGraceTask(.graceTask, continuedLaunched: false, refused: false))
        #expect(BackgroundReplyPolicy.holdsGraceTask(.continuedProcessing, continuedLaunched: false, refused: false))
        #expect(!BackgroundReplyPolicy.holdsGraceTask(.continuedProcessing, continuedLaunched: true, refused: false))
        #expect(BackgroundReplyPolicy.holdsGraceTask(.continuedProcessing, continuedLaunched: false, refused: true))
    }

    /// the maintainer 2026-11-29 ("Only when needed"): the system's banner shows only for a reply the user actually leaves.
    @Test func theRequestIsSubmittedWhenTheAppLeavesNotOnSend() {
        #expect("\(BackgroundReplyPolicy.submitAt)" == "resignActive")
    }

    @Test func expiryStopsTheTurnAsInterruptedThenReleasesTheTask() {
        #expect(BackgroundReplyPolicy.onExpiry == [.markBackgroundTimeExpired, .stopTurn, .releaseSystemTask])
    }

    @Test func theIdentifierStartsWithTheBundleIDAsApplePermits() {
        let turn = UUID(uuidString: "6F1D2C1A-0000-4000-8000-000000000001")!
        let id = BackgroundReplyPolicy.identifier(bundleID: "ai.teemoon.app.dev", turnID: turn)
        #expect(id == "ai.teemoon.app.dev.reply.6F1D2C1A-0000-4000-8000-000000000001")
    }

    @Test func progressAlwaysMovesAndIsNeverFullMidStream() {
        var last = -1.0
        for ticks in Int64(0)...500 {
            let p = BackgroundReplyPolicy.progress(ticks: ticks)
            let fraction = Double(p.completed) / Double(p.total)
            #expect(fraction > last && fraction < 1, "ticks \(ticks)")
            last = fraction
        }
    }

    /// The Live Activity shows on the lock screen: its words are fixed text, never the chat's.
    @Test func theLiveActivityWordsAreGenericConstants() throws {
        // StaticString: a literal by type, so no interpolated message, model or chat title can reach it.
        let words: [StaticString] = [BackgroundReplyPolicy.Wording.title, BackgroundReplyPolicy.Wording.subtitle]
        for word in words.map({ "\($0)" }) {
            #expect(!word.isEmpty)
            #expect(!word.contains("\\("), "\(word)")
            for field in ["model", "chat title", "message", "%@", "{", "}"] {
                #expect(!word.lowercased().contains(field), "\(word) names \(field)")
            }
        }
        // The source declares each as a bare literal: no interpolation, no field reads.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("teemoon/Chat/BackgroundReplyPolicy.swift"), encoding: .utf8)
        let wording = try #require(source.components(separatedBy: "enum Wording").last)
        #expect(!wording.contains("\\("))
        for field in ["content", "model", "thread", "title(", "provider", "message"] {
            #expect(!wording.contains(field + "."), "Wording reads \(field)")
        }
    }
}

@Suite("Background replies: the lease")
@MainActor struct ReplyBackgroundLeaseTests {
    @Test func aCloudTurnSubmitsWithTheGenericWordsAndHandsOverFromTheGraceTask() {
        let fake = FakeReplyScheduler()
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        #expect(lease.mechanism == .continuedProcessing)
        fake.resignActive()
        #expect(fake.submitted.count == 1)
        #expect(fake.submitted.first?.identifier.hasPrefix("ai.teemoon.app.reply.") == true)
        #expect(fake.submitted.first?.title == "\(BackgroundReplyPolicy.Wording.title)")
        #expect(fake.submitted.first?.subtitle == "\(BackgroundReplyPolicy.Wording.subtitle)")
        #expect(fake.graceBegun == 1 && fake.graces.isEmpty, "the grace task ends once the continued task runs")
        lease.tick(); lease.tick()
        #expect(fake.tasks.first?.progress.last.map { $0.0 } == 2)
        lease.end()
        #expect(fake.tasks.first?.completed == true)
    }

    @Test func anOnDeviceTurnSubmitsNothingAndHoldsTheGraceTask() {
        let fake = FakeReplyScheduler()
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: true, scheduler: fake) {}
        #expect(lease.mechanism == .graceTask)
        fake.resignActive()
        #expect(fake.submitted.isEmpty)
        #expect(fake.graces.count == 1)
        lease.end()
        #expect(fake.graces.isEmpty)
    }

    @Test func belowIOS26ACloudTurnHoldsTheGraceTask() {
        let fake = FakeReplyScheduler(continued: false)
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        #expect(lease.mechanism == .graceTask)
        fake.resignActive()
        #expect(fake.submitted.isEmpty)
        #expect(fake.graces.count == 1)
        lease.end()
    }

    @Test func aRefusedRequestKeepsTheGraceTask() {
        let fake = FakeReplyScheduler(answer: .refuse)
        var expired = 0
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) { expired += 1 }
        fake.resignActive()
        #expect(fake.submitted.count == 1)
        #expect(fake.graces.count == 1)
        fake.graceRunsOut()
        #expect(expired == 1)
        #expect(fake.graces.isEmpty)
        #expect(lease.ended)
    }

    @Test func aTaskThatLaunchesAfterTheTurnEndedCompletesAtOnce() {
        let fake = FakeReplyScheduler(answer: .hold)
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        fake.resignActive()
        lease.end()
        let late = FakeContinuedTask()
        fake.pendingLaunch.first?(late)
        #expect(late.completed == true)
        #expect(fake.graces.isEmpty)
    }

    @Test func expiryStopsOnceAndCompletesTheTaskUnsuccessfully() {
        let fake = FakeReplyScheduler()
        var expired = 0
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) { expired += 1 }
        fake.resignActive()
        fake.tasks.first?.expire?()
        fake.tasks.first?.expire?()
        lease.end()
        #expect(expired == 1)
        #expect(fake.tasks.first?.completed == false)
    }

    // 1.2.0, the maintainer 2026-11-29 ("Only when needed"): submit when the app leaves mid-reply, never at Send.

    @Test func nothingIsSubmittedAtSend() {
        let fake = FakeReplyScheduler()
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        #expect(fake.submitted.isEmpty)
        #expect(fake.graces.count == 1, "the grace task is held from Send")
        lease.end()
        #expect(fake.submitted.isEmpty)
        #expect(fake.graces.isEmpty)
    }

    @Test func leavingTheAppWhileStreamingSubmitsAndHandsOver() {
        let fake = FakeReplyScheduler()
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        #expect(fake.submitted.isEmpty)
        fake.resignActive()
        #expect(fake.submitted.count == 1)
        #expect(fake.graces.isEmpty, "the continued task took over from the grace task")
        lease.end()
        #expect(fake.tasks.first?.completed == true)
    }

    @Test func leavingAfterTheTurnEndedSubmitsNothing() {
        let fake = FakeReplyScheduler()
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        lease.end()
        fake.resignActive()
        #expect(fake.submitted.isEmpty)
        #expect(fake.resignHandlers.isEmpty, "the ended turn stops listening")
    }

    /// Notification Centre and back, then Home: one turn, one request.
    @Test func oneSubmitPerTurnAcrossTwoResignActives() {
        let fake = FakeReplyScheduler(answer: .hold)
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) {}
        #expect(fake.submitted.isEmpty)
        fake.resignActive()
        fake.resignActive()
        #expect(fake.submitted.count == 1)
        lease.end()
    }

    @Test func aRefusedLateSubmitKeepsTheGraceTaskAndIsNotRetried() {
        let fake = FakeReplyScheduler(answer: .refuse)
        var expired = 0
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: false, scheduler: fake) { expired += 1 }
        #expect(fake.submitted.isEmpty)
        fake.resignActive()
        fake.resignActive()
        #expect(fake.submitted.count == 1, "a refusal is not retried")
        #expect(fake.graces.count == 1)
        fake.graceRunsOut()
        #expect(expired == 1)
        #expect(lease.ended)
    }
}

@Suite("Background replies: through the send path", .serialized)
@MainActor struct BackgroundReplySendTests {
    final class Scripted: GenerationTransport, @unchecked Sendable {
        let script: @Sendable (@escaping @Sendable (String) -> Void) async throws -> TurnOutput
        init(_ script: @escaping @Sendable (@escaping @Sendable (String) -> Void) async throws -> TurnOutput) {
            self.script = script
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            try await script(onPartialContent)
        }
    }

    struct Run {
        let vm: ChatViewModel
        let llm: ChatGeneration
        let container: ModelContainer
        var thread: ChatThread?
        var replies: [Message] { thread?.sortedMessages.filter { $0.role == .assistant } ?? [] }
    }

    /// A slow cloud answer: the first words, a pause long enough to switch apps, then the rest.
    static let slowAnswer = Scripted { partial in
        partial("The first half")
        try await Task.sleep(for: .milliseconds(600))
        partial("The first half, and the rest.")
        return TurnOutput(content: "The first half, and the rest.", finish: .stop)
    }

    private func start(_ transport: Scripted, scheduler: FakeReplyScheduler) throws -> Run {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let llm = ChatGeneration()
        llm.backgroundScheduler = scheduler
        llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: transport, priorMessages: prior, events: events)
        }
        let vm = ChatViewModel()
        vm.prompt = "a long question"
        var thread: ChatThread?
        vm.generate(currentThread: &thread, modelContext: container.mainContext, settings: AppSettings(),
                    providers: store, session: ConfidentialSession(providers: store), llm: llm)
        return Run(vm: vm, llm: llm, container: container, thread: thread)
    }

    private func waitForFirstWords(_ run: Run) async throws {
        for _ in 0..<250 where run.llm.output != "The first half" { try await Task.sleep(for: .milliseconds(10)) }
        try #require(run.llm.output == "The first half")
    }

    private func settle(_ run: Run) async throws {
        for _ in 0..<250 where run.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(run.vm.generatingThreadID == nil, "the turn is still running")
    }

    /// The bug 1.1.2 fixes: switch apps mid-answer, the grace period runs out, the reply was cut off.
    @Test func aCloudReplyBackgroundedMidStreamCompletesAndIsStored() async throws {
        let fake = FakeReplyScheduler()
        let run = try start(Self.slowAnswer, scheduler: fake)
        try await waitForFirstWords(run)
        fake.resignActive()
        fake.graceRunsOut()
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["complete"])
        #expect(run.replies.map(\.content) == ["The first half, and the rest."])
        #expect(fake.submitted.count == 1)
        #expect(fake.tasks.first?.completed == true)
        #expect((fake.tasks.first?.progress.count ?? 0) >= 2, "progress is reported per stream event")
        #expect(fake.graces.isEmpty)
    }

    /// The common case: the user stays in the app, so the system shows nothing and the reply finishes.
    @Test func aReplyThatFinishesInTheForegroundSubmitsNothing() async throws {
        let fake = FakeReplyScheduler()
        let run = try start(Self.slowAnswer, scheduler: fake)
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["complete"])
        #expect(fake.submitted.isEmpty)
        #expect(fake.graces.isEmpty)
        fake.resignActive()
        #expect(fake.submitted.isEmpty, "leaving after the reply ended asks for nothing")
    }

    /// iOS 18.6–25: no continued processing, so today's grace task, and its expiry still stops the turn.
    @Test func belowIOS26TheGracePeriodStillEndsTheTurnInterrupted() async throws {
        let fake = FakeReplyScheduler(continued: false)
        let run = try start(Self.slowAnswer, scheduler: fake)
        try await waitForFirstWords(run)
        #expect(fake.submitted.isEmpty)
        #expect(fake.graces.count == 1)
        fake.graceRunsOut()
        try await settle(run)
        #expect(run.llm.backgroundTimeExpired)
        #expect(run.replies.map(\.statusRaw) == ["interrupted"])
        #expect(run.replies.map(\.content) == ["The first half"])
        #expect(fake.graces.isEmpty)
    }

    /// The system ends the continued task (pressure, or the user's cancel): today's grace-expiry path.
    @Test func aContinuedTaskThatExpiresEndsTheTurnInterrupted() async throws {
        let fake = FakeReplyScheduler()
        let run = try start(Self.slowAnswer, scheduler: fake)
        try await waitForFirstWords(run)
        fake.resignActive()
        fake.tasks.first?.expire?()
        try await settle(run)
        #expect(run.llm.backgroundTimeExpired)
        #expect(run.replies.map(\.statusRaw) == ["interrupted"])
        #expect(run.replies.map(\.content) == ["The first half"])
        #expect(fake.tasks.first?.completed == false)
        // A cloud turn is not asked again on its own (reply-machine.json): only an on-device abandon is.
        #expect(run.llm.interruptedThreadID == nil)
    }

    @Test func aRefusedRequestFallsBackToTheGraceTask() async throws {
        let fake = FakeReplyScheduler(answer: .refuse)
        let run = try start(Self.slowAnswer, scheduler: fake)
        try await waitForFirstWords(run)
        fake.resignActive()
        #expect(fake.graces.count == 1)
        fake.graceRunsOut()
        try await settle(run)
        #expect(run.replies.map(\.statusRaw) == ["interrupted"])
    }

    /// The lock-screen words for a real turn: none of the question, the model or the chat.
    @Test func theSubmittedWordsCarryNothingFromTheTurn() async throws {
        let fake = FakeReplyScheduler()
        let run = try start(Self.slowAnswer, scheduler: fake)
        try await waitForFirstWords(run)
        fake.resignActive()
        try await settle(run)
        let sent = try #require(fake.submitted.first)
        for leaked in ["a long question", "m", "p", run.thread?.title ?? "a long question"] where leaked.count > 1 {
            #expect(!sent.title.contains(leaked) && !sent.subtitle.contains(leaked), "\(leaked)")
        }
        #expect(sent.title == "\(BackgroundReplyPolicy.Wording.title)")
    }
}
