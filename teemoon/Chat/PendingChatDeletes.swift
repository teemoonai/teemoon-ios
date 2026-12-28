//
//  PendingChatDeletes.swift
//  teemoon
//

import Foundation
import SwiftData

/// Chats whose delete was confirmed but whose store delete has not landed. The marker is written before the row
/// leaves the list and cleared only once the store delete has landed or failed; do not reorder that.
enum PendingChatDeletes {
    static let key = "pendingChatDeletes"
    private static let lock = NSLock()

    static func ids(in defaults: UserDefaults = .standard) -> Set<UUID> {
        lock.withLock { read(defaults) }
    }

    static func add(_ id: UUID, in defaults: UserDefaults = .standard) {
        lock.withLock { write(read(defaults).union([id]), defaults) }
    }

    static func remove(_ id: UUID, in defaults: UserDefaults = .standard) {
        lock.withLock { write(read(defaults).subtracting([id]), defaults) }
    }

    /// Launch: each pending delete runs off the main actor on its own context. A failed one keeps its marker.
    /// `drop`: the deleted messages' marks go on the main actor (HeldSendStore is main actor only).
    static func finish(in container: ModelContainer, defaults: UserDefaults = .standard,
                       drop: @escaping @MainActor ([UUID]) -> Void = { HeldSendStore.dropDeleted($0) }) async {
        let pending = ids(in: defaults)
        guard !pending.isEmpty else { return }
        let deleted = await Task.detached(priority: .utility) {
            var messageIDs: [UUID] = []
            for id in pending {
                guard let ids = try? ThreadDeletion.delete(id: id, in: container) else { continue }
                messageIDs += ids
                remove(id, in: defaults)
            }
            return messageIDs
        }.value
        await drop(deleted)
    }

    private static func read(_ defaults: UserDefaults) -> Set<UUID> {
        Set((defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private static func write(_ ids: Set<UUID>, _ defaults: UserDefaults) {
        if ids.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(ids.map(\.uuidString), forKey: key) }
    }
}
