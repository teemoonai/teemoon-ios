//
//  ChatListDeletionTests.swift
//  teemoonTests
//
//  protects: 1.2.2 "deleting a chat is slow" (the maintainer, 2026-12-17): a confirmed delete hides the row at once
//  and the store work follows; a failed delete puts the row back and says so; the deleted chat's messages and images
//  are gone afterward and no other chat is touched. The UI-level timing is ChatListDeleteUITests.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@MainActor
struct ChatListDeletionTests {

    private struct Fixture {
        let container: ModelContainer
        let doomed: UUID
        let bystander: UUID
        let bystanderMessages: Set<UUID>
        let bystanderImages: Set<UUID>
    }

    /// A 400-message chat with 80 images, and a small one beside it with images of its own.
    private func fixture() throws -> Fixture {
        let container = try TestStore.inMemory()
        let context = ModelContext(container)
        let image = Data(repeating: 0xA5, count: 64 * 1024)
        var made: [(UUID, Set<UUID>, Set<UUID>)] = []
        for turns in [200, 2] {
            let thread = ChatThread()
            context.insert(thread)
            var messages: Set<UUID> = [], images: Set<UUID> = []
            for i in 0..<(turns * 2) {
                let message = Message(role: i.isMultiple(of: 2) ? .user : .assistant, content: "turn \(i)", thread: thread)
                context.insert(message)
                messages.insert(message.id)
                guard i % 10 == 0 else { continue }
                for n in 0..<2 {
                    let attachment = ImageAttachment(id: UUID(), messageID: message.id, index: n, mimeType: "image/jpeg",
                                                     width: 1024, height: 768, data: image, thumbnail: image.prefix(1024))
                    context.insert(attachment)
                    images.insert(attachment.id)
                }
            }
            made.append((thread.id, messages, images))
        }
        try context.save()
        return Fixture(container: container, doomed: made[0].0, bystander: made[1].0,
                       bystanderMessages: made[1].1, bystanderImages: made[1].2)
    }

    private func listed(_ deletion: ChatListDeletion, _ container: ModelContainer) throws -> [UUID] {
        deletion.visible(try container.mainContext.fetch(FetchDescriptor<ChatThread>()), id: \.id).map(\.id)
    }

    @Test func theRowLeavesWithinBudgetAndBeforeTheStoreIsTouched() async throws {
        let f = try fixture()
        let deletion = ChatListDeletion()
        #expect(try listed(deletion, f.container).contains(f.doomed))
        let container = f.container
        let start = ContinuousClock.now
        let task = deletion.delete(f.doomed, settle: .milliseconds(200),
                                   store: { try ThreadDeletion.delete(id: $0, in: container) })
        let elapsed = ContinuousClock.now - start
        #expect(try !listed(deletion, f.container).contains(f.doomed), "the row is still listed after the tap")
        #expect(elapsed < .milliseconds(100), "tap → row gone took \(elapsed)")
        let stillStored = try ModelContext(container).fetchCount(FetchDescriptor<ChatThread>())
        #expect(stillStored == 2, "the hide must not wait on the store")
        await task.value
        #expect(deletion.failed == nil)
    }

    @Test func theDeletedChatsMessagesAndImagesAreGoneAndTheOtherChatIsUntouched() async throws {
        let f = try fixture()
        let deletion = ChatListDeletion()
        let container = f.container
        await deletion.delete(f.doomed, store: { try ThreadDeletion.delete(id: $0, in: container) }).value

        let fresh = ModelContext(container)
        #expect(try fresh.fetch(FetchDescriptor<ChatThread>()).map(\.id) == [f.bystander])
        #expect(Set(try fresh.fetch(FetchDescriptor<Message>()).map(\.id)) == f.bystanderMessages,
                "a message of the deleted chat survived, or one of the other chat's went")
        #expect(Set(try fresh.fetch(FetchDescriptor<ImageAttachment>()).map(\.id)) == f.bystanderImages,
                "an image of the deleted chat survived, or one of the other chat's went")
        #expect(try !listed(deletion, container).contains(f.doomed), "the row came back after the store delete")
        #expect(deletion.failed == nil)
    }

    struct StoreRefused: Error {}

    @Test func aFailedDeletePutsTheRowBackAndSaysSo() async throws {
        let f = try fixture()
        let deletion = ChatListDeletion()
        var restored: [UUID] = []
        let task = deletion.delete(f.doomed, store: { _ in throw StoreRefused() }, restored: { restored.append($0) })
        #expect(try !listed(deletion, f.container).contains(f.doomed))
        await task.value
        #expect(try listed(deletion, f.container).contains(f.doomed), "a failed delete left the row hidden")
        #expect(deletion.failed == f.doomed, "a failed delete said nothing")
        #expect(restored == [f.doomed])
        #expect(try ModelContext(f.container).fetchCount(FetchDescriptor<Message>()) == 404)
    }

    /// A reply streaming into one chat on the main context: a save per token until stopped, then its ending's save,
    /// as ChatViewModel saves the reply once `generate` returns.
    @MainActor final class StreamingReply {
        private(set) var saveErrors: [String] = []
        private var task: Task<Void, Never>?
        private var stopped = false

        func start(in id: UUID, context: ModelContext) throws {
            let thread = try #require(try context.fetch(FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == id })).first)
            task = Task { @MainActor in
                let reply = Message(role: .assistant, content: "", thread: thread)
                context.insert(reply)
                while !self.stopped {
                    reply.content += "token "
                    do { try context.save() } catch { self.saveErrors.append("\(error)") }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                reply.content += "[stopped]"
                do { try context.save() } catch { self.saveErrors.append("\(error)") }
            }
        }

        func stop() async {
            stopped = true
            await task?.value
        }
    }

    /// 1.2.2: deleting a chat whose reply was streaming left the reply's rows behind (its ending saved into the deleted
    /// chat). Red without `await stopTurn(id)` in ChatListDeletion.delete.
    @Test func deletingAChatMidReplyStopsTheReplyFirstAndLeavesNoRows() async throws {
        let f = try fixture()
        let container = f.container
        let reply = StreamingReply()
        try reply.start(in: f.doomed, context: container.mainContext)
        try await Task.sleep(for: .milliseconds(50))

        let deletion = ChatListDeletion()
        await deletion.delete(f.doomed, settle: .milliseconds(30), stopTurn: { _ in await reply.stop() },
                              store: { try ThreadDeletion.delete(id: $0, in: container) }).value
        await reply.stop()
        try await Task.sleep(for: .milliseconds(50))

        let fresh = ModelContext(container)
        let doomed = f.doomed
        #expect(try fresh.fetchCount(FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == doomed })) == 0)
        let left = try fresh.fetch(FetchDescriptor<Message>()).filter { $0.thread == nil || $0.thread?.id == doomed }
        #expect(left.isEmpty, "\(left.count) message rows of the deleted chat survived")
        #expect(reply.saveErrors.isEmpty, "the reply's save failed: \(reply.saveErrors.first ?? "")")
        #expect(deletion.failed == nil)
    }

    private func scratchDefaults() -> UserDefaults {
        let name = "ChatListDeletionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// 1.2.2: a kill after the row left the list but before the store delete brought the chat back on relaunch.
    @Test func aDeleteCutOffByAKillIsFinishedAtLaunch() async throws {
        let f = try fixture()
        let defaults = scratchDefaults()
        let container = f.container
        // The kill: the delete never gets past its first step.
        _ = ChatListDeletion(defaults: defaults).delete(f.doomed, stopTurn: { _ in
            for await _ in AsyncStream<Void> { _ in } {}
        }, store: { try ThreadDeletion.delete(id: $0, in: container) })
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<ChatThread>()) == 2, "the store was touched")

        // Relaunch: the list hides it at once, launch finishes it off the main actor.
        let relaunched = ChatListDeletion(defaults: defaults)
        #expect(try !listed(relaunched, container).contains(f.doomed), "the cut-off chat flashed back on relaunch")
        await PendingChatDeletes.finish(in: container, defaults: defaults)

        let fresh = ModelContext(container)
        #expect(try fresh.fetch(FetchDescriptor<ChatThread>()).map(\.id) == [f.bystander], "the chat came back")
        #expect(Set(try fresh.fetch(FetchDescriptor<Message>()).map(\.id)) == f.bystanderMessages)
        #expect(PendingChatDeletes.ids(in: defaults).isEmpty, "the marker outlived the delete")
    }

    @Test func aFinishedOrFailedDeleteLeavesNoMarker() async throws {
        let f = try fixture()
        let defaults = scratchDefaults()
        let container = f.container
        await ChatListDeletion(defaults: defaults).delete(f.bystander, store: { _ in throw StoreRefused() }).value
        #expect(PendingChatDeletes.ids(in: defaults).isEmpty, "a failed delete would be retried at launch")
        await ChatListDeletion(defaults: defaults)
            .delete(f.doomed, store: { try ThreadDeletion.delete(id: $0, in: container) }).value
        #expect(PendingChatDeletes.ids(in: defaults).isEmpty)
    }
}
