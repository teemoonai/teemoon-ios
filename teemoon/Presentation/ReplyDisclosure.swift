//
//  ReplyDisclosure.swift
//  teemoon
//

import Foundation

/// Whether a reply's reasoning is drawn open. Resolved before the row's first measure, never in `onAppear`: a
/// disclosure that changes after the first measure is a resize under the reader. The reply that just streamed starts
/// folded, as on Android; the transcript takes the fold off the scroll in the same pass (TranscriptHandoffAnchor).
/// ReplyDisclosureTests, StreamJumpReplayTests.
@MainActor
enum ReplyDisclosure {
    /// The row's first frame: folded unless the reader holds it open or it is the reply being written.
    static func startsCollapsed(_ id: UUID, isLLMRunning: Bool) -> Bool {
        !(MessageView.DisclosureState.shared.isExpanded(id) || isLLMRunning)
    }

    /// `body` with the reply's reasoning drawn open, then the reader's own disclosure back: the hand-off measures the
    /// reply both ways to know how tall the fold is.
    static func whileOpen<T>(_ id: UUID, _ body: () -> T) -> T {
        let state = MessageView.DisclosureState.shared
        let was = state.isExpanded(id)
        state.setExpanded(id, true)
        defer { state.setExpanded(id, was) }
        return body()
    }
}
