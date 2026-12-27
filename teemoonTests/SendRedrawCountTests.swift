//
//  SendRedrawCountTests.swift
//  teemoonTests
//
//  protects: round 2, the send's glide lagging on near.ai (the maintainer, 2026-12-23: "laggy animation on near
//  ... on initial prompt"). The check's state changes while a message glides (the send's own seal, a verdict landing);
//  ChatView.body read it (the title's lock, the send ask four times a pass, the incident rule), so each change redrew
//  the whole chat screen with its transcript. Counts, not times: a check that changes redraws the title only.
//

#if os(iOS)
import SwiftData
import SwiftUI
import XCTest
@testable import teemoon

@MainActor
final class SendRedrawCountTests: XCTestCase {
    private static var keep: [Any] = []

    private func settle(_ window: UIWindow, _ seconds: TimeInterval) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window.layoutIfNeeded()
    }

    func testACheckThatChangesRedrawsTheTitleNotTheChatOrItsTranscript() throws {
        let container = try TestStore.inMemory()
        let thread = ChatThread(); thread.title = "redraws"; container.mainContext.insert(thread)
        for (i, (role, text)) in [(Role.user, "two days in lisbon?"), (.assistant, "start in alfama.")].enumerated() {
            let m = Message(role: role, content: text, thread: thread, isE2EE: true)
            m.timestamp = Date().addingTimeInterval(Double(i - 2)); container.mainContext.insert(m)
        }
        let store = previewStore()
        let session = previewSession(store: store)
        XCTAssertTrue(store.activeProvider?.isNearAI == true, "the preview session is near.ai")
        let suite = "send-redraw-count"
        UserDefaults().removePersistentDomain(forName: suite)
        let view = RedrawHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store).environment(session)
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.makeKeyAndVisible()
        Self.keep += [container, host, window]
        // At rest first, by count: a redraw still arriving from the mount is not the check's.
        var quiet = 0, rested = -1, waits = 0
        while quiet < 3, waits < 50 {
            settle(window, 0.2)
            quiet = RedrawCounts.chatView == rested ? quiet + 1 : 0
            rested = RedrawCounts.chatView
            waits += 1
        }
        XCTAssertEqual(quiet, 3, "the hosted chat never came to rest")
        XCTAssertGreaterThan(RedrawCounts.messageView, 0, "the transcript drew no message: the host is wrong")

        RedrawCounts.reset()
        // What a send does to the check while the message glides: the request's seal is recorded, then reads again.
        for used in [true, false, true] {
            session.lastRequestUsedE2EE = used
            settle(window, 0.15)
        }
        session.attestationFetchFailed.toggle()
        settle(window, 0.15)
        session.attestationFetchFailed.toggle()
        settle(window, 0.3)
        XCTAssertGreaterThan(RedrawCounts.titleBlock, 0, "the title never saw the check change: the test changes nothing")
        XCTAssertEqual(RedrawCounts.chatView, 0, "a check that changed redrew the whole chat screen")
        XCTAssertEqual(RedrawCounts.messageView, 0, "a check that changed redrew the transcript's messages")
        window.isHidden = true
    }
}

private struct RedrawHost: View {
    let thread: ChatThread
    @FocusState var focused: Bool
    var body: some View {
        ChatView(currentThread: .constant(thread), isPromptFocused: $focused, showChats: .constant(false),
                 showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
    }
}
#endif
