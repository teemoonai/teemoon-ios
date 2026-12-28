//
//  TestStore.swift
//  teemoonTests
//
//  The in-memory store every unit test opens. A container held only by a test's local `let` dies at the test's last
//  line; its contexts reset, and a send, title or save task still running on that chat then traps the whole test host
//  with "This model instance was destroyed by calling ModelContext.reset". On a fast Mac those tasks end before the
//  test returns; on the slower hosted runner (public CI, 1.2.1) one did not. Each call is still its own store; this
//  only keeps it (and any context made here) alive until the test process exits.
//

import Foundation
import SQLite3
import SwiftData
@testable import teemoon

enum TestStore {
    private static let kept = LockedBox<[AnyObject]>([])

    /// A fresh in-memory store of the app's models, alive until the process exits.
    static func inMemory() throws -> ModelContainer {
        try keep(ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }

    /// A context on a fresh in-memory store; the models it hands out never outlive it.
    static func context() throws -> ModelContext {
        try keep(ModelContext(inMemory()))
    }

    /// Keeps `object` (a container or a context) alive until the process exits.
    @discardableResult
    static func keep<T: AnyObject>(_ object: T) -> T {
        kept.withValue { $0.append(object) }
        return object
    }

    // MARK: files a test moves or rewrites

    struct CopyFailed: Error, CustomStringConvertible { let description: String }

    /// The files of the store at `store`, copied into `dir` as a killed app leaves them: the database, its `-wal`
    /// and `-shm`, and the external-data folder. No container or connection has opened the copy, so a test may move
    /// or rewrite it. Releasing a `ModelContainer` does not say when its files are closed: a move that came first
    /// cut the file from under it (`SQLITE_IOERR_VNODE`, 2026-12-28). The container that wrote `store` must still be
    /// alive (`keep`), or closing it may already have emptied the `-wal`. The database's write lock is held while it
    /// and the `-wal` are copied, so no writer changes either in between.
    static func copyAsAKilledAppLeavesIt(_ store: URL, into dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appending(path: store.lastPathComponent)
        func copyBeside(_ suffix: String) throws {
            try fm.copyItem(at: URL(fileURLWithPath: store.path + suffix), to: URL(fileURLWithPath: copy.path + suffix))
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(store.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_busy_timeout(db, 10_000) == SQLITE_OK,
              sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw CopyFailed(description: "no write lock on the seed store within 10 s: \(String(cString: sqlite3_errmsg(db)))")
        }
        let wal = (try? fm.attributesOfItem(atPath: store.path + "-wal"))?[.size] as? Int ?? 0
        guard wal > 0 else { throw CopyFailed(description: "the seed store has no -wal: was its container released?") }
        try copyBeside("")
        try copyBeside("-wal")
        let support = ".\(store.deletingPathExtension().lastPathComponent)_SUPPORT"
        let external = store.deletingLastPathComponent().appending(path: support)
        if fm.fileExists(atPath: external.path) { try fm.copyItem(at: external, to: dir.appending(path: support)) }
        guard sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK else {
            throw CopyFailed(description: "the seed store's write lock was not given back")
        }
        try copyBeside("-shm")
    }
}
