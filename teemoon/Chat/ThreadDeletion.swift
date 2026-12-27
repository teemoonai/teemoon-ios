//
//  ThreadDeletion.swift
//  teemoon
//
//  Delete means delete. `Thread.messages` carries no cascade rule — adding
//  one is a schema change on the type that holds every conversation, which
//  costs a new VersionedSchema and a stage — so the cascade
//  lives HERE, at the application layer, where it is testable and
//  migration-free. Before this type existed, deleting a thread nullified its
//  messages into invisible orphans: 915 of 8,124 messages (11.3%) on the
//  reference store. `DataModelTests` pins both the raw SwiftData behavior
//  (still .nullify — deliberately unchanged) and this type's contract.
//
//  Search-index hooks stay at the CALL SITES (`ChatSearchService` is
//  MainActor UI plumbing; this type is pure store mutation). When a model
//  gains references to Thread (the parked save-places feature had one),
//  clearing them belongs here too.
//

import Foundation
import SwiftData

enum ThreadDeletion {

    /// Deletes a thread AND its messages. Their held-send marks go only once the save succeeded.
    static func delete(_ thread: Thread, in context: ModelContext, held: HeldSendStore = HeldSendStore()) {
        let ids = thread.messages.map(\.id)
        // Pending changes first, so a rollback can only undo this delete.
        if context.hasChanges { guard (try? context.save()) != nil else { return } }
        MessageDeletion.delete(thread.messages, in: context)
        context.delete(thread)
        // Save now, not at autosave: an app killed in between brings the chat back.
        guard (try? context.save()) != nil else { context.rollback(); return }
        held.drop(messageIDs: ids)
    }

    /// The chat list's delete, off the main thread on its own context of `container`: the same cascade, but the
    /// save's error is thrown so the list can put the row back. A chat already gone is not an error.
    /// Returns the deleted messages' ids. Never touch HeldSendStore here (off the main actor, it races hold()): the
    /// caller drops their marks on the main actor, and only after this returned (HeldSendStore.dropDeleted).
    @discardableResult
    static func delete(id: UUID, in container: ModelContainer) throws -> [UUID] {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard let thread = try context.fetch(FetchDescriptor<Thread>(predicate: #Predicate { $0.id == id })).first
        else { return [] }
        let ids = thread.messages.map(\.id)
        try MessageDeletion.deleteOrThrow(thread.messages, in: context)
        context.delete(thread)
        try context.save()
        return ids
    }

    /// The "delete all chats" cascade: every thread, every message — the
    /// second sweep exists because bulk thread deletion nullifies exactly
    /// like single deletion.
    static func deleteAll(in context: ModelContext, held: HeldSendStore = HeldSendStore()) throws {
        try context.delete(model: Thread.self)
        try context.delete(model: Message.self)
        try context.delete(model: ImageAttachment.self)
        try context.save()
        NotificationCenter.default.post(name: MessageImageIndex.allImagesDeleted, object: nil)
        // Every message is gone: so is every hold and phone-only entry, or they name ids that no longer exist.
        held.dropAll()
    }
}

/// The one way a message is deleted: its attachments go with it (an ImageAttachment names its message
/// by id, with no delete rule).
enum MessageDeletion {
    /// Deletes without saving and without touching held-send marks. A caller that saves drops the marks only after
    /// its save succeeded (deleteAndSave): a failed save leaves the rows in the store, and their marks must stay.
    static func delete(_ messages: [Message], in context: ModelContext) {
        guard !messages.isEmpty else { return }
        try? deleteAttachments(of: messages, in: context)
        messages.forEach { context.delete($0) }
    }

    /// Deletes, saves, then drops the messages' held-send marks; a throwing save keeps them. `save`: tests only.
    static func deleteAndSave(_ messages: [Message], in context: ModelContext, held: HeldSendStore = HeldSendStore(),
                              save: (() throws -> Void)? = nil) throws {
        guard !messages.isEmpty else { return }
        let ids = messages.map(\.id)
        let saving = save ?? { try context.save() }
        // The caller's own unsaved changes are saved first (a failure deletes nothing), so the rollback below can
        // only undo this delete.
        if context.hasChanges { try saving() }
        delete(messages, in: context)
        do { try saving() } catch {
            // Never leave the delete pending: a fetch before the next save reads the rows as gone while the store
            // still has them (ChatViewModel.dropOrphanedHolds would drop their marks).
            context.rollback()
            throw error
        }
        held.drop(messageIDs: ids)
    }

    /// Deletes nothing when the attachments cannot be fetched: a message never goes without its images.
    static func deleteOrThrow(_ messages: [Message], in context: ModelContext) throws {
        try deleteAttachments(of: messages, in: context)
        messages.forEach { context.delete($0) }
    }

    private static func deleteAttachments(of messages: [Message], in context: ModelContext) throws {
        guard !messages.isEmpty else { return }
        let ids = messages.map(\.id)
        try context.fetch(FetchDescriptor<ImageAttachment>(predicate: #Predicate { ids.contains($0.messageID) }))
            .forEach { context.delete($0) }
    }
}
