//
//  ThreadActivityTests.swift
//  teemoonTests
//
//  protects: the chat list sorts by last activity (a send, or a reply that arrived), not by when a chat was made;
//  opening or renaming never moves a chat, and the one-time pass rewrites no message or attachment
//  (1.2.2, the maintainer's call, 2026-12-17). Before: `Thread.timestamp` was written once at creation, so an old
//  chat you replied in stayed buried.
//

import Foundation
import os
import SwiftData
import Testing
@testable import teemoon

@Suite("Chat list order is last activity", .serialized)
@MainActor struct ThreadActivityTests {

    /// Answers "fresh" after `delay`.
    final class Answers: GenerationTransport, @unchecked Sendable {
        let delay: Duration
        init(after delay: Duration) { self.delay = delay }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            try await Task.sleep(for: delay)
            onPartialContent("fresh")
            return TurnOutput(content: "fresh")
        }
    }

    struct Harness {
        let container: ModelContainer
        let store: ProviderStore
        let session: ConfidentialSession
        let llm: ChatGeneration
    }

    private func harness(_ transport: any GenerationTransport) throws -> Harness {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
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

    /// The list's own query: `ChatsListView` sorts `@Query(sort: \Thread.timestamp, order: .reverse)`.
    private func listOrder(_ context: ModelContext) throws -> [String?] {
        try context.fetch(FetchDescriptor<ChatThread>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])).map(\.title)
    }

    /// An "old" chat made and last used 30 days ago, and a "recent" one from yesterday.
    private func twoChats(in context: ModelContext) -> (old: ChatThread, recent: ChatThread, oldMessage: Message) {
        let old = ChatThread(); old.title = "old"; old.timestamp = Date().addingTimeInterval(-30 * 86_400)
        let recent = ChatThread(); recent.title = "recent"; recent.timestamp = Date().addingTimeInterval(-86_400)
        context.insert(old); context.insert(recent)
        let said = Message(role: .user, content: "a month ago", thread: old)
        said.timestamp = old.timestamp
        context.insert(said)
        try? context.save()
        return (old, recent, said)
    }

    @Test func aSendInAnOldChatMovesItToTheTop() async throws {
        let h = try harness(Answers(after: .milliseconds(200)))
        let context = h.container.mainContext
        let chats = twoChats(in: context)
        #expect(try listOrder(context) == ["recent", "old"])
        let saidAt = chats.oldMessage.timestamp

        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, _ in nil }
        var thread: ChatThread? = chats.old
        vm.prompt = "back again"
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: h.store, session: h.session, llm: h.llm)
        // Checked at the tap, before any reply: the send alone is activity.
        #expect(try listOrder(context) == ["old", "recent"], "a send in an old chat left it buried")

        try await waitFor { vm.generatingThreadID == nil }
        #expect(chats.oldMessage.content == "a month ago" && chats.oldMessage.timestamp == saidAt,
                "a send rewrote an earlier message")
    }

    @Test func aReplyThatArrivesMovesItsChatToTheTop() async throws {
        let h = try harness(Answers(after: .milliseconds(400)))
        let context = h.container.mainContext
        let chats = twoChats(in: context)

        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, _ in nil }
        var thread: ChatThread? = chats.old
        vm.prompt = "take your time"
        vm.generate(currentThread: &thread, modelContext: context, settings: AppSettings(),
                    providers: h.store, session: h.session, llm: h.llm)
        // While the reply streams, the user writes in another chat: that one is on top now.
        chats.recent.timestamp = Date()
        try context.save()
        #expect(try listOrder(context) == ["recent", "old"])

        try await waitFor { vm.generatingThreadID == nil }
        try #require(chats.old.sortedMessages.last?.content == "fresh")
        #expect(try listOrder(context) == ["old", "recent"], "a reply that arrived left its chat below")
    }

    @Test func renamingAChatDoesNotMoveIt() throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let chats = twoChats(in: context)
        let before = chats.old.timestamp

        ChatRename.apply("a better name", to: chats.old)

        #expect(chats.old.title == "a better name")
        #expect(chats.old.timestamp == before, "a rename moved the chat")
        #expect(try listOrder(context) == ["recent", "a better name"])
    }

    // MARK: The one-time pass

    private func tempStoreURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("activity-backfill-\(UUID().uuidString).store")
    }

    private func cleanUp(_ url: URL) {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    /// Opened the way the app opens the real store.
    private func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV4.self), migrationPlan: TeemoonMigrationPlan.self,
                           configurations: ModelConfiguration(url: url))
    }

    private struct Rows: Equatable {
        var messages: [[String]]
        var attachments: [[String]]
        var threads: [[String]]
    }

    /// Every stored field of every message and attachment, and each chat's id and title.
    private func rows(_ container: ModelContainer) throws -> Rows {
        let c = ModelContext(container)
        let messages = try c.fetch(FetchDescriptor<Message>()).map {
            [$0.id.uuidString, $0.role.rawValue, $0.content, "\($0.timestamp.timeIntervalSinceReferenceDate)",
             "\($0.generatingTime ?? -1)", $0.sourcesJSON ?? "-", "\($0.isE2EE)", $0.statusRaw ?? "-",
             $0.sentBeforeConfirmed ?? "-", $0.thread?.id.uuidString ?? "-"]
        }.sorted { $0[0] < $1[0] }
        let attachments = try c.fetch(FetchDescriptor<ImageAttachment>()).map {
            [$0.id.uuidString, $0.messageID.uuidString, "\($0.index)", $0.mimeType, "\($0.width)x\($0.height)",
             $0.data.base64EncodedString(), $0.thumbnail.base64EncodedString()]
        }.sorted { $0[0] < $1[0] }
        let threads = try c.fetch(FetchDescriptor<ChatThread>()).map {
            [$0.id.uuidString, $0.title ?? "-", $0.titleSourceRaw ?? "-"]
        }.sorted { $0[0] < $1[0] }
        return Rows(messages: messages, attachments: attachments, threads: threads)
    }

    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_760_000_000 + n * 86_400) }

    @Test func theOneTimePassOrdersAnExistingStoreByLastMessageAndChangesNoRow() throws {
        let url = tempStoreURL(); defer { cleanUp(url) }
        let defaults = UserDefaults(suiteName: "activity-backfill-\(UUID().uuidString)")!

        // A 1.2.1 store: chats stamped at creation. A made day 1, last used day 10; B made day 5, last used day 6;
        // C made day 8 and never used.
        do {
            let container = try open(url)
            let context = container.mainContext
            for (title, made, said) in [("A", 1.0, [1.0, 10.0]), ("B", 5.0, [5.0, 6.0]), ("C", 8.0, [])] {
                let thread = ChatThread(); thread.title = title; thread.timestamp = day(made)
                context.insert(thread)
                for (i, at) in said.enumerated() {
                    let message = Message(role: i % 2 == 0 ? .user : .assistant, content: "\(title) \(i)", thread: thread,
                                          sourcesJSON: i == 1 ? "[]" : nil, isE2EE: i == 0)
                    message.timestamp = day(at)
                    message.generatingTime = i == 1 ? 1.5 : nil
                    context.insert(message)
                    if i == 0 {
                        context.insert(ImageAttachment(id: UUID(), messageID: message.id, index: 0, mimeType: "image/jpeg",
                                                       width: 2, height: 3, data: Data([1, 2, 3]), thumbnail: Data([4])))
                    }
                }
            }
            try context.save()
            #expect(try listOrder(context) == ["C", "B", "A"])
        }

        // One container on the file at a time, as on a launch.
        let before = try rows(try open(url))
        #expect(ThreadActivity.backfillOnce(in: try open(url), defaults: defaults) == .done(changed: 2))
        do {
            let after = try open(url)
            #expect(try listOrder(ModelContext(after)) == ["A", "C", "B"], "the pass did not order by last message")
            let stamps = try ModelContext(after).fetch(FetchDescriptor<ChatThread>())
                .reduce(into: [String: Date]()) { $0[$1.title ?? ""] = $1.timestamp }
            #expect(stamps == ["A": day(10), "B": day(6), "C": day(8)], "a chat with no messages lost its time")
            #expect(try rows(after) == before, "the pass changed a message, an attachment or a chat's title")
        }

        // Guarded by the flag; and running it again anyway changes nothing.
        #expect(ThreadActivity.backfillOnce(in: try open(url), defaults: defaults) == .alreadyDone)
        defaults.removeObject(forKey: ThreadActivity.backfillDoneKey)
        #expect(ThreadActivity.backfillOnce(in: try open(url), defaults: defaults) == .done(changed: 0))
        #expect(try listOrder(ModelContext(try open(url))) == ["A", "C", "B"])
    }

    /// The pass now runs after the first frame, so a send or a reply can stamp a chat before it gets there (
    /// a send or a finished reply moves the chat). It may only move a chat forward. Before: it set every chat to
    /// its newest message's time, which is earlier than the stamp a finished reply leaves.
    @Test func theOneTimePassNeverMovesAChatBack() throws {
        let url = tempStoreURL(); defer { cleanUp(url) }
        let defaults = UserDefaults(suiteName: "activity-backfill-\(UUID().uuidString)")!
        do {
            let container = try open(url)
            let context = container.mainContext
            let thread = ChatThread(); thread.title = "D"; thread.timestamp = day(12)
            context.insert(thread)
            let message = Message(role: .assistant, content: "started day 10, finished day 12", thread: thread)
            message.timestamp = day(10)
            context.insert(message)
            try context.save()
        }
        #expect(ThreadActivity.backfillOnce(in: try open(url), defaults: defaults) == .done(changed: 0))
        let stamp = try ModelContext(try open(url)).fetch(FetchDescriptor<ChatThread>()).first?.timestamp
        #expect(stamp == day(12), "the pass moved a chat back to its newest message")
    }

    // MARK: Off the launch path

    /// A 1.2.1 store with `count` chats, each made day 1 and last used day 10.
    /// One context on a container held for the whole write; each thread is inserted before its message, and the
    /// relationship is set once both are in the context (SwiftData crashed on the inline form here).
    private func oldStore(at url: URL, chats count: Int) throws {
        let container = try open(url)
        let context = ModelContext(container)
        for i in 0..<count {
            let thread = ChatThread(); thread.title = "chat \(i)"; thread.timestamp = day(1)
            context.insert(thread)
            let message = Message(role: .user, content: "\(i)")
            message.timestamp = day(10)
            context.insert(message)
            message.thread = thread
        }
        try context.save()
        withExtendedLifetime(container) {}
    }

    private func stamps(_ url: URL) throws -> [Date] {
        try ModelContext(try open(url)).fetch(FetchDescriptor<ChatThread>()).map(\.timestamp)
    }

    struct Killed: Error {}

    /// protects: the pass is not launch work (1.2.2). Before: `sharedModelContainer` ran it inline, reading
    /// every message before the first frame. Started from the main actor, it must do its work on another thread.
    @Test func theLaunchPassRunsOffTheMainThread() async throws {
        let url = tempStoreURL(); defer { cleanUp(url) }
        let defaults = UserDefaults(suiteName: "activity-backfill-\(UUID().uuidString)")!
        try oldStore(at: url, chats: 3)
        let onMain = OSAllocatedUnfairLock(initialState: [Bool]())
        let task = try #require(ThreadActivity.backfillAfterFirstFrame(in: try open(url), defaults: defaults) { _ in
            onMain.withLock { $0.append(Foundation.Thread.isMainThread) }
        })
        #expect(!defaults.bool(forKey: ThreadActivity.backfillDoneKey), "the pass finished inside the call that starts it")
        #expect(await task.value == .done(changed: 3))
        #expect(onMain.withLock { $0 } == [false], "the pass wrote on the main thread")
        #expect(try stamps(url) == [day(10), day(10), day(10)])
        // Done for this store: no second task.
        #expect(ThreadActivity.backfillAfterFirstFrame(in: try open(url), defaults: defaults) == nil)
    }

    /// Killed between batches: what was saved stays, the flag stays unset, and the next launch does only the rest.
    @Test func aPassKilledMidwayResumesOnTheNextLaunch() throws {
        let url = tempStoreURL(); defer { cleanUp(url) }
        let defaults = UserDefaults(suiteName: "activity-backfill-\(UUID().uuidString)")!
        try oldStore(at: url, chats: 5)

        let first = ThreadActivity.backfillOnce(in: try open(url), defaults: defaults, batch: 2) { changed in
            if changed >= 4 { throw Killed() }
        }
        guard case .failed = first else { Issue.record("the stopped pass reported \(first)"); return }
        #expect(!defaults.bool(forKey: ThreadActivity.backfillDoneKey))
        #expect(try stamps(url).filter { $0 == day(10) }.count == 4, "the saved batches were lost")

        #expect(ThreadActivity.backfillOnce(in: try open(url), defaults: defaults, batch: 2) == .done(changed: 1))
        #expect(try stamps(url) == Array(repeating: day(10), count: 5))
        #expect(ThreadActivity.backfillOnce(in: try open(url), defaults: defaults) == .alreadyDone)
    }
}
