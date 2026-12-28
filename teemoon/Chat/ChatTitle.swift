//
//  ChatTitle.swift
//  teemoon
//
//  Generated chat titles (docs/CHAT_TITLES.md): the request's prompt, the reply's sanitiser, when a request is sent and
//  what a returned title may overwrite. Plain rules; the fixture is conformance/chattitles.json.
//

import Foundation

/// Where a chat's stored title came from. A stored title with no source predates titles and was imported.
enum ChatTitleSource: String, Sendable, CaseIterable {
    case generated, manual, imported
}

enum ChatTitlePrompt {
    static let system = "Write a title for this chat in at most 6 words. Use the language the user wrote in. Lowercase. No quotes, no emoji, no ending punctuation. Reply with the title only."
    static let maxTokens = 1024  // room for a model that thinks first (docs/CHAT_TITLES.md)
    static let cut = 1500
    static let separator = "\n\n---\n\n"
    static let imageOnly = "[image]"

    /// The user message: the first user text (or "[image]"), the separator, the first reply's answer without reasoning.
    static func user(firstUserText: String, firstReply: String) -> String {
        let u = firstUserText.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = ThinkingContentParser.parse(firstReply).answer ?? ""
        return String((u.isEmpty ? imageOnly : u).prefix(cut)) + separator + String(answer.prefix(cut))
    }
}

enum ChatTitleSanitiser {
    static let maxWords = 6
    static let maxUnspacedCharacters = 20
    static let maxCharacters = 60
    static let rejected: Set<String> = ["title", "untitled", "new chat", "chat", "image"]

    private static let labels = ["chat title:", "title:", "subject:"]
    private static let leaders: Set<Character> = ["#", "-", "*", ">"]
    private static let wrappers: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "「", "」", "«", "»", "`", "*", "_"]
    private static let enders: Set<Character> = [".", "!", "?", ":", ";", ",", "…"]

    /// The title in a model's reply, or nil when the reply holds none (the chat keeps its rule).
    static func title(from reply: String) -> String? {
        // 1. Reasoning out; a reasoning-only reply is empty.
        guard let answer = ThinkingContentParser.parse(reply).answer else { return nil }
        // 2. The first non-empty line.
        guard var s = answer.split(whereSeparator: { $0.isNewline }).map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }) else { return nil }
        // 3. A label, then list and heading marks.
        for label in labels where s.lowercased().hasPrefix(label) { s = String(s.dropFirst(label.count)); break }
        s = String(s.drop { leaders.contains($0) || $0 == " " })
        // 4. Surrounding quotes and marks.
        s = trimmed(s, wrappers)
        // 5. Emoji: pictographs above Latin-1, variation selectors, joiners, keycaps.
        s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !isEmojiPart($0) }))
        // 6. One space between words; no ending punctuation.
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while let last = s.last, enders.contains(last) || last == " " { s.removeLast() }
        s = trimmed(s, wrappers)
        // 7. Lowercase.
        s = s.lowercased()
        // 9a. A long run with no space is a URL or a token dump, not a title.
        if !s.contains(" "), s.count > maxCharacters { return nil }
        // 8. Six words, or twenty characters of unspaced script; sixty characters at most, at a word boundary.
        if s.contains(" ") {
            s = s.split(separator: " ").prefix(maxWords).joined(separator: " ")
        } else if s.count > maxUnspacedCharacters {
            s = String(s.prefix(maxUnspacedCharacters))
        }
        if s.count > maxCharacters {
            var words: [Substring] = []
            for w in s.split(separator: " ") {
                guard (words + [w]).joined(separator: " ").count <= maxCharacters else { break }
                words.append(w)
            }
            s = words.joined(separator: " ")
        }
        // 9b. Nothing a person would call a title.
        guard s.contains(where: { $0.isLetter || $0.isNumber }), !rejected.contains(s) else { return nil }
        return s
    }

    private static func isEmojiPart(_ u: Unicode.Scalar) -> Bool {
        if u.properties.isEmoji && u.value > 0xFF { return true }
        if u.properties.isEmojiModifier { return true }
        return (0xFE00...0xFE0F).contains(u.value) || u.value == 0x200D || u.value == 0x20E3
    }

    private static func trimmed(_ s: String, _ set: Set<Character>) -> String {
        var t = Substring(s)
        while let f = t.first, set.contains(f) || f.isWhitespace { t = t.dropFirst() }
        while let l = t.last, set.contains(l) || l.isWhitespace { t = t.dropLast() }
        return String(t)
    }
}

/// When a title request is sent, checked as a turn ends.
enum ChatTitleTrigger {
    enum TurnEnd: String, Sendable { case complete, failed, cancelled }

    struct State: Equatable, Sendable {
        var turnEnd: TurnEnd
        /// Completed assistant replies in the thread, counting the one that just ended.
        var completedReplies: Int
        var storedTitle: String?
        var source: ChatTitleSource?
        var settingOn: Bool
        /// The send policy would send without asking or blocking.
        var sendClear: Bool
        var triedThisLaunch: Bool
        /// The thread's first reply completed this launch while the send was not clear: its title is still owed.
        var owed: Bool = false
    }

    static func shouldRequest(_ s: State) -> Bool {
        due(s) && s.sendClear
    }

    /// Due but the send is not clear: owe the title to the next complete reply that is. Never sends anything itself.
    static func shouldOwe(_ s: State) -> Bool {
        due(s) && !s.sendClear
    }

    private static func due(_ s: State) -> Bool {
        s.turnEnd == .complete && (s.completedReplies == 1 || s.owed)
            && ChatTitleWrite.effectiveSource(title: s.storedTitle, source: s.source) == nil
            && !hasText(s.storedTitle) && s.settingOn && !s.triedThisLaunch
    }

    static func hasText(_ t: String?) -> Bool { !(t ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// What a returned title may overwrite: nothing a person or the importer wrote, and nothing already titled.
enum ChatTitleWrite {
    /// A stored title with no source predates titles and came from the importer.
    static func effectiveSource(title: String?, source: ChatTitleSource?) -> ChatTitleSource? {
        source ?? (ChatTitleTrigger.hasText(title) ? .imported : nil)
    }

    /// The stored title and source after a generated title arrives; nil when nothing changes.
    static func apply(generated: String, storedTitle: String?, source: ChatTitleSource?) -> (title: String, source: ChatTitleSource)? {
        guard effectiveSource(title: storedTitle, source: source) == nil, !ChatTitleTrigger.hasText(storedTitle) else { return nil }
        return (generated, .generated)
    }
}
