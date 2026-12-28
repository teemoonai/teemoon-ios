//
//  ExposureWatch.swift
//  teemoon
//
//  The exposure filter's live state for the chats list, the transcript divider and the expert row (4A / D1 / Q1),
//  and "delete these chats" (android ExposureDelete). Views read these; nothing here draws.
//

import Foundation
import SwiftData

@Observable
@MainActor
final class ExposureWatch {
    private(set) var state = ExposureFilter.State.none
    private(set) var incidents: [String: AuditIndex.Incident] = [:]
    /// Q1: the expert view's incidents row asked for the chats list, filtered. The list takes it once.
    var openFilteredRequested = false
    /// A near.ai place or key is configured (ProviderStore); the app sets it.
    var nearaiConfigured = false
    /// The store holds a sealed message or an imported near.ai chat; read on each refresh, even with no incident loaded.
    private(set) var nearaiHistory = false
    /// Every refresh reads this one index, so no caller can refresh the list against a different one.
    private let audit: AuditIndex

    init(audit: AuditIndex = .shared) { self.audit = audit }

    /// A store that can't answer hides the chips: an empty filter would read as "no chats were exposed".
    func refresh(context: ModelContext, now: Date = Date()) {
        let found = ExposureFilter.incidents(audit)
        incidents = found
        let history = (try? NearAIHistory.read(in: context)) ?? (sealed: false, imported: false)
        if nearaiHistory != (history.sealed || history.imported) { nearaiHistory = history.sealed || history.imported }
        guard !found.isEmpty,
              let candidates = try? ExposureCandidates.fetch(windows: ExposureFilter.windows(found, now: now), in: context)
        else { state = .none; return }
        let user = ExposureFilter.isNearAIUser(configured: nearaiConfigured, sealedHistory: history.sealed,
                                               importedHistory: history.imported)
        state = ExposureFilter.state(found, candidates: candidates, nearaiUser: user, now: now)
    }

    func divider(_ messages: [Message], now: Date = Date()) -> ExposureFilter.Divider? {
        incidents.isEmpty ? nil : ExposureFilter.divider(messages, incidents: incidents, now: now)
    }

    /// Q1's path into the list. Each read clears it, so any other way in opens unfiltered.
    func takeOpenFiltered() -> Bool {
        defer { openFilteredRequested = false }
        return openFilteredRequested
    }
}

/// "delete these chats", confirmed: every open chat is told first, on the caller's actor, then the deletes run
/// off the main thread on their own context. Never a default, never automatic.
enum ExposureDelete {
    /// What the store step did: messages of chats whose delete saved, and chats whose delete threw (still there).
    struct Outcome: Sendable, Equatable {
        var deletedMessages: [UUID] = []
        var failed: Set<UUID> = []
    }

    /// Returns the store step's outcome on the caller's actor: its marks are the caller's to drop there.
    @MainActor
    @discardableResult
    static func run(_ ids: Set<UUID>, tellOpen: (UUID) -> Void, settle: Duration = .zero,
                    delete: @escaping @Sendable (Set<UUID>) -> Outcome) async -> Outcome {
        ids.sorted { $0.uuidString < $1.uuidString }.forEach(tellOpen)
        if settle > .zero { try? await Task.sleep(for: settle) }
        return await Task.detached(priority: .userInitiated) { delete(ids) }.value
    }

    /// The single delete (ThreadDeletion.delete(id:in:)), once per chat: each saves on its own and a failure is kept.
    static func delete(_ ids: Set<UUID>, in container: ModelContainer) -> Outcome {
        var outcome = Outcome()
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            do { outcome.deletedMessages += try ThreadDeletion.delete(id: id, in: container) }
            catch { outcome.failed.insert(id) }
        }
        return outcome
    }
}
