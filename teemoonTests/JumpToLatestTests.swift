//
//  JumpToLatestTests.swift
//  teemoonTests
//
//  Jump to the latest message (1.1.2), ported from Android 541d440d (the maintainer's pick B): the show/hide rule, the picked
//  sizes and contrast, the font-scale mapping, and where the button, the fade and the tap's glide land. Cases 1-6 and
//  8-12 mirror Android's JumpToLatestTest; its case 7 (the follow re-attaching) is JumpToLatestTranscriptTests here,
//  on the real collection view; its case 13 (light) is `lightTheGlyphReadsOnTheSurface`.
//

#if os(iOS)

import SwiftUI
import Testing
import UIKit
@testable import teemoon

@Suite("Jump to latest")
struct JumpToLatestTests {
    private let vp: CGFloat = 700

    // MARK: - Show and hide

    @Test func hiddenAtTheBottom() {
        var j = JumpToLatestState(); j.onGeometry(distance: 0, viewport: vp)
        #expect(!j.visible)
    }

    @Test func hiddenWithinOneScreen() {
        var j = JumpToLatestState(); j.onGeometry(distance: vp * 0.9, viewport: vp)
        #expect(!j.visible)
    }

    @Test func appearsPastOneScreen() {
        var j = JumpToLatestState(); j.onGeometry(distance: vp + 1, viewport: vp)
        #expect(j.visible)
    }

    @Test func theLastRowNotLaidOutCountsAsFar() {
        let d = JumpToLatestState.distance(lastRow: .notLaidOut, visibleEnd: 0)
        var j = JumpToLatestState(); j.onGeometry(distance: d, viewport: vp)
        #expect(j.visible)
    }

    @Test func staysOnTheWayDownUntilTheEndIsInView() {
        var j = JumpToLatestState(); j.onGeometry(distance: vp * 2, viewport: vp)
        j.onGeometry(distance: vp * 0.5, viewport: vp); #expect(j.visible)
        j.onGeometry(distance: TranscriptViewport.interruptionThreshold, viewport: vp); #expect(!j.visible)
    }

    @Test func theTapHidesItAtOnce() {
        var j = JumpToLatestState(); j.onGeometry(distance: vp * 3, viewport: vp)
        j.onTap()
        #expect(!j.visible)
    }

    /// The button hides exactly where the follow re-attaches: one threshold, so a hidden button means a following chat.
    @Test func theButtonHidesWhereTheFollowReattaches() {
        #expect(JumpToLatestState.atEnd == TranscriptViewport.interruptionThreshold)
        #expect(JumpToLatestState.atEnd == 50)
    }

    /// An empty chat (first open, no messages) has no last row: nothing to jump to, so the button never shows, and a
    /// chat emptied while it showed hides it (Android 8a9a3c9f).
    @Test func anEmptyChatNeverShowsIt() {
        var j = JumpToLatestState()
        j.onGeometry(distance: JumpToLatestState.distance(lastRow: .none, visibleEnd: 0), viewport: vp)
        #expect(!j.visible)
        j.onGeometry(distance: vp * 3, viewport: vp); #expect(j.visible)
        j.onGeometry(distance: JumpToLatestState.distance(lastRow: .none, visibleEnd: 0), viewport: vp)
        #expect(!j.visible)
    }

    // iOS only: the rows the distance is read from.

    /// An empty chat has no end to jump to.
    @Test func anEmptyChatIsAtTheEnd() {
        #expect(JumpToLatestState.distance(lastRow: .none, visibleEnd: 400) == 0)
    }

    @Test func theDistanceIsTheLastRowsBottomBelowTheVisibleEnd() {
        #expect(JumpToLatestState.distance(lastRow: .bottom(1_400), visibleEnd: 600) == 800)
        // above the visible end (the reserve below a short reply, a card under it): at the end
        #expect(JumpToLatestState.distance(lastRow: .bottom(500), visibleEnd: 600) == 0)
    }

    /// A thread opening or a turn landing moves the offset itself; the button must not flash up on the way.
    @Test func aLandingNeverRaisesItButMayLowerIt() {
        var j = JumpToLatestState()
        let changed = j.onGeometry(distance: vp * 3, viewport: vp, landing: true)
        #expect(!j.visible && !changed)
        j.onGeometry(distance: vp * 3, viewport: vp)
        #expect(j.visible)
        let lowered = j.onGeometry(distance: 0, viewport: vp, landing: true)
        #expect(lowered && !j.visible)
    }

    @Test func onGeometryReportsOnlyChanges() {
        var j = JumpToLatestState()
        let changes = [vp * 2, vp * 2.5, vp * 0.5, 0].map { j.onGeometry(distance: $0, viewport: vp) }
        #expect(changes == [true, false, false, true])
    }

    // MARK: - Size (the review's round 2)

    @Test func fortyFourAtTheDefaultSizeGrowingToFiftySixAtTwo() {
        #expect(abs(JumpToLatestGeometry.disc(fontScale: 1) - 44) < 0.01)
        #expect(abs(JumpToLatestGeometry.disc(fontScale: 1.5) - 50) < 0.01)
        #expect(abs(JumpToLatestGeometry.disc(fontScale: 2) - 56) < 0.01)
        #expect(abs(JumpToLatestGeometry.disc(fontScale: 3) - 56) < 0.01)
        #expect(abs(JumpToLatestGeometry.disc(fontScale: 0.85) - 44) < 0.01)
    }

    /// iOS's minimum is 44pt (Android's is 48dp).
    @Test func theTouchTargetIsNeverUnder44() {
        for f: CGFloat in [0.8, 1, 1.3, 2, 3.2] { #expect(JumpToLatestGeometry.target(fontScale: f) >= 44) }
    }

    /// At the right, its disc's right edge on the send disc's (25pt in), the disc's bottom 8pt above the panel; at
    /// font 2.0 still wholly above it and on the screen (the maintainer, pm 2026-11-28, "Right-aligned (Recommended)").
    @Test func theDiscSitsAtTheRightEightAboveThePanel() {
        for f: CGFloat in [1, 2, 3.1] {
            let disc = JumpToLatestGeometry.disc(fontScale: f)
            let target = JumpToLatestGeometry.buttonFrame(panelTop: 700, width: 393, fontScale: f)
            #expect(abs((target.midX + disc / 2) - (393 - 25)) < 0.01)
            #expect(target.maxX <= 393)
            #expect(target.width >= 44 && abs(target.width - target.height) < 0.01)
            // the disc is centred in its target
            #expect(abs((target.midY + disc / 2) - (700 - 8)) < 0.01)
            #expect(target.midY + disc / 2 <= 700)
        }
    }

    // MARK: - The tap's glide

    /// pm 2026-12-03 (the maintainer: "Tapping character when chat is at top shows rough scrolling"): past two screens, one
    /// unanimated snap to a screen above the end, then the glide of that last screen.
    @Test func aFarJumpSnapsThenGlidesTheLastScreen() {
        let plan = JumpPlan.make(offset: 0, end: 20_000, viewport: vp, reduceMotion: false)
        #expect(plan.snapTo == 19_300)
        #expect(plan.glideFrom == 19_300)
        #expect(plan.end == 20_000)
    }

    /// Android 4b75502b: a far jump builds its rows from the end up before the snap. The hidden offset climbs a quarter
    /// screen a frame from a screen below the end, read against the end that frame, and lands on the ride's start.
    @Test func aFarJumpBuildsFromBelowTheEndUpToTheRidesStart() {
        var build = JumpBuildAhead(viewport: vp)
        var steps: [JumpBuildAhead.Step] = []
        while steps.last?.landed != true, steps.count < 50 { steps.append(build.next(end: 20_000)) }
        #expect(steps.count == JumpBuildAhead.frameCount)
        #expect(steps.count == 8)
        #expect(steps.first?.offset == 20_000 + vp * 0.75)
        #expect(steps.last == JumpBuildAhead.Step(offset: 19_300, landed: true))
        for (a, b) in zip(steps, steps.dropFirst()) { #expect(a.offset - b.offset == vp / 4) }

        // rows realising on the way move the end: the next step and the landing follow it
        var moving = JumpBuildAhead(viewport: vp)
        _ = moving.next(end: 20_000)
        #expect(moving.next(end: 20_400).offset == 20_400 + vp * 0.5)
        for _ in 0..<5 { _ = moving.next(end: 20_400) }
        #expect(moving.next(end: 20_400) == JumpBuildAhead.Step(offset: 19_700, landed: true))
    }

    /// Two screens or nearer: the glide alone, from where the reader is (no snap that skips text they can see coming).
    @Test(arguments: [350, 1050, 1400] as [CGFloat])
    func aNearJumpOnlyGlides(distance: CGFloat) {
        let plan = JumpPlan.make(offset: 20_000 - distance, end: 20_000, viewport: vp, reduceMotion: false)
        #expect(plan.snapTo == nil, "snapped at \(distance / vp) screens")
        #expect(plan.glideFrom == 20_000 - distance)
    }

    @Test(arguments: [350, 2100, 20_000] as [CGFloat])
    func reduceMotionJumpsInstantly(distance: CGFloat) {
        let plan = JumpPlan.make(offset: 20_000 - distance, end: 20_000, viewport: vp, reduceMotion: true)
        #expect(plan.snapTo == 20_000)
        #expect(plan.glideFrom == nil)
    }

    @Test func atTheEndNothingMoves() {
        let plan = JumpPlan.make(offset: 20_000, end: 20_000, viewport: vp, reduceMotion: false)
        #expect(plan.snapTo == nil)
        #expect(plan.glideFrom == nil)
    }

    /// The glide starts from rest and lands within pm's 300 ms cap: a curve that starts at speed lurches out of the
    /// snap's long frame (11-29 trace: 30-50 pt in the first frame after a 45-81 ms freeze).
    @Test func theGlideStartsFromRestAndEndsWithin300ms() {
        let ride = JumpPlan.ride(from: 19_300, to: 20_000, start: 10)
        #expect(ride.velocity(at: 10) == 0)
        #expect(ride.duration <= 0.3)
        #expect(ride.offset(at: 10 + ride.duration) == 20_000)
        #expect(ride.velocity(at: 10 + ride.duration) == 0)
        // never past the end on the way
        var t: CFTimeInterval = 10
        while t < 10 + ride.duration { #expect(ride.offset(at: t) <= 20_000); t += 1.0 / 240 }
    }

    // MARK: - Contrast (the review's round 2)

    private func luminance(_ rgb: UInt32) -> Double {
        func lin(_ c: UInt32) -> Double {
            let v = Double(c) / 255
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(rgb >> 16 & 0xFF) + 0.7152 * lin(rgb >> 8 & 0xFF) + 0.0722 * lin(rgb & 0xFF)
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// WCAG 1.4.11: the control's boundary (its edge) 3:1 on the black ground; the glyph (white) on the fill at 4.5.
    @Test func darkTheEdgeReadsOnBlackAndTheGlyphOnTheFill() {
        let black: UInt32 = 0x000000, white: UInt32 = 0xFFFFFF
        #expect(contrast(JumpToLatestColors.edgeRGB, black) >= 3.0, "edge on black")
        #expect(contrast(white, JumpToLatestColors.fillRGB) >= 4.5, "glyph on fill")
        #expect(JumpToLatestColors.fillRGB == 0x3A3A3C && JumpToLatestColors.edgeRGB == 0x636366)
    }

    private func rgb(_ color: UIColor, _ style: UIUserInterfaceStyle) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return UInt32((r * 255).rounded()) << 16 | UInt32((g * 255).rounded()) << 8 | UInt32((b * 255).rounded())
    }

    /// The tokens resolve per appearance: dark is the raised fill and its edge; light is the composer's own surface
    /// (`secondarySystemBackground`, the composer's fallback and plate), so the two read as one family, as on Android.
    @Test func theDiscFollowsTheAppearance() {
        #expect(rgb(JumpToLatestColors.fill, .dark) == 0x3A3A3C)
        #expect(rgb(JumpToLatestColors.edge, .dark) == 0x636366)
        #expect(rgb(JumpToLatestColors.fill, .light) == rgb(.secondarySystemBackground, .light))
        #expect(rgb(JumpToLatestColors.edge, .light) == rgb(.separator, .light))
    }

    /// Light: the label glyph on the composer's surface.
    @Test func lightTheGlyphReadsOnTheSurface() {
        // The light disc is the composer's Lift surface (white), solid since it floats over text.
        let c = contrast(rgb(.label, .light), rgb(UIColor(LiftTone.of(LiftPalette.surface)), .light))
        #expect(c >= 4.5, "glyph on surface \(c)")
    }

    /// The maintainer's final wording (pm 2026-11-27), the same as Android's JUMP_TO_LATEST_LABEL.
    /// the maintainer (pm 2026-11-28, "True glass, both modes"): on iOS 26 the disc is Liquid Glass alone in light and dark, no
    /// opaque plate under it, so the reply blurs through; before 26 the solid discs stay.
    @Test func onIOS26TheDiscIsGlassWithNoPlateInBothModes() {
        #expect(JumpDiscLook.of(dark: true, glassAvailable: true) == .glass)
        #expect(JumpDiscLook.of(dark: false, glassAvailable: true) == .glass)
        #expect(JumpDiscLook.of(dark: true, glassAvailable: false) == .solidDark)
        #expect(JumpDiscLook.of(dark: false, glassAvailable: false) == .solidLift)
    }

    @Test func theLabelIsTheApprovedWording() {
        #expect(JumpToLatestCopy.label == "jump to latest")
    }
}

#endif
