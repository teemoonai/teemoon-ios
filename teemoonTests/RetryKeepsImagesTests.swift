//
//  RetryKeepsImagesTests.swift
//  teemoonTests
//
//  , the iOS side of Android's RetryKeepsImagesTest (android-dev 979e8d3). Every retry path keeps the
//  question's two photos: the same bytes in the same order, their files still on disk, and both on the wire.
//  On 1.2.1 the question and its photos already survived every path; what failed was a retry to a model that
//  can't see images: the request "went out" (deleting the old reply), and only then did the image check refuse.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite("Retry keeps the question's images", .serialized)
@MainActor struct RetryKeepsImagesTests {

    final class Transport: GenerationTransport, @unchecked Sendable {
        let sent = LockedBox<[[[String: Any]]]>([])
        /// The server's answer, when it is an error.
        let fails = LockedBox<LLMError?>(nil)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            sent.value = sent.value + [messages]
            if let error = fails.value { throw error }
            let text = "ANSWER \(sent.value.count)"
            onPartialContent(text)
            return TurnOutput(content: text)
        }

        /// The image data URLs of turn `i`'s last user message, in order.
        func promptImageURLs(_ i: Int) -> [String] {
            guard sent.value.indices.contains(i),
                  let user = sent.value[i].last(where: { $0["role"] as? String == "user" }),
                  let parts = user["content"] as? [[String: Any]] else { return [] }
            return parts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }
        }
    }

    /// One row after the question: an assistant reply with its stored status.
    struct After { var content: String; var status: ReplyStatus? = .complete }

    @MainActor final class Rig {
        let disk: OnDiskChatStore
        let thread: ChatThread
        let question: Message
        let questionID: UUID
        let originals: [Data]
        let vm = ChatViewModel.offline()
        let llm = ChatGeneration()
        let store = ProviderStore(inMemory: true)
        let transport = Transport()
        lazy var session = ConfidentialSession(providers: store)

        var context: ModelContext { disk.context }

        init(text: String = "what is in these?", after: [After] = [After(content: "OLD ANSWER")],
             seesImages: Bool = true) throws {
            disk = try OnDiskChatStore()
            let context = disk.context
            thread = ChatThread()
            context.insert(thread)
            let earlier = Message(role: .user, content: "first", thread: thread)
            earlier.timestamp = Date(timeIntervalSince1970: 1_000)
            let earlierReply = Message(role: .assistant, content: "first reply", thread: thread)
            earlierReply.timestamp = Date(timeIntervalSince1970: 1_001)
            question = Message(role: .user, content: text, thread: thread)
            question.timestamp = Date(timeIntervalSince1970: 1_002)
            questionID = question.id
            for m in [earlier, earlierReply, question] { context.insert(m) }
            // Two distinct photos, each well past the external-storage threshold, so each is its own file.
            originals = (0..<2).map { _ in Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }) }
            for (i, bytes) in originals.enumerated() {
                context.insert(ImageAttachment(id: UUID(), messageID: question.id, index: i, mimeType: "image/jpeg",
                                               width: 4, height: 3, data: bytes, thumbnail: Data([UInt8(i)])))
            }
            for (i, row) in after.enumerated() {
                let m = Message(role: .assistant, content: row.content, thread: thread)
                m.timestamp = Date(timeIntervalSince1970: 1_003 + Double(i))
                m.statusRaw = row.status?.rawValue
                context.insert(m)
            }
            try context.save()

            var provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
            provider.modelCapabilities = seesImages ? [.vision] : []
            store.addProvider(provider)
            store.currentProviderID = provider.id.uuidString
            let transport = transport
            llm.makeLanguageModel = { _, _, prior, _, events, images in
                TransportLanguageModel(transport: transport, priorMessages: prior, events: events, promptImages: images)
            }
        }

        func finish() async {
            for _ in 0..<250 where vm.generatingThreadID != nil { try? await Task.sleep(for: .milliseconds(20)) }
        }

        func retry(_ from: Message? = nil, effort: ReasoningEffort = .chatDefault) async {
            var current: ChatThread? = thread
            vm.retry(from: from ?? question, currentThread: &current, modelContext: context, settings: AppSettings(),
                     providers: store, session: session, llm: llm, effort: effort)
            await finish()
        }

        /// ChatView's "send anyway" on a retry held for the alert: `ChatViewModel.sendAnyway` resends it.
        func sendAnyway() async {
            vm.holdRetryForAlert(question, effort: .chatDefault)
            var current: ChatThread? = thread
            vm.sendAnyway(answering: .verification, currentThread: &current, modelContext: context,
                          settings: AppSettings(), providers: store, session: session, llm: llm)
            await finish()
        }

        var contents: [String] { thread.sortedMessages.map(\.content) }

        /// The question's images as the store has them now, fetched fresh by the question's id.
        func storedImages() throws -> [Data] {
            let id = questionID
            return try context.fetch(FetchDescriptor<ImageAttachment>(predicate: #Predicate { $0.messageID == id }))
                .sorted { $0.index < $1.index }.map(\.data)
        }

        func storedQuestion() throws -> Message? {
            let id = questionID
            return try context.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })).first
        }

        var expectedURLs: [String] { originals.map { "data:image/jpeg;base64,\($0.base64EncodedString())" } }

        /// The question, its two photos byte for byte and in order, and both files on disk.
        func expectQuestionKept(_ text: String, _ label: String) throws {
            #expect(try storedQuestion()?.content == text, "\(label): the question is gone")
            #expect(try storedImages() == originals, "\(label): the photos changed or went")
            let onDisk = Set(disk.externalFiles.compactMap { try? Data(contentsOf: $0) })
            #expect(onDisk.isSuperset(of: originals), "\(label): a photo's file left the disk")
        }
    }

    @Test func theErrorCardsRetryKeepsAndSendsThePhotos() async throws {
        let rig = try Rig(after: [After(content: "", status: .failed)])
        await rig.retry()
        try rig.expectQuestionKept("what is in these?", "error card")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(rig.contents == ["first", "first reply", "what is in these?", "ANSWER 1"])
    }

    /// protects: two taps on a failed turn's retry send once (2026-12-25), and a photo without text goes again whole.
    @Test func twoTapsOnTheRetrySendOnce() async throws {
        let rig = try Rig(text: "", after: [After(content: "", status: .failed)])
        var current: ChatThread? = rig.thread
        var taps = 0
        // ChatView's own step for a tap: the second finds the first's turn, before it has sent anything.
        func tap() {
            guard rig.vm.retryTapStands(rig.question, open: current) else { return }
            taps += 1
            rig.vm.retry(from: rig.question, currentThread: &current, modelContext: rig.context, settings: AppSettings(),
                         providers: rig.store, session: rig.session, llm: rig.llm)
        }
        tap(); tap()
        await rig.finish()
        #expect(taps == 1 && rig.transport.sent.value.count == 1, "\(taps) taps went on, \(rig.transport.sent.value.count) requests")
        try rig.expectQuestionKept("", "double tap")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(rig.contents == ["first", "first reply", "", "ANSWER 1"])
        #expect(rig.vm.retryTapStands(rig.question, open: rig.thread), "the next failure's retry would do nothing")
    }

    @Test func aRetryOfARetryKeepsAndSendsThePhotos() async throws {
        let rig = try Rig()
        await rig.retry()
        await rig.retry()
        try rig.expectQuestionKept("what is in these?", "retry of a retry")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(rig.transport.promptImageURLs(1) == rig.expectedURLs)
        #expect(rig.contents == ["first", "first reply", "what is in these?", "ANSWER 2"])
    }

    @Test func sendAnywayKeepsAndSendsThePhotos() async throws {
        let rig = try Rig()
        await rig.sendAnyway()
        try rig.expectQuestionKept("what is in these?", "send anyway")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(rig.contents == ["first", "first reply", "what is in these?", "ANSWER 1"])
    }

    /// The offer card's retry (search off, or a Brave key entered in the card) re-asks past the refusal.
    @Test func theOfferCardsRetryKeepsAndSendsThePhotos() async throws {
        let rig = try Rig(after: [After(content: "I can't browse the web.")])
        await rig.retry()
        try rig.expectQuestionKept("what is in these?", "offer card")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(!rig.contents.contains("I can't browse the web."))
    }

    @Test func thinkHarderKeepsAndSendsThePhotos() async throws {
        let rig = try Rig()
        await rig.retry(effort: .thinkHarder)
        try rig.expectQuestionKept("what is in these?", "think harder")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(rig.contents == ["first", "first reply", "what is in these?", "ANSWER 1"])
    }

    @Test func theForegroundReaskKeepsAndSendsThePhotos() async throws {
        let rig = try Rig(after: [After(content: "a cut-off ans", status: .interrupted)])
        let phoneModel = LocalModelCatalog.all[0].id
        rig.llm.interruptedThreadID = rig.thread.id
        rig.llm.interruptedModelID = phoneModel
        rig.vm.phoneModelInstalled = { _ in true }
        let reask = try #require(rig.vm.interruptedUserMessage(in: rig.thread, llm: rig.llm, activeModelID: phoneModel))
        #expect(reask.id == rig.questionID)
        await rig.retry(reask)
        try rig.expectQuestionKept("what is in these?", "foreground re-ask")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
    }

    /// Android's vanished case: a question with photos and no text.
    @Test func aPhotoOnlyQuestionSurvivesItsRetry() async throws {
        let rig = try Rig(text: "")
        await rig.retry()
        try rig.expectQuestionKept("", "photo only")
        #expect(rig.transport.promptImageURLs(0) == rig.expectedURLs)
        #expect(rig.contents == ["first", "first reply", "", "ANSWER 1"])
    }

    /// Red on 1.2.1: the old reply was deleted when the request "went out", before the image check refused.
    @Test func aModelThatCantSeeImagesRefusesBeforeAnythingIsDeleted() async throws {
        let rig = try Rig(seesImages: false)
        await rig.retry()
        #expect(rig.transport.sent.value.isEmpty, "nothing goes out")
        #expect(rig.vm.lastError(in: rig.thread.id)?.userMessage == ChatGeneration.cantSeeImagesMessage)
        try rig.expectQuestionKept("what is in these?", "can't see images")
        #expect(rig.contents == ["first", "first reply", "what is in these?", "OLD ANSWER"], "the old reply was lost")
    }

    @Test func thinkHarderOnAModelThatCantSeeImagesKeepsEverything() async throws {
        let rig = try Rig(seesImages: false)
        await rig.retry(effort: .thinkHarder)
        #expect(rig.transport.sent.value.isEmpty)
        #expect(rig.vm.lastError(in: rig.thread.id)?.userMessage == ChatGeneration.cantSeeImagesMessage)
        try rig.expectQuestionKept("what is in these?", "think harder, can't see images")
        #expect(rig.contents == ["first", "first reply", "what is in these?", "OLD ANSWER"])
    }
}
