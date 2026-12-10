//
//  ChatRenameTests.swift
//  teemoonTests
//
//  Renaming a chat (docs/CHAT_TITLES.md): a rename is manual, a cleared field removes the title but stays manual, and a
//  manual chat is never auto-titled. A rename landing while a title request runs: ChatTitleRequestTests
//  .aRenameWhileTheRequestRunsWins.
//

import Foundation
import SwiftData
import Testing
import XCTest
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import teemoon

@Suite("Renaming a chat")
@MainActor struct ChatRenameTests {
    /// A thread outlives its container only while the container lives.
    private static var keep: [ModelContainer] = []

    private func stored(title: String?, source: ChatTitleSource?) throws -> (ModelContainer, ChatThread) {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let thread = ChatThread()
        thread.title = title
        thread.titleSource = source
        container.mainContext.insert(thread)
        container.mainContext.insert(Message(role: .user, content: "what should i see in paris?", thread: thread))
        try container.mainContext.save()
        Self.keep.append(container)
        return (container, thread)
    }

    private func reread(_ container: ModelContainer, _ id: UUID) throws -> ChatThread? {
        try ModelContext(container).fetch(FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == id })).first
    }

    @Test func aRenameStoresTheTrimmedNameAsManual() throws {
        let (container, thread) = try stored(title: "paris sights", source: .generated)
        ChatRename.apply("  lisbon weekend \n", to: thread)
        let saved = try #require(try reread(container, thread.id))
        #expect(saved.title == "lisbon weekend")
        #expect(saved.titleSource == .manual)
    }

    @Test func aClearedFieldRemovesTheTitleAndStaysManual() throws {
        let (container, thread) = try stored(title: "paris sights", source: .generated)
        ChatRename.apply(" \n ", to: thread)
        let saved = try #require(try reread(container, thread.id))
        #expect(saved.title == nil)
        #expect(saved.titleSource == .manual)
    }

    @Test func aClearedChatShowsTodaysRuleAndIsNeverTitled() throws {
        let (_, thread) = try stored(title: nil, source: nil)
        ChatRename.apply("", to: thread)
        let turns = thread.sortedMessages.map { (role: $0.role, content: $0.content) }
        #expect(ThreadListTitle.text(title: thread.title, messages: turns) == "what should i see in paris?")
        #expect(ThreadListTitle.header(title: thread.title, messages: turns) == "what should i see in paris?")
        let state = ChatTitleTrigger.State(turnEnd: .complete, completedReplies: 1, storedTitle: thread.title,
                                           source: thread.titleSource, settingOn: true, sendClear: true,
                                           triedThisLaunch: false)
        #expect(!ChatTitleTrigger.shouldRequest(state))
        #expect(ChatTitleWrite.apply(generated: "paris sights", storedTitle: thread.title, source: thread.titleSource) == nil)
    }

    @Test func theSheetOpensOnTheTitleTheChatShows() throws {
        #expect(ChatRename.initialText(for: try stored(title: "paris sights", source: .generated).1) == "paris sights")
        #expect(ChatRename.initialText(for: try stored(title: nil, source: nil).1) == "what should i see in paris?")
        #expect(ChatRename.initialText(for: try stored(title: nil, source: .manual).1) == "what should i see in paris?")
        #expect(ChatRename.initialText(for: ChatThread()) == "")
    }

    /// An image-only chat shows "image", but that is the rule's word, not a name: the field opens empty (android
    /// feat/120-rename-prefill, 2026-11-30). A stored title "image" is a name and opens as itself.
    @Test func anImageOnlyChatOpensTheFieldEmpty() throws {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let thread = ChatThread()
        container.mainContext.insert(thread)
        container.mainContext.insert(Message(role: .user, content: "", thread: thread))
        try container.mainContext.save()
        #expect(ChatRename.initialText(for: thread) == "")
        thread.title = "image"
        #expect(ChatRename.initialText(for: thread) == "image")
    }

    @Test func theWordsAreTheMaintainers() {
        #expect([ChatRename.title, ChatRename.placeholder, ChatRename.cancel, ChatRename.save]
            == ["rename", "chat name", "cancel", "save"])
    }
}

#if canImport(UIKit)
/// The sheet as presented: the field holds the shown title with all of it selected, so typing replaces it.
@MainActor
final class RenameSheetHostedTests: XCTestCase {
    private static var keep: [ModelContainer] = []

    private func textFields(in view: UIView) -> [UITextField] {
        (view as? UITextField).map { [$0] } ?? view.subviews.flatMap(textFields(in:))
    }

    func testTheFieldOpensOnTheShownTitleAllSelected() throws {
        let container = try ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let thread = ChatThread()
        container.mainContext.insert(thread)
        container.mainContext.insert(Message(role: .user, content: "what should i see in paris?", thread: thread))
        let host = UIHostingController(rootView: Color.clear.sheet(isPresented: .constant(true)) { RenameChatSheet(thread: thread) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { host.dismiss(animated: false); window.isHidden = true }
        var field: UITextField?
        for _ in 0..<40 where field?.selectedTextRange.map({ !$0.isEmpty }) != true {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            field = textFields(in: window).first
        }
        let f = try XCTUnwrap(field, "the sheet's field")
        XCTAssertEqual(f.text, "what should i see in paris?")
        let range = try XCTUnwrap(f.selectedTextRange)
        XCTAssertEqual(f.offset(from: f.beginningOfDocument, to: range.start), 0)
        XCTAssertEqual(f.offset(from: f.beginningOfDocument, to: range.end), f.text?.count)
    }
}
#endif
