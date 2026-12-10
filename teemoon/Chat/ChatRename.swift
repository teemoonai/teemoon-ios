//
//  ChatRename.swift
//  teemoon
//
//  Renaming a chat (docs/CHAT_TITLES.md, "Setting and rename"): the list row's menu and a long-press on the chat's title
//  open one sheet. Words final (the maintainer via pm, 2026-11-30).
//

import Foundation
import SwiftData

enum ChatRename {
    static let title = "rename"
    static let placeholder = "chat name"
    static let cancel = "cancel"
    static let save = "save"

    /// The field opens on the title the chat shows (pm 2026-11-30), all of it selected so typing replaces it.
    /// The rule's own word for an image-only chat ("image") is not a name: the field opens empty for it.
    static func initialText(for thread: Thread) -> String {
        if let title = thread.title, ChatTitleTrigger.hasText(title) { return title }
        let shown = ThreadListTitle.header(title: nil,
                                           messages: thread.sortedMessages.lazy.map { (role: $0.role, content: $0.content) })
        return shown == "image" ? "" : shown ?? ""
    }

    /// A cleared field removes the title but stays manual: the chat shows today's rule and is never auto-titled.
    static func result(_ text: String) -> (title: String?, source: ChatTitleSource) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty ? nil : trimmed, .manual)
    }

    static func apply(_ text: String, to thread: Thread) {
        let (title, source) = result(text)
        thread.title = title
        thread.titleSource = source
        try? thread.modelContext?.save()
    }
}
