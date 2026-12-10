//
//  ImageSendFixtures.swift
//  teemoonTests
//
//  Images and in-memory threads with images, for the image-send tests.
//

import Foundation
import SwiftData
@testable import teemoon

@MainActor
enum ImageSendFixtures {
    static func image(_ n: Int, bytes: Int = 1000) -> WireImage {
        WireImage(mimeType: "image/jpeg", data: Data(repeating: UInt8(n), count: bytes), width: 10 + n, height: 10)
    }

    static func store() throws -> ModelContext {
        ModelContext(try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                        configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }

    /// A thread of `turns` user/assistant pairs; user turn i carries `imagesPerTurn` images.
    static func thread(_ context: ModelContext, turns: Int, imagesPerTurn: Int, bytes: Int = 1000) throws -> [Message] {
        let thread = ChatThread()
        context.insert(thread)
        var all: [Message] = []
        for t in 0..<turns {
            let q = Message(role: .user, content: "question \(t)", thread: thread)
            q.timestamp = Date(timeIntervalSince1970: Double(1000 + t * 10))
            let a = Message(role: .assistant, content: "answer \(t)", thread: thread)
            a.timestamp = Date(timeIntervalSince1970: Double(1001 + t * 10))
            [q, a].forEach(context.insert)
            for i in 0..<imagesPerTurn {
                context.insert(ImageAttachment(id: UUID(), messageID: q.id, index: i, mimeType: "image/jpeg", width: 4, height: 3,
                                               data: Data(repeating: UInt8(t), count: bytes), thumbnail: Data([1])))
            }
            all += [q, a]
        }
        let next = Message(role: .user, content: "the new question", thread: thread)
        next.timestamp = Date(timeIntervalSince1970: 99_999)
        context.insert(next)
        try context.save()
        return all + [next]
    }
}
