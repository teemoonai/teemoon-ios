//
//  ChatTypingCostTests.swift
//
//  the maintainer 2026-11-29 on 43b69da9, iPhone 16 Pro: "near.ai glm 5.3 flash has alot of latency when typing. very laggy
//  input". The trace (trace/typing-lag): every keystroke re-ran ChatView.body, because the image-refusal alert's
//  title read the draft (`viewModel.isPromptEmpty`) in body; and 1.1.2's body evaluates the near.ai incident notices
//  twice (the sheet rule and the title lock), each one a pass over the audit index with fresh date formatters. Only a
//  near.ai chat pays the incident part. This hosts the chat on the near.ai preview session and types into the real
//  composer: a keystroke must not reach the session (its clock is read by every incident evaluation).
//

#if os(iOS)
import SwiftData
import SwiftUI
import XCTest
@testable import teemoon

@MainActor
final class ChatTypingCostTests: XCTestCase {
    private static var keep: [Any] = []

    private func field(in view: UIView) -> UITextView? {
        if let t = view as? UITextView, t.accessibilityIdentifier == "chat.composer" { return t }
        for sub in view.subviews { if let hit = field(in: sub) { return hit } }
        return nil
    }

    private func settle(_ window: UIWindow, _ seconds: TimeInterval) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window.layoutIfNeeded()
    }

    func testAKeystrokeInANearAIChatNeverReEvaluatesTheSession() throws {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let thread = ChatThread(); thread.title = "typing"; container.mainContext.insert(thread)
        for (i, (role, text)) in [(Role.user, "two days in lisbon?"), (.assistant, "start in alfama.")].enumerated() {
            let m = Message(role: role, content: text, thread: thread, isE2EE: true)
            m.timestamp = Date().addingTimeInterval(Double(i - 2)); container.mainContext.insert(m)
        }
        let store = previewStore()
        let session = previewSession(store: store)
        XCTAssertTrue(store.activeProvider?.isNearAI == true, "the preview session is near.ai")
        var sessionReads = 0
        session.now = { sessionReads += 1; return Date() }
        let suite = "chat-typing-cost"
        UserDefaults().removePersistentDomain(forName: suite)
        let view = TypingHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store).environment(session)
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.makeKeyAndVisible()
        Self.keep += [container, host, window]
        for _ in 0..<6 { settle(window, 0.2) }
        // At rest before the first key, by count and not by a fixed wait: a redraw still arriving from the mount is
        // not a keystroke's. Backlog #102: near.ai's model list, loaded live by the session and by the app host,
        // landed in LiveCatalogStore.shared mid-typing in a full run (30 reads over 19 keys). No hosted session
        // loads it now (HostedSessionAsksNoLiveHostTests); a screen that never rests still fails, here.
        var quiet = 0, rested = sessionReads, waits = 0
        while quiet < 3, waits < 50 {
            settle(window, 0.2)
            quiet = sessionReads == rested ? quiet + 1 : 0
            rested = sessionReads
            waits += 1
        }
        XCTAssertEqual(quiet, 3, "the hosted chat never came to rest: something redraws it with no key pressed")
        let composer = try XCTUnwrap(field(in: window), "no chat.composer text view in the hosted chat")

        let before = sessionReads
        var ms: [Double] = []
        for ch in "the quick brown fox" {
            let t0 = CACurrentMediaTime()
            // What a key press does to the coordinator: the text changes, then the delegate hears it.
            composer.text += String(ch)
            composer.delegate?.textViewDidChange?(composer)
            settle(window, 0.02)
            ms.append((CACurrentMediaTime() - t0) * 1000)
        }
        let reads = sessionReads - before
        let sorted = ms.sorted()
        print("[typing-cost] keystrokes=\(ms.count) session reads=\(reads) median ms=\(sorted[sorted.count / 2]) max ms=\(sorted.last!)")
        XCTAssertEqual(reads, 0, "a keystroke re-ran the chat screen's trust reads (\(reads) session clock reads over \(ms.count) keys)")
        window.isHidden = true
    }
}

private struct TypingHost: View {
    let thread: ChatThread
    @FocusState var focused: Bool
    var body: some View {
        ChatView(currentThread: .constant(thread), isPromptFocused: $focused, showChats: .constant(false),
                 showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
    }
}
#endif
