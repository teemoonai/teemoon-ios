//
//  ThemeRowPickerTests.swift
//  teemoonTests
//
//  The theme row (the maintainer 2026-12-03, "row", via pm) as data and pure motion, against the picked mock
//  (pm/evidence/1.2.0-ui/row-picker/row-picker-v3.html): seven equal slots across the composer, the finger's nearest
//  slot, the open's wave out from the current theme (20 ms since 2026-12-06; the mock's 45 ms came ~1.3 s late) and the close's out from the pick (35 ms), the neighbours'
//  lean, the label kept inside the screen, the release's rule (back on the start changes nothing), Reduce Motion's fades
//  and one haptic per slot change. The screen is ThemeRowChatTests's.
//

import CoreGraphics
import Foundation
import Testing
@testable import teemoon

@MainActor
struct ThemeRowPickerTests {
    /// A 402 pt screen: the panel is 16 in from each side.
    private let layout = ThemeRowLayout(width: 370, panelMinX: 16, screenWidth: 402,
                                        characters: Themes.shown.compactMap(\.jumpCharacter),
                                        homeSizes: Themes.shown.compactMap { $0.jumpCharacter?.peek })

    private func opened(start: Int, reduceMotion: Bool = false, fingerX: CGFloat? = nil) -> ThemeRowPicker {
        var p = ThemeRowPicker(start: start, layout: layout, reduceMotion: reduceMotion)
        if let fingerX { _ = p.move(toX: fingerX, at: 0.1) }
        p.opened(at: p.opensAt)
        return p
    }

    @Test func sevenEqualSlotsAcrossTheComposer() {
        #expect(layout.count == 7 && Themes.shown.count == 7)
        let xs = (0..<7).map(layout.x)
        #expect(abs(xs[0] - 370.0 / 14) < 1e-9 && abs(xs[6] - (370 - 370.0 / 14)) < 1e-9)
        for i in 1..<7 { #expect(abs(xs[i] - xs[i - 1] - 370.0 / 7) < 1e-9, "slot \(i)") }
        #expect(layout.size == 44, "the mock's 44 pt characters")
        // a slot narrower than 44 shrinks them to fit
        var narrow = layout; narrow.width = 280
        #expect(narrow.size == 40)
    }

    @Test func theNearestSlotFollowsTheFinger() {
        for i in 0..<7 {
            #expect(layout.nearest(layout.x(i)) == i)
            #expect(layout.nearest(layout.x(i) - layout.step * 0.49) == i && layout.nearest(layout.x(i) + layout.step * 0.49) == i)
        }
        #expect(layout.nearest(-60) == 0 && layout.nearest(0) == 0)
        #expect(layout.nearest(370) == 6 && layout.nearest(500) == 6)
    }

    /// Each sits at its own seat depth: the row's 44 pt drawing hides what the character hides at home.
    @Test func eachRestsAtItsSeatDepth() {
        for (i, m) in layout.characters.enumerated() {
            #expect(layout.rest(i) == JumpCharacterGeometry.sink(44, m))
            #expect(layout.rest(i) > 0, "\(m.asset) peeks")
        }
        let moon = layout.rest(0), mochi = layout.rest(1)
        #expect(moon > mochi, "the moon hides 45%, the animals 22%")
    }

    @Test func theOpenWavesOutFromTheCurrentTheme() {
        let open = (0..<7).map { ThemeRowMotion.openDelay($0, from: 2) }
        #expect(zip(open, [0.04, 0.02, 0, 0.02, 0.04, 0.06, 0.08]).allSatisfy { abs($0 - $1) < 1e-9 }, "\(open)")
        let p = ThemeRowPicker(start: 2, layout: layout, reduceMotion: false)
        // the current crouches at home first (60 ms), then each rises after its stagger
        #expect(p.pose(2, at: 0.03).scaleY < 1 && p.pose(2, at: 0.03).x == layout.homeX(2))
        for i in 0..<7 where i != 2 {
            let rise = ThemeRowMotion.crouch + ThemeRowMotion.openDelay(i, from: 2)
            #expect(p.pose(i, at: 0.03).opacity == 0, "\(i) shows before the crouch ends")
            #expect(p.pose(i, at: rise - 0.001).foot == layout.hidden, "\(i) rose early")
            #expect(p.pose(i, at: rise + 0.05).foot < layout.hidden, "\(i) did not rise")
            #expect(abs(p.pose(i, at: rise + ThemeRowMotion.rise).foot - layout.rest(i)) < 1e-6, "\(i) not seated")
        }
        #expect(abs(p.pose(2, at: ThemeRowMotion.crouch + ThemeRowMotion.toSlot).x - layout.x(2)) < 1e-6, "the current reaches its slot")
        #expect(abs(p.opensAt - (0.06 + 0.3 + 0.12)) < 1e-9)
    }

    @Test func theCloseWavesOutFromThePick() {
        let close = (0..<7).map { ThemeRowMotion.closeDelay($0, from: 5) }
        #expect(zip(close, [0.175, 0.14, 0.105, 0.07, 0.035, 0, 0.035]).allSatisfy { abs($0 - $1) < 1e-9 }, "\(close)")
        var p = opened(start: 0, fingerX: layout.x(6))
        _ = p.move(toX: layout.x(5), at: 2)
        let r1 = p.release(at: 3)
        #expect(r1 == 5)
        for i in 0..<7 where i != 5 {
            let leave = 3 + ThemeRowMotion.closeDelay(i, from: 5) + ThemeRowMotion.duckDelay
            #expect(abs(p.pose(i, at: leave - 0.001).foot - layout.rest(i)) < 1e-6, "\(i) left early")
            #expect(p.pose(i, at: leave + 0.1).foot > layout.rest(i), "\(i) did not duck")
            #expect(p.pose(i, at: leave + ThemeRowMotion.duck + 0.01).opacity == 0, "\(i) still shows")
        }
        // the pick hops twice in place, then home
        let pick = (0..<160).map { p.pose(5, at: 3 + Double($0) / 100) }
        #expect(pick.map(\.foot).min()! <= layout.rest(5) - 26 + 0.5)
        #expect(abs(pick.last!.x - layout.homeX(5)) < 1e-6 && abs(pick.last!.size - layout.homeSizes[5]) < 1e-6)
        #expect(!p.sparkles(at: 3 + 0.38 + 0.1).isEmpty)
        #expect(p.closesAt! > 3 + 1.13)
    }

    @Test func theNeighboursLeanIn() {
        #expect((0..<7).map { ThemeRowMotion.lean($0, hover: 3) } == [0, 4, 10, 0, -10, -4, 0])
        #expect(ThemeRowMotion.lean(1, hover: 0) == -10 && ThemeRowMotion.lean(0, hover: 1) == 10)
        var p = opened(start: 0, fingerX: layout.x(6))
        _ = p.move(toX: layout.x(3), at: 2)
        let after = 2 + ThemeRowMotion.lean + 0.01
        for i in [1, 2, 4, 5, 6] {
            #expect(abs(p.pose(i, at: after).rotation - ThemeRowMotion.lean(i, hover: 3)) < 1e-6, "\(i)")
        }
        // the hovered one hops 16 and grows to 1.3
        let top = p.pose(3, at: 2 + 0.5)
        #expect(top.scaleX == 1.3 && top.scaleY == 1.3)
        #expect(abs(top.foot - (layout.rest(3) - 16)) <= 3.01, "hopped 16 (and the bob's 3)")
    }

    @Test func theLabelStaysInsideTheScreen() {
        // slot 0's centre is 42 pt in, slot 6's 42 from the right: a label over 72 pt wide would cross the screen's edge
        for w: CGFloat in [100, 140] {
            #expect(abs(layout.panelMinX + layout.labelX(0, labelWidth: w) - 6) < 1e-9, "left end, \(w)")
            #expect(abs(layout.panelMinX + layout.labelX(6, labelWidth: w) + w - (402 - 6)) < 1e-9, "right end, \(w)")
        }
        #expect(abs(layout.labelX(3, labelWidth: 60) - (layout.x(3) - 30)) < 1e-9, "centred in the middle")
        #expect(abs(layout.labelX(0, labelWidth: 60) - (layout.x(0) - 30)) < 1e-9, "a short name at the end stays centred")
        #expect(abs(layout.labelBottom(3) - (layout.rest(3) - 16 - 44 * 1.3 - 14)) < 1e-9)
    }

    @Test func liftingOnTheStartKeepsTheTheme() {
        // no slide
        var still = opened(start: 3, fingerX: 300)
        let r2 = still.release(at: 2)
        #expect(r2 == nil)
        // a finger's jitter at open never leaves the start
        var jitter = opened(start: 3, fingerX: 300)
        let r3 = jitter.move(toX: 306, at: 1.5)
        #expect(!r3)
        let r4 = jitter.release(at: 2)
        #expect(jitter.hover == 3 && r4 == nil)
        // out and back
        var back = opened(start: 3, fingerX: layout.x(6))
        _ = back.move(toX: layout.x(1), at: 1.5)
        _ = back.move(toX: layout.x(3), at: 1.8)
        let r5 = back.release(at: 2)
        #expect(r5 == nil)
        // a release while it opens: nothing, and it closes once open
        var early = ThemeRowPicker(start: 3, layout: layout, reduceMotion: false)
        let r6 = early.release(at: 0.3)
        #expect(r6 == nil)
        early.opened(at: early.opensAt)
        #expect(early.phase == .closing(pick: 3))
    }

    /// pm 2026-12-06 (the maintainer: "i have to also shift up to see the selections bounce"), iMessage's tapback row: any height
    /// from the row down to the screen's bottom follows x; more than 60 pt above the row, or off the panel's sides, is away.
    @Test func awayIsFarAboveTheRowOrOffItsSides() {
        var l = layout; l.panelMinY = 700
        let rowTop = 700 - l.size
        #expect(!l.away(CGPoint(x: 200, y: 700 + 6)), "just under the panel's edge")
        #expect(!l.away(CGPoint(x: 200, y: 870)), "down at the screen's bottom")
        #expect(!l.away(CGPoint(x: 200, y: rowTop - 59)))
        #expect(l.away(CGPoint(x: 200, y: rowTop - 61)))
        #expect(l.away(CGPoint(x: 15, y: 700)) && l.away(CGPoint(x: 16 + 370 + 1, y: 700)), "off the panel's sides")
        #expect(!l.away(CGPoint(x: 16, y: 700)) && !l.away(CGPoint(x: 16 + 370, y: 700)))
    }

    @Test func awayShowsTheStartAndTheLiftKeepsTheTheme() {
        var p = opened(start: 0, fingerX: layout.x(6))
        let toFour = p.move(toX: layout.x(4), at: 1.5)
        #expect(toFour && p.hover == 4)
        let away = p.move(toX: layout.x(4), away: true, at: 1.6)
        #expect(away && p.hover == 0, "away: one change, back to the start")
        let stillAway = p.move(toX: layout.x(2), away: true, at: 1.7)
        #expect(!stillAway, "still away: no change")
        let r = p.release(at: 2)
        #expect(r == nil)
        // back from away, x leads again
        var q = opened(start: 0, fingerX: layout.x(6))
        _ = q.move(toX: layout.x(4), away: true, at: 1.5)
        let back = q.move(toX: layout.x(3), at: 1.6)
        #expect(back && q.hover == 3)
        let r2 = q.release(at: 2)
        #expect(r2 == 3)
    }

    @Test func liftingElsewhereCommits() {
        var p = opened(start: 0, fingerX: layout.x(6))
        let r7 = p.move(toX: layout.x(4), at: 1.5)
        #expect(r7)
        let r8 = p.release(at: 2)
        #expect(r8 == 4)
        #expect(p.phase == .closing(pick: 4))
        let r9 = p.release(at: 2.1)
        #expect(r9 == nil, "one release")
    }

    /// Through the model and the appearance page's setter: the slide previews, the release saves; back on the start, nothing.
    @Test func theModelPreviewsAndSavesThroughTheSwitcher() {
        let suite = "theme-row-picker"
        UserDefaults().removePersistentDomain(forName: suite)
        let s = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        let model = JumpCharacterModel()
        model.rowLayout = layout
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(model.openRow(current: .teemoon, character: layout.characters[0], atGlobalX: 16 + layout.homeX(0), reduceMotion: false, now: t0))
        model.rowOpened(now: t0.addingTimeInterval(1))
        let mochi = model.moveRow(to: CGPoint(x: 16 + layout.x(1), y: layout.panelMinY), now: t0.addingTimeInterval(1.2))
        #expect(mochi == .mochi)
        ThemeSwitcher(settings: s).preview(mochi)
        #expect(s.shownTheme == .mochi && s.appTheme == .teemoon)
        model.releaseRow(now: t0.addingTimeInterval(1.5), switcher: ThemeSwitcher(settings: s))
        #expect(s.appTheme == .mochi && s.themePreview == nil)
        model.rowClosed()
        #expect(model.row == nil && model.rowCharacter == nil)

        #expect(model.openRow(current: .mochi, character: layout.characters[1], atGlobalX: 16 + layout.homeX(1), reduceMotion: false, now: t0))
        model.rowOpened(now: t0.addingTimeInterval(1))
        let pond = model.moveRow(to: CGPoint(x: 16 + layout.x(3), y: layout.panelMinY), now: t0.addingTimeInterval(1.2))
        #expect(pond == .pond)
        ThemeSwitcher(settings: s).preview(pond)
        let back = model.moveRow(to: CGPoint(x: 16 + layout.x(1), y: layout.panelMinY), now: t0.addingTimeInterval(1.4))
        #expect(back == .mochi)
        ThemeSwitcher(settings: s).preview(back)
        model.releaseRow(now: t0.addingTimeInterval(1.6), switcher: ThemeSwitcher(settings: s))
        #expect(s.appTheme == .mochi && s.themePreview == nil, "back on the start: nothing saved")
    }

    /// Reduce Motion: the characters fade in and out; nothing hops, squashes, leans or bobs.
    @Test func reduceMotionFadesOnly() {
        var p = ThemeRowPicker(start: 1, layout: layout, reduceMotion: true)
        var samples: [(Int, RowPose)] = []
        for k in 0..<100 { let t = Double(k) / 100; for i in 0..<7 { samples.append((i, p.pose(i, at: t))) } }
        p.opened(at: p.opensAt)
        _ = p.move(toX: layout.x(6), at: 1)
        _ = p.move(toX: layout.x(4), at: 1.5)
        for k in 0..<100 { let t = 1 + Double(k) / 50; for i in 0..<7 { samples.append((i, p.pose(i, at: t))) } }
        let r10 = p.release(at: 3.1)
        #expect(r10 == 4)
        for k in 0..<100 { let t = 3.1 + Double(k) / 50; for i in 0..<7 where i != 4 { samples.append((i, p.pose(i, at: t))) } }
        for (i, s) in samples {
            #expect(s.scaleX == 1 && s.scaleY == 1 && s.rotation == 0, "\(i) moved: \(s)")
            #expect(s.foot == layout.rest(i) && s.x == layout.x(i), "\(i) hopped: \(s)")
        }
        let fades = samples.map(\.1.opacity)
        #expect(fades.contains { $0 > 0 && $0 < 1 }, "no fade")
        #expect(p.pose(0, at: 3.1 + ThemeRowMotion.fadeOut).opacity == 0)
        // the pick is home at once
        #expect(p.pose(4, at: 3.1).x == layout.homeX(4))
        #expect(p.sparkles(at: 3.5).isEmpty)
        #expect(p.label(at: 1.6)?.scale == 1)
    }

    @Test func theHapticFiresOncePerSlotChange() {
        var p = opened(start: 0, fingerX: layout.x(6) + 10)
        var fired = 0
        // a slow slide from slot 6 to slot 3's centre, a point at a time
        var x = layout.x(6) + 10, t = 1.2
        while x > layout.x(3) { if p.move(toX: x, at: t) { fired += 1 }; x -= 1; t += 0.01 }
        // standing still in slot 3
        for _ in 0..<20 { if p.move(toX: layout.x(3) + 3, at: t) { fired += 1 } }
        #expect(p.hover == 3)
        #expect(fired == 4 && p.slotChanges == 4, "6 (left the start's place), 5, 4, 3: \(fired)")
    }

    @Test func theHoldIs200ms() {
        #expect(JumpPress.hold == 0.2 && ThemeRowMotion.hold == 0.2, "variant: the maintainer felt 0.26 s as long (2026-12-07)")
    }

    @Test func theCurvesOvershootAsTheMocksDo() {
        let rise = (0...100).map { ThemeRowMotion.riseCurve(Double($0) / 100) }
        #expect(rise.max()! > 1.1, "the pop overshoots its seat")
        #expect(abs(CubicCurve.easeInOut(0.5) - 0.5) < 1e-6 && abs(CubicCurve.linear(0.3) - 0.3) < 1e-6)
    }
}
