//
//  KeyHint.swift
//  teemoon
//
//  The one provider a pasted key's own line, or the line above, names in plain words ("DeepSeek 密钥：sk-…").
//  A hint only orders and preselects the answers to a question. Never send, check or save a key on it: the user confirms first.
//

import Foundation

enum KeyHint: Equatable, Sendable {
    case service(KeyService)
    case server(KeyServer)

    var label: String {
        switch self {
        case .service(let s): s.displayName
        case .server(let s): s.label
        }
    }

    /// The provider's two addresses are still to be chosen between after it is confirmed.
    var regions: KeyServer? { if case .server(let s) = self, s.asksRegion { s } else { nil } }

    /// Whether this provider could have given out a key that starts like this: the rule its variable name follows.
    fileprivate func fits(_ guess: KeyPrefix.Guess?) -> Bool {
        switch (self, guess) {
        case (_, nil), (.service(.nearAI), .askSK?): true
        case (.server(let s), .askSK?): !s.onlyItsPrefixes
        default: false
        }
    }
}

/// Who each line of a paste names.
struct PastedNames {
    private struct Entry {
        let hint: KeyHint
        let words: [String]
        let latin: NSRegularExpression?
        /// Names in another script.
        let local: [String]

        init(_ hint: KeyHint, _ words: [String]) {
            self.hint = hint
            self.words = words
            let ascii = words.filter { $0.utf8.count == $0.count }
            local = words.filter { $0.utf8.count != $0.count }
            latin = ascii.isEmpty ? nil : try! NSRegularExpression(
                pattern: "(?<![a-z0-9_])(?:" + ascii.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")(?![a-z0-9_])")
        }

        func isIn(_ line: String) -> Bool {
            local.contains { line.contains($0) }
                || latin?.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
        }
    }
    private static let entries = KeyProviderTable.presetSpoken.map { Entry(.service($0.service), $0.spoken) }
        + KeyProviderTable.servers.map { Entry(.server($0), $0.spoken) }
    private static let openAI = KeyServer.named("OPENAI_API_KEY").map(KeyHint.server)
    private static let longWord = try! NSRegularExpression(pattern: "[A-Za-z0-9_-]{20,}")

    private let lines: [String]
    /// Lines whose own key took their name.
    private var spent: Set<Int> = []
    /// Each line's names and each host's presence, worked out once. Never per key: a paste of thousands of keys then
    /// reads every line again for each of them.
    private final class Memo {
        var named: [Int: [KeyHint]] = [:]
        var holds: [String: Bool] = [:]
        var china: [Int: Bool] = [:]
    }
    private let memo = Memo()

    init(_ pasted: [PasteLine]) { lines = pasted.map(\.text) }

    /// Line `i` has a key, or a broken one: what it says is about that key, not the next line's.
    mutating func spend(_ i: Int) { spent.insert(i) }

    /// The line's words, ASCII in lower case, without what is long enough to be a key.
    private func words(_ i: Int) -> String {
        let ns = lines[i] as NSString
        let bare = Self.longWord.stringByReplacingMatches(in: lines[i], range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        return Self.lowered(bare)
    }

    static func lowered(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0 }))
    }

    private func named(_ i: Int) -> [KeyHint] {
        if let known = memo.named[i] { return known }
        let line = words(i)
        var named = Self.entries.filter { $0.isIn(line) }.map(\.hint)
        // "openai compatible" is said of every other provider.
        if KeyProviderTable.compatibleWords.contains(where: { line.contains($0) }) { named = named.filter { $0 != Self.openAI } }
        memo.named[i] = named
        return named
    }

    /// The provider that line `i`, or the line above when it names none, names alone; and which line did.
    func hint(_ i: Int) -> (hint: KeyHint, line: Int)? {
        let own = named(i)
        if let only = own.first { return own.count == 1 ? (only, i) : nil }
        guard i > 0, !spent.contains(i - 1) else { return nil }
        let above = named(i - 1)
        return above.count == 1 ? (above[0], i - 1) : nil
    }

    static func hint(_ hint: KeyHint?, fits guess: KeyPrefix.Guess?) -> KeyHint? { hint.flatMap { $0.fits(guess) ? $0 : nil } }

    static func isName(_ word: String, of hint: KeyHint) -> Bool { entries.first { $0.hint == hint }?.words.contains(word) ?? false }

    /// Whether `text` ends in one of the provider's own names.
    static func ends(_ text: String, with hint: KeyHint) -> Bool {
        entries.first { $0.hint == hint }?.words.contains { text.hasSuffix($0) } ?? false
    }

    /// "china", when the paste holds that address of the provider, or its Chinese name stands on the key's line or the one
    /// above, and the other address is nowhere in it. Only ever a preselection: the region question still comes.
    func region(of server: KeyServer, line i: Int) -> (address: KeyServer.Address, line: Int?)? {
        guard server.asksRegion, let china = server.addresses.first(where: { $0.region == "china" }),
              !server.addresses.contains(where: { $0 != china && holds(host: PastedAddress.host(of: $0.base)) }) else { return nil }
        let local = server.spoken.filter { $0.utf8.count != $0.count }
        if let line = [i, i - 1].first(where: { l in l >= 0 && (l == i || !spent.contains(l)) && local.contains { lines[l].contains($0) } }) {
            return (china, line)
        }
        return holds(host: PastedAddress.host(of: china.base)) ? (china, nil) : nil
    }

    private static let china = try! NSRegularExpression(pattern: "(?<![a-z0-9_])china(?![a-z0-9_])")
    /// A host or a URL is a run of these with a dot or a slash between two of them. Never one pattern for both: it read a
    /// long line of marks again from each of its characters.
    private static let addressRun = try! NSRegularExpression(pattern: "[A-Za-z0-9._~:/?#@&=%+-]+")
    private static let addressMark = try! NSRegularExpression(pattern: "[A-Za-z0-9][./]+[A-Za-z0-9]")

    /// Whether the key's line, or the one above, says "china" in words of its own: never read out of an address or a
    /// longer word.
    func saysChina(_ i: Int) -> Bool {
        [i, i - 1].contains { l in
            guard l >= 0, l == i || !spent.contains(l) else { return false }
            if let known = memo.china[l] { return known }
            let line = words(l), ns = line as NSString
            var bare = "", end = 0
            for run in Self.addressRun.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range)
            where Self.addressMark.firstMatch(in: line, range: run) != nil {
                bare += ns.substring(with: NSRange(location: end, length: run.location - end)) + " "
                end = NSMaxRange(run)
            }
            bare += ns.substring(from: end)
            let says = bare.contains("中国") || bare.contains("中國")
                || Self.china.firstMatch(in: bare, range: NSRange(location: 0, length: (bare as NSString).length)) != nil
            memo.china[l] = says
            return says
        }
    }

    private func holds(host: String) -> Bool {
        if let known = memo.holds[host] { return known }
        let whole = try! NSRegularExpression(
            pattern: "(?<![A-Za-z0-9.-])" + NSRegularExpression.escapedPattern(for: host) + "(?![A-Za-z0-9-]|\\.[A-Za-z0-9])")
        let found = lines.contains { $0.contains(host) && whole.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
        memo.holds[host] = found
        return found
    }
}
