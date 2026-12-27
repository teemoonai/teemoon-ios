//
//  ExposureDeleteTests.swift
//  teemoonTests
//
//  "delete these chats" (4A), android ExposureDelete: every open chat is told before any store delete, the deletes
//  run off the main thread, and each chat goes through ThreadDeletion's cascade (no orphaned messages).
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@MainActor
struct ExposureDeleteTests {
    final class Log: @unchecked Sendable {
        let lock = NSLock()
        var events: [String] = []
        var deletedOnMain: Bool?
        func add(_ e: String) { lock.lock(); events.append(e); lock.unlock() }
    }

    @Test func openChatsAreToldFirstThenTheStoreDeletesOffTheMainThread() async {
        let a = UUID(), b = UUID()
        let log = Log()
        await ExposureDelete.run([a, b], tellOpen: { log.add("tell \($0)") }, delete: { ids in
            log.deletedOnMain = Foundation.Thread.isMainThread
            log.add("delete \(ids.count)")
            return ExposureDelete.Outcome()
        })
        #expect(log.events.count == 3)
        #expect(log.events.prefix(2).allSatisfy { $0.hasPrefix("tell ") })
        #expect(log.events.last == "delete 2")
        #expect(log.deletedOnMain == false)
    }

    @Test func theMarkedChatsGoWithTheirMessagesAndTheRestStay() throws {
        let container = try TestStore.inMemory()
        let context = container.mainContext
        var threads: [ChatThread] = []
        for n in 0..<3 {
            let t = ChatThread()
            context.insert(t)
            context.insert(Message(role: .user, content: "q\(n)", thread: t))
            context.insert(Message(role: .assistant, content: "a\(n)", thread: t))
            threads.append(t)
        }
        try context.save()
        let outcome = ExposureDelete.delete([threads[0].id, threads[2].id], in: container)
        #expect(outcome.failed.isEmpty)
        #expect(outcome.deletedMessages.count == 4, "each deleted chat's messages are handed back for their marks")

        let fresh = ModelContext(container)
        let left = try fresh.fetch(FetchDescriptor<ChatThread>())
        #expect(left.map(\.id) == [threads[1].id])
        let messages = try fresh.fetch(FetchDescriptor<Message>())
        #expect(messages.count == 2, "no orphaned messages from the deleted chats")
        #expect(Set(messages.compactMap { $0.thread?.id }) == [threads[1].id])
    }
}
