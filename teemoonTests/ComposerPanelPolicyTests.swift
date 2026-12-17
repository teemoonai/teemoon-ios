//
//  ComposerPanelPolicyTests.swift
//  teemoonTests
//
//  The composer as one panel (docs/COMPOSER_PANEL.md, the maintainer 2026-11-12): what the bottom row shows.
//

import CoreGraphics
import Testing
@testable import teemoon

@Suite("Composer panel — the bottom row")
struct ComposerPanelPolicyTests {

    /// + and the chips pack left at -2 (8 between capsules), send ends the row; the slack goes after the chips, never
    /// between them (backlog #47: a short name floated the where chip mid-row).
    @Test func theRowPacksLeftAndOnlyTheChipsGiveWay() {
        let f = { (chips: CGFloat, row: CGFloat?) in ComposerRowLayout.frames(ideal: [44, chips, 44], available: row, spacing: -2) }
        let short = f(150, 393)
        #expect(short.map { $0.x } == [0, 42, 349], "grok-length chips start right after the +: \(short)")
        #expect(short[1].width == 150, "at their own width, not the slack")
        let long = f(260, 393)
        #expect(long.map { $0.x } == [0, 42, 349] && long[1].width == 260, "a longer name packs the same way")
        let tooLong = f(400, 393)
        #expect(tooLong[1].width == 309 && tooLong[2].x == 349, "a row too short truncates the chips, send stays: \(tooLong)")
        let noChips = ComposerRowLayout.frames(ideal: [44, 44], available: 393, spacing: -2)
        #expect(noChips.map { $0.x } == [0, 349], "no chips: + left, send right")
        #expect(f(150, nil).map { $0.x } == [0, 42, 190], "no width offered: the row's own width")
    }

    @Test func theWebChipHidesOnlyForAModelThatCantTakeTools() {
        #expect(!ComposerPanelPolicy(modelTakesTools: false).showsWebChip)
        #expect(ComposerPanelPolicy(modelTakesTools: true).showsWebChip)
        #expect(ComposerPanelPolicy(modelTakesTools: nil).showsWebChip, "unknown is optimistic, as modelSupportsTools")
    }

    @Test func aChipWithAStatusOrALargeSizePutsWebIconOnly() {
        #expect(!ComposerPanelPolicy(modelTakesTools: true).webIconOnly)
        #expect(ComposerPanelPolicy(modelTakesTools: true, chipHasStatus: true).webIconOnly)
        #expect(ComposerPanelPolicy(modelTakesTools: true, accessibilitySize: true).webIconOnly)
    }

    @Test func atAccessibilitySizesTheChipDropsItsNameNotItsStatus() {
        let large = ComposerPanelPolicy(modelTakesTools: true, chipHasStatus: true, accessibilitySize: true)
        #expect(!large.chipShowsName)
        #expect(large.chipShowsStatus)
        #expect(ComposerPanelPolicy(modelTakesTools: true).chipShowsName)
    }

    @Test func theTextGrowsToSixLinesThenScrolls() {
        #expect(ComposerPanelPolicy(modelTakesTools: true).maxLines == 6)
        #expect(ComposerPanelPolicy(modelTakesTools: true, accessibilitySize: true).maxLines == 4)
    }

    /// Developer mode's level on the where chip keeps the name whole: web goes glyph-only, as for a status.
    @Test func aLevelOnTheChipPutsWebIconOnly() {
        #expect(ComposerPanelPolicy(modelTakesTools: true, chipShowsLevel: true).webIconOnly)
        #expect(!ComposerPanelPolicy(modelTakesTools: true, chipShowsLevel: false).webIconOnly)
    }
}
