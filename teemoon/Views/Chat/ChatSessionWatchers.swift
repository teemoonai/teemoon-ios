//
//  ChatSessionWatchers.swift
//  teemoon
//
//  Small views that read the check's state for ChatView ( round 2), so that ChatView.body itself never reads it:
//  a check that changes while a message glides redraws one of these, not the chat screen, its transcript and composer.
//

import SwiftUI

/// The near.ai incident's one-time sheet: due only while nothing else is presented over the chat (two sheets on one
/// screen fight). `blocked`: something else is presented.
struct IncidentSheetTrigger: View {
    @Environment(ConfidentialSession.self) private var confidentialSession
    let blocked: Bool
    let seen: (IncidentNotice.Notice) -> Bool
    let onDue: (IncidentNotice.Notice?) -> Void

    var body: some View {
        let due = blocked ? nil : IncidentSheetRule.sheet(confidentialSession.incidentNotices(), seen: seen)
        Color.clear.onChange(of: due, initial: true) { _, due in onDue(due) }
    }
}

/// Runs `changed` when the session's held send settles (`sendPending` turns), as ChatView's own onChange did, and when
/// a check that had ended turns out otherwise: a later failure marks what was sent before it.
struct SendPendingWatch: View {
    @Environment(ConfidentialSession.self) private var confidentialSession
    let changed: () -> Void

    var body: some View {
        Color.clear.onChange(of: confidentialSession.sendPending) { changed() }
            .onChange(of: confidentialSession.checkedClean) { changed() }
            .onChange(of: confidentialSession.blockFraming) { changed() }
    }
}
