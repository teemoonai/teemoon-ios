//
//  ChatSurfacesTests.swift
//  teemoonTests
//
//   V2, regular width only (the Duo unfolded, iPad-width windows); compact keeps today's sheets.
//  Measured against Apple's own apps at 1376 pt (the maintainer's brief, 2026-12-19): Messages' chat info is a ~390 pt
//  trailing inspector that narrows the conversation in place with no dim and stays open through +, the keyboard and
//  rotation; Settings are two columns; Photos opens as a card anchored above +; the composer field is ~85 % of its
//  column. teemoon before V2: a 304.5 pt field in a fixed 720 pt column, where as a 400 pt popover, settings as a
//  centred ~590 x 670 card over a dim, attach as a centred card that swipe and Done did not close.
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import teemoon

@Suite("Chat surfaces — V2")
struct ChatSurfacesTests {

    // MARK: which surface each picker takes

    @Test func whereIsATrailingInspectorAtRegularWidthAndTheSheetWhenCompact() {
        #expect(WindowLayout.split.wherePresentation == .inspector)
        #expect(WindowLayout.stack.wherePresentation == .sheet, "the phone and the Duo folded keep today's sheet")
    }

    @Test func modelInfoAndAttachHangOffTheirControlsAtRegularWidth() {
        #expect(WindowLayout.split.modelDetailPresentation == .popover)
        #expect(WindowLayout.split.attachPresentation == .popover)
        #expect(WindowLayout.stack.modelDetailPresentation == .sheet)
        #expect(WindowLayout.stack.attachPresentation == .sheet)
    }

    @Test func settingsTakeTheWindowAsTwoColumnsAtRegularWidth() {
        #expect(WindowLayout.split.settingsPresentation == .columns)
        #expect(WindowLayout.stack.settingsPresentation == .sheet)
        #expect(!SettingsPresentation.columns.pushesPages, "the page sits beside the list: no back chevron")
        #expect(SettingsPresentation.sheet.pushesPages)
    }

    /// : the merge made the sheet's rows `NavigationLink(value)`. places & keys → the provider list
    /// push view-destination links on top of that value entry, and the picker's preset row (a
    /// `navigationDestination(isPresented:)`) then popped the whole sheet back to the settings root instead of
    /// opening the key form. Proof on device: UseCaseJourneysTests/testPlacesAndKeysAddsACloudKeyToItsList.
    @Test func theSheetPushesCategoriesWithDestinationLinksAndColumnsSelectByValue() {
        #expect(SettingsPresentation.sheet.rowLink == .destination,
                "a value link in the sheet's stack pops the provider list's key form to the root")
        #expect(SettingsPresentation.columns.rowLink == .value, "List(selection:) only selects value links")
        #expect(WindowLayout.stack.settingsPresentation.rowLink == .destination)
    }

    /// One flag per picker; the layout only decides how it is drawn. A fold to compact moves an open where from the
    /// inspector to the sheet instead of closing it, and an unfold moves it back.
    @Test func anOpenPickerMovesSurfaceOnASizeClassChangeAndStaysOpen() {
        let open = true
        #expect(SurfaceRoute.shows(open, route: WindowLayout.split.wherePresentation, as: .inspector))
        #expect(!SurfaceRoute.shows(open, route: WindowLayout.split.wherePresentation, as: .sheet))
        #expect(SurfaceRoute.shows(open, route: WindowLayout.stack.wherePresentation, as: .sheet), "folded: the sheet")
        #expect(!SurfaceRoute.shows(open, route: WindowLayout.stack.wherePresentation, as: .inspector))
        #expect(!SurfaceRoute.shows(false, route: WindowLayout.split.wherePresentation, as: .inspector))
        for route in [SettingsPresentation.sheet, .columns] {
            #expect(SurfaceRoute.shows(open, route: route, as: route))
        }
    }

    /// The inspector closes with a circled X, as Messages' info; the phone's sheet keeps its plain X.
    @Test func theInspectorClosesWithACircledX() {
        #expect(WherePresentation.inspector.closeGlyph == "xmark.circle.fill")
        #expect(WherePresentation.sheet.closeGlyph == "xmark")
    }

    /// The inspector's close is a header in its own content, never a toolbar item (a toolbar close in the chat's
    /// NavigationStack showed nowhere in split and reached the phone's bar). Both headers carry the title the phone's
    /// sheet has in its bar. DuoInspectorCloseUITests taps it at regular width.
    @Test func theInspectorsCloseIsAHeaderInItsContentNotAToolbarItem() {
        #expect(!WherePresentation.inspector.closeInToolbar)
        #expect(WherePresentation.sheet.closeInToolbar, "the phone's sheet keeps its toolbar X")
        #expect(InspectorPane.closeGlyph == "xmark.circle.fill")
        #expect(InspectorPane.closeLabel == "close")
        #expect(InspectorPane.whereList.headerTitle == "where")
        #expect(InspectorPane.trust.headerTitle == "who can read this?")
    }

    /// : the inspector's content sits inside the chat's NavigationStack, so its toolbar reaches the chat's bar even
    /// while the inspector is down. Built at compact width, where's circled X (`.barLeading`) sat in the phone's
    /// leading pill beside the chats button on the empty chat (iPhone 16 Pro, iOS 27.3). Compact builds no content.
    @Test func compactBuildsNoInspectorContentSoItsCloseNeverReachesThePhoneBar() {
        for whereOpen in [false, true] {
            for trustOpen in [false, true] {
                #expect(InspectorPane.content(layout: .stack, whereOpen: whereOpen, trustOpen: trustOpen) == nil,
                        "compact, where \(whereOpen), trust \(trustOpen)")
            }
        }
        #expect(InspectorPane.content(layout: .split, whereOpen: false, trustOpen: false) == .whereList,
                "regular width keeps where built under a closed inspector, as before")
        #expect(InspectorPane.content(layout: .split, whereOpen: true, trustOpen: false) == .whereList)
        #expect(InspectorPane.content(layout: .split, whereOpen: false, trustOpen: true) == .trust)
        #expect(InspectorPane.content(layout: .split, whereOpen: true, trustOpen: true) == .trust)
    }

    // MARK: the inspector's room

    @Test func theInspectorIsMessagesWidthAndKeepsTheChatAt400() {
        #expect(WhereInspector.width == 390)
        #expect(WhereInspector.minChat == 400)
    }

    /// Opening: the sidebar folds when the chat beside the inspector would fall under 400 pt (Messages does the same).
    @Test func openingFoldsTheSidebarOnlyWhenTheChatWouldFallUnder400() {
        // iPad 13" landscape, sidebar 375: chat 1001, 611 beside the inspector.
        #expect(!WhereInspector.foldsSidebar(window: 1376, sidebarShown: true))
        // iPad 13" portrait, sidebar 375: chat 657, 267 beside it.
        #expect(WhereInspector.foldsSidebar(window: 1032, sidebarShown: true))
        // The Duo unfolded (951), sidebar 375: chat 576, 186 beside it.
        #expect(WhereInspector.foldsSidebar(window: 951, sidebarShown: true))
        #expect(!WhereInspector.foldsSidebar(window: 1165, sidebarShown: true), "exactly 400")
        #expect(!WhereInspector.foldsSidebar(window: 951, sidebarShown: false), "nothing to fold")
        #expect(!WhereInspector.foldsSidebar(window: 0, sidebarShown: true),
                "a window not yet measured is not a narrow one")
    }

    private func room(_ window: CGFloat, _ column: CGFloat, sidebar: Bool, open: Bool = true,
                      insets: CGFloat = 0, asks: Int = 0) -> WhereInspector.Room {
        WhereInspector.Room(open: open, window: window, content: window - insets, column: column, sidebarShown: sidebar,
                            listAsks: asks)
    }

    /// 2026-12-27, the Duo's inner size: a picker opened folded, then unfolded, lay over the chat and dimmed it. The old
    /// rule took the 576 pt column as one the inspector had already narrowed, so it kept the sidebar. Now the sidebar
    /// goes first, and the inspector waits until the chat has its room. The column is measured inside the safe areas:
    /// against the whole window, large insets left the tap waiting for good.
    @Test(arguments: [CGFloat(951), 1032], [CGFloat(0), 84, 94, 124])
    func theSidebarFoldsBeforeTheInspectorShows(window: CGFloat, insets: CGFloat) {
        #expect(WhereInspector.route(layout: .split, phone: true, content: window - insets) == .inspector)
        let start = room(window, 0, sidebar: true, insets: insets)
        let beside = room(window, window - insets - 375, sidebar: true, insets: insets)
        #expect(WhereInspector.step(from: start, to: start, presented: false) == .wait, "not measured yet")
        #expect(WhereInspector.step(from: start, to: beside, presented: false) == .foldSidebar)
        let going = room(window, window - insets - 375, sidebar: false, insets: insets)
        #expect(WhereInspector.step(from: beside, to: going, presented: false) == .wait, "the sidebar is still there")
        let alone = room(window, window - insets, sidebar: false, insets: insets)
        #expect(WhereInspector.step(from: going, to: alone, presented: false) == .present)
        #expect(alone.column - WhereInspector.width >= WhereInspector.minChat)
        let narrowed = room(window, alone.column - 390, sidebar: false, insets: insets)
        #expect(WhereInspector.step(from: alone, to: narrowed, presented: true) == .present, "it stays up beside the chat")
    }

    /// A phone whose chat would be under 400 beside the inspector even with the list hidden keeps the sheet.
    @Test func aPhoneTooNarrowForTheInspectorKeepsTheSheet() {
        #expect(WhereInspector.route(layout: .split, phone: true, content: 669) == .sheet, "the Duo open, turned upright")
        #expect(WhereInspector.route(layout: .split, phone: true, content: 0) == .inspector, "not measured")
        #expect(WhereInspector.route(layout: .split, phone: false, content: 744) == .inspector, "an iPad as before")
        #expect(WhereInspector.route(layout: .stack, phone: true, content: 402) == .sheet)
        #expect(WhereInspector.patience < 1, "a tap ends with the picker up within a moment")
    }

    @Test func aWideWindowPresentsBesideTheSidebarAndAClosedPaneShowsNothing() {
        let wide = room(1376, 1001, sidebar: true)
        #expect(WhereInspector.step(from: wide, to: wide, presented: false) == .present)
        let closed = room(951, 576, sidebar: true, open: false)
        #expect(WhereInspector.step(from: closed, to: closed, presented: true) == .down)
    }

    /// A turn that narrows the window folds the sidebar; the person bringing the list back closes the inspector.
    @Test func aRotationFoldsTheSidebarAndTheListAskedForWins() {
        #expect(WhereInspector.step(from: room(1376, 611, sidebar: true), to: room(1032, 657, sidebar: true),
                                    presented: true) == .foldSidebar)
        let asked = room(951, 561, sidebar: true, asks: 1)
        #expect(WhereInspector.step(from: room(951, 561, sidebar: false), to: asked, presented: true) == .yieldToSidebar)
        #expect(WhereInspector.step(from: room(951, 561, sidebar: false), to: asked, presented: true, pageUp: true)
                == .foldSidebar, "a form or found keys stay open")
    }

    /// 2026-12-27, a 13-inch iPad turned from 1376 to 1032 with the picker open: the picker went and the list stayed. The
    /// split view brings the list back by itself during the turn, and that was read as the person asking for it.
    @Test func aTurnWithThePickerOpenFoldsTheListAndKeepsThePicker() {
        let turn: [(WhereInspector.Room, WhereInspector.Step)] = [
            (room(1376, 611, sidebar: true), .present),
            (room(1032, 267, sidebar: true), .foldSidebar),
            (room(1032, 642, sidebar: false), .present),
            (room(1032, 657, sidebar: true), .foldSidebar),   // the split view's own doing
            (room(1032, 642, sidebar: false), .present),
        ]
        var last = turn[0].0
        for (now, step) in turn {
            #expect(WhereInspector.step(from: last, to: now, presented: true) == step, "\(now)")
            last = now
        }
        // Taken down by the system on the way, it waits for the list to go and comes back.
        #expect(WhereInspector.step(from: turn[0].0, to: room(1032, 657, sidebar: true), presented: false) == .foldSidebar)
        #expect(WhereInspector.step(from: last, to: room(1032, 1032, sidebar: false), presented: false) == .present)
    }

    @Test func onlyThePersonsDismissalClosesThePicker() {
        func byPerson(scene: CGFloat = 1032, window: CGFloat = 1032, list: Bool = false, since: TimeInterval = 60) -> Bool {
            WhereInspector.downByPerson(scene: scene, window: window, listInTheWay: list, sinceWindowChanged: since)
        }
        #expect(byPerson() && byPerson(scene: 0))
        #expect(!byPerson(list: true), "no room yet: the system's")
        #expect(!byPerson(since: 0.3), "the window just changed")
        #expect(!byPerson(window: 1376), "the scene has turned, the layout has not heard yet")
    }

    /// The sidebar comes back on close only if the inspector folded it; a sidebar the user hid stays hidden.
    @Test func closingRestoresOnlyASidebarTheInspectorFolded() {
        #expect(WhereInspector.restoresSidebar(foldedByInspector: true))
        #expect(!WhereInspector.restoresSidebar(foldedByInspector: false))
    }

    /// ~400 ms, decelerating, no overshoot: Material's decelerate curve, the control points inside the unit square.
    @Test func theSlideIsFourHundredMillisecondsDeceleratingWithNoOvershoot() {
        let c = WhereInspector.slideCurve
        #expect(WhereInspector.slideDuration == 0.4)
        #expect(c.x1 == 0 && c.y1 == 0, "starts at full speed")
        #expect((0...1).contains(c.x2) && (0...1).contains(c.y2) && c.y2 == 1, "no overshoot: y never passes 1")
    }

    // MARK: the composer's row

    /// The card above + closes on a swipe down, as the sheet does; a sideways drag is not a swipe to close.
    @MainActor @Test func theAttachCardSitsAbovePlusAndASwipeDownClosesIt() {
        #if os(iOS)
        #expect(AttachSheet.swipeCloses(translation: CGSize(width: 0, height: 60)))
        #expect(!AttachSheet.swipeCloses(translation: CGSize(width: 0, height: 20)), "a nudge")
        #expect(!AttachSheet.swipeCloses(translation: CGSize(width: 120, height: 50)), "sideways")
        #expect(!AttachSheet.swipeCloses(translation: CGSize(width: 0, height: -80)), "up")
        #endif
    }

    /// Where's flag lives on the window's view model with the draft, so the fold or unfold that rebuilds the chat
    /// keeps both.
    @MainActor @Test func whereAndTheDraftLiveOnTheWindowsViewModel() {
        let model = ChatViewModel()
        #expect(!model.whereOpen && !model.whereFoldedSidebar)
        model.prompt = "half a question"
        model.whereOpen = true
        #expect(model.whereOpen && model.prompt == "half a question")
    }

    // MARK: settings pages

    @Test func settingsOpenOnTheDeepLinkedPageOrTheFirstAtRegularWidth() {
        #expect(SettingsPage.initial(openToSearch: true, openToProviders: false) == .search)
        #expect(SettingsPage.initial(openToSearch: false, openToProviders: true) == .places)
        #expect(SettingsPage.initial(openToSearch: false, openToProviders: false) == .appearance,
                "two columns never open on an empty page")
    }
}
