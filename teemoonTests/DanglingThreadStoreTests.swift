//
//  DanglingThreadStoreTests.swift
//  teemoonTests
//
//  A message can outlive its thread's row: deletion is application-level and the relationship is .nullify by design,
//  so an interrupted delete leaves a message whose foreign key names a missing thread. Following `message.thread` into
//  that row is a SwiftData fatal error ("This model instance was invalidated because its backing data could no longer
//  be found the store"). the maintainer's store has such rows: the first keystroke in the chats search crashed on them
//  (teemoon-2026-12-08-113555.ips, ChatListFirstWords.build). Every fetch that maps a message to its thread runs here.
//

import Foundation
import SQLite3
import SwiftData
import Testing
@testable import teemoon

/// An on-disk store opened through the migration plan, with one kept thread and one whose row is gone; each has one
/// sealed user message at `at`.
@MainActor
struct DanglingThreadStore {
    static var keep: [ModelContainer] = []
    let container: ModelContainer
    let kept: UUID
    let at = Date(timeIntervalSince1970: 1_762_400_000)
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(component: "dangling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(component: "chats.store")
        let keptThread = ChatThread(), goneThread = ChatThread()
        kept = keptThread.id
        do {
            let writer = try Self.open(url)
            let ctx = ModelContext(writer)
            for (thread, text) in [(keptThread, "kept kettle"), (goneThread, "orphaned kettle")] {
                ctx.insert(thread)
                let message = Message(role: .user, content: text, thread: thread)
                message.timestamp = at
                message.isE2EE = true
                ctx.insert(message)
            }
            try ctx.save()
        }
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(db) }
        // the gone thread's row goes (by its id; row order is not insertion order); its message's foreign key stays
        let hex = withUnsafeBytes(of: goneThread.id.uuid) { $0.map { String(format: "%02X", $0) }.joined() }
        guard sqlite3_exec(db, "DELETE FROM ZTHREAD WHERE ZID = x'\(hex)'", nil, nil, nil) == SQLITE_OK,
              sqlite3_changes(db) == 1 else { throw CocoaError(.fileWriteUnknown) }
        container = try Self.open(url)
        Self.keep.append(container)
    }

    static func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV4.self), migrationPlan: TeemoonMigrationPlan.self,
                           configurations: ModelConfiguration(url: url))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }
}

@Suite("A message whose thread row is gone")
@MainActor struct DanglingThreadStoreTests {

    @Test func theSearchIndexCatchUpSkipsIt() async throws {
        let store = try DanglingThreadStore()
        defer { store.cleanUp() }
        let url = FileManager.default.temporaryDirectory.appending(component: "dangling-index-\(UUID().uuidString).sqlite")
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + s) } }
        let index = ChatSearchIndex(databaseURL: url)
        _ = try await ChatSearchReconciler(index: index).reconcile(in: store.container.mainContext)
        let hits = try await index.search("kettle", granularity: .messages, limit: 10)
        #expect(hits.map(\.threadID) == [store.kept])
    }

    @Test func theExposureCandidatesSkipIt() throws {
        let store = try DanglingThreadStore()
        defer { store.cleanUp() }
        let window = store.at.addingTimeInterval(-3600)..<store.at.addingTimeInterval(3600)
        let candidates = try ExposureCandidates.fetch(windows: [window], in: store.container.mainContext)
        #expect(Array(candidates.keys) == [store.kept])
    }

    /// the maintainer's dev store (shape read 2026-12-08, his go): 28 of 3,452 messages have ZTIMESTAMP stored as INTEGER, a
    /// whole-second date under the column's NUMERIC affinity. The search's first-words fetch sorts by timestamp.
    @Test func theFirstWordsBuildOnWholeSecondTimestamps() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(component: "wholesecond-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(component: "chats.store")
        let thread = ChatThread()
        do {
            let ctx = ModelContext(try DanglingThreadStore.open(url))
            ctx.insert(thread)
            for (n, text) in ["imported question", "later question"].enumerated() {
                let message = Message(role: .user, content: text, thread: thread)
                message.timestamp = Date(timeIntervalSinceReferenceDate: 786_000_000 + Double(n) * 60)   // whole seconds
                ctx.insert(message)
            }
            let fractional = Message(role: .assistant, content: "answer", thread: thread)
            fractional.timestamp = Date(timeIntervalSinceReferenceDate: 786_000_030.25)
            ctx.insert(fractional)
            try ctx.save()
        }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM ZMESSAGE WHERE typeof(ZTIMESTAMP) = 'integer'", -1, &stmt, nil)
        sqlite3_step(stmt)
        let integerRows = sqlite3_column_int(stmt, 0)
        sqlite3_finalize(stmt); sqlite3_close(db)
        #expect(integerRows == 2, "the fixture must hold INTEGER timestamps like his store")
        let container = try DanglingThreadStore.open(url)
        DanglingThreadStore.keep.append(container)
        let built = await ChatListFirstWords.build(container: container)
        #expect(built[thread.id] == "imported question")
    }

    @Test func theFirstWordsSkipIt() async throws {
        let store = try DanglingThreadStore()
        defer { store.cleanUp() }
        let built = await ChatListFirstWords.build(container: store.container)
        #expect(built == [store.kept: "kept kettle"])
    }
}
