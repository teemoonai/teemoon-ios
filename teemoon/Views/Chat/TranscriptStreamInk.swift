//
//  TranscriptStreamInk.swift
//  teemoon
//

#if os(iOS) || os(visionOS)

import CoreGraphics

/// The live reply's height as the scroll view counts it. A small shrink at the end (the activity chip leaving, a
/// closing fence, a table column settling) is held, so the follow never pulls a reader back; a large one (the reader
/// folding the reasoning) passes. At the hand-off the persisted row's shortfall against it is reserved until the next
/// send. Never feed it the card: that is ink of its own. TranscriptStreamInkTests, StreamJumpReplayTests.
struct TranscriptStreamInk: Equatable {
    /// The most a live shrink is held: the chip (33 pt) and a line's worth of re-layout.
    static let absorb: CGFloat = 48
    /// The most the hand-off reserves under the reply. Anything larger is a real change of content.
    static let handoffCap: CGFloat = 96

    private(set) var held: CGFloat = 0
    /// `held` when the turn ended.
    private(set) var handedOff: CGFloat = 0
    /// How much shorter the persisted reply is for its folded reasoning (open less folded, measured at the hand-off).
    /// Content, not slack: never reserved.
    var fold: CGFloat = 0

    mutating func beginTurn() {
        held = 0
        handedOff = 0
        fold = 0
    }

    /// This pass's measured height; returns the height to count.
    mutating func measure(_ fitted: CGFloat) -> CGFloat {
        if fitted >= held || held - fitted > Self.absorb { held = fitted }
        return held
    }

    mutating func endTurn() { handedOff = held }

    /// Reserved under the reply after the hand-off: what the reply and the card below it are short of the stream.
    func reserve(inkBelowReplyTop: CGFloat) -> CGFloat {
        let short = handedOff - fold - inkBelowReplyTop
        return short > 0.5 && short <= Self.handoffCap ? short : 0
    }
}

/// Where a reader who walked away is held through the hand-off: the row under their eye, never an absolute offset.
/// An off-screen row above re-estimated at 120 pt (the prompt leaving `.latest`) moves every row below it, and an
/// absolute hold then moves the reader by that much. TranscriptHandoffAnchorTests, StreamJumpReplayTests.
enum TranscriptHandoffAnchor: Equatable {
    /// The eye is in the live reply: its top (the cells' end while it streams, the reply's cell after) stays put, less
    /// the fold above the eye. `topInReply`/`bottomInReply`/`eyeInReply`: the viewport's edges and the eye from the
    /// reply's top when captured.
    case reply(topFromOffset: CGFloat, topInReply: CGFloat, bottomInReply: CGFloat, eyeInReply: CGFloat,
               latestBefore: TranscriptItem?)
    /// The eye is in history: that row's top stays put.
    case row(TranscriptItem, topFromOffset: CGFloat)

    /// `rows`: history rows and their tops, in content coordinates. `eyeY` likewise.
    static func capture(offset: CGFloat, viewport: CGFloat, eyeY: CGFloat, cellsEnd: CGFloat, latest: TranscriptItem?,
                        rows: [(item: TranscriptItem, minY: CGFloat, maxY: CGFloat)]) -> TranscriptHandoffAnchor {
        let reply = TranscriptHandoffAnchor.reply(topFromOffset: cellsEnd - offset, topInReply: offset - cellsEnd,
                                                  bottomInReply: offset + viewport - cellsEnd,
                                                  eyeInReply: eyeY - cellsEnd, latestBefore: latest)
        if eyeY >= cellsEnd { return reply }
        if let row = rows.first(where: { $0.minY <= eyeY && eyeY < $0.maxY }) {
            return .row(row.item, topFromOffset: row.minY - offset)
        }
        return reply
    }

    /// How far the fold moves a reader standing in the reply: all of it when any of the answer was on screen, as far as
    /// the reply's top when only the reasoning was. A viewport that began above the reply moves only for an eye below
    /// the reasoning: never key this on the viewport's top alone.
    static func shift(fold: CGFloat, topInReply: CGFloat, bottomInReply: CGFloat, eyeInReply: CGFloat) -> CGFloat {
        guard fold > 0 else { return 0 }
        guard topInReply >= 0 else { return eyeInReply > fold ? fold : 0 }
        return bottomInReply > fold ? fold : min(fold, topInReply)
    }

    /// The offset that keeps the anchor still, or nil when its row is gone. `latest` is `.latest`'s item and its top
    /// now; until the reply has replaced the stream there, the stream starts at `cellsEnd`.
    func offset(cellsEnd: CGFloat, latest: (item: TranscriptItem, minY: CGFloat)?, fold: CGFloat = 0,
                rowMinY: (TranscriptItem) -> CGFloat?) -> CGFloat? {
        switch self {
        case .reply(let top, let inTop, let inBottom, let eye, let before):
            if let latest, latest.item != before {
                return latest.minY - top - Self.shift(fold: fold, topInReply: inTop, bottomInReply: inBottom,
                                                      eyeInReply: eye)
            }
            return cellsEnd - top
        case .row(let item, let top):
            return rowMinY(item).map { $0 - top }
        }
    }
}

/// UIKit's copies of the content size: each height the layout reported, with the trailing ink in it then. The ink is set
/// by hand between invalidations (never invalidate to move it), so a height UIKit re-applies, or an end it clamps to, is
/// short by the ink added since THAT read. Key on the height, never on the latest read: UIKit reads the layout without
/// applying it (testUIKitsCopyOfTheContentSizeNeverClampsTheFollow). TranscriptCachedInkTests.
struct TranscriptCachedInk: Equatable {
    struct Read: Equatable {
        var height: CGFloat
        var ink: CGFloat
    }

    /// Distinct heights, newest last. UIKit re-applies the turn start's copy for a whole stream: never trim to a few.
    private(set) var reads: [Read] = []
    static let kept = 256

    mutating func read(height: CGFloat, ink: CGFloat) {
        if let last = reads.last, abs(last.height - height) < 0.25, last.ink == ink { return }
        reads.removeAll { abs($0.height - height) < 0.25 }
        reads.append(Read(height: height, ink: ink))
        if reads.count > Self.kept { reads.removeFirst(reads.count - Self.kept) }
    }

    /// The ink in a height UIKit applies: from the read that gave that height, else the latest read.
    func ink(in uikit: CGFloat) -> CGFloat {
        reads.last { abs($0.height - uikit) < 0.25 }?.ink ?? reads.last?.ink ?? 0
    }

    /// A content height UIKit applies, with the ink it was told then swapped for the ink now.
    func height(uikit: CGFloat, ink: CGFloat) -> CGFloat { uikit - self.ink(in: uikit) + ink }

    /// The heights UIKit holds that are short of the ink now by more than half a point: a clamp to the end any of them
    /// gives is UIKit's stale copy, never the reader's.
    func shortCopies(ink: CGFloat) -> [CGFloat] {
        reads.filter { ink - $0.ink > 0.5 }.map(\.height)
    }
}

#endif
