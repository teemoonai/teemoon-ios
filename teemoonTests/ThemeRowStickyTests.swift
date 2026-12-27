//
//  ThemeRowStickyTests.swift
//  teemoonTests
//
//  , variant A (2026-12-12), narrowed by the review's call of 2026-12-20 (matching Android): a finger's tap on the
//  character always jumps (JumpCharacterLogicTests, JumpTouchTests) and a hold opens the long press's row. The sticky
//  row is VoiceOver's: at the end of the chat its activation opens the row and it stays up. It closes on a pick
//  (applied), a second activation, or a touch anywhere outside the row, which is swallowed (only closes). Scrolled up
//  the activation jumps. Reduce Motion: no hop, still sticky.
//

import CoreGraphics
import Foundation
import Testing
@testable import teemoon

@MainActor
struct ThemeRowStickyTests {
    /// A 402 pt screen: the panel 16 in from each side, its top edge at 700.
    private let layout = ThemeRowLayout(width: 370, panelMinX: 16, screenWidth: 402,
                                        characters: Themes.shown.compactMap(\.jumpCharacter),
                                        homeSizes: Themes.shown.compactMap { $0.jumpCharacter?.peek }, panelMinY: 700)
    private let t0 = Date(timeIntervalSince1970: 1000)

    private func settings(_ suite: String = "theme-row-sticky", theme: ThemeID = .teemoon) -> AppSettings {
        UserDefaults().removePersistentDomain(forName: suite)
        let s = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        s.appTheme = theme
        return s
    }

    private func index(_ id: ThemeID) -> Int { Themes.shown.firstIndex { $0.id == id }! }

    /// A model at the end of the chat (no jump) with a row layout, and the jumps it took.
    private func model(jumpAvailable: Bool = false) -> (JumpCharacterModel, () -> Int) {
        let m = JumpCharacterModel()
        m.rowLayout = layout
        m.jumpAvailable = jumpAvailable
        var jumps = 0
        m.performJump = { jumps += 1 }
        return (m, { jumps })
    }

    /// VoiceOver's activation at the end, and the wave settled.
    private func activateOpen(_ m: JumpCharacterModel, _ s: AppSettings, reduceMotion: Bool = false) -> JumpCharacterTap {
        let i = index(s.appTheme)
        let r = m.activateForVoiceOver(current: s.appTheme, character: layout.characters[i], reduceMotion: reduceMotion,
                                       now: t0, switcher: ThemeSwitcher(settings: s))
        m.rowOpened(now: t0.addingTimeInterval(m.row?.opensAt ?? 0))
        return r
    }

    /// A point on screen over slot `i` of the row (just above the panel's edge).
    private func onSlot(_ i: Int) -> CGPoint { CGPoint(x: 16 + layout.x(i), y: 700 - layout.size / 2) }

    @Test func theVoiceOverActivationAtTheEndOpensTheRow() {
        let (m, jumps) = model()
        let s = settings()
        let r = activateOpen(m, s)
        #expect(r == .openedRow)
        #expect(m.row != nil && m.row?.start == index(.teemoon), "the long press's row, on the current theme")
        #expect(jumps() == 0, "at the end the activation does not scroll")
        #expect(!m.isReacting(at: t0.addingTimeInterval(0.1)), "the row's own crouch is the answer, not the reaction")
    }

    @Test func itStaysOpenAfterTheLiftAndTheCurrentThemeHopsWithItsName() throws {
        let (m, _) = model()
        let s = settings(theme: .pond)
        _ = activateOpen(m, s)
        let row = try #require(m.row)
        #expect(row.phase == .open && !row.released, "the lift is already over: the row stays")
        #expect(m.stickyRowOpen)
        let start = index(.pond), t = row.openedAt + ThemeRowMotion.hopUp
        #expect(row.hover == start)
        #expect(row.pose(start, at: t).foot < layout.rest(start) - 10, "the current theme hops as in the long press's row")
        #expect(row.label(at: t)?.index == start, "with its name")
        // much later, still open: nothing but a pick or a tap closes it
        #expect(m.row?.phase == .open && m.stickyRowOpen)
        #expect(s.appTheme == .pond && s.themePreview == nil)
    }

    @Test func aPickAppliesTheThemeAndCloses() {
        let (m, _) = model()
        let s = settings()
        _ = activateOpen(m, s)
        let r = m.stickyTouch(at: onSlot(index(.pond)), now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r == .picked(.pond))
        #expect(s.appTheme == .pond && s.themePreview == nil, "applied and saved")
        #expect(m.row?.phase == .closing(pick: index(.pond)), "the close plays from the pick, as the long press's")
        #expect(!m.stickyRowOpen, "the touches go back to the screen once it closes")
        m.rowClosed()
        #expect(m.row == nil && !m.stickyRowOpen)
    }

    @Test func aPickOnTheCurrentThemeClosesAndChangesNothing() {
        let (m, _) = model()
        let s = settings(theme: .mochi)
        _ = activateOpen(m, s)
        let r = m.stickyTouch(at: onSlot(index(.mochi)), now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r == .closed)
        #expect(s.appTheme == .mochi && s.themePreview == nil)
        #expect(m.row?.phase == .closing(pick: index(.mochi)))
    }

    @Test func aSecondActivationCloses() {
        let (m, jumps) = model()
        let s = settings()
        _ = activateOpen(m, s)
        let r = m.activateForVoiceOver(current: s.appTheme, character: layout.characters[index(.teemoon)], reduceMotion: false,
                                       now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r == .closedRow)
        #expect(m.row?.phase == .closing(pick: index(.teemoon)) && !m.stickyRowOpen)
        #expect(s.appTheme == .teemoon && s.themePreview == nil)
        #expect(jumps() == 0)
    }

    @Test func aTapOutsideClosesAndIsSwallowed() {
        let (m, jumps) = model()
        let s = settings()
        _ = activateOpen(m, s)
        // the transcript, high above the row
        let r = m.stickyTouch(at: CGPoint(x: 200, y: 300), now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r == .closed, "the touch is the row's: it closes it")
        #expect(m.row?.phase == .closing(pick: index(.teemoon)) && !m.stickyRowOpen)
        #expect(s.appTheme == .teemoon && s.themePreview == nil, "nothing applied")
        #expect(jumps() == 0)
    }

    /// The screen's touches are the row's exactly while VoiceOver's row is up: never under a long press (the finger is
    /// the row's there), never once it has started to close.
    @Test func onlyTheStickyRowTakesTheScreensTouches() {
        let (m, _) = model()
        let s = settings()
        #expect(!m.stickyRowOpen)
        let none = m.stickyTouch(at: CGPoint(x: 200, y: 300), now: t0, switcher: ThemeSwitcher(settings: s))
        #expect(none == .none, "no row: the touch is the screen's")
        _ = m.activateForVoiceOver(current: .teemoon, character: layout.characters[0], reduceMotion: false, now: t0,
                                   switcher: ThemeSwitcher(settings: s))
        #expect(m.stickyRowOpen, "up from the activation, before the wave has settled too")
        _ = m.stickyTouch(at: CGPoint(x: 200, y: 300), now: t0.addingTimeInterval(0.1), switcher: ThemeSwitcher(settings: s))
        let again = m.stickyTouch(at: onSlot(3), now: t0.addingTimeInterval(0.2), switcher: ThemeSwitcher(settings: s))
        #expect(again == .none && s.appTheme == .teemoon, "a closing row takes nothing more")
    }

    @Test func theLongPressIsUnchanged() {
        let (m, _) = model()
        let s = settings()
        #expect(m.openRow(current: .teemoon, character: layout.characters[0], atGlobalX: 16 + layout.homeX(0),
                          reduceMotion: false, now: t0))
        m.rowOpened(now: t0.addingTimeInterval(1))
        #expect(!m.stickyRowOpen, "a held row is the finger's, not sticky")
        let outside = m.stickyTouch(at: CGPoint(x: 200, y: 300), now: t0.addingTimeInterval(1.1), switcher: ThemeSwitcher(settings: s))
        #expect(outside == .none && m.row?.phase == .open)
        let mochi = m.moveRow(to: CGPoint(x: 16 + layout.x(1), y: 700), now: t0.addingTimeInterval(1.2))
        #expect(mochi == .mochi)
        ThemeSwitcher(settings: s).preview(mochi)
        m.releaseRow(now: t0.addingTimeInterval(1.5), switcher: ThemeSwitcher(settings: s))
        #expect(s.appTheme == .mochi && s.themePreview == nil, "press, slide, lift picks")
        #expect(m.row?.phase == .closing(pick: 1))
    }

    @Test func whileTheJumpIsAvailableTheActivationJumps() {
        let (m, jumps) = model(jumpAvailable: true)
        let s = settings()
        let r = m.activateForVoiceOver(current: .teemoon, character: layout.characters[0], reduceMotion: false, now: t0,
                                       switcher: ThemeSwitcher(settings: s))
        #expect(r == .jumped)
        #expect(jumps() == 1 && m.row == nil && !m.stickyRowOpen)
        #expect(m.isReacting(at: t0.addingTimeInterval(0.3)), "today's reaction")
        // back at the end, the next activation opens the row; a finger's tap there still jumps
        m.jumpAvailable = false
        let tap = m.tapCharacter(current: .teemoon, character: layout.characters[0], reduceMotion: false,
                                 now: t0.addingTimeInterval(1), switcher: ThemeSwitcher(settings: s))
        #expect(tap == .jumped && jumps() == 2 && m.row == nil)
        let r2 = m.activateForVoiceOver(current: .teemoon, character: layout.characters[0], reduceMotion: false,
                                        now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r2 == .openedRow && jumps() == 2)
    }

    @Test func reduceMotionDoesNotHopAndStaysOpen() throws {
        let (m, _) = model()
        let s = settings(theme: .pond)
        let r = activateOpen(m, s, reduceMotion: true)
        #expect(r == .openedRow)
        let row = try #require(m.row)
        let start = index(.pond)
        for k in 0..<60 {
            let p = row.pose(start, at: row.openedAt + Double(k) / 30)
            #expect(p.foot == layout.rest(start) && p.scaleX == 1 && p.scaleY == 1 && p.rotation == 0, "moved: \(p)")
        }
        #expect(row.label(at: row.openedAt + 0.5)?.index == start, "the name still shows")
        #expect(m.stickyRowOpen && row.phase == .open)
    }

    /// Which slot a touch on screen lands on: the row's band across the panel, from over a hopped character down to a
    /// little under the edge; anything else is outside.
    @Test func aTouchFindsItsSlot() {
        #expect(layout.slot(at: onSlot(0)) == 0 && layout.slot(at: onSlot(6)) == 6)
        #expect(layout.slot(at: CGPoint(x: 16 + layout.x(3), y: 700 - layout.size * ThemeRowMotion.hoverScale - ThemeRowMotion.hop + 1)) == 3,
                "the hopped character's top")
        #expect(layout.slot(at: CGPoint(x: 16 + layout.x(3), y: 700 + 4)) == 3, "a finger a little low")
        #expect(layout.slot(at: CGPoint(x: 200, y: 300)) == nil, "the transcript")
        #expect(layout.slot(at: CGPoint(x: 200, y: 760)) == nil, "the composer's field")
        #expect(layout.slot(at: CGPoint(x: 8, y: 690)) == nil && layout.slot(at: CGPoint(x: 395, y: 690)) == nil, "off the panel's sides")
    }

    // MARK: - VoiceOver

    @Test func voiceOverActivatesTheCharacterAtTheEndToo() {
        #expect(JumpCharacterAccess.activates(jumpAvailable: false), "at the end activation opens the row (activateForVoiceOver)")
        #expect(JumpCharacterAccess.activates(jumpAvailable: true))
    }

    /// Each theme in the open row is its own element, named by the theme's approved name; VoiceOver's activation picks it.
    @Test func voiceOverPicksAThemeByItsElement() {
        #expect(ThemeRowAccess.labels == Themes.shown.map(\.id.label))
        let (m, _) = model()
        let s = settings()
        _ = activateOpen(m, s)
        let r = m.pickInRow(index(.mochi), now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r == .picked(.mochi) && s.appTheme == .mochi)
        // escape: closes, nothing applied
        let (m2, _) = model()
        let s2 = settings("theme-row-sticky-2")
        _ = activateOpen(m2, s2)
        m2.closeStickyRow(now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s2))
        #expect(m2.row?.phase == .closing(pick: index(.teemoon)) && s2.appTheme == .teemoon)
    }
}
