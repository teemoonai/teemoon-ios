//
//  FailedTurnRetryHostedTests.swift
//  teemoonTests
//
//  protects: a turn that failed, was stopped before a word or never left has exactly one retry on screen, and it asks that question (the
//  maintainer, 2026-12-25: "If we ask to retry then we need to have a way for user to retry"). A photo without text had none: the
//  retry was a ring on the text's bubble. The real transcript in a window, for text, photo with text, and photo only.
//

#if os(iOS)
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class FailedTurnRetryHostedTests: XCTestCase {
    private static let suite = "failed-turn-retry"
    private var settings: AppSettings?
    private var window: UIWindow?
    private var previousKey: UIWindow?

    override func setUpWithError() throws {
        // SwiftUI builds its accessibility tree only for a client that asks (HeldRowNoteHostedTests).
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let sym = dlsym(handle, "_AXSApplicationAccessibilitySetEnabled") else { throw XCTSkip("no libAccessibility in this host") }
        unsafeBitCast(sym, to: (@convention(c) (Bool) -> Void).self)(true)
    }

    override func tearDown() { MainActor.assumeIsolated { release() } }

    private func release() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        previousKey?.makeKey()
        previousKey = nil
    }

    enum Asked: String, CaseIterable { case text, photoWithText, photoOnly }
    /// The reply's row under the question, if any.
    struct Reply { var status: ReplyStatus; var text = "" }

    @MainActor
    private final class Chat {
        /// Views can outlive the test; their stores must too, or SwiftData traps at teardown.
        private static var keep: [OnDiskChatStore] = []
        let disk: OnDiskChatStore
        let thread = ChatThread()
        let question: Message
        let vm = ChatViewModel.offline()
        let store = ProviderStore(inMemory: true)

        init(_ asked: Asked, reply: Reply?, place: Provider) throws {
            disk = try OnDiskChatStore()
            Self.keep.append(disk)
            disk.context.insert(thread)
            question = Message(role: .user, content: asked == .photoOnly ? "" : "what is in this?", thread: thread)
            question.timestamp = Date(timeIntervalSince1970: 1_000)
            disk.context.insert(question)
            if asked != .text {
                let photo = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48)).jpegData(withCompressionQuality: 0.8) {
                    UIColor.systemTeal.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
                }
                disk.context.insert(ImageAttachment(id: UUID(), messageID: question.id, index: 0, mimeType: "image/jpeg",
                                                    width: 64, height: 48, data: photo, thumbnail: photo))
            }
            if let reply {
                let row = Message(role: .assistant, content: reply.text, thread: thread)
                row.timestamp = Date(timeIntervalSince1970: 1_001)
                row.statusRaw = reply.status.rawValue
                disk.context.insert(row)
            }
            try disk.context.save()
            thread.invalidateSortedMessages()
            store.addProvider(place)
            store.currentProviderID = place.id.uuidString
        }
    }

    private static let home = Provider(name: "home", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)

    private static func error(_ status: Int?, _ line: String) -> LLMError {
        LLMError(source: .provider(name: "home"), userMessage: line, httpStatus: status, url: URL(string: "http://127.0.0.1:9/v1"),
                 requestHeaders: ["Content-Type": "application/json"], requestBodyJSON: "{}", messageHistory: nil, responseBody: "busy", underlyingError: nil)
    }

    /// What ChatView tells the transcript beside the chat itself; a test changes it with the chat on screen.
    @MainActor @Observable
    final class Told {
        var held: ChatViewModel.HeldRows?
        var cardPlaceStands = true
        var underWay = false
        init(held: ChatViewModel.HeldRows? = nil, cardPlaceStands: Bool = true, underWay: Bool = false) {
            (self.held, self.cardPlaceStands, self.underWay) = (held, cardPlaceStands, underWay)
        }
    }

    private struct Screen: View {
        let chat: Chat
        let told: Told
        let onRetry: (Message) -> Void
        var body: some View {
            ConversationView(
                messages: chat.vm.replies.transcriptRows(chat.thread.sortedMessages), threadID: chat.thread.id, generatingThreadID: nil,
                onRetry: onRetry, unsentQuestionID: chat.vm.unsentQuestionID(in: chat.thread, providers: chat.store),
                heldRows: told.held ?? chat.vm.heldRows(in: chat.thread, providers: chat.store),
                errorRetryQuestionID: chat.vm.errorRetryQuestionID(in: chat.thread, providers: chat.store),
                turnError: chat.vm.lastError(in: chat.thread.id), cardPlaceStands: told.cardPlaceStands, turnUnderWay: told.underWay)
        }
    }

    private func show(_ chat: Chat, webSearch: Bool = false, told: Told? = nil, onRetry: @escaping (Message) -> Void) throws -> UIView {
        release()
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { throw XCTSkip("no window scene") }
        UserDefaults().removePersistentDomain(forName: Self.suite)
        let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: Self.suite)))
        settings.braveGroundingEnabled = webSearch
        self.settings = settings
        previousKey = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: Screen(chat: chat, told: told ?? Told(), onRetry: onRetry)
            .environment(ChatGeneration()).environment(settings).environment(chat.store))
        window.makeKeyAndVisible()
        self.window = window
        settle()
        return try XCTUnwrap(window.rootViewController?.view)
    }

    private func settle() {
        for _ in 0..<4 { window?.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
    }

    /// For what has to happen: a slow machine takes longer than `settle`.
    private func wait(_ what: String, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(8)
        while !done(), Date() < end { window?.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(done(), "never: \(what)")
    }

    private func elements(in root: NSObject) -> [(id: String, element: NSObject)] { AXTree.elements(in: root) }

    private func retries(in root: UIView) -> [(id: String, element: NSObject)] {
        elements(in: root).filter { ["chat.retry", "chat.replyRetry"].contains($0.id)
            || $0.id == "chat.heldRowNote" && $0.element.accessibilityLabel?.contains("retry") == true }
    }

    /// How a turn can end with no answer, in this launch (its card) and in a chat opened again (no card).
    private static let ends: [(name: String, error: LLMError?, reply: Reply?)] = [
        ("busy", error(429, "home isn't taking more requests right now. try again in a minute."), Reply(status: .failed)),
        ("http 500", error(500, "home server error (http 500)."), Reply(status: .failed)),
        ("no network", error(nil, "no connection, so nothing was sent. try again when you're online."), Reply(status: .failed)),
        ("a check blocked it", error(nil, "verification is still running, so nothing was sent. try again in a moment."), nil),
        ("a check blocked a retry", error(nil, "verification is still running, so nothing was sent. try again in a moment."), Reply(status: .interrupted)),
        ("busy between two rounds", error(nil, BusyCopy.checksChanged), Reply(status: .interrupted, text: "half an ans")),
        ("couldn't decrypt", error(nil, "the encrypted answer couldn't be decrypted, so it isn't shown. try again."), Reply(status: .decryptFailed)),
        ("never left", nil, nil),
        ("stopped before a word", nil, Reply(status: .stopped)),
        ("app closed", nil, Reply(status: .interrupted)),
        ("opened again: failed", nil, Reply(status: .failed)),
        ("opened again: couldn't decrypt", nil, Reply(status: .decryptFailed)),
        // HTTP 200, and the model wrote its tool call as text: no card, and the reply isn't marked.
        ("a raw tool call", nil, Reply(status: .complete, text: "<tool_call>{\"name\": \"web_search\"}</tool_call>")),
        // The old answer is back, and the card is about the turn that was to replace it.
        ("think harder failed", error(500, "home server error (http 500)."), Reply(status: .complete, text: "the old answer")),
    ]

    func testEveryTurnWithoutAnAnswerHasOneRetryAndItAsksItsQuestion() throws {
        for asked in Asked.allCases {
            for end in Self.ends {
                let chat = try Chat(asked, reply: end.reply, place: Self.home), name = "\(asked.rawValue), \(end.name)"
                if let error = end.error { chat.vm.showCard(error, in: chat.thread.id) }
                var retried: [UUID] = []
                let root = try show(chat) { retried.append($0.id) }
                if elements(in: root).isEmpty { throw XCTSkip("no accessibility tree in this host") }
                let found = retries(in: root)
                XCTAssertEqual(found.count, 1, "\(name): \(found.map(\.id))")
                _ = found.first?.element.accessibilityActivate()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(retried, found.isEmpty ? [] : [chat.question.id], name)
            }
        }
    }

    /// A 401 is about the key: its card is the only way on. A 403 isn't always, so the plain retry stays beside the key card.
    func testOnlyARefusedKeyLeavesOutThePlainRetry() throws {
        for asked in Asked.allCases {
            for status in [401, 403] {
                let keyed = try Chat(asked, reply: Reply(status: .failed), place: .fireworks), name = "\(asked), \(status)"
                keyed.vm.showCard(Self.error(status, "fireworks rejected the request (http \(status))."), in: keyed.thread.id)
                try keyed.store.setCredential("fake-key", forProviderID: Provider.fireworks.id)
                defer { try? keyed.store.setCredential("", forProviderID: Provider.fireworks.id) }
                var retried: [UUID] = []
                let root = try show(keyed) { retried.append($0.id) }
                let found = retries(in: root)
                XCTAssertEqual(found.map(\.id), status == 401 ? [] : ["chat.retry"], name)
                XCTAssertTrue(elements(in: root).contains { $0.id.hasPrefix("keyFix.") }, "\(name): no key card")
                _ = found.first?.element.accessibilityActivate()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(retried, status == 401 ? [] : [keyed.question.id], name)
            }
        }
    }

    /// A 400 can be about anything: the plain retry, and "turn off web search" below it, only for the place that answered.
    func testA400WithWebSearchOnKeepsThePlainRetryAboveTheOffer() throws {
        for asked in Asked.allCases {
            for stands in [true, false] {
                let tools = try Chat(asked, reply: Reply(status: .failed), place: Self.home), name = "\(asked), place stands \(stands)"
                tools.vm.showCard(Self.error(400, "home returned an error (http 400)."), in: tools.thread.id)
                var retried: [UUID] = []
                let root = try show(tools, webSearch: true, told: Told(cardPlaceStands: stands)) { retried.append($0.id) }
                let found = retries(in: root), offers = elements(in: root).filter { $0.id == "chat.error.searchOff" }
                XCTAssertEqual(found.map(\.id), ["chat.retry"], name)
                XCTAssertEqual(offers.count, stands ? 1 : 0, "\(name): the web search offer")
                if let retry = found.first?.element, let offer = offers.first?.element {
                    XCTAssertLessThan(retry.accessibilityFrame.minY, offer.accessibilityFrame.minY, "\(name): the retry comes first")
                }
                _ = found.first?.element.accessibilityActivate()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(retried, [tools.question.id], name)
                XCTAssertEqual(settings?.braveGroundingEnabled, true, "\(name): the plain retry turned web search off")
            }
        }
    }

    /// protects: a retry that would be refused isn't drawn (2026-12-25): a retried turn that was still asking for its place left the old
    /// reply's line on screen with a "retry" that did nothing. The rows on screen are drawn again, both ways.
    func testNoRetryIsDrawnWhileATurnIsUnderWay() throws {
        for asked in [Asked.text, .photoOnly] {
            for end in Self.ends {
                let chat = try Chat(asked, reply: end.reply, place: Self.home), told = Told(), name = "\(asked.rawValue), \(end.name)"
                if let error = end.error { chat.vm.showCard(error, in: chat.thread.id) }
                let root = try show(chat, told: told) { _ in }
                XCTAssertEqual(retries(in: root).count, 1, name)
                told.underWay = true
                wait("\(name): the retry goes") { retries(in: root).isEmpty }
                settle()
                XCTAssertEqual(retries(in: root).map(\.id), [], "\(name): a retry that does nothing")
                told.underWay = false
                wait("\(name): the retry comes back") { retries(in: root).count == 1 }
                settle()
                XCTAssertEqual(retries(in: root).count, 1, "\(name): the retry did not come back")
            }
        }
    }

    /// A phone-only question's label goes with the turn too, on a row that is on screen.
    func testAPhoneOnlyQuestionsRetryGoesWhileItsTurnIsUnderWay() throws {
        let chat = try Chat(.text, reply: Reply(status: .stopped), place: Self.home), id = chat.question.id
        let idle = ChatViewModel.HeldRows(phoneOnly: [id], notSent: [id], retryLabels: [id: "retry on gemma 4 e2b"])
        let told = Told(held: idle)
        let root = try show(chat, told: told) { _ in }
        XCTAssertEqual(retries(in: root).count, 1)
        told.held = ChatViewModel.HeldRows(phoneOnly: [id])
        told.underWay = true
        wait("the retry goes") { retries(in: root).isEmpty }
        settle()
        XCTAssertEqual(retries(in: root).map(\.id), [], "a retry that does nothing")
        told.held = idle
        told.underWay = false
        wait("the retry comes back") { retries(in: root).count == 1 }
        settle()
        XCTAssertEqual(retries(in: root).count, 1)
    }

    /// The way on changes with the chat open (another place, a new key, another error): the card and the rows on screen follow.
    func testTheWayOnChangesWithTheChatOnScreen() throws {
        for asked in Asked.allCases {
            let chat = try Chat(asked, reply: Reply(status: .interrupted, text: "half an ans"), place: .fireworks), told = Told(), id = chat.thread.id
            try chat.store.setCredential("fake-key", forProviderID: Provider.fireworks.id)
            defer { try? chat.store.setCredential("", forProviderID: Provider.fireworks.id) }
            var retried: [UUID] = []
            let root = try show(chat, told: told) { retried.append($0.id) }
            func expect(_ ids: [String], keyCard: Bool, line: Bool, _ when: String) {
                settle()
                let all = elements(in: root).map(\.id)
                XCTAssertEqual(retries(in: root).map(\.id), ids, "\(asked), \(when)")
                XCTAssertEqual(all.contains { $0.hasPrefix("keyFix.") }, keyCard, "\(asked), \(when): the key card")
                XCTAssertEqual(all.contains("chat.replyMarker"), line, "\(asked), \(when): the line under the reply")
            }
            expect(["chat.replyRetry"], keyCard: false, line: true, "no card")
            chat.vm.showCard(Self.error(401, "refused (http 401)."), in: id)
            expect([], keyCard: true, line: false, "a refused key")
            told.cardPlaceStands = false
            expect(["chat.retry"], keyCard: false, line: false, "another place")
            told.cardPlaceStands = true
            expect([], keyCard: true, line: false, "the first place again")
            chat.vm.showCard(Self.error(500, "server error (http 500)."), in: id)
            expect(["chat.retry"], keyCard: false, line: false, "a server error")
            _ = retries(in: root).first?.element.accessibilityActivate()
            settle()
            XCTAssertEqual(retried, [chat.question.id], "\(asked)")
        }
    }

    /// An empty reply that couldn't be decrypted is the card's to say, as every other failed one; without the card its line says it.
    func testAnEmptyReplyThatCouldntBeDecryptedIsTheCards() throws {
        for status in [ReplyStatus.failed, .interrupted, .decryptFailed] {
            let chat = try Chat(.text, reply: Reply(status: status), place: Self.home)
            func rows() -> Int { chat.vm.replies.transcriptRows(chat.thread.sortedMessages).count }
            XCTAssertEqual(rows(), 2, "\(status): no card, and the reply is gone")
            chat.vm.showCard(Self.error(nil, "the encrypted answer couldn't be decrypted, so it isn't shown. try again."), in: chat.thread.id)
            XCTAssertEqual(rows(), 1, "\(status): an empty row beside the card")
        }
    }

    /// protects: a retry of a failed turn draws no "this reply didn't finish." between the tap and the gate (2026-12-26): the card had
    /// just gone, and the line came and went where the waiting chip stands. A retry the gate refuses gets it back.
    func testARetryOnItsWayDrawsNoDidntFinishLine() throws {
        let chat = try Chat(.text, reply: Reply(status: .failed), place: Self.home)
        let replies = chat.vm.replies, context = chat.disk.context
        func rows() -> Int { replies.transcriptRows(chat.thread.sortedMessages).count }
        let failed = try XCTUnwrap(chat.thread.sortedMessages.last)
        XCTAssertEqual(rows(), 2, "precondition: no card, and the line says it")
        let retry = replies.newGeneration()
        replies.handle(.retry(retry, place: .remote, replaces: [replies.generation(of: failed)], restorable: false),
                       in: chat.thread, context: context)
        XCTAssertEqual(rows(), 1, "the failed row is drawn while its retry is on its way")
        replies.handle(.gateRefused(retry), in: chat.thread, context: context)
        XCTAssertEqual(rows(), 2, "a refused retry leaves nothing that says how the turn ended")
    }

    /// A phone-only question that failed names its phone model once: on the card, not on its row too.
    func testAPhoneOnlyQuestionsRetryIsDrawnOnce() throws {
        for asked in Asked.allCases {
            for card in [true, false] {
                let chat = try Chat(asked, reply: Reply(status: .failed), place: Self.home)
                if card { chat.vm.showCard(Self.error(nil, "something went wrong talking to home. the details are below."), in: chat.thread.id) }
                let held = ChatViewModel.HeldRows(phoneOnly: [chat.question.id], notSent: [chat.question.id],
                                                  retryLabels: [chat.question.id: "retry on gemma 4 e2b"])
                let root = try show(chat, told: Told(held: held)) { _ in }
                let found = retries(in: root)
                XCTAssertEqual(found.map(\.element.accessibilityLabel), ["retry on gemma 4 e2b"], "\(asked) card \(card): \(found.map(\.id))")
            }
        }
    }
}
#endif
