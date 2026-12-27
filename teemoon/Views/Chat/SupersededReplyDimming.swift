//
//  SupersededReplyDimming.swift
//  teemoon
//

import SwiftUI

/// Think Harder's old reply, dimmed in place while the new one has no text
/// (`ReplySupersession`). Opacity only: the row keeps its size, so nothing below it moves.
struct SupersededReplyDimming: ViewModifier {
    let messageID: UUID
    @Environment(\.replySupersession) private var supersession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(supersession.value.isDimmed(messageID) ? 0.45 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: supersession.value.isDimmed(messageID))
    }
}

/// The open chat's Think Harder supersession (ChatViewModel.supersession(in:)), read where it is drawn: a hosted row
/// redraws on the view model's change only if its own body reads it. Never the engine's: that is whichever turn ran.
struct SupersessionReader {
    var read: @MainActor () -> ReplySupersession = { ReplySupersession() }
    @MainActor var value: ReplySupersession { read() }
}

extension EnvironmentValues {
    @Entry var replySupersession = SupersessionReader()
}
