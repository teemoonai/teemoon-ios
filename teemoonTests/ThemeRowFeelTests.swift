//
//  ThemeRowFeelTests.swift
//  teemoonTests
//
//  The maintainer 2026-12-06 on the dev app (via review): "the char selector row is broken. It takes a long time to see the row then
//  selection isnt smooth", and his recording (the maintainer's evidence captures): the row came
//  ~1.3 s after the hold's start, slides before then did nothing, and each slot change re-themed fonts too, so the
//  transcript re-wrapped under a 0.2 s dissolve (ghosted double text; "they shouldt distort the screen", 12-03).
//  The maintainer's targets: the row takes the finger at the hold and is fully up ~0.5 s after touch-down; a slide previews
//  colours only, the fonts and shape change once on release; a move inside one slot invalidates nothing on screen.
//

#if os(iOS)
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import Testing
import QuartzCore
import UIKit
@testable import teemoon

@MainActor
struct ThemeRowFeelTests {
    private let layout = ThemeRowLayout(width: 370, panelMinX: 16, screenWidth: 402,
                                        characters: Themes.shown.compactMap(\.jumpCharacter),
                                        homeSizes: Themes.shown.compactMap { $0.jumpCharacter?.peek })

    /// 2026-12-06: the row takes the finger at the hold, never at the end of the crouch or wave; a slide during the
    /// opening is tracked.
    @Test func aSlideDuringTheOpeningPicks() {
        var p = ThemeRowPicker(start: 2, layout: layout, reduceMotion: false, fingerX: layout.x(2))
        let moved = p.move(toX: layout.x(5), at: 0.02)
        #expect(moved, "a slide 20 ms after the hold was dropped")
        #expect(p.hover == 5)
        p.opened(at: p.opensAt)
        #expect(p.hover == 5, "the open's settle took the hover back to the start")
        let saved = p.release(at: p.opensAt + 0.1)
        #expect(saved == 5)
    }

    /// The whole row is up about 0.5 s after touch-down.
    @Test func everyCharacterIsUpByHalfASecondAfterTouchDown() {
        for start in [0, 2, 6] {
            let p = ThemeRowPicker(start: start, layout: layout, reduceMotion: false)
            for i in 0..<7 where i != start {
                let up = stride(from: 0.0, through: 2.0, by: 0.005).first { p.pose(i, at: $0).foot <= layout.rest(i) + 0.5 }
                #expect(up.map { JumpPress.hold + $0 <= 0.53 } == true, "from \(start): \(i) seated \(String(describing: up)) s after the hold")
            }
        }
    }

    /// The finger's every move inside one slot is read by nothing on screen: the row isn't rewritten.
    @Test func aSlideInsideOneSlotDoesntRewriteTheRow() {
        let model = JumpCharacterModel()
        model.rowLayout = layout
        let t0 = Date(timeIntervalSince1970: 1000)
        let opened = model.openRow(current: .teemoon, character: layout.characters[0], atGlobalX: 16 + layout.homeX(0), reduceMotion: false, now: t0)
        #expect(opened)
        model.rowOpened(now: t0.addingTimeInterval(1))
        let first = model.moveRow(to: CGPoint(x: 16 + layout.x(3), y: layout.panelMinY), now: t0.addingTimeInterval(1.1))
        #expect(first != nil)
        nonisolated(unsafe) var rewritten = 0
        withObservationTracking { _ = model.row } onChange: { rewritten += 1 }
        for k in 0..<8 {
            let x = 16 + layout.x(3) - 4 + CGFloat(k)
            let id = model.moveRow(to: CGPoint(x: x, y: layout.panelMinY), now: t0.addingTimeInterval(1.2 + Double(k) / 60))
            #expect(id == nil)
        }
        #expect(rewritten == 0, "8 moves inside slot 3 rewrote the observed row")
    }

    /// The slide's preview: the hovered theme's colours over the saved theme's fonts, shape and title.
    @Test func theSlidePreviewsColoursOnly() throws {
        let base = Themes.of(.teemoon)
        let other = try #require(Themes.shown.first { $0.type != base.type && $0.shape != base.shape })
        let mixed = base.previewing(colorsFrom: other)
        #expect(mixed.type == base.type && mixed.shape == base.shape && mixed.title == base.title)
        #expect(mixed.light == other.light && mixed.dark == other.dark && mixed.identity == other.identity)
        #expect(mixed.background == other.background)

        let suite = "ThemeRowFeelTests-\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: suite)
        let s = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        s.appTheme = .teemoon
        ThemeSwitcher(settings: s).preview(other.id)
        #expect(s.shownTokens.type == base.type && s.shownTokens.light == other.light, "the slide re-fonts the chat")
        ThemeSwitcher(settings: s).commit(other.id)
        #expect(s.shownTokens.type == other.type && s.shownTokens.shape == other.shape, "the release applies the fonts")
    }

    /// The maintainer 2026-12-06 on the 16 Pro: "low frame rate and slow and unresponsive"; 2026-12-07: "hard to believe this simple
    /// interaction cant be 120hz". The phone trace (Animation Hitches, Release dev app, 2026-12-07): the main thread busy
    /// every frame, ~15 commits/s, CoreSVG in ~40% of its samples under SwiftUI's `ImageLayer.update` →
    /// `CachedVectorImageContents.image(size:)` — a TimelineView re-ran the row's body each frame and resized seven vector
    /// characters, re-rendering each SVG. The row is now Core Animation layers: a bitmap per character, set once; a frame
    /// only moves them.
    @Test func thirtyFramesOfTheRowRenderEachCharacterOnce() throws {
        JumpArtRaster.reset()
        let model = JumpCharacterModel()
        model.rowLayout = layout
        let t0 = Date()
        let opened = model.openRow(current: .teemoon, character: layout.characters[0], atGlobalX: 16 + layout.homeX(0),
                                   reduceMotion: false, now: t0)
        #expect(opened)
        let view = ThemeRowLayerView()
        view.model = model
        for frame in 0..<30 { view.step(at: t0.addingTimeInterval(Double(frame) / 120)) }
        #expect(view.characterLayers.count == 7)
        #expect(view.characterLayers.allSatisfy { $0.contents != nil }, "a character layer has no drawing")
        #expect(JumpArtRaster.renders == 7, "30 frames rendered the characters \(JumpArtRaster.renders) times")
    }

    /// A layer's art box lands where the SwiftUI row put it: centred on x, its foot on `foot`, `size` square; scale and turn
    /// about the foot.
    @Test func aRowLayerPlacesTheArtBoxWhereTheRowDid() {
        let pose = RowPose(x: 120, foot: -10, size: 44)
        let g = ThemeRowLayerGeometry.place(pose, pad: JumpArtRaster.pad)
        let l = CALayer()
        l.bounds = g.bounds; l.anchorPoint = g.anchor; l.position = g.position; l.transform = g.transform
        let inset = 44 * JumpArtRaster.pad
        let art = l.frame.insetBy(dx: inset, dy: inset)
        #expect(abs(art.minX - (120 - 22)) < 0.01 && abs(art.maxY - -10) < 0.01 && abs(art.width - 44) < 0.01,
                "art box \(art), want x 98…142, foot -10")
        var hop = pose; hop.scaleX = 1.3; hop.scaleY = 1.3
        let h = ThemeRowLayerGeometry.place(hop, pad: JumpArtRaster.pad)
        l.transform = h.transform
        #expect(abs(l.frame.maxY - (-10 + inset * 1.3)) < 0.01, "the 1.3 hover didn't grow about the foot")
    }

    /// The character at home idles every frame (its bob, its reactions' squash): the simulator profile after the row moved to
    /// layers (2026-12-07) still had CoreSVG under `ImageLayer.update` in every second, the row closed. The home art draws
    /// from the same one-time bitmap; 30 frames of poses render its drawing once.
    @Test func thirtyFramesOfTheHomeCharacterRenderItsDrawingOnce() throws {
        JumpArtRaster.reset()
        let character = try #require(layout.characters.first)
        for frame in 0..<30 {
            let a = CGFloat(frame) / 30
            let pose = JumpPose(dy: -0.1 * a, scaleX: 1 + 0.1 * a, scaleY: 1 - 0.1 * a)
            let renderer = ImageRenderer(content: JumpCharacterArt(character: character, size: 62, pose: pose, raster: true)
                .offset(y: 0.37 * CGFloat(frame)).environment(\.colorScheme, .light))
            renderer.scale = 3
            _ = renderer.uiImage
        }
        let drawings = 1 + (character.part == nil ? 0 : 1)
        #expect(JumpArtRaster.renders == drawings, "30 idle frames rendered the home drawing \(JumpArtRaster.renders) times")
    }
}
#endif
