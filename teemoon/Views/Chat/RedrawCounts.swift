#if DEBUG
//
//  RedrawCounts.swift
//  teemoon
//
//  Debug builds only: how many times the chat screen and a message ran their bodies, for the count tests that hold a
//  send's redraws (SendRedrawCountTests). Never read by the app.
//

@MainActor
enum RedrawCounts {
    static var chatView = 0
    static var messageView = 0
    static var titleBlock = 0

    static func reset() { chatView = 0; messageView = 0; titleBlock = 0 }
}
#endif
