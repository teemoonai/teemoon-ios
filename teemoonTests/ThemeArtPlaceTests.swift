//
//  ThemeArtPlaceTests.swift
//  teemoonTests
//
//  ArtPlace, the background art layer's placement (kit background.art.place; android ThemeEngineTest at a dev commit and
//  a7503f19), on the mock the maintainer picked for a 200 × 260 element (2026-11-30): 260 wide on the mock's 340 × 560 screen,
//  30 past the right edge, its foot 60 up at the composer's top, never taller than 338/560 of the screen; and the empty
//  chat's moon a moon-width clear above it. No shipping theme sets an art layer.
//

import CoreGraphics
import Testing
@testable import teemoon

struct ThemeArtPlaceTests {
    private let place = ArtPlace(width: 260.0 / 340, overhang: 30.0 / 260, bottom: 60.0 / 560, maxHeight: 338.0 / 560)
    /// The mock's element: viewport 200 × 260.
    private let aspect: CGFloat = 260.0 / 200.0

    @Test func onTheMocksScreenItLandsWhereTheMockDrawsIt() {
        let r = place.rect(in: CGSize(width: 340, height: 560), aspect: aspect)
        #expect(abs(r.minX - 110) < 0.5 && abs(r.maxX - 370) < 0.5)
        #expect(abs(r.maxY - 500) < 0.5 && abs(r.minY - 162) < 0.5)
    }

    @Test(arguments: [CGSize(width: 340, height: 560), CGSize(width: 402, height: 874), CGSize(width: 874, height: 402),
                      CGSize(width: 375, height: 667)])
    func itStaysBelowTheTitleBand(_ s: CGSize) {
        #expect(place.rect(in: s, aspect: aspect).minY >= s.height * 0.25)
        #expect(place.rect(in: s, aspect: aspect).height <= s.height * 338 / 560 + 0.5)
    }

    /// An iPhone 17 Pro (402 × 874): the trunk's foot in the composer's right third, the crown at about 40% height.
    @Test func onAPhoneTheTrunkRisesFromTheComposer() {
        let w: CGFloat = 402, h: CGFloat = 874
        let r = place.rect(in: CGSize(width: w, height: h), aspect: aspect)
        let foot = r.minX + r.width * 112 / 200, crown = r.minY + r.height * 90 / 260
        #expect(foot > w * 2 / 3 && foot < w)
        #expect((0.35...0.5).contains((h - crown) / h))
        #expect((0.7...0.8).contains(r.width / w))
    }

    @Test(arguments: [CGSize(width: 402, height: 874), CGSize(width: 340, height: 560), CGSize(width: 375, height: 667),
                      CGSize(width: 874, height: 402)])
    func theMoonClearsThePalmByItsWidth(_ s: CGSize) {
        let moon: CGFloat = 32, top = s.height / 2 - moon / 2
        let lifted = top - place.lift(in: s, aspect: aspect, markTop: top, mark: moon, gap: moon)
        #expect(lifted + 2 * moon <= place.rect(in: s, aspect: aspect).minY + 0.5)
        #expect(lifted >= 0)
    }

    @Test func aMoonAlreadyClearStaysPut() {
        #expect(place.lift(in: CGSize(width: 402, height: 874), aspect: aspect, markTop: 100, mark: 32, gap: 32) == 0)
    }
}
