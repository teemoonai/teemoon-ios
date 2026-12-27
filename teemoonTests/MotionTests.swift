//
//  MotionTests.swift
//  teemoonTests
//
//  The unthemed size cues (the maintainer's feature notes §3). The themed jobs are pinned in ThemeMotionTests.
//

import SwiftUI
import Testing
@testable import teemoon

@Suite("Motion tokens")
struct MotionTests {

    @Test func reduceMotionTakesOutEveryMovement() {
        #expect(Motion.attention(reduceMotion: true) == nil)
        #expect(Motion.attention(reduceMotion: false) == .easeOut(duration: 0.35))
        #expect(Motion.scroll(reduceMotion: true) == nil)
        #expect(Motion.scroll(reduceMotion: false) == .default)
    }

    /// protects: the waiting chip's breath goes on when the streaming view's chip takes the pending row's place (2026-12-26): it
    /// started again at full brightness.
    @Test func theNextChipGoesOnWithTheBreath() {
        var breath = ChipBreath()
        let tap = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(breath.opacity(at: tap) == 1, "the first chip starts bright")
        #expect(breath.appear(at: tap) == tap)
        let swap = tap.addingTimeInterval(0.85)
        #expect(abs(breath.opacity(at: swap) - ChipBreath.dim) < 0.01, "one leg down")
        breath.leave(at: swap)
        #expect(breath.appear(at: swap.addingTimeInterval(0.02)) == tap, "the next chip joins it")
        breath.leave(at: swap.addingTimeInterval(1))
        #expect(breath.opacity(at: swap.addingTimeInterval(5)) == 1, "a later chip starts its own")
    }

    /// Motion audit : chips that grow or shrink hold their size under Reduce Motion.
    @Test func reduceMotionHoldsEverySizeCue() {
        #expect(Motion.scale(1.12, reduceMotion: true) == 1)
        #expect(Motion.scale(0.94, reduceMotion: true) == 1)
        #expect(Motion.scale(1.12, reduceMotion: false) == 1.12)
    }
}
