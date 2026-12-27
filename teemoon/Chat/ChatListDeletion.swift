//
//  ChatListDeletion.swift
//  teemoon
//

import Foundation
import Observation

/// A confirmed delete in the chats list: the row is hidden on the tap, the store work runs after, off the main
/// thread. Do not make the hide wait on the store: that wait was the 1 s the row stayed (ChatListDeletionTests).
@MainActor
@Observable
final class ChatListDeletion {
    /// Chats the list must not show. A deleted chat's id stays here, so a late store merge cannot flash it back.
    private(set) var hidden: Set<UUID>
    /// Set when a delete failed and its row came back; the list says so, then clears it.
    var failed: UUID?
    @ObservationIgnored private let defaults: UserDefaults

    /// A delete a kill cut off stays hidden until launch finishes it (PendingChatDeletes).
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hidden = PendingChatDeletes.ids(in: defaults)
    }

    func visible<T>(_ items: [T], id: KeyPath<T, UUID>) -> [T] {
        hidden.isEmpty ? items : items.filter { !hidden.contains($0[keyPath: id]) }
    }

    /// Hides `id` before returning; then `stopTurn` (the chat's streaming reply ends and saves), then `store` after
    /// `settle`, detached. Success hands `deleted` the deleted messages' ids, back on the main actor; a throw un-hides
    /// the row, sets `failed` and calls `restored`.
    @discardableResult
    func delete(_ id: UUID, settle: Duration = .zero,
                stopTurn: @escaping @MainActor (UUID) async -> Void = { _ in },
                store: @escaping @Sendable (UUID) throws -> [UUID],
                deleted: @escaping @MainActor ([UUID]) -> Void = { _ in },
                restored: @escaping @MainActor (UUID) -> Void = { _ in }) -> Task<Void, Never> {
        PendingChatDeletes.add(id, in: defaults)
        hidden.insert(id)
        let defaults = defaults
        return Task {
            await stopTurn(id)
            if settle > .zero { try? await Task.sleep(for: settle) }
            let result = await Task.detached(priority: .userInitiated) {
                Result<[UUID], any Error> { try store(id) }
            }.value
            PendingChatDeletes.remove(id, in: defaults)
            if case .success(let messageIDs) = result {
                deleted(messageIDs)
                return
            }
            hidden.remove(id)
            failed = id
            restored(id)
        }
    }
}
