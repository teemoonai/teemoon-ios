//
//  RowTickTests.swift
//  teemoonTests
//
//  The maintainer 2026-12-07 (in review): "haptic each pass over a character, so many haptics as someone chooses on the row". He
//  felt nothing from `.sensoryFeedback(.selection)` on the device; it also ignored the app's haptics setting. One soft
//  tick per character the finger crosses, never a buzz, and nothing with the setting off.
//

import CoreGraphics
import Foundation
import Testing
@testable import teemoon

@MainActor
struct RowTickTests {
    private let layout = ThemeRowLayout(width: 370, panelMinX: 16, screenWidth: 402,
                                        characters: Themes.shown.compactMap(\.jumpCharacter),
                                        homeSizes: Themes.shown.compactMap { $0.jumpCharacter?.peek })

    /// An open row on theme 0 with the finger anchored on it; returns the model and the tick times (row seconds).
    private func open() -> (JumpCharacterModel, Date, () -> [TimeInterval]) {
        let m = JumpCharacterModel()
        m.rowLayout = layout
        let t0 = Date(timeIntervalSince1970: 1000)
        nonisolated(unsafe) var at: [TimeInterval] = []
        m.onTick = { at.append($0) }
        m.openRow(current: Themes.shown[0].id, character: layout.characters[0], atGlobalX: 16 + layout.homeX(0),
                  reduceMotion: false, now: t0)
        m.rowOpened(now: t0.addingTimeInterval(0.5))
        _ = m.moveRow(to: CGPoint(x: 16 + layout.x(0), y: layout.panelMinY), now: t0.addingTimeInterval(0.5))
        return (m, t0, { at })
    }

    /// The finger slid at `speed` pt/s from slot 0 to slot 6 in 120 Hz touch events, starting at row second `from`.
    private func slide(_ m: JumpCharacterModel, _ t0: Date, from: TimeInterval, to: Int = 6, speed: CGFloat) {
        let x0 = layout.x(0), x1 = layout.x(to)
        var t = from, x = x0
        while x < x1 {
            x = min(x1, x + speed / 120); t += 1.0 / 120
            _ = m.moveRow(to: CGPoint(x: 16 + x, y: layout.panelMinY), now: t0.addingTimeInterval(t))
        }
    }

    @Test func aSlowSlideTicksOncePerCharacter() {
        let (m, t0, ticks) = open()
        slide(m, t0, from: 0.6, speed: 300)
        #expect(ticks().count == 6, "six characters crossed, \(ticks().count) ticks")
    }

    /// A quick flick across the row (2000 pt/s, a slot every ~26 ms) still ticks for each character.
    @Test func aFastSlideTicksForEachCharacterCrossed() {
        let (m, t0, ticks) = open()
        slide(m, t0, from: 0.6, speed: 2000)
        #expect(ticks().count == 6, "six characters crossed, \(ticks().count) ticks")
    }

    /// Ticks never come closer than the engine can tell apart: a jump over three slots in one event is not a buzz.
    @Test func ticksNeverBuzz() {
        let (m, t0, ticks) = open()
        _ = m.moveRow(to: CGPoint(x: 16 + layout.x(3), y: layout.panelMinY), now: t0.addingTimeInterval(0.6))
        _ = m.moveRow(to: CGPoint(x: 16 + layout.x(3) + 1, y: layout.panelMinY), now: t0.addingTimeInterval(0.6 + 1.0 / 120))
        slide(m, t0, from: 0.7, speed: 6000)
        let t = ticks()
        #expect(!t.isEmpty)
        for (a, b) in zip(t, t.dropFirst()) { #expect(b - a >= RowTicks.minGap - 1e-9, "ticks \(Int((b - a) * 1000)) ms apart") }
    }

    /// Moves inside one character are silent.
    @Test func movingInsideOneSlotIsSilent() {
        let (m, t0, ticks) = open()
        _ = m.moveRow(to: CGPoint(x: 16 + layout.x(2), y: layout.panelMinY), now: t0.addingTimeInterval(0.6))
        let after = ticks().count
        for k in 0..<30 {
            _ = m.moveRow(to: CGPoint(x: 16 + layout.x(2) - 6 + CGFloat(k % 12), y: layout.panelMinY),
                          now: t0.addingTimeInterval(0.7 + Double(k) / 120))
        }
        #expect(ticks().count == after)
    }

    /// The character's tap reaction stays silent (he dropped it for the row's ticks).
    @Test func aCharacterTapDoesNotTick() {
        let m = JumpCharacterModel()
        var n = 0
        m.onTick = { _ in n += 1 }
        m.tap(reduceMotion: false)
        #expect(n == 0)
    }

    @Test func theHapticsSettingGatesIt() {
        let suite = "RowTickTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        #expect(Haptics.enabled(d), "haptics default on")
        d.set(false, forKey: UserDefaultsKey.shouldPlayHaptics)
        #expect(!Haptics.enabled(d))
    }
}
