//
//  ChatListFirstWords.swift
//  teemoon
//
//  The first words the chats list searches a never-renamed chat by (ChatListTitleSearch.searchTitle).
//

import Foundation
import SwiftData

/// Built with ONE fetch of user messages off the main thread, never by walking `thread.messages` in a view body or
/// per keystroke.
struct ChatListFirstWords {
    private(set) var titles: [UUID: String] = [:]
    /// Bumped by a store change during a search: the view's task id, so a build restarts once per change.
    private(set) var generation = 0
    private var builtGeneration: Int?

    private var fresh: Bool { builtGeneration == generation }

    func needsRefresh(searching: Bool) -> Bool { searching && !fresh }

    /// False when the change needs no write: a same-value @State write still re-renders the list.
    func noticesChange(searching: Bool) -> Bool { searching || fresh }

    mutating func storeChanged() { generation += 1 }

    /// A build that started before a later change is kept but left stale, so the next refresh rebuilds.
    mutating func store(_ built: [UUID: String], builtAt generation: Int) {
        titles = built
        builtGeneration = generation
    }

    /// The synchronous path: rebuilds only while a search is up and the store changed since. Returns whether it built.
    mutating func refreshIfNeeded(searching: Bool, in context: ModelContext) -> Bool {
        guard needsRefresh(searching: searching) else { return false }
        store(Self.build(in: context), builtAt: generation)
        return true
    }

    static func build(container: ModelContainer) async -> [UUID: String] {
        await Task.detached(priority: .userInitiated) { build(in: ModelContext(container)) }.value
    }

    /// Each thread's first non-blank user text, as `ChatListTitleSearch.firstWords`. Use `context` on its own thread.
    /// A message's thread through `ThreadRows` only: an orphan's missing row is fatal to follow.
    static func build(in context: ModelContext) -> [UUID: String] {
        guard let rows = try? ThreadRows(in: context),
              let messages = try? context.fetch(LinkedMessages.descriptor()) else { return [:] }
        var first: [UUID: (at: Date, words: String)] = [:]
        for message in messages where message.role == .user {
            guard let id = rows.thread(of: message)?.id else { continue }
            if let have = first[id], have.at <= message.timestamp { continue }
            guard let words = ChatListTitleSearch.firstWords(message.content) else { continue }
            first[id] = (message.timestamp, words)
        }
        return first.mapValues(\.words)
    }
}
