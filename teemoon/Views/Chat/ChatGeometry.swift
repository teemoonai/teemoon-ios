//
//  ChatGeometry.swift
//  teemoon
//
//  The composer's measured geometry, kept out of ChatView's own state ( round 2). The composer moves every frame
//  while a send collapses its photo strip or the keyboard goes down; written into ChatView's @State, each frame re-ran
//  ChatView.body: 13 passes in the 350 ms after a photo send on the simulator, each with the whole screen's layout.
//  Now each frame reaches only what draws from it: the transcript's bottom fade (ConversationView reads ChatFadeSource)
//  and the theme row (ChatView pushes its layout to the jump character). ChatView redraws only when the composer's
//  height changes a character's size.
//

import SwiftUI

/// The transcript's bottom fade, measured from the real chrome (ChatFadeBand). Read by ConversationView, not ChatView.
@Observable
@MainActor
final class ChatFadeSource {
    var chipFrame = CGRect(x: 0, y: 16, width: 0, height: 44)
    var insetHeight: CGFloat = 96
    var endTrim: CGFloat = 0

    var band: ChatFadeBand {
        ChatFadeBand(chipTop: chipFrame.minY, chipBottom: chipFrame.maxY, insetHeight: insetHeight,
                     chipMinX: chipFrame.minX, chipWidth: chipFrame.width, endTrim: endTrim)
    }
}

/// The panel's frame on screen, read by the theme row's layout only: not observed, so a frame that moves it redraws
/// nothing by itself (ChatView pushes the row's new layout when it changes).
@MainActor
final class ChatPanelFrame {
    var frame: CGRect = .zero
    /// The panel's height as last measured; ChatView's `composerHeight` state changes only when this changes a size.
    var height: CGFloat = 0
}
