//
//  ThreadActivity.swift
//  teemoon
//
//  The chat list sorts by `Thread.timestamp`, which means last activity: a send, or a reply that arrived.
//  Only `touch` (and the importer, which stamps a chat's last message) may move it; opening or renaming never does.
//

import Foundation
import OSLog
import os
import SwiftData

enum ThreadActivity {
    /// Never moves a chat backwards, so a clock step or an imported future date cannot bury it.
    static func touch(_ thread: Thread, at now: Date = Date()) {
        if now > thread.timestamp { thread.timestamp = now }
    }

    /// A reply arrived when its text came to an end; stopped, failed and interrupted turns are not activity.
    static func replyArrived(_ ended: ReplyState) -> Bool {
        ended == .complete || ended == .cutOff
    }

    static let backfillDoneKey = "threadActivityBackfillDone"

    enum BackfillOutcome: Equatable { case alreadyDone, done(changed: Int), failed(String) }

    /// Stores from before 1.2.2 hold each chat's creation time: it becomes its newest message's time, once.
    /// Writes `Thread.timestamp` and nothing else, forward only, saved per batch: a kill keeps the batches already
    /// saved and the next launch skips them. A failure leaves the flag unset and tries again next launch.
    /// It reads every message: never call it from launch code or on the main actor (`backfillAfterFirstFrame`).
    @discardableResult
    static func backfillOnce(in container: ModelContainer, defaults: UserDefaults = .standard, batch: Int = 200,
                             afterBatch: (Int) throws -> Void = { _ in }) -> BackfillOutcome {
        guard !defaults.bool(forKey: backfillDoneKey) else { return .alreadyDone }
        let outcome: BackfillOutcome
        do {
            let reader = ModelContext(container)
            reader.autosaveEnabled = false
            var newest: [PersistentIdentifier: Date] = [:]
            var messages = FetchDescriptor<Message>()
            messages.propertiesToFetch = [\.timestamp]
            messages.relationshipKeyPathsForPrefetching = [\.thread]
            for message in try reader.fetch(messages) {
                guard let id = message.thread?.persistentModelID else { continue }
                if let have = newest[id], have >= message.timestamp { continue }
                newest[id] = message.timestamp
            }
            let ids = Array(newest.keys)
            var changed = 0
            for start in stride(from: 0, to: ids.count, by: max(batch, 1)) {
                let chunk = Array(ids[start..<min(start + max(batch, 1), ids.count)])
                // A fresh context per batch: a chat the user just sent in is read with its new stamp, and kept.
                let writer = ModelContext(container)
                writer.autosaveEnabled = false
                for thread in try writer.fetch(FetchDescriptor<Thread>(predicate: #Predicate { chunk.contains($0.persistentModelID) })) {
                    guard let last = newest[thread.persistentModelID], last > thread.timestamp else { continue }
                    thread.timestamp = last
                    changed += 1
                }
                if writer.hasChanges { try writer.save() }
                try afterBatch(changed)
            }
            defaults.set(true, forKey: backfillDoneKey)
            outcome = .done(changed: changed)
        } catch {
            outcome = .failed(String(describing: error))
        }
        Logger(subsystem: "ai.teemoon", category: "store")
            .notice("activity backfill \(String(describing: outcome), privacy: .public)")
        return outcome
    }

    private static let backfillInFlight = OSAllocatedUnfairLock(initialState: false)

    /// The app's only caller is the root view's `.task`: the pass starts after the first frame, at utility priority,
    /// off the main actor. Nil when the store is already done or a pass is running.
    @discardableResult
    static func backfillAfterFirstFrame(in container: ModelContainer, defaults: UserDefaults = .standard,
                                        afterBatch: @escaping @Sendable (Int) throws -> Void = { _ in }) -> Task<BackfillOutcome, Never>? {
        guard !defaults.bool(forKey: backfillDoneKey) else { return nil }
        let claimed = backfillInFlight.withLock { running -> Bool in
            if running { return false }
            running = true
            return true
        }
        guard claimed else { return nil }
        return Task.detached(priority: .utility) {
            defer { backfillInFlight.withLock { $0 = false } }
            // One main-actor turn first: the frame that started this task is committed before the store is read.
            await MainActor.run {}
            return backfillOnce(in: container, defaults: defaults, afterBatch: afterBatch)
        }
    }
}
