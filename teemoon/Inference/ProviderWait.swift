//
//  ProviderWait.swift
//  teemoon
//
//  A request that has gone out and whose model has not written a word yet. Says only that: no "queue" or "busy" unless
//  the provider tells us so.
//

import Foundation

enum ProviderWait {
    /// `elapsed` is the whole turn's; no number under a second.
    static func label(providerName: String, elapsed: TimeInterval?) -> String {
        guard let elapsed, elapsed >= 1 else { return "waiting for \(providerName)…" }
        let seconds = Int(elapsed)
        return "waiting for \(providerName)… \(seconds)s"
    }
}

/// What a request's model has written first: the chip says "thinking…" only from here on. Reasoning counts on its own
/// channel (`reasoning_content`, a Messages thinking block) as in a `<think>` block; response headers, empty deltas and
/// tool calls do not. ProviderWaitTests.
enum ModelText: Equatable, Sendable {
    /// Words of the answer, about to be drawn: there was no thinking to name.
    case answer
    case reasoning

    static func of(reasoning: String, content: String) -> ModelText? {
        if !reasoning.isEmpty { return .reasoning }
        guard !content.isEmpty else { return nil }
        return content.drop(while: \.isWhitespace).hasPrefix("<think>") ? .reasoning : .answer
    }

    /// Tells `tell` what is being written, each time it changes: the first text, reasoning after an answer's first characters
    /// ("<th", "ink>"), the answer after the reasoning. Whole texts come in, and only what is new in them is read.
    final class Teller: @unchecked Sendable {
        private struct Heard { var told: ModelText?; var reasoning = 0, content = 0, thoughtEnded = false }
        private let heard = LockedBox(Heard())
        private let tell: @Sendable (ModelText) -> Void
        init(_ tell: @escaping @Sendable (ModelText) -> Void) { self.tell = tell }

        func heard(reasoning: String, content: String) {
            let news: [ModelText] = heard.withValue { h in
                var news: [ModelText] = []
                func note(_ now: ModelText) { if h.told != now { h.told = now; news.append(now) } }
                if reasoning.utf8.count > h.reasoning { note(.reasoning) }
                let grown = content.utf8.count - h.content
                if grown > 0 {
                    if ModelText.of(reasoning: "", content: content) == .answer {
                        note(.answer)
                    } else {
                        var fresh = String(decoding: content.utf8.suffix(grown + (h.thoughtEnded ? 0 : 7)), as: UTF8.self)
                        if !h.thoughtEnded, let end = fresh.range(of: "</think>") { h.thoughtEnded = true; fresh = String(fresh[end.upperBound...]) }
                        else if !h.thoughtEnded { fresh = ""; note(.reasoning) }
                        if h.thoughtEnded, fresh.contains(where: { !$0.isWhitespace }) { note(.answer) }
                    }
                }
                h.reasoning = reasoning.utf8.count
                h.content = content.utf8.count
                return news
            }
            news.forEach(tell)
        }
    }
}
