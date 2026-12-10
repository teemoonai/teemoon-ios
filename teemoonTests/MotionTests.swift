//
//  MotionTests.swift
//  teemoonTests
//
//  The unthemed size cues (pm/features/motion-audit.md §3). The themed jobs are pinned in ThemeMotionTests.
//

import SwiftUI
import Testing
@testable import teemoon

@Suite("Motion tokens")
struct MotionTests {

    @Test func reduceMotionTakesOutEveryMovement() {
        #expect(Motion.attention(reduceMotion: true) == nil)
        #expect(Motion.attention(reduceMotion: false) == .easeOut(duration: 0.35))
    }

    /// Motion audit #5: chips that grow or shrink hold their size under Reduce Motion.
    @Test func reduceMotionHoldsEverySizeCue() {
        #expect(Motion.scale(1.12, reduceMotion: true) == 1)
        #expect(Motion.scale(0.94, reduceMotion: true) == 1)
        #expect(Motion.scale(1.12, reduceMotion: false) == 1.12)
    }
}
