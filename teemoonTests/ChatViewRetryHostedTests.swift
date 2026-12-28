//
//  ChatViewRetryHostedTests.swift
//  teemoonTests
//
//  protects: what ChatView itself does with a tap on a failed turn's retry (2026-12-25): two taps start one turn, a turn that started during
//  the tap's own wait is left alone, a key saved after its chat was left sends nothing and pulls nobody back, and the card is about the
//  place that failed. The rules are ChatViewModel's; only the real ChatView shows that it asks them.
//

#if os(iOS)
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class ChatViewRetryHostedTests: XCTestCase {
    private static let suite = "chat-view-retry"
    /// Views can outlive the test; their stores must too, or SwiftData traps at teardown.
    private static var keep: [Any] = []
    private var window: UIWindow?
    private var previousKey: UIWindow?

    override func setUpWithError() throws {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let sym = dlsym(handle, "_AXSApplicationAccessibilitySetEnabled") else { throw XCTSkip("no libAccessibility in this host") }
        unsafeBitCast(sym, to: (@convention(c) (Bool) -> Void).self)(true)
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
            previousKey?.makeKey()
            previousKey = nil
        }
    }

    @MainActor @Observable final class Open { var chat: ChatThread?; init(_ chat: ChatThread?) { self.chat = chat } }

    private struct Host: View {
        @Bindable var open: Open
        let vm: ChatViewModel
        @FocusState var focused: Bool
        var body: some View {
            ChatView(currentThread: $open.chat, isPromptFocused: $focused, showChats: .constant(false), showSettings: .constant(false),
                     showSettingsProviders: .constant(false), showSettingsSearch: .constant(false), viewModel: vm)
        }
    }

    private func show(_ open: Open, vm: ChatViewModel, llm: ChatGeneration, store: ProviderStore, session: ConfidentialSession,
                      context: ModelContext, webSearch: Bool = false) throws -> UIView {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { throw XCTSkip("no window scene") }
        UserDefaults().removePersistentDomain(forName: Self.suite)
        let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: Self.suite)))
        settings.braveGroundingEnabled = webSearch
        previousKey = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: Host(open: open, vm: vm)
            .environment(settings).environment(store).environment(session)
            .environment(llm).environment(ExposureWatch(audit: .shared)).environment(\.modelContext, context).modelContainer(context.container))
        window.makeKeyAndVisible()
        self.window = window
        Self.keep += [open, vm, llm, store, session, context]
        settle(0.8)
        let root = try XCTUnwrap(window.rootViewController?.view)
        if AXTree.elements(in: root).isEmpty { throw XCTSkip("no accessibility tree in this host") }
        return root
    }

    private func show(_ rig: RetryKeepsImagesTests.Rig, _ open: Open) throws -> UIView {
        Self.keep.append(rig)
        return try show(open, vm: rig.vm, llm: rig.llm, store: rig.store, session: rig.session, context: rig.context)
    }

    private func settle(_ seconds: TimeInterval = 0.6) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { window?.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func wait(_ what: String, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(8)
        while !done(), Date() < end { settle(0.05) }
        XCTAssertTrue(done(), "never: \(what)")
    }

    private func ids(_ root: UIView) -> [String] { AXTree.elements(in: root).map(\.id) }
    private func element(_ id: String, _ root: UIView) throws -> NSObject {
        try XCTUnwrap(AXTree.elements(in: root).first { $0.id == id }?.element, "no \(id): \(Set(ids(root)).sorted())")
    }

    private static func error(_ status: Int) -> LLMError {
        LLMError(source: .provider(name: "p"), userMessage: "p returned an error (http \(status)).", httpStatus: status, url: nil,
                 requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: nil)
    }

    func testTwoTapsAtOnceStartOneTurn() throws {
        let rig = try RetryKeepsImagesTests.Rig(text: "", after: [.init(content: "", status: .failed)])
        rig.vm.showCard(Self.error(500), in: rig.thread.id)
        let root = try show(rig, Open(rig.thread))
        var turns = 0
        rig.vm.onPlayHaptic = { turns += 1 }   // once for each turn a retry starts
        let retry = try element("chat.retry", root)
        _ = retry.accessibilityActivate()
        _ = retry.accessibilityActivate()
        wait("an answer") { rig.contents.last?.hasPrefix("ANSWER") == true && rig.vm.generatingThreadID == nil }
        settle(1.2)
        XCTAssertEqual(turns, 1, "two taps started \(turns) turns")
        XCTAssertEqual(rig.transport.sent.value.count, 1)
        XCTAssertEqual(rig.contents, ["first", "first reply", "", "ANSWER 1"])
    }

    /// The tap's wait (near.ai's record is asked for again) ends with a turn on its way in the chat.
    func testATurnThatStartedDuringTheTapsWaitIsLeftAlone() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let store = ConfidentialSessionTests.storeMatchingPreviewRecord(), disk = try OnDiskChatStore(), vm = ChatViewModel.offline()
            Self.keep.append(disk)
            let near = try XCTUnwrap(store.activeProvider)
            try store.setCredential("fake-key", forProviderID: near.id)
            defer { try? store.setCredential("", forProviderID: near.id) }
            let session = ConfidentialSession(providers: store, dcapService: DCAPService(services: .offline), nrasService: NRASService(services: .offline))
            session.attestationTask?.cancel()
            session.freezeAttestationFixtures = true
            session.fetchRecord = { _, _, _ in throw URLError(.notConnectedToInternet) }
            session.refreshAttestation()
            wait("the offline answer") { session.attestationFetchFailed }
            let answers = LockedBox(false)
            session.fetchRecord = { _, _, _ in
                while !answers.value { try await Task.sleep(for: .milliseconds(20)) }
                throw AttestationKeyRejected(status: 401)
            }
            let chat = ChatThread(), question = Message(role: .user, content: "q", thread: chat), reply = Message(role: .assistant, content: "", thread: chat)
            question.timestamp = Date(timeIntervalSince1970: 1_000)
            reply.timestamp = Date(timeIntervalSince1970: 1_001)
            reply.statusRaw = ReplyStatus.failed.rawValue
            disk.context.insert(chat); disk.context.insert(question); disk.context.insert(reply)
            try disk.context.save()
            chat.invalidateSortedMessages()
            for started in [false, true] {
                vm.generatingThreadID = nil
                answers.value = false
                let root = try show(Open(chat), vm: vm, llm: ChatGeneration(), store: store, session: session, context: disk.context)
                // The second time near.ai has refused the key already: it is asked again only past the retry interval.
                session.attestationAttemptedAt = Date().addingTimeInterval(-120)
                _ = try element("chat.replyRetry", root).accessibilityActivate()
                wait("the tap asks near.ai again (\(session.sendPolicy), failed \(session.attestationFetchFailed), refused \(session.attestationKeyRejected))") { vm.refetchingBeforeAsk }
                if started { vm.generatingThreadID = chat.id }
                answers.value = true
                wait("the wait ends") { !vm.refetchingBeforeAsk }
                settle()
                // Read again, the gate asks about the key near.ai refused, with this retry held for the answer.
                XCTAssertEqual(vm.pendingRetry?.question.id, started ? nil : question.id, "a turn started meanwhile: \(started)")
                vm.clearPendingRetry()
                window?.rootViewController?.dismiss(animated: false)
                window?.isHidden = true
                window = nil
            }
            session.clearDerivedState(resetCounts: true)
        }
    }

    /// NVIDIA: a keyed place whose save asks nobody. Another chat opens before the save's task ends.
    private func keyed(_ rig: RetryKeepsImagesTests.Rig, _ preset: Provider = .nvidia) throws {
        var place = preset
        place.modelCapabilities = [.vision]
        rig.store.addProvider(place)
        rig.store.currentProviderID = place.id.uuidString
        try rig.store.setCredential("fake-old-key", forProviderID: place.id)
        let store = rig.store
        addTeardownBlock { @MainActor in try? store.setCredential("", forProviderID: place.id) }
    }

    /// The chosen place answers the question with `status`; what is asked after that is answered.
    private func refuse(_ rig: RetryKeepsImagesTests.Rig, _ status: Int) throws {
        rig.transport.fails.value = Self.error(status)
        defer { rig.transport.fails.value = nil }
        var current: ChatThread? = rig.thread
        rig.vm.retry(from: rig.question, currentThread: &current, modelContext: rig.context, settings: AppSettings(), providers: rig.store,
                     session: rig.session, llm: rig.llm)
        wait("the refusal") { rig.vm.lastError(in: rig.thread.id) != nil && rig.vm.generatingThreadID == nil }
    }

    func testAKeySavedAfterItsChatWasLeftSendsNothingAndPullsNobodyBack() throws {
        for leaves in [false, true] {
            let rig = try RetryKeepsImagesTests.Rig(after: [.init(content: "", status: .failed)]), other = ChatThread(), open = Open(rig.thread)
            rig.context.insert(other)
            try rig.context.save()
            try keyed(rig)
            try refuse(rig, 401)
            let root = try show(rig, open)
            XCTAssertFalse(ids(root).contains("chat.retry"), "precondition: the key card is the way on")
            let before = rig.transport.sent.value.count
            let field = try XCTUnwrap(AXTree.textFields(in: root).first { $0.isSecureTextEntry }, "no key field")
            _ = field.becomeFirstResponder()
            field.insertText("fake-new-key")
            settle()
            _ = try element("keyFix.save", root).accessibilityActivate()
            if leaves { open.chat = other }
            wait("the key is saved") { rig.store.credential(for: rig.store.activeProvider!) == "fake-new-key" }
            // The stored key is the sign that the save's task is over: it stores the key and decides whether the question
            // goes again in one step on the main actor, with no wait between.
            if leaves {
                XCTAssertFalse(rig.vm.turnUnderWay(in: rig.thread.id), "left: a turn started in the chat that was left")
            } else {
                wait("the question goes again") { rig.transport.sent.value.count - before == 1 }
            }
            settle(1.2)   // and nothing more goes
            XCTAssertEqual(rig.transport.sent.value.count - before, leaves ? 0 : 1, "left: \(leaves)")
            XCTAssertEqual(open.chat?.id, leaves ? other.id : rig.thread.id, "left: \(leaves): the reader was moved")
            if leaves {
                open.chat = rig.thread
                wait("the retry is drawn again") { ids(root).filter { $0 == "chat.retry" }.count == 1 }
                settle()
                XCTAssertEqual(ids(root).filter { $0 == "chat.retry" }.count, 1, "the question lost its retry in its own chat")
            }
            window?.isHidden = true
            window = nil
        }
    }

    /// protects: a search key pasted into the offer's card is saved, but the old question goes again only in its own open chat with no turn
    /// on its way there. Before, it pulled the reader back or replaced the turn.
    func testASearchKeyAcceptedAfterTheReaderMovedOnAsksNothing() throws {
        let saved = Keychain.load(for: BraveWebSearchTool.keychainKey), settings = AppSettings()
        defer { settings.braveSearchKey = saved ?? ""; WebSearchOfferModel.testChecker = nil }
        for (name, leaves, busy) in [("still here", false, false), ("another chat open", true, false), ("a turn on its way", false, true)] {
            settings.braveSearchKey = ""
            let answers = LockedBox(false), asked = LockedBox(0)
            WebSearchOfferModel.testChecker = { _ in
                asked.value += 1
                while !answers.value { try? await Task.sleep(for: .milliseconds(20)) }
                return .valid
            }
            let rig = try RetryKeepsImagesTests.Rig(), other = ChatThread(), open = Open(rig.thread)
            rig.context.insert(other)
            try rig.context.save()
            let reply = try XCTUnwrap(rig.thread.sortedMessages.last)
            rig.llm.offerByMessageID[reply.id] = "weather lisbon"
            let root = try show(rig, open)
            // What the system's button does with a tap: the clipboard itself is not read.
            func button(_ view: UIView) -> KeyPasteHost? { (view as? KeyPasteHost) ?? view.subviews.lazy.compactMap { button($0) }.first }
            wait("\(name): the card has its paste button") { button(root) != nil }
            try XCTUnwrap(button(root)).paste(itemProviders: [NSItemProvider(object: "fake-search-key" as NSString)])
            wait("\(name): the key is checked") { asked.value == 1 }
            if leaves { open.chat = other }
            if busy { rig.vm.generatingThreadID = rig.thread.id }
            answers.value = true
            wait("\(name): the key is saved") { settings.braveSearchKey == "fake-search-key" }
            let goes = !leaves && !busy
            if goes { wait("\(name): the question goes") { rig.transport.sent.value.count == 1 } }
            settle(1.2)
            XCTAssertEqual(rig.transport.sent.value.count, goes ? 1 : 0, "\(name): questions sent")
            XCTAssertEqual(open.chat?.id, leaves ? other.id : rig.thread.id, "\(name): the reader was moved")
            if !goes { XCTAssertEqual(rig.contents.last, "OLD ANSWER", "\(name): the old reply went") }
            window?.isHidden = true
            window = nil
        }
    }

    /// The reply's own menu, as UIKit asks for it when it opens.
    private func menuItem(_ id: String, _ root: UIView) -> UIAction? {
        func views(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(views) }
        for case let anchor as any UIEditMenuInteractionDelegate & UIView in views(root) {
            guard let menu = anchor.interactions.lazy.compactMap({ $0 as? UIEditMenuInteraction }).first else { continue }
            let shown = anchor.editMenuInteraction?(menu, menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero), suggestedActions: [])
            if let item = shown?.children.compactMap({ $0 as? UIAction }).first(where: { $0.accessibilityIdentifier == id }) { return item }
        }
        return nil
    }

    /// protects: Think Harder is a retry too. While a turn is under way and has not reached the model (its stop wait, key wait or a held-back
    /// question) the old reply's menu does not offer it, and a menu opened before that does nothing.
    func testThinkHarderLeavesATurnUnderWayAlone() throws {
        let rig = try RetryKeepsImagesTests.Rig()
        try keyed(rig)
        let root = try show(rig, Open(rig.thread))
        let opened = try XCTUnwrap(menuItem("chat.thinkHarder", root), "precondition: a finished reply offers think harder")
        // A retry's wait: the chat has its turn, the engine does not run yet.
        rig.vm.generatingThreadID = rig.thread.id
        XCTAssertFalse(rig.llm.running, "precondition: nothing runs")
        settle(0.3)
        XCTAssertNil(menuItem("chat.thinkHarder", root), "think harder is offered over a turn under way")
        XCTAssertNotNil(menuItem("chat.copyReply", root), "copy is not a turn")
        var turns = 0
        rig.vm.onPlayHaptic = { turns += 1 }   // once for each turn a retry starts
        opened.performWithSender(nil, target: nil)
        settle(1.2)
        XCTAssertEqual(turns, 0, "a tap on the open menu replaced the turn under way")
        XCTAssertEqual(rig.transport.sent.value.count, 0)
        // The turn over, it is offered again, and two taps start one turn.
        rig.vm.generatingThreadID = nil
        settle(0.3)
        turns = 0
        let again = try XCTUnwrap(menuItem("chat.thinkHarder", root), "think harder did not come back")
        again.performWithSender(nil, target: nil)
        again.performWithSender(nil, target: nil)
        wait("an answer") { rig.contents.last?.hasPrefix("ANSWER") == true && rig.vm.generatingThreadID == nil }
        settle(1.2)
        XCTAssertEqual(turns, 1, "two taps started \(turns) turns")
        XCTAssertEqual(rig.transport.sent.value.count, 1)
    }

    /// The card asks for a key, or offers to turn web search off, only for the place that failed.
    func testTheCardIsAboutThePlaceThatFailed() throws {
        let rig = try RetryKeepsImagesTests.Rig(after: [.init(content: "", status: .failed)])
        try keyed(rig, .fireworks)
        try keyed(rig)
        try refuse(rig, 401)
        let root = try show(rig, Open(rig.thread))
        XCTAssertTrue(ids(root).contains("keyFix.save"), "no key card at the place that refused the key")
        XCTAssertFalse(ids(root).contains("chat.retry"))
        rig.store.currentProviderID = Provider.fireworks.id.uuidString
        wait("the card follows the chosen place") { !ids(root).contains("keyFix.save") && ids(root).filter { $0 == "chat.retry" }.count == 1 }
        settle()
        XCTAssertFalse(ids(root).contains("keyFix.save"), "another place is chosen, and the card asks for its key")
        XCTAssertEqual(ids(root).filter { $0 == "chat.retry" }.count, 1, "another place is chosen, and nothing asks it")
    }

    // MARK: stills, a capture rig (TEST_RUNNER_TEEMOON_CAPTURE=1, TEST_RUNNER_TEEMOON_SHOT_DIR=<dir>): the real screen, a made-up answer

    func testStillsOfARefusalWithTwoWaysOn() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["TEEMOON_CAPTURE"] == "1", let path = env["TEEMOON_SHOT_DIR"] else { throw XCTSkip("capture rig") }
        for (name, status, place) in [("400", 400, Provider(name: "home", endpoint: "http://127.0.0.1:9/v1", model: "qwen3", requiresAPIKey: false)),
                                      ("403", 403, Provider.fireworks), ("401", 401, .fireworks)] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let disk = try OnDiskChatStore(), chat = ChatThread(), vm = ChatViewModel.offline(), store = ProviderStore(inMemory: true)
                Self.keep.append(disk)
                disk.context.insert(chat)
                chat.title = "one day in lisbon"
                let question = Message(role: .user, content: "what should I look at in Lisbon in one day?", thread: chat)
                question.timestamp = Date(timeIntervalSince1970: 1_000)
                disk.context.insert(question)
                try disk.context.save()
                store.addProvider(place)
                store.currentProviderID = place.id.uuidString
                if place.requiresAPIKey { try store.setCredential("fake-key", forProviderID: place.id) }
                defer { if place.requiresAPIKey { try? store.setCredential("", forProviderID: place.id) } }
                vm.showCard(LLMError(source: .provider(name: place.name), userMessage: LLMError.providerMessage(httpStatus: status, provider: place.name),
                                     httpStatus: status, url: place.openAIBaseURL, requestHeaders: nil, requestBodyJSON: "{}", messageHistory: nil,
                                     responseBody: "{}", underlyingError: nil), in: chat.id)
                let session = ConfidentialSession(providers: store)
                _ = try show(Open(chat), vm: vm, llm: ChatGeneration(), store: store, session: session, context: disk.context,
                             webSearch: status == 400)
                let window = try XCTUnwrap(window)
                window.overrideUserInterfaceStyle = style
                settle(1.5)
                let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png"))
                window.isHidden = true
                self.window = nil
            }
        }
    }
}

/// SwiftUI's accessibility elements in a hosted view.
@MainActor
enum AXTree {
    /// The elements with an identifier, once each (the element tree and the view tree both reach some).
    static func elements(in root: NSObject) -> [(id: String, element: NSObject)] {
        var seen = Set<ObjectIdentifier>(), found: [(String, NSObject)] = []
        func walk(_ o: NSObject, _ depth: Int) {
            guard depth < 60, seen.insert(ObjectIdentifier(o)).inserted else { return }
            // SwiftUI's elements answer the selector without conforming to UIAccessibilityIdentification: a cast finds none.
            if o.responds(to: #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)),
               let id = o.value(forKey: "accessibilityIdentifier") as? String, !id.isEmpty { found.append((id, o)) }
            for case let child as NSObject in o.accessibilityElements ?? [] { walk(child, depth + 1) }
            let count = o.accessibilityElementCount()
            if count != NSNotFound, count > 0 { for i in 0..<count { if let c = o.accessibilityElement(at: i) as? NSObject { walk(c, depth + 1) } } }
            if let view = o as? UIView { for sub in view.subviews { walk(sub, depth + 1) } }
        }
        walk(root, 0)
        return found
    }

    static func textFields(in view: UIView) -> [UITextField] {
        (view as? UITextField).map { [$0] } ?? view.subviews.flatMap { textFields(in: $0) }
    }
}
#endif
