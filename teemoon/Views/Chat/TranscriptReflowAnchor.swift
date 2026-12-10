//
//  TranscriptReflowAnchor.swift
//  teemoon
//
//  What a theme change's reflow keeps still: the transcript's bottom, never its top (JumpCharacterChatTests,
//  testHoveringAThemeWithAnotherFontKeepsTheTranscriptsBottom).
//

#if os(iOS) || os(visionOS)

import CoreGraphics

/// Captured before a reflow, applied on every layout pass while it settles.
enum TranscriptReflowAnchor: Equatable {
    /// At the end: the content's end stays this far below the offset (`contentSize.height - contentOffset.y`).
    case end(fromEnd: CGFloat)
    /// Scrolled up: this row's bottom stays this far below the offset.
    case row(TranscriptItem, bottomFromOffset: CGFloat)

    /// Within this of the end, the end is what the reader sees.
    static let atEnd: CGFloat = 1

    /// `rows`: the rows on screen and their bottoms in content coordinates; `viewportBottom` likewise.
    static func capture(contentHeight: CGFloat, offset: CGFloat, distanceFromEnd: CGFloat, viewportBottom: CGFloat,
                        rows: [(item: TranscriptItem, maxY: CGFloat)]) -> TranscriptReflowAnchor? {
        if distanceFromEnd <= atEnd { return .end(fromEnd: contentHeight - offset) }
        guard let nearest = rows.min(by: { abs($0.maxY - viewportBottom) < abs($1.maxY - viewportBottom) }) else {
            return .end(fromEnd: contentHeight - offset)
        }
        return .row(nearest.item, bottomFromOffset: nearest.maxY - offset)
    }

    /// The offset that keeps the anchor where it was, or nil when its row is gone.
    func offset(contentHeight: CGFloat, rowMaxY: (TranscriptItem) -> CGFloat?) -> CGFloat? {
        switch self {
        case .end(let fromEnd): return contentHeight - fromEnd
        case .row(let item, let bottom): return rowMaxY(item).map { $0 - bottom }
        }
    }
}

/// The anchor across the layout passes a theme change causes: re-applied on each, released once the content's height
/// has changed and then held for `settledPasses` passes, or never changed in `quietPasses` (a font with the same
/// metrics). No timer: a late re-measure keeps it; the first pass after a reconfigure still has the old height.
struct TranscriptReflowHold: Equatable {
    static let settledPasses = 2
    static let quietPasses = 4

    let anchor: TranscriptReflowAnchor
    private var lastHeight: CGFloat?
    private var stablePasses = 0
    private var changed = false

    init(anchor: TranscriptReflowAnchor) { self.anchor = anchor }

    /// Another theme change inside the hold: the first capture stays (no drift accumulates), the count starts over.
    mutating func rearm() {
        lastHeight = nil
        stablePasses = 0
        changed = false
    }

    /// One layout pass at `contentHeight`: false once the layout has settled and the hold is over.
    mutating func pass(contentHeight: CGFloat) -> Bool {
        if let last = lastHeight {
            if abs(last - contentHeight) < 0.5 { stablePasses += 1 } else { stablePasses = 0; changed = true }
        }
        lastHeight = contentHeight
        return stablePasses < (changed ? Self.settledPasses : Self.quietPasses)
    }
}

#endif
