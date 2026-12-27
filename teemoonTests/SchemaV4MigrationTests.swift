import Foundation
import SwiftData
import Testing
@testable import teemoon

/// V4 adds `Thread.titleSourceRaw` (generated titles; the maintainer approved 2026-11-30, review features/chat-titles.md).
/// `schema-v3.store` was written by the frozen V3 models under a plan that ends at V3 (as a 1.1.2 build opens its store),
/// by `writeTheV3Fixture` below, so these tests open a real on-disk V3 store.
@Suite("Schema V4: one optional Thread field, lightweight")
struct SchemaV4MigrationTests {
    enum V3Only: SchemaMigrationPlan {
        static var schemas: [any VersionedSchema.Type] { [TeemoonSchemaV1.self, TeemoonSchemaV2.self, TeemoonSchemaV3.self] }
        static var stages: [MigrationStage] {
            [.lightweight(fromVersion: TeemoonSchemaV1.self, toVersion: TeemoonSchemaV2.self),
             .lightweight(fromVersion: TeemoonSchemaV2.self, toVersion: TeemoonSchemaV3.self)]
        }
    }

    private func copyFixture(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).store")
        try FileManager.default.copyItem(at: try TestFixture.url("\(name).store"), to: url)
        return url
    }

    private func openV4(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV4.self), migrationPlan: TeemoonMigrationPlan.self,
                           configurations: ModelConfiguration(url: url))
    }

    @Test @MainActor func aV3StoreOpensUnderV4WithEveryFieldIntact() throws {
        let url = try copyFixture("schema-v3")
        let container = try openV4(url)   // held: a context outlives a released container only as a trap
        let context = container.mainContext
        let threads = try context.fetch(FetchDescriptor<teemoon.Thread>(sortBy: [SortDescriptor(\.timestamp)]))
        #expect(threads.map(\.title) == ["imported in 1.1.0", nil])
        #expect(threads.allSatisfy { $0.titleSourceRaw == nil }, "old rows have no source")
        #expect(ChatTitleWrite.effectiveSource(title: threads[0].title, source: threads[0].titleSource) == .imported)
        #expect(ChatTitleWrite.effectiveSource(title: threads[1].title, source: threads[1].titleSource) == nil)
        let messages = try context.fetch(FetchDescriptor<Message>(sortBy: [SortDescriptor(\.content)]))
        #expect(messages.map(\.content) == ["V3 reply", "written by a V3 build"])
        let reply = try #require(messages.first)
        #expect(reply.isE2EE && reply.statusRaw == "interrupted" && reply.sentBeforeConfirmed == "pending|1|abc")
        let image = try #require(try context.fetch(FetchDescriptor<ImageAttachment>()).first)
        #expect(image.data.count == 2_000 && image.width == 4)
    }

    @Test @MainActor func theSourcePersistsAcrossReopen() throws {
        let url = try copyFixture("schema-v3")
        do {
            let container = try openV4(url)   // held: a context outlives a released container only as a trap
            let context = container.mainContext
            let t = try #require(try context.fetch(FetchDescriptor<teemoon.Thread>()).first { $0.title == nil })
            t.title = "lisbon weekend"; t.titleSource = .generated
            try context.save()
        }
        let reopened = try openV4(url)
        let t = try #require(try reopened.mainContext.fetch(FetchDescriptor<teemoon.Thread>()).first { $0.title == "lisbon weekend" })
        #expect(t.titleSourceRaw == "generated" && t.titleSource == .generated)
    }

    /// Rollback = the previous build: a V3-only app can't open a V4 store, and the failed open leaves the file
    /// untouched, so the V4 build opens it again with the rows intact.
    @Test @MainActor func aV3BuildFailsOnAV4StoreWithoutHarmingIt() throws {
        let url = try copyFixture("schema-v3")
        do {
            let container = try openV4(url)   // held: a context outlives a released container only as a trap
            let context = container.mainContext
            try #require(try context.fetch(FetchDescriptor<teemoon.Thread>()).first).titleSource = .manual
            try context.save()
        }
        #expect(throws: (any Error).self) {
            let c = try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV3.self), migrationPlan: V3Only.self,
                                       configurations: ModelConfiguration(url: url))
            _ = try c.mainContext.fetch(FetchDescriptor<TeemoonSchemaV3.Thread>())
        }
        let reopened = try openV4(url)
        let threads = try reopened.mainContext.fetch(FetchDescriptor<teemoon.Thread>())
        #expect(threads.count == 2 && threads.contains { $0.titleSource == .manual })
    }

    /// Writes `schema-v3.store` the way a V3 build does. Run once with TEEMOON_WRITE_V3_STORE=<path>; the committed
    /// fixture is that file after `sqlite3 <path> 'PRAGMA wal_checkpoint(TRUNCATE)'`.
    @Test @MainActor func writeTheV3Fixture() throws {
        guard let out = ProcessInfo.processInfo.environment["TEEMOON_WRITE_V3_STORE"] else { return }
        let url = URL(fileURLWithPath: out)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: out + suffix) }
        let container = try ModelContainer(for: Schema(versionedSchema: TeemoonSchemaV3.self), migrationPlan: V3Only.self,
                                           configurations: ModelConfiguration(url: url))
        let context = container.mainContext
        let imported = TeemoonSchemaV3.Thread(id: UUID(uuidString: "66666666-6666-5666-8666-666666666666")!,
                                              timestamp: Date(timeIntervalSince1970: 1_760_000_000))
        imported.title = "imported in 1.1.0"
        let mine = TeemoonSchemaV3.Thread(id: UUID(uuidString: "77777777-7777-4777-8777-777777777777")!,
                                          timestamp: Date(timeIntervalSince1970: 1_760_000_100))
        context.insert(imported); context.insert(mine)
        let q = TeemoonSchemaV3.Message(id: UUID(uuidString: "88888888-8888-4888-8888-888888888888")!, role: .user,
                                        content: "written by a V3 build", timestamp: Date(timeIntervalSince1970: 1_760_000_101))
        let r = TeemoonSchemaV3.Message(id: UUID(uuidString: "99999999-9999-4999-8999-999999999999")!, role: .assistant,
                                        content: "V3 reply", timestamp: Date(timeIntervalSince1970: 1_760_000_102))
        r.isE2EE = true; r.statusRaw = "interrupted"; r.sentBeforeConfirmed = "pending|1|abc"
        q.thread = mine; r.thread = mine
        context.insert(q); context.insert(r)
        context.insert(TeemoonSchemaV3.ImageAttachment(id: UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!,
                                                       messageID: q.id, index: 0, mimeType: "image/png", width: 4, height: 4,
                                                       data: Data(repeating: 7, count: 2_000), thumbnail: Data(repeating: 1, count: 10)))
        try context.save()
    }
}
