//
//  MessageImageIndex.swift
//  teemoon
//
//  A message bubble's images, fetched once per message and kept ( round 2): MessageView.body ran a SwiftData fetch
//  for every user message on every pass, also for the many with no picture. The send path never reads this; it fetches
//  (ImageAttachment.images(of:)).
//
//  Why a kept answer stays true: a message's attachments are inserted in the same main-actor turn as the message
//  (ChatViewModel's send and hold, the import writer, UI-test seeding), so no body sees a message before its pictures;
//  and nothing adds a picture to an existing message. Any save that inserts or deletes an attachment, and delete-all,
//  drop every kept answer.
//

import Foundation
import SwiftData

@MainActor
enum MessageImageIndex {
    private static var kept: [UUID: [ImageAttachment]] = [:]
    private static var observers: [NSObjectProtocol] = []
    /// Fetches made: the count tests' (MessageImageIndexTests), never the app's.
    private(set) static var fetches = 0

    static func images(of message: Message) -> [ImageAttachment] {
        if let hit = kept[message.id] { return hit }
        guard message.modelContext != nil else { return [] }
        observeOnce()
        fetches += 1
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript("img-fetch", "")
        #endif
        let found = ImageAttachment.images(of: message)
        kept[message.id] = found
        return found
    }

    static func forgetAll() { kept = [:] }

    private static func observeOnce() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let forget: @Sendable (Notification) -> Void = { note in
            if note.name == ModelContext.didSave {
                let info = note.userInfo ?? [:]
                let changed = [ModelContext.NotificationKey.insertedIdentifiers, .deletedIdentifiers]
                    .flatMap { info[$0.rawValue] as? [PersistentIdentifier] ?? [] }
                guard changed.contains(where: { $0.entityName == String(describing: ImageAttachment.self) }) else { return }
            }
            if Foundation.Thread.isMainThread {
                MainActor.assumeIsolated { MessageImageIndex.forgetAll() }
            } else {
                DispatchQueue.main.async { MessageImageIndex.forgetAll() }
            }
        }
        observers = [center.addObserver(forName: ModelContext.didSave, object: nil, queue: nil, using: forget),
                     center.addObserver(forName: allImagesDeleted, object: nil, queue: nil, using: forget)]
    }

    /// Posted by ThreadDeletion.deleteAll: a batch delete's save may not list each attachment.
    nonisolated static let allImagesDeleted = Notification.Name("ai.teemoon.allImagesDeleted")

    /// Tests only.
    static func reset() { kept = [:]; fetches = 0 }
}
