//
//  TranscriptCollectionView.swift
//  teemoon
//
//  THE TRANSCRIPT IS A UICOLLECTIONVIEW, AND THE REASON IS OFFSET OWNERSHIP.
//
//  Every rule in this file was paid for with a device freeze, a blank screen,
//  or rows painted over each other, and each is pinned: the follow contract by
//  `LongThreadStreamingUITests`, the hand-off hold by `TranscriptHandoffTests`,
//  first-measure resolution by `StructuredTextMeasurementTests`, and the
//  overscroll metric by the scroll-trace gates. Change behavior only with the
//  pinning test in front of you.
//
//  The one-paragraph version. `LazyVStack` ESTIMATES the height of rows it has
//  not built and revises those estimates as they realise. Under this app's
//  content variance — 30-character questions beside 7,150-character
//  table-and-link replies — the estimate swings by 10,000+ points in a single
//  step, and every mechanism built on top inherited the instability: the
//  `.sizeChanges` anchor died under it, the explicit follow chased it, the
//  row-size cache livelocked against it, and the viewport got stranded past a
//  deflating content end (597 overscrolled samples in one traced generation —
//  the blank screen). A collection view does not have this class of problem,
//  because it OWNS `contentOffset` and adjusts it in the same layout pass that
//  resolves a cell's real size. That is not a better estimate; it is the
//  absence of an estimate that anyone downstream has to trust.
//
//  macOS is deliberately NOT on this path — there is no UIKit there, it has
//  none of the reported symptoms, and `ConversationView` keeps its SwiftUI
//  ScrollView for the Mac.
//

#if os(iOS) || os(visionOS)

import os
import SwiftUI
import UIKit

// MARK: - Sections and items

/// Two sections, and the split is load-bearing.
///
/// `.transcript` holds the persisted conversation. `.tail` holds the small
/// transient cards — the pending chip, the debug card, the error card — so a
/// tail change never diffs the message list.
///
/// THE STREAMING VIEW IS IN NEITHER, and that is the contract's rule, learned
/// the expensive way. It first lived here as a `.tail` item, on the reading
/// that a separate section counted as "outside the list". It does not: a
/// section is still the list, and a SELF-SIZING CELL invalidates
/// collection-view layout on every pacer tick. O(1) diffing is not O(1)
/// layout. Measured on `testATapMidAnswerDoesNotStopTheFollow`, the streaming
/// view in a cell kept the app non-quiescent for 34.1s of a 26s generation
/// (main: 6.1s) — and since every XCUI query waits for idle first, the suite
/// could no longer see the app at all. See `TranscriptViewController`'s
/// trailing-view mount for where it lives now.
enum TranscriptSection: Int, Hashable, CaseIterable {
    case transcript
    /// The newest message, alone, so its `.estimated` can be the hand-off
    /// seed without changing history's 120pt guess. Off-screen items keep
    /// the estimate; that is how contentH survives the first layout when
    /// the cell is not dequeued (device 2026-08-24).
    case latest
    case tail
}

func transcriptLastMessageIndexPath(in collection: UICollectionView) -> IndexPath? {
    let latest = TranscriptSection.latest.rawValue
    if collection.numberOfSections > latest, collection.numberOfItems(inSection: latest) > 0 {
        return IndexPath(item: collection.numberOfItems(inSection: latest) - 1, section: latest)
    }
    let history = TranscriptSection.transcript.rawValue
    guard collection.numberOfSections > history else { return nil }
    let count = collection.numberOfItems(inSection: history)
    guard count > 0 else { return nil }
    return IndexPath(item: count - 1, section: history)
}

func transcriptMessageFrames(in collection: UICollectionView) -> [CGRect] {
    var frames: [CGRect] = []
    for section in [TranscriptSection.transcript, .latest] {
        let index = section.rawValue
        guard collection.numberOfSections > index else { continue }
        for item in 0..<collection.numberOfItems(inSection: index) {
            if let frame = collection.layoutAttributesForItem(at: IndexPath(item: item, section: index))?.frame {
                frames.append(frame)
            }
        }
    }
    return frames
}

/// Identity for the diffable data source. Deliberately VALUE identity (ids,
/// not `Message` objects): a SwiftData `@Model` is a reference whose contents
/// change under you, and hashing one would make the diff depend on mutation
/// timing. A message's id is stable for its whole life, which is exactly what
/// a snapshot identifier is supposed to be.
enum TranscriptItem: Hashable {
    /// The "the provider never saw the turns above this" rule, drawn before
    /// the message it precedes. Keyed by that message so inserting a turn
    /// higher up moves the rule instead of recreating every one below it.
    case freshStart(before: UUID)
    case message(UUID)
    /// D1: the exposure rule after the last message an incident may have exposed.
    case exposureDivider(after: UUID)
    case offer(UUID)
    case pending
    /// Keyed by the turn ordinal, so the card for a new turn is a NEW item and
    /// gets a freshly built cell. A dequeued cell holds the SwiftUI view it was
    /// configured with; an identity that ignored the turn would leave the
    /// previous request's numbers on screen.
    case debugInfo(turn: Int)
    /// Keyed by the error's description for the same reason: a different
    /// failure has to redraw, and it is not worth a reconfigure path when
    /// identity already says it.
    case error(String)

    var isDebugInfo: Bool {
        if case .debugInfo = self { return true }
        return false
    }
}

/// The room a failure card leaves under its question on a retry.
struct CardRoomLeft: Equatable {
    /// How long it waits for the turn: a tap may have to ask first.
    static let grace: CFTimeInterval = 1.0
    /// How much of the question stays under the title, however tall the card was.
    static let questionShown: CGFloat = 44

    let question: TranscriptItem?
    /// From the question's foot down: what is drawn there and the room, together.
    var below: CGFloat
    let since: CFTimeInterval
    /// It was cut to what the reader's own offset needs, on the first pass without the card.
    var isPlaced = false
    /// The pass already asked for, that gives back what no reply filled.
    var looksAgain: CFTimeInterval = 0
}

/// The card, at the top of whatever room its view has. A section opens or closes in SwiftUI's pass, and the view's frame
/// follows in another; `UIHostingController` centres a root of any other height than its view, so the card would move by half
/// the difference (filmed 2026-12-26). Taking the room it is offered, the root is never of another height.
struct CardAtTheTop: Layout {
    /// The height the transcript asks the card's own height with: more than any view has.
    static let measuring: CGFloat = 1_000_000

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let card = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        guard let room = proposal.height, room < Self.measuring / 2 else { return card }
        return CGSize(width: card.width, height: room)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

// MARK: - The pinning collection view

/// A collection view that can hold itself at the end of its content, or at
/// the prompt (see `TranscriptViewport`).
///
/// THE FOLLOW LIVES IN `layoutSubviews`, AFTER `super`. Anything that writes
/// `contentOffset` outside the layout pass scrolls to a position the content
/// has not been measured into yet — the near-end flash, seen on a Release
/// build. After `super` returns, the offset lands in the same CATransaction
/// as the layout that produced it.
///
/// Keep the 40ms floor (constraint 3). Pinning on every pass moves the offset
/// on every frame, and a scroll view that never settles is one XCUI never
/// calls idle — the suite stops being able to see the app at all. The floor
/// only decides how OFTEN the pin runs, so it does not weaken the rule above.
final class PinningCollectionView: UICollectionView {
    /// Every row wraps anew at another width. Told before the change, with the rows still where the reader sees them:
    /// UIKit may set either property, so both say it.
    var willChangeWidth: ((_ from: CGFloat, _ to: CGFloat) -> Void)?
    override var bounds: CGRect {
        willSet { if abs(newValue.width - bounds.width) > 0.5 { willChangeWidth?(bounds.width, newValue.width) } }
    }
    override var frame: CGRect {
        willSet { if abs(newValue.width - bounds.width) > 0.5 { willChangeWidth?(bounds.width, newValue.width) } }
    }

    /// UICollectionView validates the offset against the cells-only size it cached (the card's ink is added by hand,
    /// with no layout pass) and animates the reader back to the end without the card: that one call is refused, every
    /// other animated scroll passes (docs/LATE_CARD_FOLLOW.md, LateCardFollowUITests). Never answer it with a layout pass.
    /// The same copy, animated or not, clamping to the end it gives (ink streamed since the layout's last report): refused
    /// too (testUIKitsCopyOfTheContentSizeNeverClampsTheFollow). Nothing of ours calls this: every call is UIKit's.
    override func setContentOffset(_ offset: CGPoint, animated: Bool) {
        TranscriptSignposts.event(animated ? "offset request: uikit animated" : "offset request: uikit",
                                  contentOffset.y, offset.y)
        // UIKit's clamp of a reader the closing section's ride is bringing back there itself.
        if !isTracking, !isDragging, let glide, glide.curve == .disclosure, glide.to < glide.from,
           abs(offset.y - maxContentOffsetY) < 1 { return }
        if !isTracking, !isDragging, !isDecelerating, offset.y < contentOffset.y,
           contentOffset.y <= maxContentOffsetY + 0.5,
           let layout = collectionViewLayout as? TranscriptLayout {
            let ink = layout.trailingInk
            let cellsOnly = animated && ink > 0.5 && abs(offset.y - (maxContentOffsetY - ink)) < 1
            let truth = contentSize.height, below = adjustedContentInset.bottom - bounds.height
            let copy = layout.cachedInk.shortCopies(ink: ink).contains {
                $0 < truth - 0.5 && abs(offset.y - max(-adjustedContentInset.top, $0 + below)) < 1
            }
            if cellsOnly || copy {
                TranscriptSignposts.event("offset refused: uikit's copy", contentOffset.y, offset.y)
                #if TEEMOON_FRAME_LOG
                RowFrameLog.transcript("clamp-refused", "to=\(Int(offset.y)) off=\(Int(contentOffset.y)) "
                    + "end=\(Int(maxContentOffsetY)) ink=\(Int(ink)) told=\(Int(layout.cachedInk.ink(in: offset.y - below)))")
                #endif
                return
            }
        }
        super.setContentOffset(offset, animated: animated)
    }

    /// UIKit re-applies the size it read at the layout's last invalidation, short of the ink set by hand since: keep the
    /// ink now, never invalidate to fix it (testUIKitsCopyOfTheContentSizeNeverClampsTheFollow).
    override var contentSize: CGSize {
        get { super.contentSize }
        set {
            guard !ownSizeWrite, let layout = collectionViewLayout as? TranscriptLayout else {
                super.contentSize = newValue
                return
            }
            var size = newValue
            size.height = layout.cachedInk.height(uikit: newValue.height, ink: layout.trailingInk)
            if abs(size.height - newValue.height) > 0.25 {
                TranscriptSignposts.event("content size: uikit's copy", newValue.height, size.height)
            }
            super.contentSize = size
        }
    }

    private var ownSizeWrite = false

    /// The cells plus the stream and the card, written by the trailing pass. Never through UIKit's copy.
    func setInkedContentHeight(_ height: CGFloat) {
        ownSizeWrite = true
        contentSize = CGSize(width: contentSize.width, height: height)
        ownSizeWrite = false
    }


    /// How a pin-to-end should fire. Phase B only — while a reply still fits
    /// the viewport the follow anchors the prompt instead and never reaches
    /// here. See TranscriptViewport.
    enum PinMode: Equatable {
        /// Not following; leave the offset alone.
        case off
        /// A turn is streaming: hold the end, but no more than once per
        /// `minimumPinInterval` so the runloop gets to idle in between.
        case throttled
        /// A settle window (thread open, hand-off). Content is not growing, so
        /// the pin converges within a few passes and then stops on its own —
        /// throttling here would just make the landing slow, and would stall
        /// entirely under a synchronous `layoutIfNeeded` loop with no runloop
        /// to deliver a deferred retry (`ConversationScrollBenchmarks`).
        case immediate
    }

    /// Asked once per layout pass. Hold outranks pin; see TranscriptViewport.
    var viewport: (() -> TranscriptViewport)?

    /// The settle after a turn rides an end that moved on (0.12 s, 0.40 s past 80 pt, as on Android) and meets one
    /// that came in within the pass. Off for a thread opening: that still snaps. TranscriptHandoffTests.
    var settleGlides = false
    /// The settle's aim when it is not the end: the end still caps it. Asked once per `.immediate` pass.
    var settleTarget: (() -> CGFloat?)?
    /// While the hand-off's re-measure is still coming: the settle never pins above this, not even to the end. That end
    /// is the reply's first measure (testTheSwapsFirstMeasureNeverPullsAFollowingReaderUp).
    var settleFloor: (() -> CGFloat?)?

    /// Called after a pin actually moved the offset, so the trace can record
    /// the geometry the user is looking at rather than the one before it.
    var didPin: (() -> Void)?

    private var lastBoundsHeight: CGFloat = 0
    private var resized = false
    private var resizedLastPass = false
    private var isPinning = false
    private var lastPinTime: CFTimeInterval = 0
    private var deferredPinScheduled = false
    /// A linear follow-glide is in flight. layoutSubviews must not snap
    /// over it — that would turn every wrap back into a 22pt teleport.
    private var isGliding = false
    /// The glide in flight rides down (every ride but the keyboard's going away): its steps never go up.
    private var glideRidesDown = true
    private(set) var glide: FollowGlide?
    private var glideLink: CADisplayLink?
    /// The jump's ride holds at its start until two frames arrive on time, at most two frames (JumpToLatestTranscriptTests):
    /// a clock running through the snap's long frame spent half the ride in one step; an unbounded hold never moves on 30 Hz.
    private var glideClockPending = false
    private var lastGlideStep: CFTimeInterval = 0
    private var glideHeldFrames = 0
    private static let lateFrame: CFTimeInterval = 0.025

    /// The floor from constraint 3, in seconds. Worst case ~25 pins/s —
    /// invisible behind a stream, impossible to storm, and it leaves the
    /// runloop real gaps to go idle in.
    private static let minimumPinInterval: CFTimeInterval = 0.040

    /// `UIView.animate` of `contentOffset` from `layoutSubviews` does not
    /// interpolate — the model offset jumps on the first frame — so a glide
    /// is a display link writing `FollowGlide`'s curve, then stopping.

    /// How long a resize-driven pin takes. UIKit's keyboard animation is
    /// 0.25s; matching it by constant rather than by reading the
    /// notification keeps this to a condition on the glide that already
    /// exists, with no observer and no second animation path.
    static let resizeGlideDuration: CFTimeInterval = 0.25

    /// The offset at which the last line of content sits on the bottom edge of
    /// the viewport. Insets included: the composer is a `safeAreaInset`, so the
    /// real end of the scroll is `contentSize + bottom inset - bounds`.
    var maxContentOffsetY: CGFloat {
        let bottom = contentSize.height + adjustedContentInset.bottom - bounds.height
        return max(-adjustedContentInset.top, bottom)
    }

    /// How far the viewport is from the end, in points. Positive means there is
    /// content below the fold.
    var distanceFromEnd: CGFloat { maxContentOffsetY - contentOffset.y }

    /// Positions the trailing streaming view and sizes the space reserved for
    /// it. Runs after `super` (so `contentSize` is final) and before the pin
    /// (so the pin's target already includes it).
    var layoutTrailingView: (() -> Void)?

    /// The streaming host is a subview, not a cell, so the collection view's
    /// default accessibility container does not list it. Without this, XCUI
    /// and VoiceOver cannot see the thinking chip (or the streaming text)
    /// while a turn is in flight.
    var supplementalAccessibilityViews: [UIView] = []

    override var accessibilityElements: [Any]? {
        get {
            var elements: [Any] = []
            if let existing = super.accessibilityElements {
                elements.append(contentsOf: existing)
            } else {
                elements.append(contentsOf: visibleCells)
            }
            for view in supplementalAccessibilityViews where view.superview != nil {
                elements.append(view)
            }
            return elements
        }
        set { super.accessibilityElements = newValue }
    }

    #if DEBUG
    /// Offset at the end of every layout pass, with whether THIS pass wrote
    /// it. `didPin` alone is blind to the offset moving without us — the
    /// scroll view's own compensation when a cell above resolves, or an
    /// inset rewrite — which is the class "it stutters while I am scrolled
    /// up" lives in.
    var didLayoutPass: ((_ offset: CGFloat, _ pinned: Bool) -> Void)?
    /// Set by EVERY write of ours, cleared when reported — deliberately NOT
    /// reset at the start of a pass. The glide writes from a display link
    /// and the deferred pin from a dispatch, both BETWEEN passes; a per-pass
    /// flag calls those "unpinned" and the instrument answers its own
    /// question wrong.
    private var wroteOffsetSinceReport = false
    /// Every offset write with its reason (ours by call site, UIKit's as "other"): tests that must name a writer.
    var onOffsetWrite: ((_ why: String, _ from: CGFloat, _ to: CGFloat) -> Void)?
    #endif

    override func layoutSubviews() {
        // THE VIEWPORT RESIZED, so this pass's pin is the keyboard's, not the
        // content's. Bounds do not change while a reply streams — only the
        // keyboard, rotation and split view move them — so this cannot fire
        // on a normal follow.
        // `lastBoundsHeight > 0` excludes the FIRST layout, where the height
        // goes 0 -> full: that is a thread opening, and a thread-open snaps.
        resizedLastPass = resized
        resized = lastBoundsHeight > 0 && abs(bounds.height - lastBoundsHeight) > 0.5
        lastBoundsHeight = bounds.height
        // A run of resizes is somebody else's animation; abandon our own.
        if resized, resizedLastPass, isGliding { abandonGlide() }
        #if DEBUG
        defer {
            didLayoutPass?(contentOffset.y, wroteOffsetSinceReport)
            wroteOffsetSinceReport = false
        }
        #endif
        // Points of Interest: the pass, with the offset it started and ended at.
        let passStart = contentOffset.y, heightStart = contentSize.height
        let pass = TranscriptSignposts.begin("layout pass")
        defer {
            TranscriptSignposts.end("layout pass", pass, offset: (passStart, contentOffset.y),
                                    height: (heightStart, contentSize.height))
        }
        // The slide's own animation would carry each row from its old frame to the new one, wrapped anew (PaneSlide).
        if PaneSlide.isOn() {
            UIView.performWithoutAnimation { super.layoutSubviews(); layoutTrailingView?() }
        } else {
            super.layoutSubviews()
            layoutTrailingView?()
        }

        guard !isPinning else { return }
        switch viewport?() ?? .free {
        case .free:
            return
        case .hold(let held):
            // A HAND-OFF MUST NOT MOVE A VIEWPORT THE USER PLACED. Re-assert
            // the held offset before considering the pin: `layoutTrailingView`
            // has just resized the space the streaming view was occupying, and
            // any residual clamp lands in this pass.
            guard !isTracking, !isDragging, !isDecelerating else { return }
            let target = min(max(held, -adjustedContentInset.top), maxContentOffsetY)
            if abs(contentOffset.y - target) > 0.5 {
                isPinning = true
                let adjust = TranscriptSignposts.begin("hold adjust")
                let from = contentOffset.y
                UIView.performWithoutAnimation { writeOffset(target, "offset write: hold") }
                TranscriptSignposts.end("hold adjust", adjust, from, target)
                isPinning = false
                didPin?()
            }
            return
        case .pinToEnd(let mode):
            guard mode != .off else { return }
            applyPin(mode: mode)
        }
    }

    private func applyPin(mode: PinMode) {
        // A PIN DURING A TOUCH IS A CANCELLED GESTURE. The 50pt interruption
        // rule needs a drag to travel 50pt before it latches; pinning under
        // the finger would fight — and win — the first 50pt of every
        // scroll-away, and the user would never be able to leave the bottom.
        guard !isTracking, !isDragging, !isDecelerating else { return }

        // The settle after a turn may aim short of the end: a following reader's answer stays where it is, and only
        // what grew below it is ridden to (TranscriptViewController.handoffFollow).
        let end = maxContentOffsetY
        var target = mode == .immediate ? min(end, settleTarget?() ?? end) : end
        if mode == .immediate, let floor = settleFloor?(), target < floor { target = floor }
        // Half a point is below anything that can be seen or that a subsequent
        // layout pass would preserve; without an epsilon the pin would rewrite
        // the offset forever on sub-pixel rounding.
        guard abs(contentOffset.y - target) > 0.5 else { return }

        // A GLIDE IN FLIGHT FOLLOWS ITS TARGET ON THIS PASS, before the 40 ms floor: the floor limits writes, and a
        // re-aim writes nothing. Behind the floor a frame on an end that had come in wrote the stale aim, and the next
        // pass pulled the offset back (testAGlideNeverWritesPastTheEnd).
        // A glide past its clock lands here too, before the floor: behind it, the link's next frame wrote the old aim.
        if isGliding, let finished = glide, finished.isFinished(at: CACurrentMediaTime()) {
            writeOffset(min(finished.to, target), "offset write: glide landing")
            stopGlideLink()
            guard abs(contentOffset.y - target) > 0.5 else { return }
        }
        if isGliding, let inFlight = glide, !inFlight.isFinished(at: CACurrentMediaTime()), abs(inFlight.to - target) > 1 {
            if glideClockPending {
                glide = inFlight.retargeted(to: target, at: inFlight.start)
                glide?.start = CACurrentMediaTime()
            } else {
                glide = inFlight.retargeted(to: target, at: CACurrentMediaTime())
            }
            return
        }

        if mode == .throttled {
            let waited = CACurrentMediaTime() - lastPinTime
            guard waited >= Self.minimumPinInterval else {
                // Come back when the floor has elapsed. The DELAY is the point:
                // it hands the runloop back, which is what lets the app go idle
                // between pins. Re-arming synchronously here instead is a
                // busy-wait that spins until the wall clock advances — that was
                // the first thing tried, and it changed the measured idle wait
                // not at all, precisely because it never yielded.
                scheduleDeferredPin(after: Self.minimumPinInterval - waited)
                return
            }
        }

        lastPinTime = CACurrentMediaTime()
        var delta = target - contentOffset.y

        // A wrap grows height ~22pt. Snapping there is the "one line at a
        // time" generation scroll. Glide on `.throttled` (a live stream) and
        // on the turn's settle onto an end that moved on; a thread-open snaps.
        if isGliding {
            // A GLIDE PAST ITS OWN DURATION IS NOT A GLIDE. The link owns the
            // offset while one runs, and this branch returns — so a glide that
            // never steps swallows every later pin, permanently. That happens
            // wherever `CADisplayLink` does not fire: a test runloop is the
            // reachable case (`TranscriptHandoffTests` wedged at 129pt against
            // an expected 4,082), and it is latent for any off-window view.
            // The glide knows when it is over; ask it rather than the link.
            if let finished = glide, finished.isFinished(at: CACurrentMediaTime()) {
                // Where the link would have left it: its aim, never past the end.
                writeOffset(min(finished.to, maxContentOffsetY), "offset write: glide landing")
                stopGlideLink()
                delta = target - contentOffset.y
                guard abs(delta) > 0.5 else { return }
            } else if glide == nil {
                stopGlideLink()
            }
        }
        if isGliding {
            // A RESIZE GLIDE FOLLOWS ITS TARGET, because the target moves.
            // The end of the content shifts a little while the safe area
            // settles under the keyboard, so a glide aimed at where the end
            // WAS finishes short and the next pin yanks the difference. In
            // the recording that is the tail of the ride: a clean S-curve of
            // -1,-9,-16,-22,-26,-30,-32,-33,-33,-32,-30,-26 and then -11,
            // -25, +15 — an overshoot and a snap back. Moving `to` keeps the
            // curve and its clock, where restarting the glide would not.
            if let inFlight = glide, abs(inFlight.to - target) > 1 {
                // A spring is RE-AIMED, never restarted from rest: a restart
                // drops its velocity, the kink "looks 30fps" came from.
                // A ride still holding at its start is re-aimed from its start.
                if glideClockPending {
                    glide = inFlight.retargeted(to: target, at: inFlight.start)
                    glide?.start = CACurrentMediaTime()
                } else {
                    glide = inFlight.retargeted(to: target, at: CACurrentMediaTime())
                }
                #if TEEMOON_FRAME_LOG
                RowFrameLog.transcript("glide-retarget", "from=\(Int(inFlight.to)) to=\(Int(target)) off=\(Int(contentOffset.y)) "
                    + "size=\(Int(contentSize.height)) adj=\(Int(adjustedContentInset.bottom)) h=\(Int(bounds.height))")
                #endif
            }
            return
        }
        // A RESIZE IS THE ONE PIN THAT MAY GLIDE ON `.immediate`.
        //
        // The comment on `contentInsetAdjustmentBehavior` promised the follow
        // would RIDE the keyboard, on the reasoning that the inset change is a
        // bounds change and the pin runs at the end of every layout pass.
        // Measured on the simulator: SwiftUI delivers that bounds change in
        // ONE pass, 874 -> 539, and the pin moved the offset 335pt in 14ms
        // against a keyboard that takes ~250ms. There is nothing to ride.
        //
        // So the ride is made explicit, with the mechanism that already exists
        // for spreading an offset change over time. Not the settle's own
        // landing and not a thread-open — those still snap, because `resized`
        // is only true on the pass where the viewport itself changed size.
        //
        // ONLY A RESIZE THAT JUMPS. On dismissal SwiftUI animates the bounds
        // itself, in steps (device: 539 -> 615 -> 649 -> 874), and starting a
        // fresh 0.25s glide on each one retargets the last: the ride took
        // 890-917ms against a ~250ms keyboard. When the previous pass also
        // resized we are already riding a real animation, so snap and let it
        // carry us.
        // Reduce Motion: no glides; the explicit pin below snaps instead.
        let glides = !UIAccessibility.isReduceMotionEnabled
        if glides, resized, !resizedLastPass, abs(delta) > FollowGlide.startThreshold {
            startGlide(kind: "resize", FollowGlide(from: contentOffset.y, to: target, start: CACurrentMediaTime(),
                                   duration: Self.resizeGlideDuration))
            return
        }
        if glides, settleGlides, mode == .immediate, delta > FollowGlide.startThreshold {
            startGlide(kind: "settle", .settle(from: contentOffset.y, to: target, start: CACurrentMediaTime()))
            return
        }
        if glides, FollowGlide.shouldStart(delta: delta, mode: mode) {
            startGlide(kind: "follow", .pin(from: contentOffset.y, to: target, start: CACurrentMediaTime()))
            return
        }

        isPinning = true
        // EXPLICITLY UNANIMATED, not merely "assigned rather than animated".
        //
        // `contentOffset = ` is documented as equivalent to
        // `setContentOffset(_:animated: false)`, but that is only true when no
        // implicit action is in scope. This runs inside a layout pass that can
        // be nested in a transaction SwiftUI opened — the streaming view alone
        // carries two `.animation(.spring…)` modifiers and the hand-off runs a
        // `withAnimation` — and an inherited action would turn every pin into a
        // 0.3s spring. That is the pre-anchor chase all over again: interrupted
        // springs restarting on every token are exactly what made the follow
        // ride unevenly.
        let adjust = TranscriptSignposts.begin("follow adjust")
        let from = contentOffset.y
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            #if DEBUG
            wroteOffsetSinceReport = true
            #endif
            TranscriptSignposts.event("offset write: pin", contentOffset.y, target)
            #if DEBUG
            onOffsetWrite?("pin", contentOffset.y, target)
            #endif
            ownWrite = true
            contentOffset.y = target
            ownWrite = false
            CATransaction.commit()
        }
        TranscriptSignposts.end("follow adjust", adjust, from, target)
        isPinning = false
        didPin?()
    }

    /// The jump's ride, as `JumpPlan` says: far, the rows built a frame at a time out of sight (`JumpBuildAhead`), then a
    /// snap a screen above the end and a glide from rest of the last screen;
    /// near, the glide; Reduce Motion, one snap. Pins while it flies re-aim it (the end moves as rows realise). Never aim
    /// it at a row: the end includes the reserve. Returns how long the ride takes (0: a snap or nothing to do).
    @discardableResult
    func glideToEnd() -> CFTimeInterval {
        let from = contentOffset.y
        let plan = JumpPlan.make(offset: from, end: maxContentOffsetY, viewport: bounds.height,
                                 reduceMotion: UIAccessibility.isReduceMotionEnabled)
        guard plan.snapTo != nil || plan.glideFrom != nil else { return 0 }
        stopGlideLink()
        guard plan.glideFrom != nil else {
            writeOffset(plan.end, "offset write: jump snap")
            setNeedsLayout()
            return 0
        }
        let jump = "from \(TranscriptSignposts.number(from)) to \(TranscriptSignposts.number(plan.end))"
        jumpInterval = Self.signposter.beginInterval("jump", "\(jump, privacy: .public)")
        // The ride is in flight first, or the follow's pin in these layouts puts the offset back on the end.
        startGlide(kind: "jump", JumpPlan.ride(from: from, to: plan.end, start: CACurrentMediaTime()))
        glideClockPending = true; glideHeldFrames = 0; lastGlideStep = 0
        if plan.snapTo != nil {
            beginBuildAhead()
            return JumpPlan.duration + Double(JumpBuildAhead.frameCount) / 60
        }
        // Near: build the ride's rows here, not under the moving glide: the last screen, then the start's.
        writeOffset(plan.end, "offset write: jump lay out end")
        layoutIfNeeded()
        let start = layOutRideStart(from: from, far: plan.snapTo != nil)
        let ride = JumpPlan.ride(from: start, to: maxContentOffsetY, start: CACurrentMediaTime())
        glide = ride
        return ride.duration
    }

    /// The ride with a card section the reader opened, or back from past the end with one they closed, on the section's
    /// clock and curve; Reduce Motion: one step. `y` is worked out once, from the card's final height. No pin runs
    /// meanwhile; a drag cancels it as any glide.
    func rideWithTheSection(to y: CGFloat) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            moveOffset(to: y, "offset write: card section")
            return
        }
        startGlide(kind: "section", .disclosure(from: contentOffset.y, to: y, start: CACurrentMediaTime()))
    }

    /// Writes the ride's start (far: a screen above the end; near: `from`) and lays it out, re-aimed until the end holds.
    private func layOutRideStart(from: CGFloat, far: Bool) -> CGFloat {
        var start = from
        for _ in 0..<4 {
            let end = maxContentOffsetY
            start = far ? end - bounds.height * JumpToLatestGeometry.glideScreens : min(from, end)
            writeOffset(start, "offset write: jump ride start")
            layoutIfNeeded()
            if abs(maxContentOffsetY - end) < 0.5 { break }
        }
        return start
    }

    /// A far jump's build (JumpBuildAhead): the link climbs the hidden offset a step a frame under `buildCover`.
    private var buildAhead: JumpBuildAhead?
    private var buildCover: UIView?
    var isBuildingAhead: Bool { buildAhead != nil }

    /// Covers the screen with a still copy of itself and hides the rows behind it. Never lay out the landing in this
    /// frame: that is the two-screen frame the build exists to split.
    private func beginBuildAhead() {
        let cover = snapshotView(afterScreenUpdates: false) ?? UIView()
        cover.frame = frame
        cover.isUserInteractionEnabled = false
        superview?.insertSubview(cover, aboveSubview: self)
        buildCover = cover
        UIView.performWithoutAnimation { alpha = 0 }
        buildAhead = JumpBuildAhead(viewport: bounds.height)
    }

    /// One frame of the build; on the landed one, shows the rows and starts the ride from rest at `now`.
    private func stepBuildAhead(at now: CFTimeInterval) {
        guard var build = buildAhead else { return }
        let step = build.next(end: maxContentOffsetY)
        buildAhead = build
        writeOffset(step.offset, "offset write: jump build ahead")
        layoutIfNeeded()
        guard step.landed else { return }
        let start = layOutRideStart(from: contentOffset.y, far: true)
        endBuildAhead()
        glide = JumpPlan.ride(from: start, to: maxContentOffsetY, start: now)
        glideClockPending = true; glideHeldFrames = 0; lastGlideStep = 0
        didPin?()
    }

    private func endBuildAhead() {
        guard buildAhead != nil || buildCover != nil else { return }
        buildAhead = nil
        UIView.performWithoutAnimation { alpha = 1 }
        buildCover?.removeFromSuperview()
        buildCover = nil
    }

    static let signposter = TranscriptSignposts.poster
    private var jumpInterval: OSSignpostIntervalState?

    /// Stops a glide WITHOUT writing its position.
    ///
    /// Every glide is aimed at the end of the content, so for a reader who has
    /// left the end there is nothing there worth landing on — and `cancelGlide`
    /// would write that aim into `contentOffset`, which is the follow moving
    /// someone who asked not to be followed. (In a test runloop, where the
    /// display link never ran, that write is the glide's ORIGINAL target: a
    /// position thousands of points stale.)
    func abandonGlide() {
        stopGlideLink()
    }

    /// A finger on the transcript outranks the glide. Called from
    /// `scrollViewWillBeginDragging` so the animation cannot fight the drag.
    func cancelGlide() {
        guard isGliding else { return }
        if let y = glide?.offset(at: CACurrentMediaTime()) {
            writeOffset(y, "offset write: glide cancelled")
        }
        stopGlideLink()
    }

    /// Only called with no glide in flight; one in flight is re-aimed in `applyPin`.
    private func startGlide(kind: StaticString, _ next: FollowGlide) {
        #if TEEMOON_FRAME_LOG
        RowFrameLog.glideKind = "\(kind)"
        RowFrameLog.transcript("glide", "kind=\(kind) from=\(Int(next.from)) to=\(Int(next.to)) dur=\(Int(next.duration * 1000)) "
            + "off=\(Int(contentOffset.y)) size=\(Int(contentSize.height)) inset=\(Int(contentInset.bottom)) h=\(Int(bounds.height))")
        #endif
        glide = next
        glideRidesDown = next.to >= next.from
        #if DEBUG
        StreamTrace.event("[glide] from=\(Int(next.from)) to=\(Int(next.to)) "
            + "dur=\(Int(next.duration * 1000)) eased=\(next.eased ? 1 : 0) "
            + "restart=\(isGliding ? 1 : 0)")
        #endif
        isGliding = true
        if glideLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(stepGlide(_:)))
            // THE SAME OPT-IN `DisplayLinkPacer` MAKES, for the same reason.
            // Without it iOS clamps the link to 60 on a ProMotion phone, so
            // the glide steps every OTHER frame of a 120Hz keyboard
            // animation and the ride reads as judder. `Info.plist` already
            // carries `CADisableMinimumFrameDurationOnPhone`.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120,
                                                            preferred: 120)
            link.add(to: .main, forMode: .common)
            glideLink = link
        }
    }

    /// Sampled at the frame's display time, never the callback's: a callback run late in one frame and early in the
    /// next drew two frames of the ride in one (trace/jump-snap-after, 2026-12-03: a 128 pt step between 51 and 70).
    @objc private func stepGlide(_ link: CADisplayLink) {
        #if TEEMOON_FRAME_LOG
        let begun = CACurrentMediaTime()
        #endif
        stepGlide(at: link.targetTimestamp)
        #if TEEMOON_FRAME_LOG
        RowFrameLog.glideFrame(link, work: CACurrentMediaTime() - begun)
        #endif
    }

    /// One display-link frame of the glide at `now` (internal: tests play the frames the link never fires there).
    func stepGlide(at now: CFTimeInterval) {
        guard var glide else {
            stopGlideLink()
            return
        }
        if buildAhead != nil {
            stepBuildAhead(at: now)
            return
        }
        if glideClockPending {
            if glideHeldFrames < 2, lastGlideStep == 0 || now - lastGlideStep > Self.lateFrame {
                glide.start = now
                self.glide = glide
                glideHeldFrames += 1
            } else {
                glideClockPending = false
            }
            lastGlideStep = now
        }
        let adjust = TranscriptSignposts.begin("glide step")
        let from = contentOffset.y
        // THE AIM NEVER OUTRUNS THE END. An end that came in since the last pass re-aims the glide here, from where it
        // is (a re-aim, never a plateau: a clamp under a stale aim stopped the send's ride short, 0324801), and no
        // frame lands past it (testAGlideNeverWritesPastTheEnd). An end that moves on is re-aimed by the pass.
        let end = maxContentOffsetY
        if glide.to > end + 0.5 {
            glide = glide.retargeted(to: end, at: now)
            self.glide = glide
        }
        // A RIDE DOWN NEVER STEPS UP: an offset written ahead of the curve (the hand-off anchor, UIKit's compensation)
        // is held until the curve passes it (testAGlideDownNeverStepsUp). An end that came in above it still wins.
        // The ride back from past the end, with a section that closes, starts beyond it.
        let backWithTheSection = glide.curve == .disclosure && glide.to < glide.from
        var y = backWithTheSection ? glide.offset(at: now) : min(glide.offset(at: now), end)
        if glideRidesDown, y < from, from <= end { y = from }
        writeOffset(y, "offset write: glide step")
        TranscriptSignposts.end("glide step", adjust, from, contentOffset.y)
        didPin?()
        if glide.isFinished(at: now) {
            stopGlideLink()
            setNeedsLayout()
        }
    }

    /// Every write of ours, named on the trace (Points of Interest event, from/to).
    private func writeOffset(_ y: CGFloat, _ why: StaticString = "offset write: transcript") {
        #if DEBUG
        wroteOffsetSinceReport = true
        #endif
        TranscriptSignposts.event(why, contentOffset.y, y)
        #if DEBUG
        onOffsetWrite?("\(why)", contentOffset.y, y)
        #endif
        ownWrite = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentOffset.y = y
        CATransaction.commit()
        ownWrite = false
    }

    /// An offset write the controller makes for a reason of its own: signposted under that reason.
    func moveOffset(to y: CGFloat, _ why: StaticString) {
        UIView.performWithoutAnimation { writeOffset(y, why) }
    }

    /// Set while this class writes the offset; every other write is signposted by the observer below.
    private var ownWrite = false

    /// EVERY OFFSET WRITE IS ON THE TRACE: ours are intervals at their call sites; this names the rest —
    /// UIKit's own (self-sizing compensation, clamping, the deep link's set) and the finger's.
    override var contentOffset: CGPoint {
        didSet {
            guard !ownWrite, abs(contentOffset.y - oldValue.y) > 0.25 else { return }
            if isTracking || isDragging || isDecelerating {
                TranscriptSignposts.event("offset write: scroll", oldValue.y, contentOffset.y)
            } else {
                TranscriptSignposts.event("offset write: other", oldValue.y, contentOffset.y)
                #if DEBUG
                onOffsetWrite?("other (uikit)", oldValue.y, contentOffset.y)
                #endif
                uncommandedShift += contentOffset.y - oldValue.y
            }
        }
    }

    /// What UIKit moved the offset by on its own since the last take: chiefly its compensation when a row above the
    /// viewport changes height (the fold, the prompt re-measured), which keeps the content still by itself.
    private var uncommandedShift: CGFloat = 0

    func takeUncommandedShift() -> CGFloat {
        defer { uncommandedShift = 0 }
        return uncommandedShift
    }

    /// An up-move of UIKit's that the controller has already undone: never answer it twice. Only what is still recorded.
    func forgiveUncommandedShift(_ dy: CGFloat) {
        uncommandedShift -= max(dy, min(0, uncommandedShift))
    }

    private func stopGlideLink() {
        // A build cut short (a resize, a second tap) lands where the tap asked: the end, shown.
        if buildAhead != nil {
            endBuildAhead()
            writeOffset(maxContentOffsetY, "offset write: build cut short")
            setNeedsLayout()
        }
        if let jumpInterval { Self.signposter.endInterval("jump", jumpInterval) }
        jumpInterval = nil
        glideLink?.invalidate()
        glideLink = nil
        #if TEEMOON_FRAME_LOG
        RowFrameLog.glideEnded()
        #endif
        glide = nil
        isGliding = false
        glideClockPending = false
        lastGlideStep = 0
        glideHeldFrames = 0
    }

    deinit {
        glideLink?.invalidate()
    }

    /// One outstanding retry at a time — a queue of them would be the storm
    /// this exists to prevent.
    private func scheduleDeferredPin(after delay: CFTimeInterval) {
        guard !deferredPinScheduled else { return }
        deferredPinScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.deferredPinScheduled = false
            self.setNeedsLayout()
        }
    }
}

// MARK: - The controller

/// Hosts the collection view and owns the follow state machine.
@MainActor
/// The cells' layout, with the stream and the card counted in its content size: iOS 26's top edge effect shows only
/// over `contentSize`, and a reply held in the inset ran sharp through the bar. Never invalidate it to move `trailingInk`.
final class TranscriptLayout: UICollectionViewCompositionalLayout {
    /// The streaming view and the card below the cells (pt): set by `layoutStreamingView`, nothing else.
    var trailingInk: CGFloat = 0
    /// Every height UIKit was told, with its ink (PinningCollectionView.contentSize). Only UIKit reads
    /// `collectionViewContentSize`; ours is `cellsHeight`.
    private(set) var cachedInk = TranscriptCachedInk()
    /// Where the cells end: the stream and the card start here.
    var cellsHeight: CGFloat { super.collectionViewContentSize.height }
    /// Asked before a full invalidation (a forced one, a trait or size change): it re-estimates every off-screen row,
    /// so the controller holds the reader's row through it. Never on a data-source apply.
    var willInvalidateEverything: (() -> Void)?

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        if context.invalidateEverything, !context.invalidateDataSourceCounts { willInvalidateEverything?() }
        super.invalidateLayout(with: context)
    }
    override var collectionViewContentSize: CGSize {
        var size = super.collectionViewContentSize
        size.height += trailingInk
        cachedInk.read(height: size.height, ink: trailingInk)
        return size
    }
}

final class TranscriptViewController: UIViewController {

    // MARK: State pushed in from SwiftUI

    var rowBuilder: (TranscriptItem) -> AnyView = { _ in AnyView(EmptyView()) }
    private(set) var isGenerating = false
    private(set) var threadID = UUID()

    /// Raised when the follow's interruption state changes because of something
    /// the user did. The host writes it back into `ChatGeneration` — which is
    /// still the source of truth across components, so the streaming view and
    /// the tests keep reading the flag they always read.
    var onInterruptionChanged: ((Bool) -> Void)?

    // MARK: Follow state

    /// Whether the user has scrolled away from the end FOR THIS TURN. Mirrors
    /// `llm.scrollInterrupted`; the mirror exists so the scroll callbacks can
    /// read it without a SwiftUI round trip.
    private var interrupted = false
    /// Where the drag began: a fling's travel is measured from here. Never a distance from the end (the pin is off under
    /// a finger, so the stream alone moves the end away), and never the offset under a finger (TranscriptScrollAway).
    private var dragAnchorY: CGFloat = 0
    /// The last drag's release moved toward the history (`TranscriptScrollAway.momentum`).
    private var flungTowardHistory = false
    private var isUserDriving = false
    /// A drag has to travel this far before it counts as leaving the end.
    /// Pinned from both sides: `testASmallDragUnderTheThresholdDoesNotStop-
    /// TheFollow` (~30pt, must not latch) and
    /// `testScrollingAwayMidAnswerStopsTheFollow` (a full page, must latch).
    private static let interruptionThreshold = TranscriptViewport.interruptionThreshold

    /// A window during which the transcript holds the end of its content even
    /// though nothing is generating. Two uses, both of them "the layout is
    /// still resolving and the user has not asked for anything else yet":
    /// opening a thread, and the hand-off at the end of a turn.
    private var settleDeadline: CFTimeInterval = 0

    /// The settle's mirror image, for a turn the reader walked away from:
    /// the hand-off moves the end of the scrollable content, and the clamp
    /// that follows lands on the top of the new reply. `hold` re-asserts
    /// their place through it, expiring on its own; the first touch wins.
    ///
    /// It holds an OFFSET AND NOTHING ELSE. Propping the scrollable end up
    /// with reserved inset instead reserves a band with nothing drawn in it
    /// — constraint 9, and `TranscriptHandoffTests`.
    private var hold: CGFloat?
    private var holdDeadline: CFTimeInterval = 0
    /// The row under the reader's eye when the hold was armed; outranks `hold` while it resolves.
    private var holdAnchor: TranscriptHandoffAnchor?
    /// The live reply's counted height, and the hand-off's reserve after it (TranscriptStreamInk).
    private var streamInk = TranscriptStreamInk()
    /// The reply the last hand-off put in `.latest`; the reserve is its alone.
    private var handoffReply: TranscriptItem?
    /// Where a following reader's follow was headed when the turn ended (a glide's aim, else the offset).
    private var followAimAtTurnEnd: CGFloat?
    /// A following reader through the hand-off: `aim` is their offset against the stream that started at `streamTop`;
    /// `applied` is the anchored offset already written. Ends on a drag, a send, a thread change, or after `until`.
    private struct HandoffFollow {
        let aim: CGFloat
        let streamTop: CGFloat
        var applied: CGFloat
        let until: CFTimeInterval
    }
    private var handoffFollow: HandoffFollow?
    /// The hand-off's re-measure (`handoffReconfigure`) has run. Until it has, and until the layout has taken the reply's
    /// measured height, the end is the reply's first measure: never pin a following reader to it.
    private var handoffRemeasured = true
    /// "frame commit" / "frame" signposts from the swap through the re-measure and the settle (Points of Interest only).
    private let frameCommits = TranscriptFrameCommits()
    /// A theme change's reflow keeps the bottom still (TranscriptReflowHold) until the layout settles; a drag ends it.
    private var reflowHold: TranscriptReflowHold?
    /// The bottom inset when the hold began: kept while it or the theme row lasts, so a hovered font that eats the
    /// reply's slack never clamps the end. Never drop it while the row is open.
    private var reflowInsetFloor: CGFloat?

    /// Jump to the latest message (JumpToLatest.swift): the rule, and the fade and button it shows.
    private var jump = JumpToLatestState()
    private lazy var jumpLayer = JumpToLatestLayer(onTap: { [weak self] in self?.jumpToLatest() })
    /// Whether the jump is available (scrolled up past the threshold), whoever offers it.
    var isJumpToLatestShown: Bool { jump.visible }
    /// Whether the plain chevron shows: only when no jump character takes the jump.
    var isJumpChevronShown: Bool { jumpLayer.isShown }
    /// The chat's jump character (ChatView), or nil: the theme has none, or a trust screen is up. With one, the
    /// character is the jump and the chevron never shows beside it (the maintainer 2026-12-01).
    var jumpCharacter: JumpCharacterModel? {
        didSet {
            guard jumpCharacter !== oldValue else { return }
            jumpCharacter?.performJump = { [weak self] in self?.jumpToLatest() }
            publishJump(animated: false)
            watchThemeRow()
        }
    }

    /// The row's close ends the inset floor (`reflowInsetFloor`) on a pass of its own.
    private func watchThemeRow() {
        guard let model = jumpCharacter else { return }
        withObservationTracking { _ = model.row == nil } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.jumpCharacter === model else { return }
                if model.row == nil, self.reflowInsetFloor != nil { self.collectionView.setNeedsLayout() }
                self.watchThemeRow()
            }
        }
    }

    /// The jump's availability to whichever control offers it: the character, else the chevron.
    private func publishJump(animated: Bool) {
        if let jumpCharacter, jumpCharacter.jumpAvailable != jump.visible { jumpCharacter.jumpAvailable = jump.visible }
        jumpLayer.setShown(jump.visible && jumpCharacter == nil, animated: animated)
    }

    // MARK: Views

    private lazy var collectionView: PinningCollectionView = {
        let view = PinningCollectionView(frame: .zero, collectionViewLayout: makeLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        // NAMED, because `app.scrollViews.firstMatch` is not a way to find a
        // transcript. It never was: a reply containing a table puts Textual's
        // horizontal `Overflow` scroll view in the tree, and on the runs where
        // one is on screen that is what `firstMatch` returns — a UI test then
        // swipes a table sideways and reports on the transcript. The UIKit
        // transcript makes the miss total rather than intermittent (a
        // collection view is not a ScrollView to XCUI at all), which is how
        // the latent bug surfaced. See `XCUIApplication.transcript`.
        view.accessibilityIdentifier = "chat.transcript"
        // The top is the system's soft effect, sized by the bar's items (Claude's top); never our band over it.
        // The bottom stays the composer band (`ChatChrome`).
        view.topEdgeEffect.style = .soft
        view.topEdgeEffect.isHidden = false
        view.bottomEdgeEffect.isHidden = true
        // The composer is a `safeAreaInset` and the keyboard raises it. Letting
        // the scroll view adjust for the safe area is what makes constraint 7
        // free: the inset change is a bounds change, a bounds change is a
        // layout pass, and the pin runs at the end of every layout pass — so
        // the follow RIDES the keyboard instead of fighting it.
        view.contentInsetAdjustmentBehavior = .always
        view.keyboardDismissMode = .interactive
        view.delegate = self
        view.viewport = { [weak self] in self?.layoutPassIntent() ?? .free }
        view.settleTarget = { [weak self] in self?.followSettleTarget() }
        view.settleFloor = { [weak self] in self?.followSettleFloor() }
        view.layoutTrailingView = { [weak self] in
            self?.layoutStreamingView()
            self?.updateJumpToLatest()
        }
        view.willChangeWidth = { [weak self] in self?.widthWillChange(from: $0, to: $1) }
        #if DEBUG
        view.didPin = { [weak self] in self?.recordGeometry() }
        view.didLayoutPass = { [weak self] offset, pinned in
            self?.recordUnpinnedMotion(offset: offset, pinned: pinned)
        }
        #endif
        return view
    }()

    /// Viewport-fixed fades, siblings of the collection view: never a `layer.mask` on the scroll layer (it follows
    /// `contentOffset` and blanks the app). On iOS 26 the top one shows only under Reduce Transparency.
    /// The theme's ground and pattern, drawn into the fades (ChatBackdrop); nil: they dim to the plain ground.
    var backdropSource: ChatBackdrop.Source? {
        didSet { if backdropSource != oldValue { updateBackdrop() } }
    }
    /// The top and bottom fades' crops of the backdrop (GlassEdgeFadeView.backdropCrop).
    var fadeBackdropCrops: [CGRect?] { [topFadeView, bottomFadeView].map(\.backdropCrop) }
    private var backdropKey: (source: ChatBackdrop.Source, size: CGSize, scale: CGFloat)?
    private var backdropImage: UIImage?
    /// The row's slide comes back to themes it passed; each is drawn once per window size.
    private var renderedBackdrops: [(source: ChatBackdrop.Source, size: CGSize, scale: CGFloat, image: UIImage?)] = []

    /// Renders only when the theme, the mode or the window changes; every layout pass only re-points the crops.
    private func updateBackdrop() {
        guard let window = view.window, let source = backdropSource else {
            backdropKey = nil
            backdropImage = nil
            for v in [topFadeView, bottomFadeView] { v.setBackdrop(nil, frameInImage: .zero) }
            return
        }
        let size = window.bounds.size, scale = window.screen.scale
        if backdropKey?.source != source || backdropKey?.size != size || backdropKey?.scale != scale {
            backdropKey = (source, size, scale)
            if renderedBackdrops.first?.size != size || renderedBackdrops.first?.scale != scale { renderedBackdrops = [] }
            if let kept = renderedBackdrops.first(where: { $0.source == source }) {
                backdropImage = kept.image
            } else {
                backdropImage = ChatBackdrop.render(source, size: size, scale: scale)
                renderedBackdrops.append((source, size, scale, backdropImage))
                if renderedBackdrops.count > 16 { renderedBackdrops.removeFirst() }
            }
        }
        for v in [topFadeView, bottomFadeView] { v.setBackdrop(backdropImage, frameInImage: v.convert(v.bounds, to: window)) }
    }

    private let topFadeView = GlassEdgeFadeView(edge: .top)
    private let bottomFadeView = GlassEdgeFadeView(edge: .bottom)
    var groundTheme: ThemeID = .teemoon
    /// The theme's ground, for the fades (they dim toward it).
    var ground: UIColor = ThemeTokens.default.uiGround {
        didSet { for v in [topFadeView, bottomFadeView] { v.ground = ground } }
    }
    var chrome = ChatChrome(bottom: ChatFadeBand(chipTop: 16, chipBottom: 60, insetHeight: 132)) {
        didSet {
            bottomChromeInset = chrome.bottom.insetHeight - chrome.bottom.endTrim
            updateFadeOverlays()
        }
    }

    private var dataSource: UICollectionViewDiffableDataSource<TranscriptSection, TranscriptItem>!

    /// Plain cells over a list configuration, on purpose. A
    /// `UICollectionViewListCell` brings separators, accessories and a
    /// background configuration this transcript draws none of, and
    /// `ConversationScrollBenchmarks` counts exactly that — layers and gesture
    /// recognisers behind the scroll view. `UIHostingConfiguration` works on
    /// any cell, so the list appearance buys nothing here and costs a census.
    ///
    /// `.latest` uses the cached seed as its estimate so an off-screen reply
    /// still contributes its height. History stays `.estimated(120)` and
    /// self-sizes; cache-absolute frames froze every cell at 120pt.
    private func makeLayout() -> TranscriptLayout {
        let layout = TranscriptLayout { [weak self] sectionIndex, _ in
            let height: NSCollectionLayoutDimension
            if sectionIndex == TranscriptSection.latest.rawValue {
                let estimate = max(self?.latestEstimate ?? 120, 1)
                // Absolute only while we have a real seed. `.estimated(6483)`
                // was replaced by an unfitted ~400pt self-size (device:
                // 14674→8524 with latestEst already 6483). History and a
                // default last row stay estimated so they can shrink.
                // A retried question's height is one the row reported itself: it stays free to change (a rotation).
                height = self?.latestIsRetriedQuestion == true ? .estimated(estimate)
                    : estimate > 120 ? .absolute(estimate) : .estimated(120)
            } else {
                height = .estimated(120)
            }
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                              heightDimension: height)
            let item = NSCollectionLayoutItem(layoutSize: size)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
            return NSCollectionLayoutSection(group: group)
        }
        layout.willInvalidateEverything = { [weak self] in self?.holdReaderThroughFullInvalidation() }
        return layout
    }

    /// viewDidLoad has run: the collection view and its data source exist. UIKit invalidates while making them.
    private var isLoaded = false

    /// A full invalidation re-estimates the rows off screen (120 pt): the reflow hold keeps the reader's row where it
    /// was. Not while the open's settle, a hand-off hold or the follow own the offset, and not before rows exist.
    private func holdReaderThroughFullInvalidation() {
        guard isLoaded, collectionView.window != nil, !collectionView.visibleCells.isEmpty, !isFollowingStream,
              settleDeadline <= CACurrentMediaTime(), hold == nil, handoffFollow == nil else { return }
        holdBottomThroughReflow()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(collectionView)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let registration = UICollectionView.CellRegistration<UICollectionViewCell, TranscriptItem> {
            [weak self] cell, _, item in
            guard let self else { return }
            TranscriptCellBuilds.count += 1
            // Last self-sized height for this identity, if we have one.
            // minSize only: the cell can still grow. Not a correction loop —
            // we never compare and invalidate. Stops a just-finished reply
            // from appearing at the 120pt estimate, painting its prose over
            // the next row, then jumping when Textual reports its real height.
            var hosting = UIHostingConfiguration {
                self.rowBuilder(item)
                    .modifier(StillWhilePanesSlide())
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if height > 1 { TranscriptRowHeightCache.store(height, for: item) }
                        let isLatest = self.dataSource.snapshot()
                            .itemIdentifiers(inSection: .latest).first == item
                        guard isLatest else { return }
                        if let relax = self.handoffItemToRelax, relax == item {
                            // Ignore unfitted first measures while the seed
                            // is holding contentH.
                            if height >= self.latestEstimate * 0.5 {
                                self.handoffItemToRelax = nil
                                self.latestEstimate = height
                                self.refreshLatestSection()
                            }
                        } else if self.handoffItemToRelax == nil,
                                  TranscriptHandoffSizing.takesMeasure(estimate: self.latestEstimate, measured: height) {
                            let before = self.latestEstimate
                            self.latestEstimate = max(height, 1)
                            // ONLY WHEN THE SECTION'S DIMENSION CAN ACTUALLY
                            // MOVE. Below the 120pt threshold `makeLayout`
                            // returns `.estimated(120)` either way, so a
                            // refresh would re-apply the snapshot for no
                            // change — mid-turn `.latest` is the user's
                            // question row, which is exactly that case. A
                            // steady-state apply during a turn is what
                            // `apply`'s own guard exists to prevent. The
                            // dimension moves when EITHER side is above
                            // the threshold: a row measuring 75pt under a
                            // section still answering `.absolute(1170)`
                            // needs the re-ask (device 2026-09-08).
                            if max(before, height) > 120 {
                                self.refreshLatestSection()
                            }
                        }
                    }
            }
            .margins(.all, 0)
            if let remembered = TranscriptRowHeightCache.height(for: item) {
                hosting = hosting.minSize(width: 0, height: remembered)
            }
            cell.contentConfiguration = hosting
            cell.backgroundConfiguration = .clear()
            // Hosting views do not clip. A 120pt estimate with a 2,000pt
            // body would otherwise draw through the cells below it.
            cell.clipsToBounds = true
            cell.contentView.clipsToBounds = true
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) {
            collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration,
                                                         for: indexPath, item: item)
        }

        installTextSelectionDismissal()
        installFadeOverlays()
        isLoaded = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateFadeOverlays()
        updateBackdrop()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The title block is a toolbar item; it can mount after the
        // first layout. Re-measure so the top overlay is not left at 0.
        cachedTitleBlock = nil
        updateFadeOverlays()
        updateBackdrop()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateFadeOverlays()
    }

    /// Top and bottom dissolves. Both are siblings of the collection view.
    private func installFadeOverlays() {
        view.addSubview(topFadeView)
        view.addSubview(bottomFadeView)
        jumpLayer.install(in: self)
        NotificationCenter.default.addObserver(forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFadeOverlays() }
        }
    }

    /// Everything `updateFadeOverlays` reads. Unchanged inputs, no work.
    private struct FadeOverlayInputs: Equatable {
        var bounds: CGRect
        var titleMaxY: CGFloat
        var controlsMaxY: CGFloat
        var chrome: ChatChrome
        var home: CGFloat
        var reduceTransparency: Bool
        var fontScale: CGFloat
    }
    private var lastFadeInputs: FadeOverlayInputs?

    private func updateFadeOverlays() {
        // SwiftUI re-applies its own edge settings to a representable's scroll view: re-assert ours every pass.
        collectionView.topEdgeEffect.style = .soft
        collectionView.topEdgeEffect.isHidden = false
        collectionView.bottomEdgeEffect.isHidden = true
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        let typeSize = DynamicTypeSize(traitCollection.preferredContentSizeCategory) ?? .large
        jumpLayer.layout(bounds: bounds,
                         panelTop: JumpToLatestGeometry.panelTop(viewHeight: bounds.height, home: fadeHomeInset,
                                                                 band: chrome.bottom),
                         fontScale: JumpToLatestGeometry.fontScale(typeSize))
        // THIS RUNS ON EVERY LAYOUT PASS, AND ALMOST NEVER HAS WORK TO DO.
        // Rebuilding two `CAGradientLayer` colour arrays and re-masking a
        // `UIVisualEffectView` is not free at 120Hz: a keyboard glide is ~31
        // passes, and the recording of one shows the render falling behind
        // the offset (frames moving 32px, then 4, then 32). The inputs are a
        // measured title, the bounds and the chrome — none of which change
        // while an offset animates.
        let measuredTitle = measuredTitleMaxY()
        let inputs = FadeOverlayInputs(bounds: bounds, titleMaxY: measuredTitle, controlsMaxY: measuredControlsMaxY(),
                                       chrome: chrome, home: fadeHomeInset,
                                       reduceTransparency: UIAccessibility.isReduceTransparencyEnabled,
                                       fontScale: JumpToLatestGeometry.fontScale(typeSize))
        guard inputs != lastFadeInputs else { return }
        lastFadeInputs = inputs
        // The top runs out below the controls' bottom: never size it from `measuredTitle`, the bar's box runs ~10 pt below.
        let rt = inputs.reduceTransparency
        let titleH = rt ? chrome.topChromeHeight(titleMaxYInCanvas: measuredTitle) : inputs.controlsMaxY
        let topH = rt ? chrome.topOverlayHeight(titleMaxYInCanvas: measuredTitle)
                      : ChatGlassFade.topOverlayHeight(controlsBottom: inputs.controlsMaxY, fontScale: inputs.fontScale)
        // The system effect draws the top; this band is Reduce Transparency's ground only.
        if !rt {
            topFadeView.isHidden = true
        } else if topH > 1 {
            topFadeView.isHidden = false
            topFadeView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: topH)
            topFadeView.setStops(ChatGlassFade.topStops(titleHeight: titleH, fontScale: inputs.fontScale, reduceTransparency: rt))
            topFadeView.radius = ChatGlassFade.topBlurRadius(fontScale: inputs.fontScale)
        } else {
            topFadeView.isHidden = true
        }
        let home = inputs.home
        let band = chrome.bottom
        let bottomH = band.overlayHeight(homeIndicator: home)
        bottomFadeView.frame = CGRect(x: 0, y: bounds.height - bottomH,
                                      width: bounds.width, height: bottomH)
        bottomFadeView.setStops(ChatGlassFade.bottomStops(ramp: band.ramp, hidden: band.hidden, home: home,
                                                          reduceTransparency: inputs.reduceTransparency))
    }

    // MARK: Snapshot

    /// Rows of the last apply that fade in when their cell shows.
    private var arriving: Set<TranscriptItem> = []
    private var lastApplied: (transcript: [TranscriptItem], tail: [TranscriptItem])?

    /// Applies the transcript. Unanimated except for the debug-card reveal
    /// (see `TranscriptApplyPolicy`). Never during a turn's steady state —
    /// the only snapshots a generating thread applies are the tail's own
    /// state changes (pending → streaming → the finished message).
    func apply(transcript: [TranscriptItem], tail: [TranscriptItem], threadChanged: Bool) {
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript("apply", "items=\(transcript.count) tail=\(tail.count) thread=\(threadChanged ? 1 : 0) " + traceState)
        #endif
        // O(1) LIST WORK PER TICK, MADE EXPLICIT.
        //
        // A diffable apply with an unchanged snapshot is still a diff over
        // every identifier — 200+ of them on a real thread — and
        // `updateUIViewController` runs on any SwiftUI update the host happens
        // to take. The host is careful not to read `llm.output` while a turn is
        // running (that is what `&&`'s short-circuit in `isPendingGeneration`
        // is doing), so this should rarely fire mid-stream; the guard is here
        // so the invariant is a property of this file rather than a property of
        // somebody remembering that.
        if !threadChanged, let last = lastApplied,
           last.transcript == transcript, last.tail == tail { return }

        let revealingDebug = !threadChanged && (lastApplied.map {
            TranscriptApplyPolicy.isDebugCardReveal(
                previousTranscript: $0.transcript,
                previousTail: $0.tail,
                transcript: transcript,
                tail: tail)
        } ?? false)

        // The offer that just came fades in. A row's first frame can't fade itself: SwiftUI plays no transition on a cell's
        // root, and `onAppear` plays again each time the row scrolls back.
        if !threadChanged, let last = lastApplied {
            arriving = Set(tail).subtracting(last.tail).subtracting(last.transcript).filter {
                if case .offer = $0 { true } else { false }
            }
            if !arriving.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.arriving = [] }
            }
        }

        let previousLatest = lastApplied?.transcript.last
        lastApplied = (transcript, tail)

        // The newest row is the question: the turn before failed without a reply, so there is nothing to hand off. Left set,
        // the retry's first apply held the reader to where the failed turn ended.
        if needsHandoffReconfigure, let anchorItem, transcript.last == anchorItem {
            needsHandoffReconfigure = false
            pendingHandoffSeed = 0
        }

        var snapshot = NSDiffableDataSourceSnapshot<TranscriptSection, TranscriptItem>()
        snapshot.appendSections([.transcript, .latest, .tail])
        if let last = transcript.last {
            snapshot.appendItems(Array(transcript.dropLast()), toSection: .transcript)
            snapshot.appendItems([last], toSection: .latest)
        }
        snapshot.appendItems(tail, toSection: .tail)

        // ANIMATION IS OFF FOR THE HAND-OFF. At the end of a turn the
        // streaming item leaves and the persisted message joins in the SAME
        // snapshot. Applied atomically and unanimated, the content never
        // passes through a state where the reply is absent.
        //
        // THE DEBUG CARD IS THE EXCEPTION. It is a ~400pt tail insert that
        // arrives after the hand-off. Animated, and with the settle pin
        // cancelled, the panel slides the answer up. Unanimated under an
        // armed settle it pops in and the pin yanks the viewport in one frame.
        if revealingDebug {
            settleDeadline = 0
            dataSource.apply(snapshot, animatingDifferences: true)
            // Second SwiftUI layout, same as the persisted-row hand-off:
            // the first hosting measure is short even with a minSize floor.
            if let debug = tail.first(where: { $0.isDebugInfo }) {
                DispatchQueue.main.async { [weak self] in
                    self?.reconfigure([debug])
                    self?.collectionView.setNeedsLayout()
                }
            }
            return
        }

        // Floor the persisted row BEFORE the apply, so the first dequeue is
        // not the 120pt estimate; `reconfigure` drops it once the row has
        // answered for itself. Do not add an `invalidateLayout()` here
        // (constraint 11). Do not force a dequeue with scrollToItem(.bottom)
        // — it parked the viewport at offset 1943 with 12kpt below the fold.
        // Do not use cache-absolute frames — cells stick at 120pt.
        if needsHandoffReconfigure, let last = transcript.last {
            let seed = max(streamingHeight, pendingHandoffSeed, lastKnownStreamingHeight)
            var floor = seed
            let width = collectionView.bounds.width
            if width > 1 {
                let measure = TranscriptSignposts.begin("handoff fold measure")
                let fit = { [rowBuilder] in
                    UIHostingController(rootView: rowBuilder(last))
                        .sizeThatFits(in: CGSize(width: width, height: UIView.layoutFittingExpandedSize.height)).height
                }
                let fitted = fit()
                // THE REASONING FOLDS WHEN THE ANSWER LANDS (as on Android): measured open as well, the difference is
                // the fold. It comes off the scroll in this same pass, above the reader (TranscriptHandoffAnchor), and
                // the stream's seed is compared without it (a long reasoning's fold is not an unfitted measure).
                var fold: CGFloat = 0
                if case .message(let id) = last {
                    fold = max(0, ReplyDisclosure.whileOpen(id) { fit() } - fitted)
                }
                streamInk.fold = fold
                floor = TranscriptHandoffSizing.floor(seed: max(seed - fold, 0), fitted: fitted)
                TranscriptSignposts.end("handoff fold measure", measure, fitted, fold)
            }
            if floor > 1 {
                TranscriptRowHeightCache.store(floor, for: last)
                latestEstimate = floor
            }
            handoffItemToRelax = last
            handoffReply = last
            handoffRemeasured = false
            frameCommits.watch(seconds: 0.5) { [weak self] in
                guard let cv = self?.collectionView else { return (0, 0) }
                return (cv.contentOffset.y, cv.maxContentOffsetY)
            }
            if !interrupted {
                _ = collectionView.takeUncommandedShift()
                // A following reader: what happens ABOVE the answer's last line (the fold, the prompt re-estimated
                // as it leaves `.latest`) moves the offset with it in the same pass; only what grows below is
                // ridden to (`followHandoff`, `settleTarget`). The base is where the follow was headed.
                let aim = followAimAtTurnEnd ?? collectionView.contentOffset.y
                handoffFollow = HandoffFollow(aim: aim, streamTop: cellsHeight, applied: aim,
                                              until: CACurrentMediaTime() + 2.0)
            }
            pendingHandoffSeed = 0
            #if DEBUG
            StreamTrace.event("[handoff-seed] seed=\(Int(seed)) floor=\(Int(floor)) "
                + "lastKnown=\(Int(lastKnownStreamingHeight)) live=\(Int(streamingHeight)) "
                + "latestEst=\(Int(latestEstimate))")
            #endif
        }

        // THE ROW LEAVING `.latest` IS MEASURED AGAIN AT ITS NEW INDEX PATH.
        // A moved item is a delete and an insert; the layout has no resolved
        // size for the new path and answers `.estimated(120)`, and a cell that
        // is already on screen is NOT re-measured for it. Device 2026-09-08,
        // twice: at a send the reply sat at 120pt over 1,139pt of content, and
        // at a hand-off the prompt grew from its measured 96pt to 120pt under
        // the reply, which moved by that much as it landed. Reconfiguring the
        // row re-runs the registration with its cached height as the floor
        // and self-sizes it where it now is.
        //
        // At a SEND the section's dimension is also still the outgoing reply's
        // measured height, so the incoming prompt would be laid out in a cell
        // the size of the reply (1,170pt over 43pt): hand it the estimate
        // first, and keep the reply's height as its floor. At a hand-off the
        // seed above owns `latestEstimate`; leave it.
        if !threadChanged, let previous = previousLatest, let last = transcript.last,
           previous != last, snapshot.itemIdentifiers(inSection: .transcript).contains(previous) {
            if !needsHandoffReconfigure {
                if handoffItemToRelax == previous {
                    // Never shown, so never relaxed: its floor is still the
                    // streaming seed, not a measurement. Drop it rather than
                    // freeze the reply at a height it may not have.
                    TranscriptRowHeightCache.forget(previous)
                } else if latestEstimate > 120 {
                    TranscriptRowHeightCache.store(latestEstimate, for: previous)
                }
                latestEstimate = TranscriptRowHeightCache.height(for: last) ?? 120
                handoffItemToRelax = nil
            }
            snapshot.reconfigureItems([previous])
        }

        // A reader who scrolled up in a long question: its new row keeps the height it had (`keepMeasuredHeight`).
        var questionLeft: (item: TranscriptItem, height: CGFloat)?
        if needsHandoffReconfigure, interrupted, !threadChanged, let previous = previousLatest, previous != transcript.last,
           let path = dataSource.indexPath(for: previous), path.section == TranscriptSection.latest.rawValue,
           let height = collectionView.layoutAttributesForItem(at: path)?.frame.height {
            questionLeft = (previous, height)
        }

        // Think Harder's swap: the old reply left and the question moved INTO `.latest`.
        // Same estimate trap as above, from the other side; crossfade it, unless Reduce Motion.
        let replyReplaced = !threadChanged
            && previousLatest.map { $0 != transcript.last && !transcript.contains($0) } == true
        if replyReplaced, let last = transcript.last {
            latestEstimate = TranscriptRowHeightCache.height(for: last) ?? 120
            snapshot.reconfigureItems([last])
        }

        if replyReplaced, !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: collectionView, duration: 0.15, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.dataSource.apply(snapshot, animatingDifferences: false)
            }
        } else {
            let before = collectionView.contentOffset.y
            dataSource.apply(snapshot, animatingDifferences: false)
            // The waiting chip's row went, and the pass that gives its height back to the room is still to come.
            if let anchorItem, transcript.last == anchorItem { undoRetryClamp(from: before) }
        }
        if let questionLeft { keepMeasuredHeight(questionLeft.height, of: questionLeft.item) }

        if needsHandoffReconfigure {
            needsHandoffReconfigure = false
            handoffReconfigure(lastItem: transcript.last)
        }

        if threadChanged {
            collectionView.settleGlides = false
            handoffFollow = nil
            // A DIFFERENT THREAD IS A DIFFERENT SCROLL POSITION. Land on the
            // end and hold it while the cells that were only estimates resolve
            // into real heights.
            armSettle(seconds: 1.5)
        }
    }

    /// The question's new row in `.transcript` is a 120 pt estimate, and with a reader far down in a long one it is off screen, so
    /// no cell ever measures it: the chat was short by the rest, and the reader lost their place (measured 2026-12-26: 1,080 pt).
    /// Told here as its cell would tell it: a scoped invalidation, never a full one (constraint 11).
    private func keepMeasuredHeight(_ height: CGFloat, of item: TranscriptItem) {
        let layout = collectionView.collectionViewLayout
        guard let path = dataSource.indexPath(for: item), let estimated = layout.layoutAttributesForItem(at: path),
              abs(estimated.frame.height - height) > 0.5,
              let measured = estimated.copy() as? UICollectionViewLayoutAttributes else { return }
        measured.frame.size.height = height
        guard layout.shouldInvalidateLayout(forPreferredLayoutAttributes: measured, withOriginalAttributes: estimated) else { return }
        layout.invalidateLayout(with: layout.invalidationContext(forPreferredLayoutAttributes: measured,
                                                                 withOriginalAttributes: estimated))
    }

    var allItems: [TranscriptItem] { dataSource.snapshot().itemIdentifiers }

    /// Call before a theme change's reconfigure: its reflow keeps the transcript's bottom, not its top. A change while a
    /// hold runs keeps the first capture, so hovering through the row never accumulates drift.
    func holdBottomThroughReflow() {
        let cv = collectionView
        guard !isUserDriving else { return }
        if reflowHold != nil {
            reflowHold?.rearm()
        } else {
            // The layout's rows in the viewport now, not `indexPathsForVisibleItems`: after a hold's write that set is
            // the last pass's, a screen off (it once anchored a row at the viewport's top).
            let shown = CGRect(origin: cv.contentOffset, size: cv.bounds.size)
            let rows = (cv.collectionViewLayout.layoutAttributesForElements(in: shown) ?? []).compactMap {
                a -> (item: TranscriptItem, maxY: CGFloat)? in
                guard a.representedElementCategory == .cell, a.frame.height > 1,
                      let item = dataSource.itemIdentifier(for: a.indexPath) else { return nil }
                return (item, a.frame.maxY)
            }
            reflowHold = TranscriptReflowAnchor.capture(
                contentHeight: cellsHeight, offset: cv.contentOffset.y, distanceFromEnd: cv.distanceFromEnd,
                // The composer's top, not the inset: that carries the prompt's reserve (565 pt once, mid-chat).
                viewportBottom: cv.contentOffset.y + cv.bounds.height - bottomChromeInset - windowBottomInset, rows: rows)
                .map(TranscriptReflowHold.init(anchor:))
        }
        if reflowHold != nil, reflowInsetFloor == nil { reflowInsetFloor = cv.contentInset.bottom }
        cv.setNeedsLayout()
    }

    /// The chats list came or went, or the window turned: the reader's row stays where it is through the new wrap, and a
    /// height remembered at a narrower width is no floor at a wider one (it would leave a gap under the row).
    func widthWillChange(from old: CGFloat, to new: CGFloat) {
        guard old > 1, new > 1, isLoaded else { return }
        holdReaderThroughFullInvalidation()
        guard new > old else { return }
        TranscriptRowHeightCache.dropAll()
        guard !rewrapScheduled else { return }
        rewrapScheduled = true
        // Not here: this is inside UIKit's own layout.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            rewrapScheduled = false
            holdReaderThroughFullInvalidation()
            reconfigure(allItems)
        }
    }
    private var rewrapScheduled = false

    /// Rebuilds a row that is already on screen without diffing the list —
    /// used when a row's INPUTS change but its identity does not (the last
    /// message learning that generation has started, say).
    /// The old frame fades out over the new one: the theme row's live preview (ThemeRowMotion.themeFade).
    func crossfade(duration: TimeInterval) {
        guard view.window != nil, let old = view.snapshotView(afterScreenUpdates: false) else { return }
        old.frame = view.bounds
        old.isUserInteractionEnabled = false
        view.addSubview(old)
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut]) { old.alpha = 0 } completion: { _ in
            old.removeFromSuperview()
        }
    }

    func reconfigure(_ items: [TranscriptItem], droppingFloor: Bool = true) {
        guard !items.isEmpty else { return }
        var snapshot = dataSource.snapshot()
        let known = Set(snapshot.itemIdentifiers)
        let present = items.filter(known.contains)
        guard !present.isEmpty else { return }
        // See `TranscriptRowHeightCache.forget`. A reconfigure means these
        // rows are being rebuilt from changed inputs; their old heights are
        // not a floor for their new content. The hand-off's second measure
        // keeps the seed until the cell is on screen (`handoffItemToRelax`).
        if droppingFloor {
            present.forEach(TranscriptRowHeightCache.forget)
            let latestIDs = snapshot.itemIdentifiers(inSection: .latest)
            // No `invalidateLayout()` here: the `apply` below already
            // re-asks the section provider, and a bare invalidation would
            // throw away every history row's resolved self-size with it
            // (see `refreshLatestSection`).
            if present.contains(where: latestIDs.contains) {
                latestEstimate = 120
            }
        }
        snapshot.reconfigureItems(present)
        let before = collectionView.contentOffset.y
        dataSource.apply(snapshot, animatingDifferences: false)
        undoApplyClamp(from: before)
    }

    /// UIKit clamps a following reader who sits past the swap's short end inside the apply, outside any pass: put them
    /// back in this call, before Core Animation commits (testTheSwapsFirstMeasureNeverPullsAFollowingReaderUp).
    private func undoApplyClamp(from before: CGFloat) {
        let cv = collectionView
        let pulled = cv.contentOffset.y - before
        guard pulled < -0.5, anchoredFollowOffset() != nil, handoffMeasurePending || cv.maxContentOffsetY >= before,
              !cv.isTracking, !cv.isDragging, !cv.isDecelerating else { return }
        cv.moveOffset(to: before, "offset write: apply clamp undone")
        cv.forgiveUncommandedShift(pulled)
    }

    private var needsHandoffReconfigure = false
    /// Streaming height captured at turn end, before `setStreaming(nil)`
    /// can zero the live value. The first-paint seed reads this.
    private var pendingHandoffSeed: CGFloat = 0
    /// Drop this item's seed floor once it is on screen, so the reasoning
    /// fold can shrink the cell. Forgetting earlier returns the 120pt estimate
    /// while the cell is still off-screen.
    private var handoffItemToRelax: TranscriptItem?
    /// `.latest` section's `.estimated` — a property, not a cache lookup
    /// during `apply`, which can run before the snapshot is visible to the
    /// layout. Change it through `refreshLatestSection`, never by
    /// invalidating the layout (constraint 11).
    private var latestEstimate: CGFloat = 120 { didSet { latestIsRetriedQuestion = false } }
    /// `latestEstimate` is the measured height of a question whose turn is tried again (`retriedQuestionHeight`).
    private var latestIsRetriedQuestion = false

    private var latestSectionRefreshScheduled = false

    /// Re-ask the layout for `.latest`'s dimension. Never
    /// `invalidateLayout()` — it discards every row's resolved self-size and
    /// history collapses to its estimate (constraint 11; the gate's
    /// history-collapse check). A scoped invalidation context does not help
    /// either. Deferred: applying from inside a geometry callback is the
    /// nested apply the deadlock comment forbids.
    private func refreshLatestSection() {
        guard !latestSectionRefreshScheduled else { return }
        latestSectionRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.latestSectionRefreshScheduled = false
            guard let item = self.dataSource.snapshot()
                .itemIdentifiers(inSection: .latest).first else { return }
            // Keeps the floor: this is a re-measure, not changed inputs.
            self.reconfigure([item], droppingFloor: false)
        }
    }


    /// Re-measure the reply's cell ONCE, on the turn that creates it: it is
    /// inserted and measured before Textual has resolved the body, and the
    /// layout keeps that first answer (a 3,801pt reply came back as 83pt).
    ///
    /// Deliberately one, deliberately scoped to the item that just appeared.
    /// A general "re-measure when it looks wrong" rule is the correction loop
    /// the row-size cache livelocked in (a dev commit..a dev commit) — this one cannot
    /// compare heights and cannot re-arm itself. `HandoffCellHeightTests`.
    private func handoffReconfigure(lastItem: TranscriptItem?) {
        guard let lastItem else { handoffRemeasured = true; return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Keep the seed: forgetting here returns the 120pt estimate
            // while the cell is still off-screen (device 2026-08-24).
            let remeasure = TranscriptSignposts.begin("handoff re-measure")
            self.reconfigure([lastItem], droppingFloor: false)
            self.takeRebuiltMeasure(of: lastItem)
            self.handoffRemeasured = true
            TranscriptSignposts.end("handoff re-measure", remeasure, self.cellsHeight, self.collectionView.contentOffset.y)
            self.collectionView.setNeedsLayout()
            #if DEBUG
            // Past the reconfigure, the re-measure and the settle window: the
            // column as the reader is left with it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.collectionView.layoutIfNeeded()
                self?.dumpColumn("turn-end")
            }
            #endif
        }
    }

    /// The rebuilt cell's height, read in the re-measure itself and only ever taller: its geometry callback lands after
    /// the next pass's pin, and until then the end is the first measure's. Never re-run this from a later pass.
    private func takeRebuiltMeasure(of item: TranscriptItem) {
        guard let path = dataSource.indexPath(for: item), path.section == TranscriptSection.latest.rawValue,
              let cell = collectionView.cellForItem(at: path),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
        let height = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: frame.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        guard height > frame.height + 0.5 else { return }
        TranscriptSignposts.event("handoff re-measure: cell", frame.height, height)
        TranscriptRowHeightCache.store(height, for: item)
        handoffItemToRelax = nil
        latestEstimate = height
        refreshLatestSection()
    }

    // MARK: The trailing streaming view

    // NOT A CELL, AND THAT IS THE WHOLE POINT. The streaming view changes
    // size every pacer tick; in a self-sizing cell that is a layout
    // invalidation per tick, and the app stops going idle (34.1s of idle wait
    // on a 26s generation — see `TranscriptSection`). As a plain subview,
    // per-tick growth costs one frame assignment and one scalar inset.
    //
    // `layoutTrailingView` runs after `super.layoutSubviews`, so it is sized
    // before the pin can move the viewport onto it.

    /// THE TRANSCRIPT RUNS BEHIND THE COMPOSER, AND IT HAS TO BE TOLD TO.
    ///
    /// SwiftUI's `.safeAreaInset` does not treat a representable the way it
    /// treats a `ScrollView`. A ScrollView keeps its full-height frame and
    /// receives the inset as `contentInset`, so the transcript runs underneath
    /// the glass capsules and `ChatFadeBand` dissolves it as it passes them —
    /// which is the whole design of that edge. A representable is given a
    /// SMALLER FRAME instead: measured, the collection view came out
    /// `{0, 116, 402, 570}`, ending at y=686 with the composer at y≈788. The
    /// transcript then stopped above the chrome, and the fade band — which is
    /// laid out in the scroll view's own bounds — masked its bottom 132pt of
    /// REAL CONTENT rather than the composer's area. That is the reply's last
    /// lines being invisible while `contentOffset` was provably at the end.
    ///
    /// So the view ignores the container's bottom safe area (regaining the
    /// full height) and pays the inset back here as `contentInset.bottom`,
    /// which is where a scroll view wanted it in the first place. The keyboard
    /// is deliberately NOT ignored — it arrives as a safe-area change and
    /// `.always` folds it in, which is what keeps constraint 7 free.
    var bottomChromeInset: CGFloat = 0 {
        didSet { if bottomChromeInset != oldValue { collectionView.setNeedsLayout() } }
    }

    private var streamingHost: UIHostingController<AnyView>?
    private var streamingHeight: CGFloat = 0
    /// The cells' end. `contentSize` also carries the stream and the card (`TranscriptLayout`): never place or measure
    /// from it.
    private var cellsHeight: CGFloat {
        (collectionView.collectionViewLayout as? TranscriptLayout)?.cellsHeight ?? collectionView.contentSize.height
    }

    /// Counts the stream and the card into `contentSize` and keeps the rest (chrome, slack) in the inset, so the scroll's
    /// end (`contentSize + inset`) is what it was with everything in the inset.
    #if TEEMOON_FRAME_LOG
    /// Numbers only (RowFrameLog.transcript): where the transcript is and what it is made of.
    private var traceState: String {
        let cv = collectionView
        let items = (0..<cv.numberOfSections).reduce(0) { $0 + cv.numberOfItems(inSection: $1) }
        return "off=\(Int(cv.contentOffset.y)) cells=\(Int(cellsHeight)) size=\(Int(cv.contentSize.height)) "
            + "inset=\(Int(cv.contentInset.bottom)) h=\(Int(cv.bounds.height)) card=\(Int(cardHeight)) "
            + "stream=\(Int(streamingHeight)) items=\(items) "
            + "anchor=\(anchorItem == nil ? 0 : 1) follow=\(isFollowingStream ? 1 : 0) "
            + "end=\(Int(cv.maxContentOffsetY)) adj=\(Int(cv.adjustedContentInset.bottom)) gen=\(isGenerating ? 1 : 0) "
            + "settle=\(settleDeadline > CACurrentMediaTime() ? 1 : 0) hold=\(hold == nil ? 0 : 1)"
    }
    #endif

    /// Unanimated: under an inherited SwiftUI action UIKit's clamp on a size or inset change becomes a ride of its own.
    private func setTrailing(ink: CGFloat, inset: CGFloat) {
        if let layout = collectionView.collectionViewLayout as? TranscriptLayout, abs(layout.trailingInk - ink) > 0.25 {
            layout.trailingInk = ink
        }
        let height = cellsHeight + ink
        let cv = collectionView
        let before = cv.contentOffset.y
        UIView.performWithoutAnimation {
            if abs(cv.contentSize.height - height) > 0.25 {
                TranscriptSignposts.event("content size: ink", cv.contentSize.height, height)
                cv.setInkedContentHeight(height)
            }
            if abs(cv.contentInset.bottom - inset) > 0.5 {
                TranscriptSignposts.event("inset: trailing", cv.contentInset.bottom, inset)
                cv.contentInset.bottom = inset
            }
        }
        if before <= cv.maxContentOffsetY + 0.5 { undoRetryClamp(from: before) }
    }
    /// The developer-mode card or the failure card, after the reply. NOT A
    /// CELL, for the reason the stream is not one: its collapsible sections
    /// change height by design, and a self-sizing tail cell invalidating the
    /// layout re-estimates the reply row above it for a pass — the card
    /// jumped up and down as sections toggled (recorded 2026-09-17). A
    /// subview costs one frame assignment and one scalar inset per change,
    /// and SwiftUI animates it the way the old scroll view did.
    private var cardHost: UIHostingController<AnyView>?
    private var cardHeight: CGFloat = 0
    /// While a section folds, the height the card's view keeps (`holdTheCardsRoom`); 0: the card's own. Nothing is drawn or
    /// takes a tap in the difference, and `cardHeight` is already the new one.
    private var cardRoom: CGFloat = 0
    private var cardRoomTurn = 0
    private var cardKey: String?
    private var cardFace = ""
    private var cardFadesOut = false
    /// The newest question when the card was last drawn.
    private var cardAnchor: TranscriptItem?
    /// The picture of a card that just went, while it fades.
    private var cardLeaving: UIView?
    /// A retry took the failure card away: its room stays under the question until the chip and the reply have filled it
    /// (`roomTheCardLeft`), so the end does not come in and the question does not move. Never on a new question.
    private var cardRoomLeft: CardRoomLeft?
    /// What was drawn under the question when the last pass ended, any room kept there included.
    private var belowTheQuestion: CGFloat = 0
    /// The card was taken down (developer mode off), not swapped, or a section of it closed under a live turn: the next
    /// pass may owe the viewport a clamp.
    private var cardLeft = false
    /// The reader opened or closed a section: the card's change of height is theirs, and nothing follows it. `.infinity`
    /// from the tap to the pass that measures it, then half a second for the geometry callbacks after that pass.
    private var cardStillUntil: CFTimeInterval = 0
    /// The tapped row in the card, from the tap to that pass.
    private var toggledRow: CGRect?
    /// Survives `setStreaming(nil)` zeroing `streamingHeight`. The hand-off
    /// apply can run after that zero; without this the seed is an unfitted
    /// ~400pt first measure and contentH drops by the whole reply
    /// (device 2026-08-24: 14674→8524).
    private var lastKnownStreamingHeight: CGFloat = 0

    /// The home indicator. NOT part of `contentInset` — see
    /// `layoutStreamingView`, where adding it double-counted against
    /// `contentInsetAdjustmentBehavior = .always`. It is still what the bottom
    /// fade has to cover, because that overlay is drawn in the view's own
    /// bounds, which do extend under the indicator.
    private var windowBottomInset: CGFloat {
        collectionView.window?.safeAreaInsets.bottom ?? 0
    }

    /// The home indicator as far as it lies in this view's bounds: what the bottom fade reserves under the panel.
    /// Not `windowBottomInset`: with the keyboard up the view ends at the keyboard and that put the band 34 pt high.
    private var fadeHomeInset: CGFloat {
        guard let window = view.window else { return 0 }
        let bottom = view.convert(view.bounds, to: window).maxY
        return ChatGlassFade.homeIndicatorInView(safeAreaBottom: window.safeAreaInsets.bottom,
                                                 gapBelowView: window.bounds.height - bottom)
    }

    /// Bottom of the nav title in this view's coordinates.
    ///
    /// `safeAreaInsets.top` is often just the status bar: iOS 26's glass
    /// title sits *below* that, which is how body text showed through
    /// the title while the clock stayed clean. The title block (and the
    /// bar that hosts it) is the overlap — never `statusBar + N`.
    private weak var cachedTitleBlock: UIView?

    private func measuredTitleMaxY() -> CGFloat {
        if let title = resolvedTitleBlock() {
            let titleBottom = title.convert(title.bounds, to: view).maxY
            if let bar = Self.enclosingNavigationBar(of: title) {
                return max(titleBottom, bar.convert(bar.bounds, to: view).maxY)
            }
            return titleBottom
        }
        if let bar = Self.enclosingNavigationBar(of: view) ?? windowNavigationBar() {
            return bar.convert(bar.bounds, to: view).maxY
        }
        return 0
    }

    /// The bottom of the bar's controls (the title block and the bar's buttons) in this view; the bar's bottom without them.
    private func measuredControlsMaxY() -> CGFloat {
        let title = resolvedTitleBlock()
        if cachedBarControls.allObjects.contains(where: { $0.window == nil }) || cachedBarControls.count == 0 {
            cachedBarControls.removeAllObjects()
            let bar = title.flatMap(Self.enclosingNavigationBar(of:)) ?? Self.enclosingNavigationBar(of: view) ?? windowNavigationBar()
            for v in bar.map(Self.descendants) ?? [] where v is UIControl { cachedBarControls.add(v) }
        }
        var bottom = title.map { $0.convert($0.bounds, to: view).maxY } ?? 0
        for v in cachedBarControls.allObjects where !v.isHidden && v.alpha > 0.01 && (20...80).contains(v.bounds.height) {
            bottom = max(bottom, v.convert(v.bounds, to: view).maxY)
        }
        return bottom > 1 ? bottom : measuredTitleMaxY()
    }

    private let cachedBarControls = NSHashTable<UIView>.weakObjects()

    private static func descendants(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(descendants) }

    private func resolvedTitleBlock() -> UIView? {
        if let cached = cachedTitleBlock,
           cached.window != nil,
           cached.accessibilityIdentifier == "chat.titleBlock" {
            return cached
        }
        guard let root = view.window else { return nil }
        let found = Self.firstView(withAccessibilityIdentifier: "chat.titleBlock", in: root)
        cachedTitleBlock = found
        return found
    }

    private func windowNavigationBar() -> UINavigationBar? {
        guard let root = view.window else { return nil }
        return Self.firstNavigationBar(in: root)
    }

    private static func firstView(withAccessibilityIdentifier id: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        for child in root.subviews {
            if let hit = firstView(withAccessibilityIdentifier: id, in: child) { return hit }
        }
        return nil
    }

    private static func firstNavigationBar(in root: UIView) -> UINavigationBar? {
        if let bar = root as? UINavigationBar { return bar }
        for child in root.subviews {
            if let hit = firstNavigationBar(in: child) { return hit }
        }
        return nil
    }

    private static func enclosingNavigationBar(of start: UIView) -> UINavigationBar? {
        var current: UIView? = start
        while let node = current {
            if let bar = node as? UINavigationBar { return bar }
            current = node.superview
        }
        return nil
    }

    var isStreamingMounted: Bool { streamingHost != nil }

    func setStreaming(_ content: AnyView?) {
        guard let content else {
            guard let host = streamingHost else { return }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            streamingHost = nil
            streamingHeight = 0
            refreshSupplementalAccessibility()
            // Do NOT zero `contentInset.bottom`. That inset is also the
            // composer chrome; dropping it to 0 for a frame is the flash
            // between the overlay leaving and the persisted row taking over.
            // `layoutStreamingView` will write chrome-only on the next pass.
            collectionView.setNeedsLayout()
            return
        }
        // Mounted ONCE per turn. Reassigning `rootView` on every SwiftUI update
        // would hand `StreamingMessageView` a fresh identity and restart its
        // `DisplayLinkPacer`; it reads everything it needs from the observable
        // models, so it does not want re-pushing.
        guard streamingHost == nil else { return }
        let host = UIHostingController(rootView: AnyView(
            content
                .modifier(StillWhilePanesSlide())
                // The host view is always the collection's full width. A
                // hugging child (the thinking chip, before any tokens) would
                // otherwise be centred in that box.
                .frame(maxWidth: .infinity, alignment: .leading)
                // The trigger, not the truth: SwiftUI says "my height changed",
                // and the layout pass below asks how much. Without it nothing
                // tells the scroll view that a subview it frames by hand has
                // grown.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                    guard let self, abs(self.streamingHeight - height) > 0.5 else { return }
                    self.streamingHeight = height
                    if height > 1 { self.lastKnownStreamingHeight = height }
                    self.collectionView.setNeedsLayout()
                }
        ))
        host.view.backgroundColor = .clear
        // The transcript draws its own background; a hosting view that clips
        // would cut the reply off at whatever height was last measured.
        host.view.clipsToBounds = false
        if cardLeaving != nil { host.view.alpha = 0 }
        addChild(host)
        collectionView.addSubview(host.view)
        host.didMove(toParent: self)
        streamingHost = host
        refreshSupplementalAccessibility()
        collectionView.setNeedsLayout()
        #if DEBUG
        // The turn-end dump cannot see a gap that only exists while the model
        // is thinking (device 2026-09-08: blank between the prompt and the
        // chip). Twice: after the follow glide, and once the reserve settled.
        for delay in [1.5, 4.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.streamingHost != nil else { return }
                self.dumpColumn("turn-start+\(delay)s")
            }
        }
        #endif
    }

    private func refreshSupplementalAccessibility() {
        collectionView.supplementalAccessibilityViews =
            [streamingHost?.view, cardHost?.view].compactMap { $0 }
    }

    /// Mounted once per identity (`key`): a new turn's card is a new view,
    /// and a card whose sections the user opened is not re-pushed under
    /// them on every SwiftUI update. A new `face` under the same key redraws
    /// that view where it is (the title request's row, the retry). Fades in —
    /// the reveal the animated tail insert used to give it.
    func setTailCard(_ content: AnyView?, key: String?, face: String = "", fadesOut: Bool = false) {
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript(content == nil ? "card-off" : (key == cardKey ? "card-same" : "card-on"), traceState)
        #endif
        guard let content, let key else {
            guard let cardHost else { return }
            // Not on a new question: its bubble takes the card's place.
            if cardFadesOut, cardAnchor == anchorItem {
                fadeOutTheCard(cardHost.view)
                keepTheCardsRoom()
            }
            unmountCard()
            cardLeft = true
            return
        }
        cardFadesOut = fadesOut
        cardAnchor = anchorItem
        if let cardHost, key == cardKey {
            guard face != cardFace else { return }
            cardFace = face
            cardHost.rootView = dressedCard(content)
            collectionView.setNeedsLayout()
            return
        }
        let follow = readerIsAtTheEnd
        if cardHost != nil { unmountCard() }
        let host = UIHostingController(rootView: dressedCard(content))
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = false
        host.view.alpha = 0
        addChild(host)
        collectionView.addSubview(host.view)
        host.didMove(toParent: self)
        cardHost = host
        cardKey = key
        cardFace = face
        refreshSupplementalAccessibility()
        if follow { followTheCard() }
        collectionView.setNeedsLayout()
        UIView.animate(withDuration: 0.25) { host.view.alpha = 1 }
    }

    /// A picture of the card fades where it was. The card itself is gone and its height with it, in the same pass, so the
    /// retry waits for nothing and the end is what it was. The waiting chip takes the same place: it comes once the picture
    /// has gone, never over it.
    private func fadeOutTheCard(_ card: UIView) {
        guard view.window != nil, let picture = card.snapshotView(afterScreenUpdates: false) else { return }
        cardLeaving?.removeFromSuperview()
        picture.frame = card.frame
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        collectionView.insertSubview(picture, at: 0)
        cardLeaving = picture
        waitingChipViews.forEach { $0.alpha = 0 }
        Self.fade { picture.alpha = 0 } completion: { [weak self] in
            picture.removeFromSuperview()
            guard let self, self.cardLeaving === picture else { return }
            self.cardLeaving = nil
            Self.fade { self.waitingChipViews.forEach { $0.alpha = 1 } }
        }
    }

    /// The waiting chip, as the tail's pending row or the streaming view.
    private var waitingChipViews: [UIView] {
        let row = dataSource.indexPath(for: .pending).flatMap { collectionView.cellForItem(at: $0)?.contentView }
        return [row, streamingHost?.view].compactMap { $0 }
    }

    /// `ThemeMotion.fade` for what UIKit owns.
    private static func fade(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        UIView.animate(withDuration: ThemeMotion.teemoon.fade.seconds, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction], animations: changes) { _ in completion?() }
    }

    /// The failure card is going and its question stays: a retry. Taken down before the snapshot that brings the waiting
    /// chip is applied: a pass with both would count the chip on top of the card.
    func takeDownTheCardForARetry() {
        guard cardHost != nil, cardFadesOut, cardAnchor == anchorItem else { return }
        setTailCard(nil, key: nil)
    }

    /// A retry leaves its question in `.latest`, already measured. Estimated again as its turn starts, a long one is 120 pt
    /// for a pass, and UIKit takes the reader to its top (testARetryUnderALongQuestionDoesNotMoveIt).
    private var retriedQuestionHeight: CGFloat? {
        guard let anchorItem, cardRoomLeft?.question == anchorItem || (cardHost != nil && cardFadesOut && cardAnchor == anchorItem),
              let path = dataSource.indexPath(for: anchorItem), path.section == TranscriptSection.latest.rawValue
        else { return nil }
        return collectionView.layoutAttributesForItem(at: path)?.frame.height
    }

    /// While a retry keeps its card's room, height and inset trade places, and UIKit clamps on each write: between two of them
    /// the end is short by the card or the chip (filmed 2026-12-26: the question fell by that much in one frame). The reader is
    /// put back in the same call, before anything is drawn.
    private func undoRetryClamp(from before: CGFloat) {
        let cv = collectionView, pulled = cv.contentOffset.y - before
        guard cardRoomLeft != nil, pulled < -0.5, !cv.isTracking, !cv.isDragging, !cv.isDecelerating else { return }
        cv.moveOffset(to: before, "offset write: retry clamp undone")
        cv.forgiveUncommandedShift(pulled)
    }

    private func keepTheCardsRoom() {
        cardRoomLeft = CardRoomLeft(question: anchorItem, below: belowTheQuestion, since: CACurrentMediaTime())
    }

    /// The room still kept under the ink of this pass, and whether this pass gave the last of it back.
    private func roomTheCardLeft(ink: CGFloat, placeholder: CGFloat) -> (kept: CGFloat, gaveBack: Bool) {
        guard let path = anchorItem.flatMap({ dataSource.indexPath(for: $0) }),
              let question = collectionView.layoutAttributesForItem(at: path)?.frame else {
            cardRoomLeft = nil
            belowTheQuestion = 0
            return (0, false)
        }
        let cv = collectionView, below = cellsHeight - question.maxY + ink
        guard var room = cardRoomLeft, room.question == anchorItem else {
            cardRoomLeft = nil
            belowTheQuestion = below
            return (0, false)
        }
        let now = CACurrentMediaTime()
        // The reply has filled it: a fold at the turn's end must not bring it back.
        if streamingHost != nil, below >= room.below {
            cardRoomLeft = nil
            belowTheQuestion = below
            return (0, false)
        }
        // On its way: the waiting chip, or the turn. Afterwards the settle lands first, then the room goes in one ride.
        if !isGenerating, dataSource.indexPath(for: .pending) == nil {
            let until = max(settleDeadline, holdDeadline, room.since + CardRoomLeft.grace)
            if now >= until {
                cardRoomLeft = nil
                belowTheQuestion = below
                return (0, room.below > below + 0.5)
            }
            if now >= room.looksAgain {
                room.looksAgain = until + 0.05
                DispatchQueue.main.asyncAfter(deadline: .now() + (room.looksAgain - now)) { [weak self] in
                    self?.collectionView.setNeedsLayout()
                }
            }
        }
        // Never more than leaves the question's last line under the title: a card taller than the screen.
        let title = chrome.topOverlayHeight(titleMaxYInCanvas: measuredTitleMaxY())
        let outside = cv.adjustedContentInset.bottom - cv.contentInset.bottom + bottomChromeInset
        room.below = min(room.below, max(0, cv.bounds.height - title - outside - CardRoomLeft.questionShown))
        // A reader above the end needs less, and one who scrolls away gives back what they leave behind.
        if !room.isPlaced || cv.isTracking || cv.isDragging || cv.isDecelerating || interrupted {
            let end = cellsHeight + ink + placeholder + outside - cv.bounds.height
            room.below = min(room.below, below + placeholder + max(0, cv.contentOffset.y - end))
            room.isPlaced = true
        }
        cardRoomLeft = room
        belowTheQuestion = max(below, room.below)
        return (max(0, room.below - below), false)
    }

    private func dressedCard(_ content: AnyView) -> AnyView {
        let willToggle: @MainActor (CGRect?) -> Void = { [weak self] row in self?.readerTogglesACardSection(row) }
        return AnyView(
            CardAtTheTop {
                VStack(alignment: .leading) { content }
                    .modifier(StillWhilePanesSlide())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .coordinateSpace(.named(CardSpace.name))
                    // The trigger, not the truth — as for the stream: the
                    // layout pass measures, this only says the height moved.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                        guard let self, abs(self.cardHeight - height) > 0.5 else { return }
                        if self.readerIsAtTheEnd { self.followTheCard() }
                        self.collectionView.setNeedsLayout()
                    }
            }
            .environment(\.cardSectionWillToggle, willToggle))
    }

    /// A tap on a section of the card: it unfolds downward, and the chat moves only to show it (`showTheOpenedSection`).
    private func readerTogglesACardSection(_ row: CGRect?) {
        cardStillUntil = .infinity
        toggledRow = row
        // A settle, a hold or a glide still running would carry the card off under the tap.
        guard !isFollowingStream else { return }
        endTheFollow()
        releaseHeldOffset()
        reflowHold = nil
    }

    /// The section that just opened under the tapped row ends behind the composer: the chat rides up with the unfolding, as
    /// far as shows it, and never so far that the row leaves the band under the title. It fits: nothing moves. Worked out
    /// once, on the pass that measured the card at its final height; never while a turn is live.
    private func showTheOpenedSection(grownBy growth: CGFloat) {
        let cv = collectionView
        guard let row = toggledRow, !isGenerating, !cv.isTracking, !cv.isDragging, !cv.isDecelerating else { return }
        let bandTop = chrome.topOverlayHeight(titleMaxYInCanvas: measuredTitleMaxY())
        let composer = cv.adjustedContentInset.bottom - cv.contentInset.bottom + bottomChromeInset
        let shown = cellsHeight + row.maxY + growth + composer - cv.bounds.height
        let target = min(shown, cellsHeight + row.minY - bandTop, cv.maxContentOffsetY)
        guard target > cv.contentOffset.y + 0.5 else { return }
        cv.rideWithTheSection(to: target)
    }

    /// The section that just closed (or a smaller one that opened mid-close) left the reader past the new end: the chat comes
    /// back with the folding, on its clock and curve. `y` is where the reader was before this pass moved the end: UIKit may
    /// clamp to it within the pass, in one frame. A live turn has its own rule (`cardLeft`).
    private func comeBackFromPastTheEnd(at y: CGFloat) {
        let cv = collectionView
        guard !isGenerating, cv.glide == nil, !cv.isTracking, !cv.isDragging, !cv.isDecelerating,
              y > cv.maxContentOffsetY + 0.5 else { return }
        if abs(cv.contentOffset.y - y) > 0.5 { cv.moveOffset(to: y, "offset write: card section kept") }
        cv.rideWithTheSection(to: cv.maxContentOffsetY)
    }

    /// Keeps the card's view as tall as it is until the folding is over: a view cut to the new height at once has a root
    /// still taller than it, which `UIHostingController` centres, half the loss up. Each tap meanwhile starts the wait again.
    private func holdTheCardsRoom(of host: UIHostingController<AnyView>) {
        cardRoom = max(cardRoom, host.view.frame.height)
        cardRoomTurn += 1
        let turn = cardRoomTurn
        let motion = ThemeMotion.teemoon.disclosure.seconds + 0.05   // and the frame it ends in
        DispatchQueue.main.asyncAfter(deadline: .now() + motion) { [weak self] in
            guard let self, self.cardRoomTurn == turn else { return }
            self.cardRoom = 0
            self.collectionView.setNeedsLayout()
            // A ride back that a second tap stopped, with nothing after it to bring the reader in.
            self.comeBackFromPastTheEnd(at: self.collectionView.contentOffset.y)
        }
    }

    private func unmountCard() {
        guard let host = cardHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        cardHost = nil
        cardHeight = 0
        cardRoom = 0
        cardRoomTurn += 1
        cardKey = nil
        cardStillUntil = 0
        toggledRow = nil
        refreshSupplementalAccessibility()
        collectionView.setNeedsLayout()
    }

    /// A free viewport is never clamped by UIKit when the card's ink leaves `contentSize`: bring an offset past the new
    /// end in on the same pass, or the card's band stays blank (DeveloperCardToggleTranscriptTests).
    private func bringInPastTheEndAfterTheCard() {
        guard cardLeft else { return }
        cardLeft = false
        let cv = collectionView
        guard !cv.isTracking, !cv.isDragging, !cv.isDecelerating, cv.contentOffset.y > cv.maxContentOffsetY + 0.5 else { return }
        let end = cv.maxContentOffsetY
        cv.moveOffset(to: end, "offset write: card left")
    }

    /// A card that changes after its turn (the title request's row under a new key, a late verdict) keeps a reader who
    /// was at its foot there; a reader above the end, a drag, a hold or a live turn is never moved.
    private var readerIsAtTheEnd: Bool {
        !isGenerating && (hold == nil || CACurrentMediaTime() >= holdDeadline)
            && !collectionView.isDragging && !collectionView.isTracking
            && collectionView.distanceFromEnd < TranscriptViewport.interruptionThreshold
    }
    /// Extends a settle already running (the open's, the hand-off's), never shortens it. Not for a section the reader
    /// opened: that growth is theirs (testASectionThatFitsMovesNothing).
    private func followTheCard() {
        guard CACurrentMediaTime() >= cardStillUntil else { return }
        armSettle(seconds: max(0.5, settleDeadline - CACurrentMediaTime()))
    }

    /// Below the cells and below the stream, measured on the pass that
    /// places it. Returns the height reserved under the content.
    private func layoutCard(after y: CGFloat, width: CGFloat) -> CGFloat {
        guard let host = cardHost, width > 0 else { cardHeight = 0; return 0 }
        let fitted = host.sizeThatFits(in: CGSize(width: width,
                                                  height: CardAtTheTop.measuring))
        let change = fitted.height - cardHeight
        if cardStillUntil == .infinity, change < -0.5 || (cardRoom > 0 && abs(change) > 0.5) { holdTheCardsRoom(of: host) }
        cardHeight = fitted.height
        let frame = CGRect(x: 0, y: y, width: width, height: max(fitted.height, cardRoom))
        if host.view.frame != frame { host.view.frame = frame }
        keepUnderTheEdgeEffect(host.view)
        return fitted.height
    }

    /// UIKit lays the top edge effect over the cells, and a subview added after it drew sharp through the bar: the
    /// stream and the card stay at the back (they overlap no cell).
    private func keepUnderTheEdgeEffect(_ hosted: UIView) {
        if collectionView.subviews.first !== hosted { collectionView.sendSubviewToBack(hosted) }
    }

    private func layoutStreamingView() {
        // CHROME ONLY — the home indicator is UIKit's to add and it already
        // does. `contentInsetAdjustmentBehavior` is `.always`, so paying it
        // back here reserves it twice and the transcript rests 34pt past its
        // own content. `testTheHomeIndicatorIsReservedOnceNotTwice`.
        let chrome = bottomChromeInset
        guard let host = streamingHost else {
            // Never reserve the gap between the old content end and the new
            // one here: that band has nothing drawn in it and the hold pins
            // the reader inside it (constraint 9, `assertNothingBlank`). The
            // clamp it avoided self-corrects in a frame. The anchor's slack
            // is a different quantity — capped at one viewport minus the
            // prompt, under the cell that just replaced the stream.
            // The card is ink, like the stream: drawn past the cells and
            // counted in `contentSize`, unlike the gap above.
            // The card grows after its settle (a verdict, the title's row): a reader on its foot stays on it. Read
            // here, not in the card's geometry callback, which a pass that measured first leaves seeing no change.
            let atFoot = cardHost != nil && readerIsAtTheEnd, before = cardHeight
            let card = layoutCard(after: cellsHeight, width: collectionView.bounds.width)
            if atFoot, card > before + 0.5 { followTheCard() }
            let toggledBy = cardStillUntil == .infinity ? card - before : 0
            if abs(toggledBy) > 0.5 {
                cardStillUntil = CACurrentMediaTime() + 0.5
                if toggledBy < 0, isGenerating { cardLeft = true }
            }
            let readerWas = collectionView.contentOffset.y
            // What the reply (and the card) are short of the stream they replaced stays reserved under them: the chip
            // that was waiting for [DONE] leaving must not pull a reader at the end down (TranscriptStreamInk).
            let reserve = inkBelowHandedOffReply().map { streamInk.reserve(inkBelowReplyTop: $0 + card) } ?? 0
            let placeholder = anchorGeometry()?.placeholder ?? 0
            let room = roomTheCardLeft(ink: card, placeholder: placeholder)
            let slack = max(placeholder, reserve, room.kept)
            setTrailing(ink: card, inset: max(chrome + slack, reflowInsetFloor ?? 0))
            followHandoff()
            bringInPastTheEndAfterTheCard()
            if room.gaveBack { comeBackFromPastTheEnd(at: readerWas) }
            if abs(toggledBy) > 0.5 {
                if toggledBy > 0 { showTheOpenedSection(grownBy: toggledBy) }
                comeBackFromPastTheEnd(at: readerWas)
                toggledRow = nil
            }
            return
        }
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        #if DEBUG
        // How many times a generation actually measures the streaming view.
        // `sizeThatFits` on a table-bearing answer costs 8.4ms mounted-once
        // (Debug sim, PerformanceBenchmarks), so the count per pacer tick is
        // the difference between a fifth of the frame budget and several
        // frames of it.
        StreamingMeasureCounter.shared.measured()
        #endif
        let chunk = TranscriptSignposts.begin("stream chunk")
        // `sizeThatFits` is the authoritative height — the reported geometry
        // above can only ever describe the box it was given, so measuring from
        // it would ratchet and never grow back.
        let fitted = host.sizeThatFits(in: CGSize(width: width,
                                                  height: UIView.layoutFittingExpandedSize.height))
        streamingHeight = fitted.height
        if fitted.height > 1 { lastKnownStreamingHeight = fitted.height }
        #if DEBUG
        traceStreamGeometry(streamHeight: fitted.height)
        #endif
        let frame = CGRect(x: 0, y: cellsHeight, width: width, height: fitted.height)
        if host.view.frame != frame { host.view.frame = frame }
        keepUnderTheEdgeEffect(host.view)
        // Counted, not drawn: a small shrink is held below the text so the follow never goes back (TranscriptStreamInk).
        let ink = streamInk.measure(fitted.height)
        let card = layoutCard(after: frame.maxY, width: width)
        // SLACK, AND WHY IT IS NOT A BLANK BAND. `placeholder` is what the
        // reply has not grown into yet; reserving it is what lets the prompt
        // sit near the top instead of being slammed against the composer, and
        // it shrinks 1:1 as `fitted.height` grows, so the reachable end stays
        // put and a whole short reply arrives without moving the offset.
        //
        // It is computed AFTER `streamingHeight` is updated above, so the
        // geometry describes this pass and not the last one. It is zero the
        // moment the streaming host is gone — see `anchorGeometry`.
        let placeholder = anchorGeometry()?.placeholder ?? 0
        let room = roomTheCardLeft(ink: ink + card, placeholder: placeholder)
        setTrailing(ink: ink + card, inset: chrome + max(placeholder, room.kept))
        TranscriptSignposts.end("stream chunk", chunk, fitted.height, ink)
    }

    /// The following reader's anchored offset this pass: their offset against the stream, moved by what moved above the
    /// answer's last line (the reply's top, less the fold). Nil once the follow is over or the reply is not `.latest`.
    private func anchoredFollowOffset() -> CGFloat? {
        guard let follow = handoffFollow, CACurrentMediaTime() < follow.until, !interrupted,
              let path = transcriptLastMessageIndexPath(in: collectionView),
              path.section == TranscriptSection.latest.rawValue,
              dataSource.itemIdentifier(for: path) == handoffReply,
              let top = collectionView.layoutAttributesForItem(at: path)?.frame.minY else { return nil }
        return follow.aim + (top - streamInk.fold - follow.streamTop)
    }

    /// Writes the change in the anchored offset, in this pass, before the pin: the content above the reader moved and
    /// the reader moves with it, so nothing on screen does. Never a glide: that is a jump with a tail.
    private func followHandoff() {
        let cv = collectionView
        let uikit = cv.takeUncommandedShift()
        guard let anchored = anchoredFollowOffset(), var follow = handoffFollow else { return }
        let moved = anchored - follow.applied
        follow.applied = anchored
        handoffFollow = follow
        // ONE WRITE, AND ONLY WHAT UIKIT DID NOT. When the change above comes in with the apply, UIKit has already
        // moved the offset by it (an "offset write: other"); writing it again doubled the fold and the settle glided
        // the difference back (ThinkThenAnswer, a 2026-12 CI run: -615, -615, then +615). A pull-back with nothing moved
        // above is not compensation: UIKit clamped a reader past a short end (the swap's first measure, or the
        // re-measure's own apply before its height is in). Put back, never past an end that is already measured.
        TranscriptSignposts.anchor(top: anchored - follow.aim + follow.streamTop, moved: moved, uikit: uikit,
                                   offset: cv.contentOffset.y, end: cv.maxContentOffsetY)
        guard !cv.isTracking, !cv.isDragging, !cv.isDecelerating else { return }
        let shift = moved - uikit
        if abs(moved) > 0.5, abs(shift) > 0.5 {
            cv.moveOffset(to: cv.contentOffset.y + shift, "offset write: fold/above anchor")
        } else if uikit < -0.5 || handoffMeasurePending {
            let back = handoffMeasurePending ? anchored : min(anchored, cv.maxContentOffsetY)
            if cv.contentOffset.y < back - 0.5 { cv.moveOffset(to: back, "offset write: anchor kept") }
        }
    }

    /// The re-measure has not run, or the layout has not taken the height the reply's cell then reported: this pass's
    /// end is the swap's first measure.
    private var handoffMeasurePending: Bool {
        guard let handoffReply else { return false }
        if !handoffRemeasured || latestSectionRefreshScheduled { return true }
        guard let path = dataSource.indexPath(for: handoffReply),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
              let measured = TranscriptRowHeightCache.height(for: handoffReply) else { return false }
        return measured > frame.height + 0.5
    }

    /// Where the settle stops pulling a following reader up while the re-measure is pending: their anchored offset.
    private func followSettleFloor() -> CGFloat? {
        guard handoffMeasurePending, anchoredFollowOffset() != nil else { return nil }
        return handoffFollow?.applied
    }

    /// The settle's aim for a following reader: the anchored offset plus whatever grew below the answer (the footer,
    /// the card), never the end when the end is further (a folded reply that now fits the screen keeps its answer).
    private func followSettleTarget() -> CGFloat? {
        guard let anchored = handoffFollow.map(\.applied), anchoredFollowOffset() != nil,
              let below = inkBelowHandedOffReply() else { return nil }
        let grown = below + cardHeight - (streamInk.handedOff - streamInk.fold)
        return anchored + max(0, grown)
    }

    /// From the top of the reply that replaced the stream to the cells' end, while it is still `.latest`; else nil.
    private func inkBelowHandedOffReply() -> CGFloat? {
        guard streamInk.handedOff > 0, let handoffReply,
              let path = transcriptLastMessageIndexPath(in: collectionView),
              path.section == TranscriptSection.latest.rawValue,
              dataSource.itemIdentifier(for: path) == handoffReply,
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
        return max(0, cellsHeight - frame.minY)
    }

    // MARK: Follow

    /// The last user message — what phase A anchors to. Supplied by the host
    /// (`Shape.lastUserMessageID`); a `TranscriptItem` carries only a UUID,
    /// so the collection view cannot work out a role for itself.
    var anchorItem: TranscriptItem?

    /// This layout pass's geometry, or nil when there is no prompt yet.
    /// Feeds `placeholder` — the reserve in `contentInset.bottom` — and
    /// nothing else. Deliberately NOT a scroll target: see
    /// `TranscriptViewport.resolve`.
    private func anchorGeometry() -> TranscriptAnchorGeometry? {
        guard let anchorItem,
              let path = dataSource.indexPath(for: anchorItem),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
              collectionView.bounds.height > 1
        else { return nil }
        return TranscriptAnchorGeometry(
            userHeight: frame.height,
            visibleHeight: collectionView.bounds.height,
            topFade: chrome.topOverlayHeight(titleMaxYInCanvas: measuredTitleMaxY()),
            // THE HOME INDICATOR COUNTS. `contentInsetAdjustmentBehavior` is
            // `.always`, so the scroll view adds its own safe area on top of
            // whatever `contentInset.bottom` says. Leaving it out here makes
            // the reserve 34pt too generous, the content scrolls 34pt past
            // the anchor, and every pin-to-end moment lands a line off — the
            // prompt drifted exactly 34pt in the anchor test before this.
            chrome: bottomChromeInset + windowBottomInset,
            // Ink, not intent: the stream lives past the cells, the cell
            // that replaces it inside. Adding both is what keeps the reserve
            // still at `[DONE]` instead of clamping the prompt back down.
            inkBelow: (streamingHost == nil ? 0 : streamInk.held) + cardHeight
                + max(0, cellsHeight - frame.maxY))
    }

    /// Asked once per layout pass: a theme change's reflow hold first (counting the pass), else the follow's rule.
    private func layoutPassIntent() -> TranscriptViewport {
        let height = cellsHeight
        if var held = reflowHold, !isFollowingStream {
            let holding = held.pass(contentHeight: height)
            reflowHold = holding ? held : nil
            if holding, let y = held.anchor.offset(contentHeight: height, rowMaxY: { item in
                dataSource.indexPath(for: item).flatMap { collectionView.layoutAttributesForItem(at: $0)?.frame.maxY }
            }) {
                return .hold(y: y)
            }
        } else if isFollowingStream {
            reflowHold = nil
        }
        if reflowInsetFloor != nil, reflowHold == nil, isFollowingStream || jumpCharacter?.row == nil {
            reflowInsetFloor = nil
            collectionView.setNeedsLayout()
        }
        return viewportIntent
    }

    private var viewportIntent: TranscriptViewport {
        TranscriptViewport.resolve(
            generating: isGenerating,
            interrupted: interrupted,
            now: CACurrentMediaTime(),
            settleUntil: settleDeadline,
            holdY: hold.map { anchoredHoldY() ?? $0 },
            holdUntil: holdDeadline)
    }

    /// The hold's offset from the row it was anchored to, this pass.
    private func anchoredHoldY() -> CGFloat? {
        guard let holdAnchor else { return nil }
        let latest = transcriptLastMessageIndexPath(in: collectionView).flatMap { path -> (TranscriptItem, CGFloat)? in
            guard path.section == TranscriptSection.latest.rawValue,
                  let item = dataSource.itemIdentifier(for: path),
                  let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
            return (item, frame.minY)
        }
        return holdAnchor.offset(cellsEnd: cellsHeight, latest: latest.map { (item: $0.0, minY: $0.1) },
                                 fold: streamInk.fold) { item in
            dataSource.indexPath(for: item).flatMap { collectionView.layoutAttributesForItem(at: $0)?.frame.minY }
        }
    }

    /// Whether the transcript is tracking the answer right now — by anchoring
    /// the prompt or by pinning the end, which is one state as far as the
    /// trace's `follow=` column is concerned.
    private var isFollowingStream: Bool { isGenerating && !interrupted }

    /// Holds the transcript steady for a beat while the layout settles: on
    /// the prompt if the answer still fits the viewport, on the end if it
    /// does not. At turn start that distinction is the whole point — this
    /// used to slam an empty answer against the composer.
    /// Cancelled by the first touch — the user asking for a position always
    /// outranks the settle.
    private func armSettle(seconds: CFTimeInterval) {
        settleDeadline = CACurrentMediaTime() + seconds
        collectionView.setNeedsLayout()
    }

    /// Holds the reader to the row under their eye (the reply's top while it is the stream), absolute offset as the
    /// fallback — never a distance from the end: that feeds every height change below a deep reader into their
    /// position (measured: it moved one 583pt). `TranscriptHandoffTests`, `StreamJumpReplayTests`.
    private func armHold(seconds: CFTimeInterval) {
        let cv = collectionView
        hold = cv.contentOffset.y
        holdDeadline = CACurrentMediaTime() + seconds
        // The row under the eye, so a row above it re-estimated (the prompt leaving `.latest`) moves the reader
        // with it, not out from under them. Still never a distance from the end.
        let eyeY = cv.contentOffset.y + cv.bounds.height / 2
        let shown = CGRect(origin: cv.contentOffset, size: cv.bounds.size)
        let rows = (cv.collectionViewLayout.layoutAttributesForElements(in: shown) ?? []).compactMap {
            a -> (item: TranscriptItem, minY: CGFloat, maxY: CGFloat)? in
            guard a.representedElementCategory == .cell, a.frame.height > 1,
                  let item = dataSource.itemIdentifier(for: a.indexPath) else { return nil }
            return (item, a.frame.minY, a.frame.maxY)
        }
        let latestPath = transcriptLastMessageIndexPath(in: cv)
        holdAnchor = TranscriptHandoffAnchor.capture(
            offset: cv.contentOffset.y, viewport: cv.bounds.height, eyeY: eyeY, cellsEnd: cellsHeight,
            latest: latestPath.flatMap { dataSource.itemIdentifier(for: $0) }, rows: rows)
        cv.setNeedsLayout()
    }

    /// Gives the offset back to the reader.
    private func releaseHeldOffset() {
        hold = nil
        holdAnchor = nil
        holdDeadline = 0
    }

    func update(isGenerating generating: Bool, interrupted externalInterruption: Bool,
                threadID newThreadID: UUID) {
        let turnStarted = generating && !isGenerating
        let turnEnded = !generating && isGenerating
        isGenerating = generating
        // A reply streaming, starting or ending wakes the character (it rests when the chat is idle).
        if generating || turnEnded { jumpCharacter?.wake(now: Date()) }
        threadID = newThreadID

        // The host is authoritative for the flag — `ChatGeneration.generate()`
        // clears it on every send, which is how the follow re-arms for the next
        // turn (`testTheFollowReArmsOnTheNextSend`).
        if interrupted != externalInterruption {
            interrupted = externalInterruption
            isUserDriving = false
            if interrupted { endTheFollow() }
        }

        if turnStarted {
            lastKnownStreamingHeight = 0
            streamInk.beginTurn()
            collectionView.settleGlides = false
            handoffFollow = nil
            latestEstimate = 120
            if let height = retriedQuestionHeight { latestEstimate = height; latestIsRetriedQuestion = true }
            // The streaming view has just been mounted; put it on screen
            // before the model has written anything into it.
            armSettle(seconds: 0.6)
        }
        if turnEnded {
            pendingHandoffSeed = max(streamingHeight, lastKnownStreamingHeight)
            streamInk.endTurn()
            // THE READER'S POSITION IS CAPTURED FIRST, before anything in this
            // method can write `contentOffset` — the glide below is exactly
            // such a writer.
            if interrupted { armHold(seconds: 1.0) }
            // A glide aimed at the streaming view's end must not keep
            // running after that view is gone — it leaves the persisted
            // row and the leftover offset overlapping. For a reader who
            // scrolled away it must not LAND either: its aim is the end, and
            // landing it would deliver them there.
            followAimAtTurnEnd = interrupted ? nil
                : collectionView.glide.map { min($0.to, collectionView.maxContentOffsetY) } ?? collectionView.contentOffset.y
            if interrupted { collectionView.abandonGlide() } else { collectionView.cancelGlide() }
            // The persisted message has just replaced the streaming view, and
            // its cell has to be MEASURED AGAIN — see `handoffReconfigure`.
            needsHandoffReconfigure = true
        }
        if turnEnded, !interrupted {
            // THE LANDING. The reasoning block folds when the persisted row
            // replaces the streaming view (~1,800pt measured), which is a real
            // content change and moves the true end of the transcript. Holding
            // the end through it puts the viewport on the answer rather than
            // wherever the pre-fold height had it.
            //
            // Skipped when the user scrolled away: dragging someone back to
            // the bottom at the end of a turn they walked away from is the
            // behaviour `scrollInterrupted` exists to prevent.
            // GLIDES, as on Android: an end that moved on (a footer, a card) is ridden to, never snapped to; an end
            // that came in is met in the pass (`PinningCollectionView.settleGlides`).
            collectionView.settleGlides = true
            armSettle(seconds: 1.0)
        }
        collectionView.showsVerticalScrollIndicator = !generating
        collectionView.setNeedsLayout()
    }

    /// The explicit "go to the end" the host asks for after a turn is
    /// committed (`llm.scrollToBottomToken`) and when the keyboard rises.
    ///
    /// `animated` is for the debug-card reveal: an immediate pin would snap
    /// the answer up by the panel's height. The keyboard path stays
    /// unanimated — it rides the keyboard's own animation via the inset.
    func scrollToEnd(animated: Bool = false) {
        guard !interrupted else { return }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            // The card's reveal is the reader's next place: the fold's hold gives way to it.
            releaseHeldOffset()
            // INSIDE THE TURN'S HAND-OFF, the card is what grew below the answer: the settle rides to it (0.12 s /
            // 0.40 s) and re-reads it each pass as it measures. Not the jump-to-latest ride, whose lay-out-the-end and
            // ride-start writes ran against UIKit's own for 0.3 s (FinishExtras, a 2026-12 CI run).
            if anchoredFollowOffset() != nil {
                armSettle(seconds: 1.0)
                return
            }
            // The transcript's own glide, re-aimed by the pin while the card measures: a UIView animation to the end
            // read when the card mounted (0 pt) landed a card's height short (LateCardFollowUITests).
            collectionView.layoutIfNeeded()
            settleDeadline = CACurrentMediaTime() + 0.3
            settleDeadline += collectionView.glideToEnd()
            return
        }
        armSettle(seconds: 0.5)
    }

    /// Lands the viewport on one message — the search deep-link. The settle
    /// pin the thread-open apply armed is cancelled: it pins the END, and
    /// this is the one open that must not land there. Self-sizing means rows
    /// above the target keep resolving estimates after the first scroll and
    /// shove the target's frame around, so the landing is re-asserted a few
    /// times — unless the user has touched the scroll view, whose position
    /// always outranks ours. No layout invalidation anywhere (constraint 11).
    func scrollTo(messageID: UUID, fraction: Double = 0) {
        let item = TranscriptItem.message(messageID)
        guard dataSource.indexPath(for: item) != nil else { return }
        settleDeadline = 0
        assertDeepLinkTarget(item, fraction: fraction, remaining: 6, flash: true)
    }

    private func assertDeepLinkTarget(_ item: TranscriptItem, fraction: Double,
                                      remaining: Int, flash: Bool) {
        guard let path = dataSource.indexPath(for: item) else { return }
        let cv = collectionView
        guard !cv.isTracking, !cv.isDragging, !cv.isDecelerating else { return }
        cv.layoutIfNeeded()
        guard let frame = cv.layoutAttributesForItem(at: path)?.frame else { return }

        // Land the MATCH on screen, not merely the message: the frame's top,
        // plus the match's share of its height, less some context above it.
        // Until the cell dequeues, `frame.height` is the 120pt estimate and
        // the fraction offset is tiny — the re-asserts below recompute
        // against the real height once self-sizing resolves it.
        let fade = chrome.topOverlayHeight(titleMaxYInCanvas: measuredTitleMaxY())
        let visible = cv.bounds.height
            - cv.adjustedContentInset.top - cv.adjustedContentInset.bottom - fade
        var target = frame.minY - fade
        if fraction > 0, frame.height > visible {
            target = frame.minY + fraction * frame.height - fade - 90
            target = min(target, frame.maxY - visible * 0.5)
            target = max(target, frame.minY - fade)
        }
        target = min(max(target, -cv.adjustedContentInset.top), cv.maxContentOffsetY)
        cv.moveOffset(to: target, "offset write: deep link")
        #if DEBUG
        StreamTrace.event("[deeplink] assert remaining=\(remaining) "
            + "frameY=\(Int(frame.minY)) h=\(Int(frame.height)) "
            + "frac=\(String(format: "%.2f", fraction)) target=\(Int(target)) "
            + "contentH=\(Int(cellsHeight))")
        #endif
        var flashStillWanted = flash
        if flash, let cell = cv.cellForItem(at: path) {
            flashDeepLinkHighlight(on: cell)
            flashStillWanted = false
        }
        guard remaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.assertDeepLinkTarget(item, fraction: fraction,
                                       remaining: remaining - 1,
                                       flash: flashStillWanted)
        }
    }

    /// One brief tint pulse so the eye finds the message it was promised.
    private func flashDeepLinkHighlight(on cell: UICollectionViewCell) {
        let overlay = UIView(frame: cell.contentView.bounds.insetBy(dx: -4, dy: -2))
        overlay.backgroundColor = cell.tintColor.withAlphaComponent(0.18)
        overlay.layer.cornerRadius = 12
        overlay.isUserInteractionEnabled = false
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cell.contentView.addSubview(overlay)
        UIView.animate(withDuration: 1.0, delay: 0.35, options: [.curveEaseOut]) {
            overlay.alpha = 0
        } completion: { _ in overlay.removeFromSuperview() }
    }

    /// Distance from the real scroll view: the last message's bottom (the stream while one runs) below the panel's
    /// top edge. Never from an estimate: a row UIKit has not dequeued counts as far.
    private func updateJumpToLatest() {
        let cv = collectionView
        guard cv.bounds.height > 1 else { return }
        let rest = cv.adjustedContentInset.bottom - cv.contentInset.bottom + bottomChromeInset
        let lastRow: JumpToLatestState.LastRow
        if streamingHost != nil {
            lastRow = .bottom(cellsHeight + streamingHeight)
        } else if let path = transcriptLastMessageIndexPath(in: cv) {
            // The request card hosts after the last cell: the end is its bottom, or the button goes with it still below.
            let card = cardHost.flatMap { $0.view.superview == nil ? nil : $0.view.frame.minY + cardHeight }
            lastRow = cv.cellForItem(at: path).map { .bottom(max($0.frame.maxY, card ?? 0)) } ?? .notLaidOut
        } else {
            lastRow = .none
        }
        let distance = JumpToLatestState.distance(lastRow: lastRow,
                                                  visibleEnd: cv.contentOffset.y + cv.bounds.height - rest)
        if jump.onGeometry(distance: distance, viewport: cv.bounds.height - rest,
                           landing: CACurrentMediaTime() < settleDeadline || cv.glide != nil) {
            publishJump(animated: true)
        }
    }

    /// The tap: one glide to where the follow holds the end — the end of the range, phase A's reserve included, so a
    /// reply still streaming keeps arriving on screen. The tap resumes the follow; it does not wait for the arrival.
    func jumpToLatest() {
        jump.onTap()
        publishJump(animated: true)
        releaseHeldOffset()
        // Armed before the glide's first write: it lands the end once rows realised on the way have moved it. A ride
        // in flight keeps the button down by itself (a re-aim outlives this deadline).
        settleDeadline = CACurrentMediaTime() + 0.3
        settleDeadline += collectionView.glideToEnd()
        setInterrupted(false)
    }

    /// The follow's glide and the settle both aim at the end: an interruption ends both, or the glide's landing clears it
    /// (StreamJumpReplayTests' scrolled-up park) and the settle's `.immediate` pin snaps the reader there
    /// (TranscriptHandoffTests.testATurnEndingWhileReadingHistoryLeavesTheReaderWhereTheyWere).
    private func endTheFollow() {
        if settleDeadline > CACurrentMediaTime() {
            TranscriptSignposts.event("settle ended: interrupted", collectionView.contentOffset.y,
                                      collectionView.maxContentOffsetY)
        }
        settleDeadline = 0
        guard collectionView.glide != nil else { return }
        TranscriptSignposts.event("glide ended: interrupted", collectionView.contentOffset.y, collectionView.glide?.to ?? 0)
        collectionView.abandonGlide()
    }

    private func setInterrupted(_ value: Bool) {
        guard interrupted != value else { return }
        interrupted = value
        if value { endTheFollow() }
        #if DEBUG
        StreamTrace.event(value
            ? "scrollInterrupted SET (drag \(Int(Self.interruptionThreshold))pt+)"
            : "scrollInterrupted CLEARED (back at the end)")
        #endif
        onInterruptionChanged?(value)
    }

    // MARK: Text selection

    /// Textual's `UITextInteractionView` does not clear its selection on a tap
    /// or after a copy. Ported verbatim in behaviour from the SwiftUI
    /// transcript's `DismissTextSelectionOnTap`, minus the representable that
    /// existed only to go looking for the scroll view — here the scroll view is
    /// right there.
    private func installTextSelectionDismissal() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionDismissTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        collectionView.addGestureRecognizer(tap)
    }

    @objc private func handleSelectionDismissTap(_ gesture: UITapGestureRecognizer) {
        guard let window = gesture.view?.window else { return }
        Self.clearTextSelections(in: window)
    }

    private static func clearTextSelections(in view: UIView) {
        if let textInput = view as? UITextInput, textInput.selectedTextRange != nil {
            view.perform(NSSelectorFromString("setSelectedTextRange:"), with: nil)
            _ = view.resignFirstResponder()
        }
        for subview in view.subviews { clearTextSelections(in: subview) }
    }

    // MARK: Trace

    /// WHERE THE SPACE ACTUALLY IS, logged once per turn end.
    ///
    /// Two "large gap" reports in one afternoon turned out to be two different
    /// defects in two different places, and both times the screenshot could
    /// say WHERE the gap was but not WHAT it was made of — a cell taller than
    /// its content, a row that renders nothing, content that ends early, or
    /// the composer's own reserved inset. Those are four different bugs with
    /// four different fixes, and a fixture reproduces none of them faithfully
    /// (`Color.clear` expands to fill a floor; the device's fonts and safe
    /// area are its own).
    ///
    /// So the transcript says it out loud, into the same trace the scroll
    /// analysis already reads. Each line is a realised row and its height;
    /// the summary line is what sits after the last one.
    #if DEBUG
    func dumpColumn(_ label: String) {
        let dump = TranscriptSignposts.begin("column dump")
        defer { TranscriptSignposts.end("column dump", dump, collectionView.contentOffset.y, cellsHeight) }
        let history = collectionView.numberOfItems(inSection: TranscriptSection.transcript.rawValue)
        let latest = collectionView.numberOfSections > TranscriptSection.latest.rawValue
            ? collectionView.numberOfItems(inSection: TranscriptSection.latest.rawValue) : 0
        let count = history + latest
        var lines = ["[column] \(label) items=\(count)"]
        var previousMaxY: CGFloat?
        let paths: [IndexPath] = {
            var out: [IndexPath] = []
            let t = TranscriptSection.transcript.rawValue
            for index in max(0, history - 6)..<history {
                out.append(IndexPath(item: index, section: t))
            }
            let l = TranscriptSection.latest.rawValue
            for index in 0..<latest {
                out.append(IndexPath(item: index, section: l))
            }
            return out
        }()
        for path in paths {
            let index = path.section == TranscriptSection.latest.rawValue
                ? history + path.item : path.item
            guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { continue }
            let gap = previousMaxY.map { frame.minY - $0 } ?? 0
            let realised = collectionView.cellForItem(at: path) != nil
            let item = dataSource.itemIdentifier(for: path)
            let floor = item.flatMap(TranscriptRowHeightCache.height(for:)) ?? -1
            let content = (collectionView.cellForItem(at: path)?.contentView.subviews.first)
                .map { $0.systemLayoutSizeFitting(
                    CGSize(width: frame.width, height: UIView.layoutFittingExpandedSize.height),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel).height } ?? -1
            lines.append(String(format: "[column]   row %d y=%.1f h=%.1f gap=%.1f realised=%@ floor=%.1f content=%.1f",
                                index, frame.minY, frame.height, gap, realised ? "y" : "n",
                                floor, content))
            previousMaxY = frame.maxY
        }
        // THE TAIL IS PART OF THE COLUMN, and the first run of this found
        // 120pt of it after the last message — one item at the layout's
        // estimate, never realised and therefore never measured down to the
        // nothing it renders.
        let tailSection = TranscriptSection.tail.rawValue
        let tailCount = collectionView.numberOfItems(inSection: tailSection)
        lines.append("[column]   tail items=\(tailCount)")
        for index in 0..<tailCount {
            let path = IndexPath(item: index, section: tailSection)
            guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { continue }
            let realised = collectionView.cellForItem(at: path) != nil
            let identity = dataSource.itemIdentifier(for: path).map { "\($0)" } ?? "?"
            let floor = dataSource.itemIdentifier(for: path)
                .flatMap(TranscriptRowHeightCache.height(for:)) ?? -1
            let content = (collectionView.cellForItem(at: path)?.contentView.subviews.first)
                .map { $0.systemLayoutSizeFitting(
                    CGSize(width: frame.width, height: UIView.layoutFittingExpandedSize.height),
                    withHorizontalFittingPriority: .required,
                    verticalFittingPriority: .fittingSizeLevel).height } ?? -1
            lines.append(String(format: "[column]   tail %d y=%.1f h=%.1f realised=%@ floor=%.1f content=%.1f %@",
                                index, frame.minY, frame.height, realised ? "y" : "n",
                                floor, content, identity))
            previousMaxY = max(previousMaxY ?? 0, frame.maxY)
        }
        if let stream = streamingHost?.view.frame {
            lines.append(String(format: "[column]   stream y=%.1f h=%.1f gapAbove=%.1f",
                                stream.minY, stream.height, stream.minY - (previousMaxY ?? 0)))
        }
        if let card = cardHost?.view.frame {
            lines.append(String(format: "[column]   card y=%.1f h=%.1f", card.minY, card.height))
        }
        let end = previousMaxY ?? 0
        lines.append(String(format: "[column]   contentH=%.1f afterLastRow=%.1f inset=%.1f "
                            + "chrome=%.1f home=%.1f offset=%.1f visible=%.1f",
                            cellsHeight,
                            cellsHeight - end,
                            collectionView.contentInset.bottom,
                            bottomChromeInset, windowBottomInset,
                            collectionView.contentOffset.y,
                            collectionView.bounds.height))
        for line in lines { StreamTrace.event(line) }
    }
    #endif

    #if DEBUG
    private var lastPassOffset: CGFloat?

    /// The offset moved and WE DID NOT MOVE IT. One line per occurrence, only
    /// while a turn is running, so a quiet generation logs nothing at all.
    fileprivate func recordUnpinnedMotion(offset: CGFloat, pinned: Bool) {
        defer { lastPassOffset = offset }
        guard isGenerating, let previous = lastPassOffset else { return }
        let delta = offset - previous
        guard !pinned, abs(delta) > 0.4 else { return }
        StreamTrace.event("[unpinned] delta=\(String(format: "%.1f", delta)) "
            + "offset=\(Int(offset)) contentH=\(Int(cellsHeight)) "
            + "inset=\(Int(collectionView.contentInset.bottom)) "
            + "intr=\(interrupted ? 1 : 0) drag=\(isUserDriving ? 1 : 0)")
    }

    private var lastTracedStreamHeight: CGFloat = -1

    /// CONTENT MOTION, WHICH `recordGeometry` STRUCTURALLY CANNOT SEE: that
    /// trace samples on scroll, so a parked reader produces no samples however
    /// much the reply reflows under them. A silent trace is not "nothing
    /// moved". Keyed on the streaming view's height; emits only on change.
    private func traceStreamGeometry(streamHeight: CGFloat) {
        guard abs(streamHeight - lastTracedStreamHeight) > 0.4 else { return }
        lastTracedStreamHeight = streamHeight
        StreamTrace.event("[streamgeom] streamH=\(Int(streamHeight)) "
            + "originY=\(Int(cellsHeight)) "
            + "inset=\(Int(collectionView.contentInset.bottom)) "
            + "offset=\(Int(collectionView.contentOffset.y))")
    }

    private var lastTracedGeometry: (CGFloat, CGFloat, CGFloat)?

    /// Emits the same `[scrolltrace]` line the SwiftUI transcript emitted, with
    /// the same columns in the same order. The out-of-band trace analyzers
    /// parse it, and the whole point of the
    /// overscroll metric is that the two implementations' numbers are
    /// comparable — ~600 samples per generation before, zero after.
    fileprivate func recordGeometry() {
        // contentH is the END OF THE SCROLLABLE CONTENT: the cells plus
        // the streaming view and the card, never the composer chrome. Getting that split
        // wrong silently rescales the overscroll metric the trace analyzer
        // computes, which is what this file is judged
        // by — reporting raw `contentSize` made a healthy follow read as
        // 31,805 against 24,664.
        let geometry = (collectionView.contentOffset.y,
                        cellsHeight + streamingHeight + cardHeight,
                        collectionView.bounds.height)
        if let last = lastTracedGeometry, last == geometry { return }
        lastTracedGeometry = geometry
        TranscriptTrace.geometry(offset: geometry.0, contentHeight: geometry.1,
                                 visibleHeight: geometry.2, generating: isGenerating,
                                 interrupted: interrupted, dragged: isUserDriving,
                                 following: isFollowingStream)
    }
    #else
    fileprivate func recordGeometry() {}
    #endif
}

// MARK: - Scroll delegate: the follow's state machine

extension TranscriptViewController: UICollectionViewDelegate {

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isUserDriving = true
        dragAnchorY = scrollView.contentOffset.y
        flungTowardHistory = false
        // A touch is a statement of intent about where the transcript should
        // be. Whatever the settle window was doing, it is now the user's.
        settleDeadline = 0
        releaseHeldOffset()
        handoffFollow = nil
        reflowHold = nil
        (scrollView as? PinningCollectionView)?.cancelGlide()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        jumpCharacter?.wake(now: Date())
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript("scroll", traceState)
        #endif
        recordGeometry()
        updateJumpToLatest()

        guard let collectionView = scrollView as? PinningCollectionView else { return }
        let fromEnd = collectionView.distanceFromEnd

        // BACK AT THE END RESUMES THE FOLLOW, whoever put it there. This is the
        // only unconditional half of the rule, and it is safe precisely because
        // it can only CLEAR: while interrupted the pin is off, so a growing
        // answer pushes the end further away, never closer.
        if fromEnd <= Self.interruptionThreshold {
            setInterrupted(false)
            if !scrollView.isTracking && !scrollView.isDragging && !scrollView.isDecelerating {
                isUserDriving = false
            }
            return
        }

        // AWAY FROM THE END ONLY COUNTS IF A FINGER PUT IT THERE: the finger's travel, never the offset's under it.
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        let pan = scrollView.panGestureRecognizer
        let touch: TranscriptScrollAway
        if scrollView.isDecelerating, !scrollView.isTracking {
            touch = .momentum(towardHistory: flungTowardHistory, travel: dragAnchorY - scrollView.contentOffset.y)
        } else if pan.state == .began || pan.state == .changed {
            touch = .finger(travel: pan.translation(in: scrollView).y)
        } else {
            touch = .finger(travel: 0)
        }
        if touch.latches, !interrupted {
            TranscriptSignposts.event("interruption: latched", dragAnchorY - scrollView.contentOffset.y,
                                      pan.translation(in: scrollView).y)
            setInterrupted(true)
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        flungTowardHistory = velocity.y < 0
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { isUserDriving = false }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        isUserDriving = false
    }

    func collectionView(_ collectionView: UICollectionView,
                        willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        #if DEBUG
        if indexPath.section == TranscriptSection.transcript.rawValue
            || indexPath.section == TranscriptSection.latest.rawValue {
            RealizedRowCounter.shared.entered()
        }
        #endif
        fadeInIfArriving(cell, item: dataSource.itemIdentifier(for: indexPath))
        if let item = dataSource.itemIdentifier(for: indexPath),
           item == handoffItemToRelax {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                TranscriptRowHeightCache.forget(item)
                self.reconfigure([item], droppingFloor: false)
            }
        }
    }

    /// The content view, not the cell: the layout writes a cell's own alpha. Cells are reused, so every other row is set
    /// back to opaque.
    private func fadeInIfArriving(_ cell: UICollectionViewCell, item: TranscriptItem?) {
        let content = cell.contentView
        content.alpha = 1
        guard let item else { return }
        if item == .pending, cardLeaving != nil {
            content.alpha = 0
        } else if arriving.remove(item) != nil {
            content.alpha = 0
            // Next turn of the run loop: the apply that shows the cell runs with animations off.
            DispatchQueue.main.async { Self.fade { content.alpha = 1 } }
        }
    }

    func collectionView(_ collectionView: UICollectionView,
                        didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        #if DEBUG
        if indexPath.section == TranscriptSection.transcript.rawValue
            || indexPath.section == TranscriptSection.latest.rawValue {
            RealizedRowCounter.shared.left()
        }
        #endif
    }
}

extension TranscriptViewController: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    /// Long presses own text selection; this tap only fires when none is
    /// recognised.
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        other is UILongPressGestureRecognizer
    }
}

/// Blur + a dim that never goes fully opaque. Masking the effect view
/// (not the scroll view) is what lets text stay faintly readable through
/// the chrome — Claude's clip — without a `CALayer.mask` on the
/// collection view, which follows `contentOffset` and blanks the app.
final class GlassEdgeFadeView: UIView {
    enum Edge { case top, bottom }

    private let blurContainer = UIView()
    private let blur = UIVisualEffectView()
    private let fadeMask = UIView()
    private let blurMask = CAGradientLayer()
    private let dim = CAGradientLayer()
    /// The chat's ground and pattern (ChatBackdrop), at the dim's strength in its place.
    private let backdrop = CALayer()
    private let backdropMask = CAGradientLayer()
    private let edge: Edge

    init(edge: Edge) {
        self.edge = edge
        radius = edge == .top ? ChatGlassFade.topBlurRadius() : ChatGlassFade.marginBlurRadius
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        // Frost of the content, not a glass plate. `UIGlassEffect` is
        // the capsule material (composer, chips). A full-width glass
        // effect reads as a card; Claude's clip is a progressive blur.
        // Mask the container, not the effect view — a mask on
        // `UIVisualEffectView` itself drops the blur on some iOS builds.
        blur.effect = UIBlurEffect(style: .systemThinMaterial)
        blurContainer.backgroundColor = .clear
        blurContainer.addSubview(blur)
        addSubview(blurContainer)
        fadeMask.backgroundColor = .clear
        fadeMask.layer.addSublayer(blurMask)
        blurContainer.mask = fadeMask
        dim.isOpaque = false
        layer.addSublayer(dim)
        backdrop.mask = backdropMask
        backdrop.isHidden = true
        layer.addSublayer(backdrop)
        setStops(edge == .top
                 ? ChatGlassFade.topStops(titleHeight: 110)
                 : ChatGlassFade.bottomStops(ramp: 44, hidden: 72, home: 34))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        clearMaterial()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurContainer.frame = bounds
        blur.frame = bounds
        fadeMask.frame = bounds
        blurMask.frame = bounds
        dim.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        backdropMask.frame = bounds
        CATransaction.commit()
        clearMaterial()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setStops(stops)
        clearMaterial()
    }

    /// Both edges are a plain blur at `radius`: the material's tint filters greyed the text (ComposerEdgeBlurTests). Do not
    /// drop this for a stock material. UIKit may rebuild the filters, so it reruns.
    private func clearMaterial() {
        for layer in blur.subviews.map(\.layer) {
            guard let filters = layer.filters, !filters.isEmpty else { continue }
            let kept = filters.compactMap { $0 as? NSObject }.filter { ($0.value(forKey: "name") as? String) == "gaussianBlur" }
            let r = radius
            guard !kept.isEmpty, kept.count != filters.count
                    || (layer.value(forKeyPath: "filters.gaussianBlur.inputRadius") as? CGFloat) != r else { continue }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for f in kept { f.setValue(r, forKey: "inputRadius") }
            layer.filters = kept
            layer.setValue(r, forKeyPath: "filters.gaussianBlur.inputRadius")
            CATransaction.commit()
        }
    }

    /// The top's blur (`ChatGlassFade.topBlurRadius`, set in lines by the transcript) or the margin's.
    var radius: CGFloat { didSet { if radius != oldValue { clearMaterial() } } }
    private(set) var stops: [ChatGlassFade.Stop] = []
    /// The chat's ground the fade dims toward: the theme's (`ThemeTokens.uiGround`), set by the transcript's owner.
    var ground: UIColor = ThemeTokens.default.uiGround { didSet { setStops(stops) } }
    func setStops(_ stops: [ChatGlassFade.Stop]) {
        self.stops = stops
        let stops = stops.isEmpty
            ? (edge == .top
               ? ChatGlassFade.topStops(titleHeight: 110)
               : ChatGlassFade.bottomStops(ramp: 44, hidden: 72, home: 34))
            : stops
        blurMask.startPoint = CGPoint(x: 0.5, y: 0)
        blurMask.endPoint = CGPoint(x: 0.5, y: 1)
        blurMask.colors = stops.map { UIColor.black.withAlphaComponent($0.blur).cgColor }
        blurMask.locations = stops.map { NSNumber(value: Double($0.location)) }
        // The chat's ground (the theme's; the default's dark is systemBackground).
        let bg = ground.resolvedColor(with: traitCollection)
        dim.startPoint = CGPoint(x: 0.5, y: 0)
        dim.endPoint = CGPoint(x: 0.5, y: 1)
        dim.colors = stops.map { bg.withAlphaComponent($0.dim).cgColor }
        dim.locations = stops.map { NSNumber(value: Double($0.location)) }
        backdropMask.startPoint = dim.startPoint
        backdropMask.endPoint = dim.endPoint
        backdropMask.colors = stops.map { UIColor.black.withAlphaComponent($0.dim).cgColor }
        backdropMask.locations = dim.locations
    }

    /// `image`: the whole window's ground and pattern; `frame`: this view's place in it. Nil: the plain dim. The two
    /// never stack (that would dim the text twice).
    func setBackdrop(_ image: UIImage?, frameInImage frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let image, let cg = image.cgImage, image.size.width > 0, image.size.height > 0 else {
            backdrop.isHidden = true
            backdrop.contents = nil
            dim.isHidden = false
            return
        }
        if backdrop.contents as AnyObject? !== cg { backdrop.contents = cg }
        let crop = CGRect(x: frame.minX / image.size.width, y: frame.minY / image.size.height,
                          width: frame.width / image.size.width, height: frame.height / image.size.height)
        if backdrop.contentsRect != crop { backdrop.contentsRect = crop }
        backdrop.isHidden = false
        dim.isHidden = true
    }

    /// The part of the window's backdrop this fade draws (unit coordinates), or nil: the plain dim.
    var backdropCrop: CGRect? { backdrop.isHidden ? nil : backdrop.contentsRect }
}

// MARK: - The SwiftUI face

/// The transcript, as SwiftUI sees it.
///
/// Rows are built by the HOST, not by this file: `rowBuilder` is a closure
/// `ConversationView` supplies, so the rendering stack (MessageView, Textual,
/// the offer card, the error card) is untouched by this change and stays in
/// one place. What crosses this boundary is a list of identifiers and a
/// function from identifier to view — nothing about how a message looks lives
/// in the collection view layer.
struct TranscriptView: UIViewControllerRepresentable {
    let transcript: [TranscriptItem]
    let tail: [TranscriptItem]
    let threadID: UUID
    let isGenerating: Bool
    let interrupted: Bool
    /// Rows whose CONTENTS depend on something other than their identity —
    /// today, the last user message while an error is showing, which grows a
    /// retry affordance without becoming a different message. A cell already
    /// dequeued holds the SwiftUI view it was built with, so a change like that
    /// has to be asked for; the coordinator diffs this set against the previous
    /// one and reconfigures the union, so an unchanged set costs nothing.
    let volatileItems: Set<TranscriptItem>
    /// What such rows draw from outside their identity: a row whose entry changed is reconfigured though the set did not change.
    var volatileDrawn: [TranscriptItem: TurnRetry.Drawn] = [:]
    /// Title and composer geometry. The canvas is full-bleed; these numbers
    /// become `contentInset` and the bottom fade. See `ChatChrome`.
    var chrome: ChatChrome
    /// The streaming view, or nil when no turn is in flight. Passed as CONTENT
    /// rather than as an item id: it is mounted as a trailing subview of the
    /// scroll view, not as a cell — see `TranscriptSection`.
    let streamingContent: AnyView?
    /// The developer-mode or failure card, hosted after the reply — see
    /// `TranscriptViewController.setTailCard`. `tailCardKey` is its identity.
    var tailCard: AnyView? = nil
    var tailCardKey: String? = nil
    /// What the card draws beyond its identity: a change redraws it in place.
    var tailCardFace: String = ""
    /// The failure card fades out when it goes while its question stays the newest: a retry.
    var tailCardFadesOut = false
    /// The last user message, for phase A of the follow. Identity only —
    /// `TranscriptItem` has no role, and working one out is the host's job.
    /// Nil means there is nothing to anchor to, and the follow is the old
    /// pin-to-end.
    var anchorItem: TranscriptItem? = nil
    /// Bumped by the host to ask for one landing at the end of the content.
    let scrollToEndToken: Int
    /// When the token bumps, slide to the end instead of pinning immediately.
    var scrollToEndAnimated: Bool = false
    /// When the TARGET token bumps, land on this message instead of the end —
    /// the search deep-link. Identity only, like everything else that crosses
    /// this boundary.
    var scrollTargetID: UUID? = nil
    /// Where in the target message the match sits (0...1); a long reply lands
    /// with the matched passage on screen, not two screens below the fold.
    var scrollTargetFraction: Double = 0
    var scrollTargetToken: Int = 0
    let onInterruptionChanged: (Bool) -> Void
    let rowBuilder: (TranscriptItem) -> AnyView

    func makeUIViewController(context: Context) -> TranscriptViewController {
        let controller = TranscriptViewController()
        controller.rowBuilder = rowBuilder
        controller.onInterruptionChanged = onInterruptionChanged
        let theme = context.environment.theme
        controller.jumpCharacter = context.environment.jumpCharacter
        controller.backdropSource = ChatBackdrop.source(theme: theme, dark: context.environment.colorScheme == .dark,
                                                        decorHidden: context.environment.chatDecorHidden)
        TranscriptRowHeightCache.use(style: Self.rowStyle(context.environment))
        // `threadID` is deliberately NOT seeded here: the first
        // `updateUIViewController` must see a thread CHANGE so it arms the
        // settle window that lands a cold open on the newest message.
        context.coordinator.scrollToEndToken = scrollToEndToken
        context.coordinator.scrollTargetToken = scrollTargetToken
        return controller
    }

    func updateUIViewController(_ controller: TranscriptViewController, context: Context) {
        // Re-captured every update: the closure holds the current messages and
        // the current generation state, and a stale one would render a stale
        // transcript into every cell dequeued after it.
        controller.rowBuilder = rowBuilder
        controller.onInterruptionChanged = onInterruptionChanged
        controller.jumpCharacter = context.environment.jumpCharacter
        let theme = context.environment.theme
        controller.backdropSource = ChatBackdrop.source(theme: theme,
                                                        dark: context.environment.colorScheme == .dark,
                                                        decorHidden: context.environment.chatDecorHidden)
        // On every update, not only at creation: a theme picked with the chat open must take the fades' ground along.
        if controller.groundTheme != theme.id { controller.groundTheme = theme.id; controller.ground = theme.uiGround }

        let threadChanged = context.coordinator.threadID != threadID
        context.coordinator.threadID = threadID

        controller.update(isGenerating: isGenerating, interrupted: interrupted,
                          threadID: threadID)
        controller.chrome = chrome
        controller.anchorItem = anchorItem

        // An animated theme change (the theme row's preview) crossfades; never a text-size change. Any theme change
        // holds the bottom through its reflow (another font rewraps every row).
        if context.coordinator.themeID != context.environment.theme.id {
            if context.coordinator.themeID != nil {
                if context.transaction.animation != nil { controller.crossfade(duration: ThemeRowMotion.themeFade) }
                controller.holdBottomThroughReflow()
            }
            context.coordinator.themeID = context.environment.theme.id
        }
        // A theme or text-size change: every row's remembered height is another layout's (TurnGapTitleTests).
        if TranscriptRowHeightCache.use(style: Self.rowStyle(context.environment)) {
            controller.reconfigure(controller.allItems)
        }

        // HAND-OFF ORDER. The overlay carries the reply until the persisted
        // row exists. Tearing it down first painted a frame with neither.
        // Apply the row first so `streamingHeight` still floors its cell,
        // then drop the overlay. Never insert the debug card in this
        // snapshot — that cancel-settle path parks the viewport on the
        // top of the new reply. The card is a later tail-only reveal.
        if tailCard == nil, !threadChanged { controller.takeDownTheCardForARetry() }
        // A turn that failed waits for nothing: the chip's row under its card for one update was taller than the card's room, and
        // the chat moved up and back (filmed 2026-12-26: 5 pt, one frame).
        let tail = tailCard != nil && tailCardFadesOut ? tail.filter { $0 != .pending } : tail
        if streamingContent == nil, controller.isStreamingMounted {
            let swap = TranscriptSignposts.begin("stream to final swap")
            controller.apply(transcript: transcript,
                             tail: TranscriptApplyPolicy.handoffTail(tail),
                             threadChanged: threadChanged)
            controller.setStreaming(nil)
            TranscriptSignposts.end("stream to final swap", swap)
        } else {
            controller.setStreaming(streamingContent)
            controller.apply(transcript: transcript, tail: tail,
                             threadChanged: threadChanged)
        }

        // After the apply and the hand-off, so the card lands under the
        // persisted row and never under the overlay.
        controller.setTailCard(tailCard, key: tailCardKey, face: tailCardFace, fadesOut: tailCardFadesOut)

        let drawnBefore = context.coordinator.volatileDrawn
        // A row that only joined was just built with what it draws.
        let changed = volatileDrawn.filter { drawnBefore[$0.key].map { [now = $0.value] in $0 != now } ?? false }.map(\.key)
        context.coordinator.volatileDrawn = volatileDrawn
        if context.coordinator.volatileItems != volatileItems {
            let touched = volatileItems.union(context.coordinator.volatileItems)
            context.coordinator.volatileItems = volatileItems
            controller.reconfigure(Array(touched.union(changed)))
        } else if !changed.isEmpty {
            controller.reconfigure(changed)
        }

        if context.coordinator.scrollToEndToken != scrollToEndToken {
            context.coordinator.scrollToEndToken = scrollToEndToken
            controller.scrollToEnd(animated: scrollToEndAnimated)
        }

        if context.coordinator.scrollTargetToken != scrollTargetToken {
            context.coordinator.scrollTargetToken = scrollTargetToken
            if let scrollTargetID {
                controller.scrollTo(messageID: scrollTargetID,
                                    fraction: scrollTargetFraction)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// What a row's height depends on beyond its own content.
    static func rowStyle(_ environment: EnvironmentValues) -> AnyHashable {
        AnyHashable([AnyHashable(environment.theme.id), AnyHashable(environment.dynamicTypeSize)])
    }

    final class Coordinator {
        var threadID: UUID?
        var themeID: ThemeID?
        var scrollToEndToken = 0
        var scrollTargetToken = 0
        var volatileItems: Set<TranscriptItem> = []
        var volatileDrawn: [TranscriptItem: TurnRetry.Drawn] = [:]
    }
}

#endif

// Platform-guarded like the transcript above it, not merely `#if DEBUG`. Its
// only caller lives inside that guard, so on a macOS Debug build this compiled
// with no users and no UIKit — and `CACurrentMediaTime` resolved only because
// UIKit re-exports QuartzCore, which AppKit does not. That broke the Mac build.
#if DEBUG && (os(iOS) || os(visionOS))
/// Counts `sizeThatFits` calls on the streaming host, reported once per
/// second into the scroll trace. Exists because "it stutters when it reflows
/// tables" is a per-frame cost question and the answer is a RATE, not a
/// stack.
@MainActor
final class StreamingMeasureCounter {
    static let shared = StreamingMeasureCounter()
    private var count = 0
    private var windowStart = CACurrentMediaTime()

    func measured() {
        count += 1
        let now = CACurrentMediaTime()
        guard now - windowStart >= 1 else { return }
        StreamTrace.event("[measures] streamingView sizeThatFits/s=\(count)")
        count = 0
        windowStart = now
    }
}
#endif

#if os(iOS) || os(visionOS)
/// Transcript cells configured, for the jump's per-frame check (JumpToLatestTranscriptTests). Never read by the app.
@MainActor
enum TranscriptCellBuilds {
    static var count = 0
}
#endif
