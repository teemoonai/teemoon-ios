//
//  ThreadRows.swift
//  teemoon
//

import Foundation
import SwiftData

/// The threads that exist, by persistent identifier. Never follow a fetched message's `thread` into its row: a message
/// can outlive its thread's row (deletion is application-level), and faulting that missing row is a SwiftData fatal
/// error (DanglingThreadStoreTests). Map it here instead; an orphan maps to nil.
struct ThreadRows {
    private let byKey: [PersistentIdentifier: Thread]

    init(in context: ModelContext) throws {
        byKey = Dictionary(try context.fetch(FetchDescriptor<Thread>()).map { ($0.persistentModelID, $0) },
                           uniquingKeysWith: { first, _ in first })
    }

    /// The message's thread if its row exists. Reads only the relationship's identifier, never the row.
    func thread(of message: Message) -> Thread? {
        message.thread.flatMap { byKey[$0.persistentModelID] }
    }
}

/// Messages that name a thread: the one Message fetch shape proven on real stores (the search index's launch catch-up).
/// No enum predicate and no sort: on iOS 27.2.1 SwiftData asserted inside a fetch that had both, on the maintainer's store, every
/// time (2026-12-08; the 27.0 simulator never did). Filter and order in Swift instead.
enum LinkedMessages {
    static func descriptor() -> FetchDescriptor<Message> {
        FetchDescriptor<Message>(predicate: #Predicate { $0.thread != nil })
    }
}
