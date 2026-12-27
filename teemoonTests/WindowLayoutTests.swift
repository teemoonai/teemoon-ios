//
//  WindowLayoutTests.swift
//  teemoonTests
//
//   A2 (docs/design/35-duo-a2/A2-README.md, the maintainer accepted 2026-12-15): the shell by window, the sidebar
//  following the open chat. Where's surface at regular width is V2's (ChatSurfacesTests). Compact width is today's phone.
//

import Foundation
import SwiftUI
import Testing
@testable import teemoon

@Suite("Window layout — A2")
struct WindowLayoutTests {

    // MARK: which layout for which window

    static func layout(_ width: CGFloat, _ height: CGFloat, _ sizeClass: UserInterfaceSizeClass?,
                       _ device: DeviceLayout = .phone) -> WindowLayout {
        WindowLayout.resolve(horizontalSizeClass: sizeClass, window: CGSize(width: width, height: height), device: device)
    }

    /// 2026-12-27: an ordinary iPhone, Plus and Pro Max included, is one column on its side as in 1.2.1; two columns there
    /// rebuilt the chat and its sheets at each turn. Regular width is what a Pro Max reports in landscape.
    @Test(arguments: [(CGFloat(440), CGFloat(956)), (402, 874), (375, 667)])
    func anIPhoneIsOneColumnBothWays(short: CGFloat, long: CGFloat) {
        for sizeClass: UserInterfaceSizeClass? in [.compact, .regular, nil] {
            #expect(Self.layout(short, long, sizeClass) == .stack, "\(short) x \(long), upright")
            #expect(Self.layout(long, short, sizeClass) == .stack, "\(long) x \(short), on its side")
        }
    }

    /// The Duo by its window, never its name: open 951 x 669 both ways, its cover about 460 x 669.
    @Test func theDuoIsTwoColumnsOpenAndOneFolded() {
        #expect(Self.layout(951, 669, .regular) == .split)
        #expect(Self.layout(669, 951, .regular) == .split)
        #expect(Self.layout(460, 669, .compact) == .stack && Self.layout(460, 669, .regular) == .stack, "folded")
        #expect(Self.layout(951, 669, .compact) == .stack, "mid-fold: the size class may come first")
    }

    @Test func theIPadSplitsWhereItsWindowHasTheRoom() {
        #expect(Self.layout(1032, 1376, .regular, .pad) == .split)
        #expect(Self.layout(1376, 1032, .regular, .pad) == .split)
        #expect(Self.layout(683, 1032, .regular, .pad) == .split, "half, on its side")
        #expect(Self.layout(981, 1032, .regular, .pad) == .split, "two thirds")
        #expect(Self.layout(375, 1032, .compact, .pad) == .stack, "a third")
        #expect(Self.layout(507, 1376, .compact, .pad) == .stack, "half, upright")
        #expect(Self.layout(900, 500, .regular, .pad) == .stack, "a low window")
    }

    /// The window is measured behind every safe area, so a keyboard over a 669 pt window changes nothing; the same rule on
    /// what a keyboard leaves would fold it.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func theKeyboardIsNotPartOfTheRule() throws {
        #expect(Self.layout(951, 669 - 300, .regular) == .stack, "why the space above a keyboard is never passed")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("teemoon/App/ContentView.swift"), encoding: .utf8)
        let measure = try #require(source.range(of: "measuredWindow = $0 }"))
        #expect(source[measure.upperBound...].prefix(60).contains(".ignoresSafeArea()"))
    }

    /// The size class alone decides nowhere: only ContentView reads it, and hands it to `resolve`.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func nothingElseReadsTheSizeClass() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon")
        let files = try #require(FileManager.default.enumerator(at: app.resolvingSymlinksInPath(), includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let readers = try files.filter {
            try String(contentsOf: $0, encoding: .utf8).contains("@Environment(\\.horizontalSizeClass)")
        }.map(\.lastPathComponent)
        #expect(readers == ["ContentView.swift"])
    }

    @Test func macAndVisionAlwaysSplitAsToday() {
        for sizeClass: UserInterfaceSizeClass? in [.compact, .regular, nil] {
            #expect(Self.layout(0, 0, sizeClass, .mac) == .split)
            #expect(Self.layout(0, 0, sizeClass, .vision) == .split)
        }
    }

    /// 2026-12-27: a fixed 720 pt made the chat as wide with the list hidden as with it shown.
    @Test func theChatFollowsTheSpace() {
        for (column, content): (CGFloat, CGFloat) in [(575, 527), (720, 672), (951, 903), (1000, 952), (1200, 1020), (1376, 1100)] {
            #expect(abs(ChatColumn.content(column) - content) < 0.01, "\(column): \(ChatColumn.content(column))")
            #expect(ChatColumn.outer(column) <= column)
        }
        var last: CGFloat = 0
        for column in stride(from: CGFloat(320), through: 2000, by: 1) {
            let now = ChatColumn.content(column)
            #expect(now >= last, "\(column): a wider column made the text narrower")
            last = now
        }
        // The Duo open: hiding the list widens both by the list's whole 375.
        let shown = ChatColumn.content(951 - WindowLayout.sidebarWidth(window: 951)), hidden = ChatColumn.content(951)
        #expect(hidden - shown == 375)
        #expect(ChatColumn.content(1376) > ChatColumn.content(1376 - 375))
        #expect(WindowLayout.stack.chatWidth(column: 402) == nil, "the phone's transcript is untouched")
        #expect(WindowLayout.split.chatWidth(column: 951) == .infinity && WindowLayout.split.chatWidth(column: 1376) == 1148)
        #expect(WindowLayout.sidebarWidth(window: 899) == 320, "android UnfoldedGeometry.LIST below 900")
    }

    /// The leading ≡ and the list's X exist because the list is a sheet; split has the system sidebar button.
    @Test func onlyStackHasTheChatsButtonAndTheListsClose() {
        #expect(WindowLayout.stack.showsChatsButton && WindowLayout.stack.chatsListShowsClose)
        #expect(!WindowLayout.split.showsChatsButton && !WindowLayout.split.chatsListShowsClose)
        #expect(WindowLayout.split.newChatGlyph == "square.and.pencil", "A2 6: compose replaces +")
        #expect(WindowLayout.stack.newChatGlyph == "plus", "the phone keeps its +")
    }

    @Test func showChatsUnfoldsTheSidebarInSplitAndOpensTheSheetInStack() {
        #expect(WindowLayout.split.chatsReveal == .sidebar)
        #expect(WindowLayout.stack.chatsReveal == .sheet)
    }

    @Test func trustIsAPageSheetOnlyInSplit() {
        #expect(WindowLayout.split.trustSheetIsPage)
        #expect(!WindowLayout.stack.trustSheetIsPage)
    }

    // MARK: the selection follows the open chat

    /// A2 1-send: the new chat joins the list highlighted as open; 2-switch: the highlight follows.
    @Test func splitHighlightsTheOpenChat() {
        let old = UUID(), new = UUID()
        #expect(SidebarSelection.after(openChanged: new, selected: old, layout: .split) == new, "a send's new chat")
        #expect(SidebarSelection.after(openChanged: new, selected: nil, layout: .split) == new, "first chat of a launch")
        #expect(SidebarSelection.after(openChanged: nil as UUID?, selected: old, layout: .split) == nil,
                "compose or a delete clears the highlight")
    }

    @Test func thePhonesSheetKeepsItsOwnSelection() {
        let tapped = UUID(), open = UUID()
        #expect(SidebarSelection.after(openChanged: open, selected: tapped, layout: .stack) == tapped)
        #expect(SidebarSelection.after(openChanged: open, selected: nil, layout: .stack) == nil)
    }

    /// Following the open chat writes the selection; that write must not open it again (haptic, deep link).
    @Test func followingTheOpenChatDoesNotReopenIt() {
        let a = UUID(), b = UUID()
        #expect(!SidebarSelection.opens(selected: a, open: a, layout: .split))
        #expect(!SidebarSelection.opens(selected: nil as UUID?, open: nil, layout: .split))
        #expect(SidebarSelection.opens(selected: b, open: a, layout: .split), "a tap on another row opens it")
        #expect(SidebarSelection.opens(selected: a, open: nil, layout: .split), "a tap with no chat open opens it")
    }

    /// The phone's sheet: a tap on the open chat's own row still closes the sheet, as today.
    @Test func thePhonesSheetOpensEveryTap() {
        let a = UUID(), b = UUID()
        #expect(SidebarSelection.opens(selected: a, open: a, layout: .stack))
        #expect(SidebarSelection.opens(selected: b, open: a, layout: .stack))
    }

    // MARK: the sidebar across a turn ( 3e; on a simulator: TurnTwiceUITests)

    /// The split view folds the list itself on the way to portrait: that is not the person's choice, and the next
    /// landscape brings the list back. A list the person folded stays folded.
    @Test func aTurnToPortraitDoesNotFoldTheSidebar() {
        for chosen in [NavigationSplitViewVisibility.all, .detailOnly] {
            var columns = SidebarColumns(.all)
            columns.choose(chosen)
            columns.shown = .detailOnly   // the split view's own write
            columns.layoutChanged(to: .stack)
            #expect(columns.shown == .detailOnly && columns.chosen == chosen, "portrait touches nothing")
            columns.layoutChanged(to: .split)
            #expect(columns.shown == chosen)
        }
    }

    // MARK: where's surface — V2 replaced A2's popover with a trailing inspector (ChatSurfacesTests)

    @Test func whereIsAnInspectorAtRegularWidthAndASheetOnThePhone() {
        #expect(WindowLayout.split.wherePresentation == .inspector)
        #expect(WindowLayout.stack.wherePresentation == .sheet)
    }
}
