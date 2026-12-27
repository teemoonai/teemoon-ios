//
//  ComposerRowsTests.swift
//  teemoonTests
//
//  The wide layout's message box (the maintainer, 2026-12-27): the phone's panel at the chat's width, the list shown or
//  hidden, where open or not. Nothing in it changes place as a pane slides; its lines give way to 120 pt of the chat; and
//  after any change of its size the caret's line is whole. While a pane slides the chat's text takes its width at once.
//

import CoreGraphics
import Foundation
import Testing
@testable import teemoon
#if os(iOS)
import SwiftUI
import UIKit
import XCTest
#endif

struct ComposerRowsTests {
    /// 120 pt of chat stay over the box, whatever the keyboard leaves, but never fewer than three lines for the text.
    @Test func theCapGivesWayToTheChatDownToThreeLines() {
        let line: CGFloat = 22, insets: CGFloat = 17
        for available in stride(from: CGFloat(150), through: 640, by: 7) {
            let room = ComposerGrowth.fieldRoom(available: available, photos: false, note: false)
            let lines = ComposerGrowth.lines(most: 6, room: room, insets: insets, lineHeight: line)
            #expect((3...6).contains(lines), "\(available): \(lines)")
            if lines > 3 {
                #expect(available - ComposerGrowth.around - insets - CGFloat(lines) * line >= ComposerGrowth.chatKept, "\(available): \(lines)")
            }
        }
        #expect(ComposerGrowth.lines(most: 6, room: 1000, insets: insets, lineHeight: line) == 6)
        #expect(ComposerGrowth.lines(most: 4, room: 1000, insets: insets, lineHeight: 50) == 4, "the accessibility sizes' four")
        #expect(ComposerGrowth.lines(most: 2, room: 0, insets: insets, lineHeight: line) == 2, "never more than the policy")
        #expect(ComposerGrowth.lines(most: 6, room: nil, insets: insets, lineHeight: line) == 6, "the phone's lines alone")
    }

    @Test func photosTakeTheirRoomFromTheText() {
        let plain = ComposerGrowth.fieldRoom(available: 500, photos: false, note: false)
        #expect(ComposerGrowth.fieldRoom(available: 500, photos: true, note: true) == plain - ComposerGrowth.photos - ComposerGrowth.note)
    }

    /// The phone measures no room, so its field is the policy's.
    @MainActor @Test func thePhoneHasNoRoomRule() {
        let room = ComposerRoom()
        room.measured(chat: CGRect(x: 0, y: 0, width: 402, height: 300), top: 60, layout: .stack)
        #expect(room.available == nil)
        room.measured(chat: CGRect(x: 0, y: 20, width: 576, height: 300), top: 77, layout: .split)
        #expect(room.available == 243, "from under the band to the keyboard")
    }

    @Test func aPaneSlidesForAMoment() {
        let now = ProcessInfo.processInfo.systemUptime + 1000
        #expect(!PaneSlide.isOn(at: now))
        PaneSlide.begin(at: now)
        #expect(PaneSlide.isOn(at: now + WhereInspector.slideDuration))
        #expect(!PaneSlide.isOn(at: now + PaneSlide.length))
        PaneSlide.begin(at: 0)
    }

    /// Everything that wraps with the chat's width is laid out still while a pane slides, and every slide says so first.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theTranscriptIsStillWhileAPaneSlides() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("teemoon/" + path), encoding: .utf8)
        }
        func count(_ text: String, _ source: String) -> Int { source.components(separatedBy: text).count - 1 }
        let still = ".modifier(StillWhilePanesSlide())"
        #expect(try count(still, source("Views/Chat/TranscriptCollectionView.swift")) == 3, "a row, the stream, the card")
        #expect(try count(still, source("Views/Chat/ConversationView.swift")) == 1, "the transcript's own width")
        #expect(try count("PaneSlide.begin()", source("App/ContentView.swift")) == 2, "the list, by the person and by the layout")
        #expect(try count("PaneSlide.begin()", source("Views/Chat/ChatView.swift")) == 3, "where: asked, up and closed")
    }
}

#if os(iOS)
/// The real message box while the chat's width and the keyboard's room change under a draft.
@MainActor
final class WideComposerKeepsItsFieldTests: XCTestCase {
    @Observable final class Pane { var width: CGFloat = 528; var wide = true }

    private struct Root: View {
        let pane: Pane
        let room: ComposerRoom
        let viewModel: ChatViewModel
        @FocusState private var focused: Bool
        var body: some View {
            ChatComposer(viewModel: viewModel, isPromptFocused: $focused, onSend: {},
                         rowChips: AnyView(WhereChip(provider: .nearAI, action: {}, inPanel: true)
                            .padding(.horizontal, 5).frame(minHeight: 44)),
                         wide: pane.wide, room: room)
                .frame(width: pane.width)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var window: UIWindow!
    private let pane = Pane(), room = ComposerRoom(), model = ChatViewModel()

    private func settle() {
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)); window.layoutIfNeeded() }
    }

    /// The chat's height over the keyboard, as ChatView measures it.
    private func keyboard(leaves height: CGFloat) {
        room.measured(chat: CGRect(x: 0, y: 0, width: pane.width, height: height), top: 0, layout: .split)
        settle()
    }

    private func open(_ draft: String) throws -> UITextView {
        model.prompt = draft
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 951, height: 600)
        window.rootViewController = UIHostingController(rootView: Root(pane: pane, room: room, viewModel: model)
            .environment(ChatGeneration()))
        window.makeKeyAndVisible()
        settle()
        let field = try XCTUnwrap(ComposerHost.find(UITextView.self, in: window), "no text view")
        XCTAssertTrue(field.becomeFirstResponder())
        return field
    }

    override func tearDown() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        super.tearDown()
    }

    func testTheTextItsCaretAndTheKeyboardStayAsThePaneSlides() throws {
        let draft = "so what would I check myself"
        let field = try open(draft)
        field.selectedRange = NSRange(location: 7, length: 0)
        for width: CGFloat in [903, 528, 513, 903] {
            withAnimation(.linear(duration: 0.2)) { pane.width = width }
            settle()
            XCTAssertTrue(ComposerHost.find(UITextView.self, in: window) === field, "\(width): another text view")
            XCTAssertTrue(field.isFirstResponder, "\(width): the keyboard went")
            XCTAssertEqual(field.text, draft, "\(width)")
            XCTAssertEqual(field.selectedRange, NSRange(location: 7, length: 0), "\(width): the caret moved")
            XCTAssertEqual(field.convert(field.bounds, to: window).width, width - 32, accuracy: 1, "\(width): the panel's whole width")
        }
        pane.wide = false
        settle()
        XCTAssertTrue(ComposerHost.find(UITextView.self, in: window) === field, "the phone's box is the same box")
    }

    private func assertCaretIsWhole(_ field: UITextView, _ when: String, line: UInt = #line) {
        guard let end = field.selectedTextRange?.end else { return XCTFail("\(when): no caret", line: line) }
        let caret = field.caretRect(for: end), top = field.contentOffset.y
        XCTAssertGreaterThanOrEqual(caret.minY, top - 1, "\(when): the caret's line is cut above", line: line)
        XCTAssertLessThanOrEqual(caret.maxY, top + field.bounds.height + 1, "\(when): the caret's line is cut below", line: line)
    }

    /// 2026-12-27: four lines typed, the list hidden and shown, and the last line and its caret stood half under the edge.
    func testTheCaretsLineIsWholeAfterEveryChangeOfSize() throws {
        let sentence = "I have the quote, the measurement and the source, but I never built the image myself"
        let draft = [sentence, sentence, "three", "four"].joined(separator: "\n")
        let field = try open(draft)
        let ends = [("the end", (draft as NSString).length), ("the start", 0), ("the middle", (sentence as NSString).length + 5)]
        for (place, location) in ends {
            field.selectedRange = NSRange(location: location, length: 0)
            keyboard(leaves: 250)
            assertCaretIsWhole(field, "\(place), the keyboard up")
            let short = field.bounds.height
            for width: CGFloat in [903, 528, 513, 903, 528] {
                withAnimation(.linear(duration: 0.2)) { pane.width = width }
                settle()
                assertCaretIsWhole(field, "\(place), \(width) wide")
            }
            keyboard(leaves: 640)
            assertCaretIsWhole(field, "\(place), the keyboard down")
            XCTAssertGreaterThan(field.bounds.height, short, "the box did not grow with the room")
            keyboard(leaves: 250)
            assertCaretIsWhole(field, "\(place), the keyboard up again")
        }
    }
}
#endif
