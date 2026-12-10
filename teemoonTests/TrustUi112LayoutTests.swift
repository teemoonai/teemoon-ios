//
//  TrustUi112LayoutTests.swift
//  teemoonTests
//
//  The picked mocks' gaps and sizes (3A / 1B / 4A / D1), byte for byte android TrustUi112LayoutTest. A change here is
//  a design change: re-render the variants first. iOS keeps capsule chips (no corner radius to pin). 2A's expert rows
//  are gone: the expert rung keeps 1.1.1's layout (the maintainer, pm 2026-11-28).
//

import CoreGraphics
import Testing
@testable import teemoon

struct TrustUi112LayoutTests {
    private typealias L = TrustUi112Layout

    /// The chat band is gone (the maintainer's pick "B + lock tweak", 2026-11-27); the sheet is system-drawn on iOS.
    @Test func incidentCard() {
        #expect(L.cardRadius == 12); #expect(L.cardPad == 12); #expect(L.cardGlyph == 16)
    }

    @Test func theSlot() { #expect(L.footGap == 14) }

    /// B's qualifier sits 16 from the sides (android ChatFilterLayout.QUALIFIER_SIDE); 4A's chip row is gone.
    @Test func filterQualifier() { #expect(L.chipsSide == 16) }

    @Test func divider() {
        #expect(L.rule == 1); #expect(L.dashOn == 4); #expect(L.dashOff == 3); #expect(L.ruleGap == 4)
    }
}
