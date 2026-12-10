//
//  CoconutHeroTests.swift
//  teemoonTests
//
//  the maintainer (pm 2026-11-30): "teemoon should be one word". The can face drew "tee / moon" on two lines. It is one word on
//  one line, shrunk to the panel's width with its outline and shadow; a short band takes a smaller hero before none.
//

import CoreGraphics
import Testing
@testable import teemoon

@Suite("The can face's hero")
struct CoconutHeroTests {
    private let font = PosterStyle.can.font

    @Test func itIsOneWordOnOneLine() {
        #expect(CanHero.word == "teemoon")
        #expect(!CanHero.word.contains("\n") && !CanHero.word.contains(" "))
    }

    /// On every phone width from an SE's panel to a Pro Max's, the word, its outline and its shadow fit.
    @Test func itShrinksToThePanelsWidth() {
        let atMax = PosterMeasure.lineWidth(CanHero.word, font: font, size: CanHero.maxSize)
        #expect(atMax > 0)
        for width in stride(from: 220.0, through: 400.0, by: 20.0) {
            let size = CanHero.size(width: width, widthAtMax: atMax)
            let drawn = PosterMeasure.lineWidth(CanHero.word, font: font, size: size) + CanHero.edges
            #expect(drawn <= width + 0.5, "width \(width): \(drawn)")
            #expect(size <= CanHero.maxSize)
        }
        #expect(CanHero.size(width: 10_000, widthAtMax: atMax) == CanHero.maxSize)
    }

    @Test func aShortBandTakesASmallerHeroThenNone() {
        #expect(CanHero.scales == [1, 0.6, -1, 0])
        #expect(CanHero.maxSize == 96 && CanHero.minSize == 28)
        let atMax = PosterMeasure.lineWidth(CanHero.word, font: font, size: CanHero.maxSize)
        let full = CanHero.size(width: 330, widthAtMax: atMax)
        #expect(abs(CanHero.size(width: 330, widthAtMax: atMax, scale: 0.6) - full * 0.6) < 0.001)
        #expect(CanHero.size(width: 330, widthAtMax: atMax, scale: -1) == CanHero.minSize)
        #expect(CanHero.size(width: 330, widthAtMax: atMax, scale: 0) == 0)
    }

    /// kit rules.hero: under the keyboard the art gives way first, gone under 120 pt of ground (engine.poster.face.artMin);
    /// at 120 and over it stands; never while a trust screen is up over the chat.
    @Test func theArtGoesUnder120PointsOfGroundAndUnderATrustScreen() {
        #expect(CanHero.artMinGround == 120)
        for ground: CGFloat in [0, 40, 119, 119.9] {
            #expect(CanHero.artHeight(ground: ground, decorHidden: false) == 0, "ground \(ground)")
        }
        for ground: CGFloat in [120, 200, 400] {
            #expect(CanHero.artHeight(ground: ground, decorHidden: false) == CanTitleLayout.figureHeight(ground: ground), "ground \(ground)")
            #expect(CanHero.artHeight(ground: ground, decorHidden: false) > 0, "ground \(ground)")
            #expect(CanHero.artHeight(ground: ground, decorHidden: true) == 0, "ground \(ground) under a trust screen")
        }
    }
}
