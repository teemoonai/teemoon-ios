//
//  ThreadListTitle.swift
//  teemoon
//
//  A chat's name: rule and cases in conformance/rowtitle.json (the maintainer 2026-11-24); Android runs the same file.
//

import Foundation

enum ThreadListTitle {
    typealias Turn = (role: Role, content: String)

    /// The owner's word for a chat whose user sent only images.
    static let imageOnly = "image"
    static let untitled = "untitled"

    /// Never fall back on nil alone: an image-only send stores "" (the blank rows of 1.1.0).
    static func text(title: String?, messages: some Sequence<Turn>) -> String {
        if let title, !trimmed(title).isEmpty { return title }
        return messageText(messages) ?? untitled
    }

    /// The chat header: a stored title (imported or renamed) first, as the row does, else the message rule.
    static func header(title: String?, messages: some Sequence<Turn>) -> String? {
        if let title, !trimmed(title).isEmpty { return title }
        return messageText(messages)
    }

    /// The rule without a stored title: first user text, else "image" if the user sent anything, else nil.
    static func messageText(_ messages: some Sequence<Turn>) -> String? {
        var sawUser = false
        for turn in messages where turn.role == .user {
            sawUser = true
            let text = trimmed(turn.content)
            if !text.isEmpty { return text }
        }
        return sawUser ? imageOnly : nil
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
