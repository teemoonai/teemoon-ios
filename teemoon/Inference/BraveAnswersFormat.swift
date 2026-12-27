//
//  BraveAnswersFormat.swift
//  teemoon
//
//  Brave Answers (`POST /res/v1/chat/completions`) is OpenAI-compatible on the
//  envelope but NOT in the delta payload: it interleaves two XML-ish blocks into
//  the assistant's `content` stream, so a client that just renders `content`
//  shows raw JSON in the middle of the prose.
//
//    …most populous city of France.<citation>{"start_index": 58, "end_index": 58,
//      "number": 1, "url": "https://…", "favicon": "https://imgs.search.brave.com/…",
//      "snippet": "Paris is the capital…"}</citation><citation>{…}</citation>
//    …renowned for the Eiffel Tower.<usage>{"X-Request-Tokens-In": 9970,
//      "X-Request-Total-Cost": 0.0548…}</usage>
//
//  Observed live 2026-07-25 (brave-pro): `<citation>` blocks appear when the
//  request sets `enable_citations` (teemoon's preset does — they ARE the
//  provider's value); the trailing `<usage>` cost block is emitted **always**,
//  citations on or off. A 16.8 KB answer to "capital of france" was mostly
//  citation JSON, base64 favicon URLs included.
//
//  So teemoon splits the stream: prose to the message, citations to the same
//  `GroundingSource` rail the web-search tool feeds, usage discarded (it is
//  already reported per-request in the debug panel).
//
//  Docs: https://api-dashboard.search.brave.com/app/documentation
//

import Foundation

enum BraveAnswersFormat {

    /// Blocks Brave inlines into `content`: the tag, how its body starts, its closing tag. The start is part of the sign: the
    /// tag alone can be the answer's own words or code (2026-12-27: everything up to the next closing tag was lost).
    private static let blocks = [Block(tag: "<citation>", start: #"{"start_index""#, closing: "</citation>"),
                                 Block(tag: "<usage>", start: #"{"X-Request-"#, closing: "</usage>")]
    private struct Block {
        let tag: String, start: String, closing: String
        var opening: String { tag + start }
    }

    /// Splits a (possibly partial) answer into the text to display and the
    /// citations found so far.
    ///
    /// Safe to call on every streaming delta: a block that hasn't closed yet is
    /// withheld rather than shown half-parsed, and so is a tail that could still
    /// become one, otherwise the user watches `{"start_ind` type across the
    /// screen before it disappears. With `isFinal` nothing more comes: a block cut
    /// off there is dropped, and a tail that never reached a body is words.
    static func split(_ text: String, isFinal: Bool = false) -> (visible: String, sources: [GroundingSource]) {
        guard text.contains("<") else { return (text, []) }

        var visible = ""
        var citations: [String] = []
        var rest = Substring(text)

        scan: while let lt = rest.utf8.firstIndex(of: UInt8(ascii: "<")) {
            visible += rest[..<lt]
            let tail = rest[lt...]
            for block in blocks {
                if tail.utf8.starts(with: block.opening.utf8) {
                    let body = tail.utf8.dropFirst(block.tag.utf8.count)
                    switch end(of: body, closing: block.closing) {
                    case .closed(let bodyEnd, let blockEnd):
                        if block.tag == "<citation>" { citations.append(String(tail[body.startIndex..<bodyEnd])) }
                        rest = tail[blockEnd...]
                        continue scan
                    case .open:
                        return (visible, parseCitations(citations))
                    case .words:
                        break
                    }
                } else if block.opening.utf8.starts(with: tail.utf8), !isFinal || tail.utf8.count > block.tag.utf8.count {
                    return (visible, parseCitations(citations))
                }
            }
            visible += "<"
            rest = tail[tail.utf8.index(after: lt)...]
        }
        visible += rest
        return (visible, parseCitations(citations))
    }

    /// Sources for the `GroundingSourcesView` rail, in first-cited order and
    /// deduplicated by URL. Brave's citation JSON carries no title, so the title
    /// is left empty — the row falls back to the domain rather than inventing one.
    static func parseCitations(_ payloads: [String]) -> [GroundingSource] {
        var seen = Set<String>()
        return payloads.compactMap { json -> GroundingSource? in
            guard let data = json.data(using: .utf8),
                  let c = try? JSONDecoder().decode(Citation.self, from: data),
                  let url = c.url, !url.isEmpty,
                  seen.insert(url).inserted else { return nil }
            return GroundingSource(
                url: url,
                domain: URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? url,
                title: "",
                snippet: c.snippet ?? "")
        }
    }

    /// One `<citation>` payload. `favicon` is a Brave image-proxy URL and
    /// `start_index`/`end_index` are offsets into the answer text — teemoon
    /// renders a source list, not inline superscripts, so neither is used yet.
    struct Citation: Decodable {
        let url: String?
        let snippet: String?
        let number: Int?
        let favicon: String?
        let start_index: Int?
        let end_index: Int?
    }

    // MARK: - Scanning

    private enum End { case closed(body: String.Index, block: String.Index), open, words }

    /// What a JSON object has outside its strings.
    private static let jsonBytes = Set("{}[]:, 0123456789.+-Etruefalsn".utf8)

    /// Where the block whose body starts here ends. Its body is one JSON object on one line, then the closing tag: `open` when
    /// the text stops inside that, `words` when something else comes, so nothing after a block that never closed is taken for it.
    private static func end(of body: Substring.UTF8View, closing: String) -> End {
        var depth = 0, inString = false, escaped = false
        var i = body.startIndex
        while i < body.endIndex {
            let byte = body[i]
            i = body.index(after: i)
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { return .words }
            if inString {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            if byte == UInt8(ascii: "\"") { inString = true; continue }
            guard jsonBytes.contains(byte) else { return .words }
            if byte == UInt8(ascii: "{") { depth += 1 }
            if byte == UInt8(ascii: "}") { depth -= 1 }
            guard depth == 0 else { continue }
            let after = body[i...]
            if after.starts(with: closing.utf8) { return .closed(body: i, block: body.index(i, offsetBy: closing.utf8.count)) }
            return closing.utf8.starts(with: after) ? .open : .words
        }
        return .open
    }
}
