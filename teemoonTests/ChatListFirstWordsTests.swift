//
//  ChatListFirstWordsTests.swift
//  teemoonTests
//
//  The chats list searches a never-renamed chat by its first words (pm features/chat-titles.md, 2026-11-30). Those come
//  from ONE fetch of user messages, rebuilt only when the store changed while a search is up: a body that faulted every
//  thread's messages froze search on a long history (hang stacks 2026-08-30). Timing: PerformanceBenchmarks
//  .testChatsListFirstWords_500Threads.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("Chat list first words")
@MainActor struct ChatListFirstWordsTests {
    private static var keep: [ModelContainer] = []

    private func context() throws -> ModelContext {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        return container.mainContext
    }

    private func add(_ role: Role, _ text: String, to thread: ChatThread, at offset: Double, in ctx: ModelContext) {
        let message = Message(role: role, content: text, thread: thread)
        message.timestamp = Date(timeIntervalSince1970: 1_700_000_000 + offset)
        ctx.insert(message)
    }

    @Test func eachChatGetsItsFirstNonBlankUserLineInTimeOrder() throws {
        let ctx = try context()
        let plain = ChatThread(), imageOnly = ChatThread(), empty = ChatThread(), late = ChatThread()
        [plain, imageOnly, empty, late].forEach(ctx.insert)
        // Inserted out of order: the earliest non-blank user message wins, never an assistant's.
        add(.user, "second question", to: plain, at: 20, in: ctx)
        add(.assistant, "an answer first", to: plain, at: 5, in: ctx)
        add(.user, "  \n", to: plain, at: 1, in: ctx)
        add(.user, "Why is the sky blue?\nOne sentence.", to: plain, at: 10, in: ctx)
        add(.user, "", to: imageOnly, at: 1, in: ctx)
        add(.assistant, "a picture of a cat", to: imageOnly, at: 2, in: ctx)
        add(.user, String(repeating: "b", count: 90), to: late, at: 3, in: ctx)
        try ctx.save()

        let titles = ChatListFirstWords.build(in: ctx)
        #expect(titles[plain.id] == "Why is the sky blue?")
        #expect(titles[imageOnly.id] == nil)
        #expect(titles[empty.id] == nil)
        #expect(titles[late.id] == String(repeating: "b", count: 60))
        #expect(titles.count == 2)
    }

    private func refresh(_ cache: inout ChatListFirstWords, searching: Bool, _ ctx: ModelContext) -> Bool {
        cache.refreshIfNeeded(searching: searching, in: ctx)
    }

    @Test func itRebuildsOnlyWhileSearchingAndOnlyAfterTheStoreChanged() throws {
        let ctx = try context()
        let thread = ChatThread()
        ctx.insert(thread)
        add(.user, "lisbon trams", to: thread, at: 1, in: ctx)
        try ctx.save()

        var cache = ChatListFirstWords()
        #expect(!refresh(&cache, searching: false, ctx))
        #expect(cache.titles.isEmpty)
        #expect(refresh(&cache, searching: true, ctx))
        #expect(cache.titles[thread.id] == "lisbon trams")
        // Keystrokes: no store change, no rebuild.
        #expect(!refresh(&cache, searching: true, ctx))
        #expect(!refresh(&cache, searching: true, ctx))

        let other = ChatThread()
        ctx.insert(other)
        add(.user, "porto wine", to: other, at: 2, in: ctx)
        try ctx.save()
        cache.storeChanged()
        #expect(!refresh(&cache, searching: false, ctx))
        #expect(refresh(&cache, searching: true, ctx))
        #expect(cache.titles[other.id] == "porto wine")
    }

    /// A save that lands while a build runs leaves the map stale, so the next refresh picks it up.
    @Test func aChangeDuringABuildIsNotLost() throws {
        var cache = ChatListFirstWords()
        let started = cache.generation
        cache.storeChanged()
        cache.store([:], builtAt: started)
        #expect(cache.needsRefresh(searching: true))
        cache.store([:], builtAt: cache.generation)
        #expect(!cache.needsRefresh(searching: true))
        // Not searching and already stale: the view skips the write.
        cache.storeChanged()
        #expect(!cache.noticesChange(searching: false))
        #expect(cache.noticesChange(searching: true))
    }

    /// the maintainer's dev app, 2026-12-08 (teemoon-2026-12-08-113555.ips): the first keystroke in the chats search crashed in
    /// a SwiftData assertion inside this fetch. Every other test here is in memory; the app's store is a file opened
    /// through the migration plan.
    @Test func theBuildDoesNotCrashOnAnOnDiskStore() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(component: "firstwords-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let container = try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV4.self),
                                           migrationPlan: TeemoonMigrationPlan.self,
                                           configurations: ModelConfiguration(url: dir.appending(component: "chats.store")))
        Self.keep.append(container)
        let ctx = container.mainContext
        var threads: [ChatThread] = []
        for n in 0..<40 {
            let thread = ChatThread()
            ctx.insert(thread)
            threads.append(thread)
            add(.user, "question \(n)", to: thread, at: Double(n * 3), in: ctx)
            add(.assistant, "answer \(n)", to: thread, at: Double(n * 3 + 1), in: ctx)
            add(.user, "follow-up \(n)", to: thread, at: Double(n * 3 + 2), in: ctx)
        }
        try ctx.save()
        let built = await ChatListFirstWords.build(container: container)
        #expect(built.count == 40)
        #expect(built[threads[7].id] == "question 7")
    }

    /// The store his chats live in came through V1 → V4 lightweight stages: the committed stores each old build wrote,
    /// opened through the plan as the app opens them, then the first keystroke's build.
    @Test(arguments: ["schema-v1", "schema-v2", "schema-v3"])
    func theBuildDoesNotCrashOnAMigratedStore(_ fixture: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(component: "firstwords-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(component: "\(fixture).store")
        try FileManager.default.copyItem(at: try TestFixture.url("\(fixture).store"), to: url)
        let container = try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV4.self),
                                           migrationPlan: TeemoonMigrationPlan.self,
                                           configurations: ModelConfiguration(url: url))
        Self.keep.append(container)
        let built = await ChatListFirstWords.build(container: container)
        #expect(!built.isEmpty, "\(fixture): no first words from its user message")
    }

    /// The first words fetch the catch-up's shape, the only Message fetch proven on the maintainer's iOS 27.2.1 store: no sort, no
    /// enum predicate (both were in the fetch SwiftData asserted in, 2026-12-08); the role and the order are Swift's.
    @Test func theFetchIsTheCatchUpsShape() throws {
        let descriptor = LinkedMessages.descriptor()
        #expect(descriptor.sortBy.isEmpty)
        let ctx = try context()
        let thread = ChatThread()
        ctx.insert(thread)
        add(.assistant, "an answer", to: thread, at: 1, in: ctx)
        add(.user, "a question", to: thread, at: 2, in: ctx)
        try ctx.save()
        #expect(Set(try ctx.fetch(descriptor).map(\.role)) == [.user, .assistant], "the role is filtered in Swift, not the fetch")
    }

    @Test func theBackgroundBuildSeesTheSavedStore() async throws {
        let ctx = try context()
        let thread = ChatThread()
        ctx.insert(thread)
        add(.user, "faro beaches", to: thread, at: 1, in: ctx)
        try ctx.save()
        #expect(await ChatListFirstWords.build(container: ctx.container)[thread.id] == "faro beaches")
    }
}
