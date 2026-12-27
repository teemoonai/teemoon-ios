//
//  MessageImageIndexTests.swift
//  teemoonTests
//
//  protects: round 2: MessageView.body ran a SwiftData fetch for its pictures on every pass, through a send's
//  glide and a streamed reply, for every user message. Counts: one fetch per message, kept until a save inserts or
//  deletes a picture; a deleted picture is never shown from the kept answer.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@MainActor
@Suite("Bubble pictures — one fetch per message", .serialized)
struct MessageImageIndexTests {
    @Test func aMessagesPicturesAreFetchedOnceAndForgottenWhenOneIsDeleted() throws {
        MessageImageIndex.reset()
        let container = try TestStore.inMemory()
        let context = container.mainContext
        let thread = ChatThread(); context.insert(thread)
        let plain = Message(role: .user, content: "no picture", thread: thread); context.insert(plain)
        let withPicture = Message(role: .user, content: "a picture", thread: thread); context.insert(withPicture)
        let picture = ImageAttachment(id: UUID(), messageID: withPicture.id, index: 0, mimeType: "image/jpeg", width: 1,
                                      height: 1, data: Data([1]), thumbnail: Data([1]))
        context.insert(picture)
        try context.save()
        MessageImageIndex.reset()

        for _ in 0..<30 {
            #expect(MessageImageIndex.images(of: plain).isEmpty)
            #expect(MessageImageIndex.images(of: withPicture).count == 1)
        }
        #expect(MessageImageIndex.fetches == 2, "fetched \(MessageImageIndex.fetches) times for two messages")

        // A save with no picture in it keeps the answers.
        plain.content = "edited"
        try context.save()
        _ = MessageImageIndex.images(of: plain)
        #expect(MessageImageIndex.fetches == 2)

        // Deleting the picture: its message reads none, never the deleted row.
        context.delete(picture)
        try context.save()
        #expect(MessageImageIndex.images(of: withPicture).isEmpty, "a deleted picture was still shown")

        // Delete-all drops every kept answer.
        _ = MessageImageIndex.images(of: plain)
        let before = MessageImageIndex.fetches
        NotificationCenter.default.post(name: MessageImageIndex.allImagesDeleted, object: nil)
        _ = MessageImageIndex.images(of: plain)
        #expect(MessageImageIndex.fetches == before + 1)
    }
}
