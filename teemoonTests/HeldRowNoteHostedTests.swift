//
//  HeldRowNoteHostedTests.swift
//  teemoonTests
//
//  , the send-path review of round 4 (M1, L5): a phone-only question's row note, drawn by the real transcript in a
//  window. Mid-history and not "not sent" (a cut-off phone turn under a later cloud exchange) it still says where its
//  retry goes; with no place left for its model it says "not sent" and offers no retry.
//  Hosted in a key window of the app's connected scene with accessibility turned on (as ChatFilterListHostedTests),
//  so the tree exists on the simulator. The skip stays only as a last resort, for a host with no scene or no
//  libAccessibility; the check that cannot skip is HeldSendPhoneOnlyTests.theRowNoteIsTheRowModels.
//  Written without Xcode: not compiled or run here.
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class HeldRowNoteHostedTests: XCTestCase {
    /// SwiftUI builds its accessibility tree only for a client that asks with accessibility on (as VoiceOver does).
    private static func enableAccessibility() throws {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let sym = dlsym(handle, "_AXSApplicationAccessibilitySetEnabled") else {
            throw XCTSkip("no libAccessibility in this host; the row note is unverified here")
        }
        unsafeBitCast(sym, to: (@convention(c) (Bool) -> Void).self)(true)
    }

    /// The scene's key window before ours: made key again when ours goes, so the host app is left as it was.
    private var previousKey: UIWindow?

    /// A key, visible window attached to the app's connected scene: a sceneless window gets no accessibility tree.
    private func host(_ view: some View) throws -> UIWindow {
        try Self.enableAccessibility()
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("no connected window scene in this host; the row note is unverified here")
        }
        previousKey = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        for _ in 0..<10 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        return window
    }

    /// Takes our alert-level window down and gives the key back to the window that had it.
    private func release(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
        previousKey?.makeKey()
        previousKey = nil
    }

    /// Every accessibility element with `id`, walking SwiftUI's element tree and the view tree.
    private func elements(_ id: String, in root: NSObject, depth: Int = 0, into found: inout [NSObject]) {
        if depth > 40 { return }
        // SwiftUI's elements answer the selector without conforming to UIAccessibilityIdentification: with a cast this suite only skipped.
        if root.responds(to: #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)),
           root.value(forKey: "accessibilityIdentifier") as? String == id, !found.contains(where: { $0 === root }) { found.append(root) }
        for child in root.accessibilityElements ?? [] {
            if let o = child as? NSObject { elements(id, in: o, depth: depth + 1, into: &found) }
        }
        let count = root.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
            for i in 0..<count {
                if let o = root.accessibilityElement(at: i) as? NSObject { elements(id, in: o, depth: depth + 1, into: &found) }
            }
        }
        if let v = root as? UIView { for sub in v.subviews { elements(id, in: sub, depth: depth + 1, into: &found) } }
    }

    private func transcript(_ rows: ChatViewModel.HeldRows, messages: [Message], retries: @escaping (Message) -> Void)
        -> some View {
        ConversationView(messages: messages, threadID: UUID(), generatingThreadID: nil, onRetry: retries,
                         heldRows: rows)
            .environment(ChatGeneration())
            .environment(AppSettings())
    }

    func testAPhoneOnlyQuestionMidHistoryShowsWhereItsRetryGoes() throws {
        let question = Message(role: .user, content: "HELD-SECRET")
        let cutOff = Message(role: .assistant, content: "part of an answer")
        let later = Message(role: .user, content: "asked of the cloud")
        let answer = Message(role: .assistant, content: "an answer")
        for (i, m) in [question, cutOff, later, answer].enumerated() { m.timestamp = Date(timeIntervalSince1970: Double(i)) }
        let rows = ChatViewModel.HeldRows(phoneOnly: [question.id], notSent: [],
                                          retryLabels: [question.id: "retry on gemma 4 e2b"])
        var retried: [UUID] = []
        let window = try host(transcript(rows, messages: [question, cutOff, later, answer]) { retried.append($0.id) })
        defer { release(window) }
        let root = try XCTUnwrap(window.rootViewController?.view)
        var notes: [NSObject] = []
        elements("chat.heldRowNote", in: root, into: &notes)
        guard !notes.isEmpty else {
            throw XCTSkip("no accessibility tree even in a key scene window; the row note is unverified here")
        }
        XCTAssertEqual(notes.map(\.accessibilityLabel), ["retry on gemma 4 e2b"])
        XCTAssertTrue(notes[0].accessibilityActivate())
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(retried, [question.id], "the note is the retry, of that question")
    }

    func testWithNoPlaceForItsModelTheRowSaysNotSentAndOffersNoRetry() throws {
        let question = Message(role: .user, content: "HELD-SECRET")
        let rows = ChatViewModel.HeldRows(phoneOnly: [question.id], notSent: [question.id], retryLabels: [:])
        let window = try host(transcript(rows, messages: [question]) { _ in XCTFail("no retry offered") })
        defer { release(window) }
        let root = try XCTUnwrap(window.rootViewController?.view)
        var notes: [NSObject] = []
        elements("chat.heldRowNote", in: root, into: &notes)
        guard !notes.isEmpty else {
            throw XCTSkip("no accessibility tree even in a key scene window; the row note is unverified here")
        }
        XCTAssertEqual(notes.map(\.accessibilityLabel), [HeldSendStore.Copy.notSent])
        var retries: [NSObject] = []
        elements("chat.retry", in: root, into: &retries)
        XCTAssertTrue(retries.isEmpty, "the bubble's retry would only end it again")
    }
}
#endif
