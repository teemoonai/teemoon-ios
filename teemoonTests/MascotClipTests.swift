#if os(iOS)
import Testing
import SwiftUI
import UIKit
@testable import teemoon

/// the maintainer 2026-12-01 (via pm): "the bunny's ears (and others?) are still clipping slightly when its at the top of its
/// animation". The character is never masked (android 87be0217): a stander is drawn whole in front of the composer, a
/// peeker's lower part goes BEHIND the panel (pm 2026-12-02), never into a clipping frame; what keeps every frame on
/// screen is that none rises past the band left above it.
@MainActor
struct MascotClipTests {
    /// The idle's bob only rises, at most 2×bob above the edge.
    @Test func theBobOnlyRises() {
        for t in stride(from: 0.0, through: MascotMotion.period, by: 0.05) {
            let y = JumpCharacterMotion.bob(at: t)
            #expect(y <= 0 && y >= -2 * MascotMotion.bob - 1e-9, "at \(t) s: \(y)")
        }
    }

    /// The idle runs at all times now (pm 2026-12-02): a stander's foot never goes below the edge in any idle or beckon
    /// frame, and a peeker's never below its seat.
    @Test(arguments: Themes.all.compactMap(\.jumpCharacter))
    func theIdleAndTheBeckonNeverGoBelowTheSeat(_ m: ThemeMascot) {
        for size in [m.peek, MascotPlacement.minimum] {
            let seat = JumpCharacterGeometry.drawn(JumpReactions.rest(m.reaction), size: size, character: m).maxY
            for p in stride(from: 0.0, through: 1.0, by: 0.01) {
                for t in stride(from: 0.0, through: MascotMotion.period, by: 0.1) {
                    let r = JumpCharacterGeometry.drawn(JumpReactions.beckon(m.reaction, CGFloat(p)), size: size, character: m,
                                                        bob: JumpCharacterMotion.bob(at: t))
                    #expect(r.maxY <= seat + 1e-9, "\(m.asset) at \(size) pt: \(r.maxY - seat) pt below its seat")
                }
            }
        }
    }

    /// Every character, at its one size and its smallest: the peak of each reaction (and the still cue, and the
    /// beckon's hop, all over the idle's top) stays inside the band the chat always leaves above the composer (`minBand`), so nothing is cut.
    @Test(arguments: Themes.all.compactMap(\.jumpCharacter))
    func everyCharactersPeakFrameSitsInsideTheVisibleArea(_ m: ThemeMascot) {
        let poses = (0...200).map { JumpReactions.pose(m.reaction, CGFloat($0) / 200) } + [JumpReactions.cue(m.reaction)]
            + (0...100).map { JumpReactions.beckon(m.reaction, CGFloat($0) / 100) }
        for size in [m.peek, MascotPlacement.minimum] {
            for q in poses {
                // the box's highest corner, strip coordinates (0 = the panel's top edge, up is negative)
                let r = q.rotation * .pi / 180
                let top = [(0.0, 0.0), (1.0, 0.0)].map { (x: CGFloat, y: CGFloat) in
                    let sx = (x - q.pivotX) * q.scaleX, sy = (y - q.pivotY) * q.scaleY
                    return (q.pivotY + sx * sin(r) + sy * cos(r) + q.dy - 1) * size
                }.min()! - 2 * MascotMotion.bob + JumpCharacterGeometry.sink(size, m)
                #expect(top >= -MascotPlacement.minBand, "\(m.asset) at \(size) pt rises \(-top) pt")
            }
        }
    }

    /// Every theme has a character (android 980df11d, 51aae8f8), its art and part in the asset catalog, so the chevron is
    /// gone everywhere; a mascot is its theme's character.
    @Test func everyThemeHasACharacterWithItsArt() {
        for t in Themes.all {
            guard let c = t.jumpCharacter else { Issue.record("\(t.id.label) has no character"); continue }
            if let m = t.mascot { #expect(c == m, "\(t.id.label): the mascot is its character") }
            for asset in [c.asset] + (c.part.map { [$0] } ?? []) {
                #expect(UIImage(named: asset) != nil, "\(t.id.label): no asset \(asset)")
            }
        }
        #expect(Set(Themes.all.compactMap(\.jumpCharacter?.asset)).count == Themes.all.count, "one character per theme")
    }

    /// The splash shows only during the reaction: hidden at rest, in the still cue and at the ends.
    @Test(arguments: [JumpReaction.bounceAndSplash])
    func aPartShowsOnlyDuringItsReaction(_ kind: JumpReaction) {
        #expect(JumpReactions.rest(kind).partAlpha == 0 && JumpReactions.cue(kind).partAlpha == 0)
        #expect(JumpReactions.pose(kind, 0).partAlpha == 0 && JumpReactions.pose(kind, 1).partAlpha == 0)
        #expect((0...100).contains { JumpReactions.pose(kind, CGFloat($0) / 100).partAlpha > 0.5 })
    }
}

#endif
