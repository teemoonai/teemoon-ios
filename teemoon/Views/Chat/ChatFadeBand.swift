//
//  ChatFadeBand.swift
//  teemoon
//
//  The shape of the mask that dissolves the transcript into the chat's bottom
//  chrome. Split out of the view because this edge has been got wrong three
//  separate ways, each time in a manner no preview and no unit test could see —
//  so the arithmetic now lives somewhere `ChatFadeBandTests` can assert on it.
//

import CoreGraphics

/// Where the SwiftUI transcript's mask (`chatBottomScrollFade`) fades inside the chat's bottom inset. The UIKit
/// transcript's glass bars are `ChatGlassFade` below, which shows the transcript softly under the panel instead.
///
/// All offsets are measured DOWN FROM THE TOP OF THE INSET, which is the space
/// the geometry reader in `ChatView` reports in.
///
/// The inset holds two floating capsules with a gap between them:
///
///     ─────────────────────  0            inset top
///        (padding)
///     ┌───────────────────┐  chipTop      ← nothing above here may fade
///     │   Where chip      │
///     └───────────────────┘  chipBottom
///        (gap)                            ← text bled through HERE
///     ┌───────────────────┐
///     │   composer        │
///     └───────────────────┘
///        (padding)
///     ─────────────────────  insetHeight
///
/// The mask is therefore three regions, not two:
///
/// * **opaque** above `chipTop` — the transcript is untouched until it reaches
///   something to hide behind. A band that starts higher dissolves text into
///   empty background.
/// * **ramp** across the chip — a gradient, so the dissolve reads as depth
///   rather than as a hard edge slicing glyphs.
/// * **hidden** from `chipBottom` down — fully masked, *including the gap*.
///
/// The third region is the whole point. A single ramp spanning the inset leaves
/// the gap between the capsules around 78% opaque, which is exactly legible: the
/// recurring "text bleeds through between the chip and the composer". Nothing
/// below the chip is ever partially visible, because everything below the chip
/// is either a capsule, a gap between capsules, or padding under them — and the
/// transcript has no business showing in any of those.
struct ChatFadeBand: Equatable {
    /// Top edge of the Where chip, from the top of the inset.
    let chipTop: CGFloat
    /// Bottom edge of the Where chip, from the top of the inset.
    let chipBottom: CGFloat
    /// Full height of the inset (note + chip + composer + padding).
    let insetHeight: CGFloat

    /// The panel's left edge and width in the inset (= overlay) width; nil width: the 16 pt gutters.
    let chipMinX: CGFloat
    let chipWidth: CGFloat?

    /// How far the transcript's end may run into the inset (MascotPlacement.endTrim): its scroll reach only, never the fade.
    let endTrim: CGFloat

    init(chipTop: CGFloat, chipBottom: CGFloat, insetHeight: CGFloat, chipMinX: CGFloat = 16, chipWidth: CGFloat? = nil,
         endTrim: CGFloat = 0) {
        self.endTrim = endTrim
        self.chipTop = max(chipTop, 0)
        self.chipBottom = max(chipBottom, self.chipTop)
        self.insetHeight = max(insetHeight, self.chipBottom)
        self.chipMinX = chipMinX
        self.chipWidth = chipWidth.flatMap { $0 > 1 ? $0 : nil }
    }

    /// Height of the gradient — the chip's own height.
    var ramp: CGFloat { chipBottom - chipTop }

    /// Height of the fully-masked region below the ramp: the gap, the composer,
    /// and the padding under it.
    var hidden: CGFloat { insetHeight - chipBottom }

    /// Total height the mask must reserve at the bottom of its container.
    ///
    /// Load-bearing: the mask stacks this beneath a flexible spacer, so if it
    /// ever exceeds the container the spacer collapses to zero and the whole
    /// stack overflows and centres — which drew the band ~160pt too high with
    /// the keyboard up. `ChatFadeBandTests` pins it to the chrome's real span.
    var total: CGFloat { ramp + hidden }

    /// Mask alpha at `offset` points below the top of the inset: 1 shows the
    /// transcript, 0 hides it.
    ///
    /// Negative offsets are above the inset entirely (the live transcript).
    func alpha(atOffsetFromInsetTop offset: CGFloat) -> Double {
        // Hiding is checked FIRST so it wins any tie. With a degenerate
        // (zero-height) chip the two boundaries coincide, and the safe reading
        // of "is this point behind chrome?" is yes — leaking text over the
        // composer is the failure that keeps getting reported, not over-hiding.
        if offset >= chipBottom { return 0 }
        if offset <= chipTop { return 1 }
        guard ramp > 0 else { return 0 }
        let travelled = Double((offset - chipTop) / ramp)
        // Full opacity through the first fifth so the dissolve starts at the
        // chip rather than just before it, then linear to nothing.
        guard travelled > Self.plateau else { return 1 }
        return 1 - (travelled - Self.plateau) / (1 - Self.plateau)
    }

    /// Fraction of the ramp held at full opacity before the gradient starts.
    static let plateau = 0.2

    // MARK: - Where the regions actually land

    /// The mask stacks `[flexible spacer][ramp][hidden]`, so both bands sit at
    /// the BOTTOM of whatever container the mask is laid out in. These project
    /// them into that container's coordinate space.
    ///
    /// This is the half that the alpha arithmetic above cannot check, and it is
    /// where every shipped failure has actually been: the numbers were right and
    /// the box was wrong. A band is only correct if these ranges land on the
    /// chrome, so the tests assert against a MEASURED container and chip frame
    /// rather than against the band in isolation.
    func rampRange(inContainerOfHeight height: CGFloat, homeIndicator: CGFloat = 0) -> ClosedRange<CGFloat> {
        let bottom = height - hidden - homeIndicator
        return (bottom - ramp)...bottom
    }

    func hiddenRange(inContainerOfHeight height: CGFloat, homeIndicator: CGFloat = 0) -> ClosedRange<CGFloat> {
        let top = height - hidden - homeIndicator
        return top...(height - homeIndicator)
    }

    /// The UIKit bottom overlay's height: from the panel's top to the view's bottom. Nothing may start above the panel.
    func overlayHeight(homeIndicator: CGFloat = 0) -> CGFloat {
        total + homeIndicator
    }

}

/// The UIKit transcript's edges (pm/evidence/1.2.0-ui/maintainer/2026-12-03-claude-ios-edge-ref.png): the transcript is sharp
/// to the panel's top; under the panel it runs on as shapes, not words (Claude's strip, pm 2026-12-05 "Match"). The top
/// stops are the fallback below iOS 26 only (26 draws the system's soft edge effect) and Reduce Transparency's solid ground.
enum ChatGlassFade {
    struct Stop: Equatable {
        var location: CGFloat
        /// Blur-mask alpha. 1 is full frost, 0 is no blur.
        var blur: CGFloat
        /// Dim alpha of the chat's ground.
        var dim: CGFloat
    }

    /// The bottom blur's ramp, starting at the panel's middle so its edge is under the panel, never beside its top.
    static let bottomBlurRamp: CGFloat = 12
    /// The strip under the panel: blurred past reading and washed toward the ground, so text and links keep ≤ 0.12 of
    /// their contrast (Claude's keeps ~0.10; BottomStripContrastTests). Lowering either brings readable words back.
    static let marginBlurRadius: CGFloat = 7
    static let marginWash: CGFloat = 0.7

    /// Reduce Transparency's solid top: it starts `topLift` above the bar's measured bottom and runs out over `topApproach`.
    static let topLift: CGFloat = 6
    static let topApproach: CGFloat = 10

    /// The top below the bar controls, in points of a 17 pt body line, scaled with the body font (Claude's): full blur
    /// through the first line under them, then one run-out to sharp. Shorter cuts a crossing line (ComposerEdgeBlurTests).
    static let topHold: CGFloat = 26
    static let topTransition: CGFloat = 18
    /// The top's blur radius (pt at a 17 pt body line): the first line under the bar stays recognisable as words, as
    /// Claude's does; 8 left a smudge, 3 a blur too heavy (ComposerEdgeBlurTests).
    static func topBlurRadius(fontScale: CGFloat = 1) -> CGFloat { 2 * max(fontScale, 0.5) }
    /// The ground washed over the top's blur at the controls' bottom and at the screen's top: the ground's own colour,
    /// never a material's grey (ComposerEdgeBlurTests holds both).
    static let topWashAtControls: CGFloat = 0.75
    static let topWashAtTop: CGFloat = 0.92
    /// Under the controls the wash falls to this over `topWashFall`: the first line keeps its ink, never washed blank.
    static let topWashUnder: CGFloat = 0.2
    static let topWashFall: CGFloat = 6

    /// The top overlay's height without Reduce Transparency: the controls' bottom plus the run-out.
    static func topOverlayHeight(controlsBottom: CGFloat, fontScale: CGFloat = 1) -> CGFloat {
        controlsBottom > 1 ? controlsBottom + (topHold + topTransition) * max(fontScale, 0.5) : 0
    }

    /// Without Reduce Transparency `titleHeight` is the bar controls' bottom and `t = 1` is `topOverlayHeight`.
    /// With it, `t = 1` is the run-out's end just under the bar (`ChatChrome.topOverlayHeight`).
    static func topStops(titleHeight: CGFloat, fontScale: CGFloat = 1, reduceTransparency: Bool = false) -> [Stop] {
        if reduceTransparency {
            let start = max(titleHeight - topLift, 0)
            let held = min(max(start / max(start + topApproach, 1), 0), 1)
            return [.init(location: 0, blur: 0, dim: 1), .init(location: held, blur: 0, dim: 1), .init(location: 1, blur: 0, dim: 0)]
        }
        let s = max(fontScale, 0.5), c = max(titleHeight, 1)
        let held = c + topHold * s, h = topOverlayHeight(controlsBottom: c, fontScale: s)
        return [
            .init(location: 0,                            blur: 1, dim: topWashAtTop),
            .init(location: c / h,                        blur: 1, dim: topWashAtControls),
            .init(location: (c + topWashFall * s) / h,    blur: 1, dim: topWashUnder),
            .init(location: held / h,                     blur: 1, dim: topWashUnder),
            .init(location: 1,                            blur: 0, dim: 0),
        ]
    }

    /// How much of the home indicator lies inside the view: none when the view ends above it (the keyboard is up).
    static func homeIndicatorInView(safeAreaBottom: CGFloat, gapBelowView: CGFloat) -> CGFloat {
        max(safeAreaBottom - max(gapBelowView, 0), 0)
    }

    /// The composer panel's tint over its glass (the maintainer 2026-11-14: "85 is fine").
    static let panelFill: Double = 0.85

    /// The composer panel's corner radius (docs/COMPOSER_PANEL.md spacing table).
    static let panelCornerRadius: CGFloat = 30

    /// Stops for a measured bottom overlay, its top at the panel's top: nothing until the panel's middle, then blur and the
    /// ground's wash ramp in under the panel and hold to the screen's bottom. No tint beyond the ground.
    static func bottomStops(ramp: CGFloat, hidden: CGFloat, home: CGFloat, reduceTransparency: Bool = false) -> [Stop] {
        let h = max(ramp + hidden + home, 1)
        if reduceTransparency {
            return [.init(location: 0, blur: 0, dim: 1), .init(location: 1, blur: 0, dim: 1)]
        }
        let start = ramp / 2, full = min(start + bottomBlurRamp, ramp)
        return [
            .init(location: 0,         blur: 0, dim: 0),
            .init(location: start / h, blur: 0, dim: 0),
            .init(location: full / h,  blur: 1, dim: marginWash),
            .init(location: 1,         blur: 1, dim: marginWash),
        ]
    }
}

/// Chrome heights are inputs. The list does not guess them from
/// safe-area constants that change with Dynamic Island, a one-line
/// title, or the two-line e2ee header.
///
/// `topInset` is an optional measured title bottom from the host.
/// When it is 0 the collection view measures `chat.titleBlock` in
/// its own coordinates. `bottom` is the measured composer + chip
/// band from `ChatView`.
struct ChatChrome: Equatable {
    var topInset: CGFloat = 0
    var bottom: ChatFadeBand

    func navOverlap(safeAreaTop: CGFloat) -> CGFloat {
        topInset > 0 ? topInset : max(safeAreaTop, 0)
    }

    /// Title bottom in the canvas. Zero when the title sits above the
    /// canvas or has not been measured.
    func topChromeHeight(titleMaxYInCanvas y: CGFloat) -> CGFloat {
        let measured = max(topInset, y)
        return measured > 1 ? measured : 0
    }

    /// Overlay height is the measured title plus a short soft edge.
    /// Never a `statusBar + N` guess.
    func topOverlayHeight(titleMaxYInCanvas y: CGFloat) -> CGFloat {
        let chrome = topChromeHeight(titleMaxYInCanvas: y)
        return chrome > 1 ? max(chrome - ChatGlassFade.topLift, 0) + ChatGlassFade.topApproach : 0
    }
}
