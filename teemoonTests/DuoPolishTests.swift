//
//  DuoPolishTests.swift
//  teemoonTests
//
//   Duo polish (the maintainer's calls, 2026-12-18), against Apple Messages measured on the iPhone Duo simulator unfolded
//  (951 x 669 pt window): sidebar 375, one 58 pt top band with every item centred on y 48, a selection that reads at
//  4.5:1 in every theme (light: solid, white on the darkened accent; dark: an 18 % wash, ink and a leading bar), plain
//  section headers, settings as the chat bar's trailing item, and the slim composer at regular width.
//
//  The band's frames here are the layout's arithmetic; DuoBandAlignmentUITests reads the real ones on the Duo.
//  Reference: an earlier teemoon build put settings at x 888, y 130 to 166 (under the time), because the title pill took
//  390 of a 547 pt column and left the trailing item no room in the bar.
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import teemoon

@Suite("Duo polish")
struct DuoPolishTests {

    /// The Duo unfolded: 951 wide, the right 84 pt kept for the time and the window's own controls.
    static let window: CGFloat = 951
    static let rightReserve: CGFloat = 84
    static let line: CGFloat = 48

    // MARK: call 3 — sidebar width

    @Test func theSidebarIsMessagesWidthFrom900() {
        #expect(WindowLayout.sidebarWidth(window: 951) == 375, "the Duo unfolded")
        #expect(WindowLayout.sidebarWidth(window: 900) == 375)
        #expect(WindowLayout.sidebarWidth(window: 1366) == 375, "a full-screen iPad")
        #expect(WindowLayout.sidebarWidth(window: 899) == 320, "narrower windows keep today's width")
        #expect(WindowLayout.sidebarWidth(window: 0) == 320, "before the first measure")
    }

    // MARK: calls 2 and 6 — one band, settings trailing, compose when folded

    @Test func settingsIsTheChatBarsTrailingItemInBothLayouts() {
        for layout in [WindowLayout.stack, .split] {
            for shown in [true, false] {
                #expect(ChatBand(layout: layout, sidebarShown: shown).trailing == [.settings])
            }
        }
    }

    @Test func composeJoinsTheChatBarOnlyWhenTheSidebarFolds() {
        #expect(ChatBand(layout: .split, sidebarShown: true).leading == [], "the sidebar's bar holds compose")
        #expect(ChatBand(layout: .split, sidebarShown: false).leading == [.sidebar, .compose], "our own toggle, then compose")
        #expect(ChatBand(layout: .stack, sidebarShown: true).leading == [.chats], "the phone is unchanged")
        #expect(!ChatBand(layout: .stack, sidebarShown: true).showsCompose)
    }

    @Test func thePhoneKeepsItsOwnTitleRule() {
        #expect(ChatBand(layout: .stack, sidebarShown: true).titleSlot(column: 402) == nil)
    }

    @Test func splitsTitleLeavesBothSidesTheirRoom() {
        let shown = ChatBand(layout: .split, sidebarShown: true)
        let shownSlot: CGFloat = 492 - 2 * 72
        #expect(shown.titleSlot(column: 492) == shownSlot)
        let folded = ChatBand(layout: .split, sidebarShown: false)
        let foldedSlot: CGFloat = 867 - 2 * (16 + 44 + 8 + 44 + 12)
        #expect(folded.titleSlot(column: 867) == foldedSlot)
        #expect(shown.titleSlot(column: 100) == nil, "no room: fall back rather than draw a negative slot")
    }

    /// Why the cap exists: the reference's 390 pt title, centred in the sidebar-shown column, runs into settings.
    @Test func anUncappedTitleWouldCollideWithSettings() {
        let column = Self.window - WindowLayout.sidebarWidth(window: Self.window) - Self.rightReserve
        let titleMaxX = (column + 390) / 2
        let settingsMinX = column - ChatBand.edge - ChatBand.item
        #expect(titleMaxX > settingsMinX)
    }

    @Test(arguments: [true, false])
    func everyBandItemSitsOnOneLineWithoutOverlap(sidebarShown: Bool) {
        let band = ChatBand(layout: .split, sidebarShown: sidebarShown)
        let sidebar = sidebarShown ? WindowLayout.sidebarWidth(window: Self.window) : 0
        let column = Self.window - sidebar - Self.rightReserve
        let frames = band.frames(column: column, title: 390, line: Self.line)
        #expect(frames.contains { $0.name == "settings" })
        #expect((frames.contains { $0.name == "compose" }) == !sidebarShown)
        for item in frames {
            #expect(abs(item.frame.midY - Self.line) <= ChatBand.lineTolerance, "\(item.name) off the line")
            #expect(item.frame.minX >= 0 && item.frame.maxX <= column, "\(item.name) outside the column")
            #expect(item.frame.height <= ChatBand.height, "\(item.name) taller than the band")
        }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] {
                #expect(!a.frame.intersects(b.frame), "\(a.name) overlaps \(b.name)")
            }
        }
    }

    // MARK: call 4 — selection (themes addendum, the maintainer's call, 2026-12-18)

    /// Title and meta read at 4.5:1 on the selection, in every theme the app offers, light and dark.
    @Test(arguments: [false, true])
    func theSelectedRowReadsInEveryTheme(dark: Bool) {
        for theme in Themes.all {
            let tokens = theme.tokens(dark: dark)
            let look = SidebarSelectionLook.of(theme, dark: dark)
            let mode = dark ? "dark" : "light"
            let title = LiftRGB.contrast(look.title(tokens), look.fill)
            let meta = LiftRGB.contrast(look.meta(tokens), look.fill)
            #expect(title >= 4.5, "\(theme.id) \(mode): title \(title)")
            #expect(meta >= 4.5, "\(theme.id) \(mode): date and preview \(meta)")
        }
    }

    /// Light rows are solid: white on the accent, darkened only as far as 4.5:1. Dark rows are the 18 % wash under ink
    /// with a 3 pt accent bar (Android's stills, the maintainer's call, 2026-12-18).
    @Test(arguments: [false, true])
    func lightIsSolidDarkIsWashAndBar(dark: Bool) {
        for theme in Themes.all {
            let tokens = theme.tokens(dark: dark)
            let accent = tokens.accentFill.over(tokens.ground)
            let look = SidebarSelectionLook.of(theme, dark: dark)
            if dark {
                #expect(look == .tint(fill: tokens.accentFill.opacity(0.18).over(tokens.ground), bar: accent), "\(theme.id)")
                #expect(look.title(tokens) == tokens.ink && look.meta(tokens) == tokens.ink2)
            } else {
                guard case .solid(let fill) = look else { Issue.record("\(theme.id) light: not solid"); continue }
                #expect(look.bar == nil && look.title(tokens) == SidebarSelectionLook.white
                        && look.meta(tokens) == SidebarSelectionLook.white, "\(theme.id)")
                #expect(fill.luminance <= accent.luminance, "\(theme.id): never lighter than the accent")
            }
        }
    }

    /// Lightness only: the fill keeps the accent's OKLCH hue, and is no darker than white needs.
    @Test func theLightFillKeepsTheHueAndStopsAt4_5() {
        for theme in Themes.all {
            let tokens = theme.tokens(dark: false)
            let accent = tokens.accentFill.over(tokens.ground)
            let fill = SidebarSelectionLook.of(theme, dark: false).fill
            let dh = abs(Oklch.of(fill).h - Oklch.of(accent).h)
            #expect(min(dh, 360 - dh) <= 2, "\(theme.id): hue moved \(dh)°")
            let white = LiftRGB.contrast(SidebarSelectionLook.white, fill)
            #expect(white >= 4.5 && white < 4.7, "\(theme.id): white reads \(white), darker than it needs")
        }
    }

    /// The default's #FF7A1A gives white 2.6:1; light darkens it to about #C15800 (Android: #B65200), dark tints.
    @Test func theDefaultsOrange() {
        let light = SidebarSelectionLook.of(.default, dark: false)
        #expect(light == .solid(fill: LiftRGB(hex: 0xC15800)))
        let dark = SidebarSelectionLook.of(.default, dark: true)
        #expect(dark.bar == LiftRGB(hex: 0xFF7A1A))
        #expect(dark.title(ThemeTokens.default.tokens(dark: true)) == ThemeTokens.default.tokens(dark: true).ink)
        #expect(SidebarSelectionLook.barWidth == 3)
    }

    @Test func anAccentThatCarriesWhiteIsUsedAsIs() {
        var theme = ThemeTokens.default
        theme.light.accentFill = LiftRGB(hex: 0x0050C8)
        let look = SidebarSelectionLook.of(theme, dark: false)
        #expect(look == .solid(fill: LiftRGB(hex: 0x0050C8)))
        #expect(look.title(theme.light) == SidebarSelectionLook.white && look.bar == nil)
    }

    // MARK: new-chat button — the same in every theme

    @Test(arguments: [false, true])
    func theNewChatButtonCastsNoShadowInAnyTheme(dark: Bool) {
        #expect(SidebarNewChatLook.shadowOpacity == 0, "a shadow on a tinted light ground reads as a grey smudge")
        for theme in Themes.all {
            let t = theme.tokens(dark: dark)
            #expect(SidebarNewChatLook.fill(theme, dark: dark) == t.card)
            #expect(LiftRGB.contrast(SidebarNewChatLook.glyph(theme, dark: dark), t.card) >= 3, "\(theme.id) glyph")
        }
    }

    // MARK: call 7 — section headers

    /// Round 7: android and the house style say "earlier", not "Earlier".
    @Test func theSidebarsHeadersAreLowercase() {
        for bucket in DateBucket.allCases {
            #expect(ChatListHeaderCase.sidebar(bucket.rawValue) == bucket.rawValue)
        }
        #expect(ChatListHeaderCase.sidebar("Earlier this week") == "earlier this week")
    }

    /// Round 7: the question sat under the band at launch (UIKit counts the system bar into the inset, not our band).
    @Test func theTranscriptStartsBelowSplitsBand() {
        #expect(!WindowLayout.split.transcriptRunsUnderTopBar)
        #expect(WindowLayout.stack.transcriptRunsUnderTopBar, "the phone's transcript still runs under its bar")
    }

    // MARK: rounds 3 and 5 — against Android's (one band, 20 pt selection, search at the foot, one ground)

    /// The system bar stays 54 whatever its items (round 4 on the Mac): split draws its own, the phone keeps the system's.
    @Test func onlySplitDrawsItsOwnBand() {
        #expect(WindowLayout.split.drawsOwnBand && ChatBand.height == 58)
        #expect(!WindowLayout.stack.drawsOwnBand, "the phone's bar stays the system's")
    }

    @Test func theSidebarsBandIsToggleChatsThenCompose() {
        let plain = ChatBand.sidebar(filterShown: false)
        #expect(plain.leading == [.toggle, .title] && plain.trailing == [.compose])
        let filtered = ChatBand.sidebar(filterShown: true)
        #expect(filtered.leading == [.toggle, .title] && filtered.trailing == [.filter, .compose])
        #expect(SidebarToggle.label(shown: true) == "Hide Sidebar" && SidebarToggle.label(shown: false) == "Show Sidebar")
    }

    @Test func theSelectionIsInset20FromEachSidebarEdge() {
        #expect(SidebarSelectionLook.rowInset == 20, "android's 20, not the system's 16")
        #expect(WindowLayout.sidebarWidth(window: Self.window) - 2 * SidebarSelectionLook.rowInset == 335)
    }

    /// Our field at the foot clears 90 pt from the bottom of a 1376 pt window with a 20 pt home indicator.
    @Test func searchSitsAtTheSidebarsFootOnlyInSplit() {
        #expect(WindowLayout.split.sidebarSearchAtFoot)
        #expect(!WindowLayout.stack.sidebarSearchAtFoot, "the phone's sheet keeps the system search on top")
        let fieldTop = 1376 - 20 - SidebarSearchLook.below - SidebarSearchLook.height
        #expect(fieldTop > 1376 - 90)
        #expect(SidebarSelectionLook.listFoot > 0, "the list ends above the field")
    }

    /// Round 5: with the composer focused the foot field rode up to y 932; only its own typing lifts it.
    @Test func onlyTheSearchsOwnTypingLiftsTheFootField() {
        #expect(SidebarSearchKeyboard.ignoresKeyboard(searchFocused: false))
        #expect(!SidebarSearchKeyboard.ignoresKeyboard(searchFocused: true))
    }

    @Test(arguments: [false, true])
    func theSearchFieldShowsOnThePaneAndNoDividerSplitsThePanes(dark: Bool) {
        for chat in Themes.all {
            let theme = PaneTone.theme(chat, beside: .chat)
            let t = theme.tokens(dark: dark)
            #expect(SidebarPaneLook.divider(chat, dark: dark) == nil, "\(chat.id): the pane's own tone parts the panes (PaneToneTests)")
            let fill = SidebarSearchLook.fill(theme, dark: dark)
            #expect(fill != t.ground && fill != t.card, "\(theme.id): android's grey pill, not the ground or a white card")
            #expect(LiftRGB.contrast(t.ink, fill) >= 4.5, "\(theme.id): the query reads on the pill")
            #expect(!SidebarSearchLook.bordered)
            #expect(t.hairline != t.ground, "\(theme.id): the hairline vanishes into the ground")
        }
    }

    /// Round 4: the wide composer was 612 in light and 624 in dark, because dark's rows took the system's 16 and light's
    /// Lift's 22. Split takes ChatColumn's in both; the phone keeps its own.
    @Test func splitsSideMarginIsOneInLightAndDark() {
        let light = TranscriptRowPadding.insets(LiftStyle.current(.light), layout: .split).horizontal
        let dark = TranscriptRowPadding.insets(LiftStyle.current(.dark), layout: .split).horizontal
        #expect(light == ChatColumn.margin && dark == ChatColumn.margin)
        #expect(TranscriptRowPadding.insets(LiftStyle.current(.light)).horizontal == 22)
        #expect(TranscriptRowPadding.insets(LiftStyle.current(.dark)).horizontal == nil, "the phone's dark is the system's")
        #expect(TranscriptRowPadding.insets(LiftStyle.current(.dark), layout: .split).vertical == nil)
    }
}
