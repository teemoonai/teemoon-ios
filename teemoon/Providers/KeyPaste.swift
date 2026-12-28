//
//  KeyPaste.swift
//  teemoon
//
//  Finds teemoon's keys in any pasted text: env dumps, .env, yaml, JSON, prose. The rules and every case are
//  conformance/keypaste.json, its providers beside the presets conformance/keyproviders.json; Android ports this from
//  those files. Never return, store or log the raw text — the
//  result holds only the keys found and a count of the other lines.
//

import Foundation

enum KeyPaste {

    /// A bare key (no variable name) must be at least this long; prose words never are.
    static let minBareLength = 20
    /// A value after `NAME=` must be at least this long.
    static let minNamedLength = 8

    enum NameMeaning: Equatable, Sendable {
        case service(KeyService)
        case askBrave
        case server(KeyServer)
    }

    /// The presets' names first, then KeyProviderTable's.
    static func meaning(of name: String) -> NameMeaning? {
        let upper = name.uppercased()
        return names[upper] ?? KeyServer.named(upper).map(NameMeaning.server)
    }

    /// Variable names that say which service a key is for, matched upper-cased.
    static let names: [String: NameMeaning] = [
        "NEAR_AI_API_KEY": .service(.nearAI), "NEARAI_API_KEY": .service(.nearAI),
        "NEAR_API_KEY": .service(.nearAI), "NEAR_AI_KEY": .service(.nearAI),
        "OPENROUTER_API_KEY": .service(.openRouter), "OPENROUTER_KEY": .service(.openRouter),
        "XAI_API_KEY": .service(.grok), "XAI_KEY": .service(.grok),
        "GROK_API_KEY": .service(.grok), "GROK_KEY": .service(.grok),
        "FIREWORKS_API_KEY": .service(.fireworks), "FIREWORKS_KEY": .service(.fireworks),
        "FIREWORKS_AI_API_KEY": .service(.fireworks),
        "NVIDIA_API_KEY": .service(.nvidia), "NVIDIA_KEY": .service(.nvidia), "NVIDIA_NIM_API_KEY": .service(.nvidia),
        "BRAVE_SEARCH_API_KEY": .service(.braveSearch), "BRAVE_SEARCH_KEY": .service(.braveSearch),
        "BRAVE_ANSWERS_API_KEY": .service(.braveAnswers), "BRAVE_ANSWERS_KEY": .service(.braveAnswers),
        "BRAVE_API_KEY": .askBrave, "BRAVE_KEY": .askBrave,
    ]

    struct Found: Equatable, Sendable {
        enum Verdict: Equatable, Sendable {
            case service(KeyService)
            case askBrave
            case askSK
            /// The variable's name says one service and the key's prefix another: shown, never checked.
            case mismatch(looksLike: KeyPrefix.Guess)
            /// Key-shaped, no known prefix, and no name or an unknown FOO_API_KEY.
            case unknown
            /// A provider that is not a preset: saved as a custom server at its one address.
            case server(KeyServer)
            /// A provider with two regions: the user picks, and the key goes only there.
            case askRegion(KeyServer)
            /// The address pasted with the key. Never checked before the user taps save.
            case pasted(KeyDestination)
            /// The pasted address can't be used: never checked, never saved, never sent to the name's provider instead.
            case badAddress(PastedAddress.Problem)
            /// Named, never checked, never saved.
            case notAChatKey(NeverChatKey)
        }
        /// Empty for `.notAChatKey`: nothing uses that secret, so it is not kept.
        let key: String
        /// The variable it was under, as written; nil for a bare key.
        let name: String?
        let verdict: Verdict
        /// `.askSK` and `.unknown` only: the answer to offer first, preselected. The user still confirms.
        var hint: KeyHint?
        /// The region to preselect, here or once `hint` is confirmed. The question still comes.
        var region: KeyServer.Address?
        /// The text says that region in words. An address of it, or the provider's Chinese name, only suggests it.
        var regionSaid = false
    }

    struct Result: Equatable, Sendable {
        var found: [Found]
        /// Lines with content on which no key was found and no key's address. Their text is gone.
        var ignoredLines: Int
    }

    static func parse(_ text: String) -> Result { redact(text).result }

    /// What the "add several keys" box draws: every pasted line, with only the keys as text.
    struct Layout: Equatable, Sendable {
        let result: Result
        let lines: [RedactedLine]
    }

    struct RedactedLine: Equatable, Sendable {
        enum Segment: Equatable, Sendable {
            /// Any other text: a grey bar this many characters wide. Its characters are never kept.
            case bar(Int)
            case space
            /// A found key; `found` is its row in `result.found`, nil for a repeat.
            case key(String, found: Int?)
        }
        let segments: [Segment]
    }

    /// The parse and the redacted drawing in one pass, so a key is drawn sharp exactly where it was found.
    static func redact(_ text: String) -> Layout {
        var found: [Found] = []
        var index: [String: Int] = [:]
        var ignored: Set<Int> = []
        var usedLines: Set<Int> = []
        var lines: [RedactedLine] = []
        let pasted = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { PasteLine(String($0)) }
        let addresses = PastedAddresses(pasted)
        var names = PastedNames(pasted)
        for (i, line) in pasted.enumerated() {
            let (all, broken) = rows(in: line, named: { names.hint(i)?.hint }, addresses: addresses, usedLines: &usedLines)
            let located = all.filter { !isPlaceholder($0.row.key) }
            if located.isEmpty, line.text.contains(where: { $0.isLetter || $0.isNumber }) { ignored.insert(i) }
            var keys: [(NSRange, String, Int?)] = []
            for (range, row) in located {
                let key = line.folded.substring(with: range)
                let first = index[key] == nil
                if first {
                    index[key] = found.count
                    found.append(hinted(row, names, line: i, usedLines: &usedLines))
                }
                // A key that can't chat is drawn as a bar like any other text.
                if !row.key.isEmpty { keys.append((range, key, first ? found.count - 1 : nil)) }
            }
            if broken || !located.isEmpty { names.spend(i) }
            lines.append(RedactedLine(segments: segments(line.folded, keys: keys)))
        }
        return Layout(result: Result(found: found, ignoredLines: ignored.subtracting(usedLines).count), lines: lines)
    }

    /// The row with what the words around it say: only ever which answer to offer first.
    private static func hinted(_ row: Found, _ names: PastedNames, line: Int, usedLines: inout Set<Int>) -> Found {
        var row = row
        var regions: KeyServer?
        switch row.verdict {
        case .askSK where row.name == nil, .unknown where row.name == nil:
            guard let (hint, at) = names.hint(line),
                  let fitting = PastedNames.hint(hint, fits: row.verdict == .askSK ? .askSK : nil) else { return row }
            row.hint = fitting
            usedLines.insert(at)
            regions = fitting.regions
        case .askRegion(let server): regions = server
        default: return row
        }
        if let regions, let (address, at) = names.region(of: regions, line: line) {
            row.region = address
            row.regionSaid = names.saysChina(line)
            if let at { usedLines.insert(at) }
        }
        return row
    }

    private static func segments(_ ns: NSString, keys: [(NSRange, String, Int?)]) -> [RedactedLine.Segment] {
        let byStart = Dictionary(keys.map { ($0.0.location, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [RedactedLine.Segment] = []
        var run = 0, pendingSpace = false
        func emit(_ segment: RedactedLine.Segment) {
            if pendingSpace, !out.isEmpty { out.append(.space) }
            pendingSpace = false
            out.append(segment)
        }
        func flushRun() { if run > 0 { emit(.bar(run)); run = 0 } }
        var j = 0
        while j < ns.length {
            if let hit = byStart[j] {
                flushRun()
                emit(.key(hit.1, found: hit.2))
                j = NSMaxRange(hit.0)
                continue
            }
            if ns.character(at: j) == PasteLine.hiddenInside { j += 1; continue }
            let isSpace = Unicode.Scalar(ns.character(at: j)).map { CharacterSet.whitespaces.contains($0) } ?? false
            if isSpace { flushRun(); pendingSpace = true } else { run += 1 }
            j += 1
        }
        flushRun()
        return out
    }

    // MARK: - One line

    private static let assignment = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])["']?([A-Za-z_][A-Za-z0-9_]*)["']?[ \t]*[:=][ \t]*["']?([A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*)"#)
    private static let keyRun = try! NSRegularExpression(pattern: "[A-Za-z0-9_-]+")
    /// Never drop the look-behind: without it a line with no space is searched again from every character.
    private static let dottedRun = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+"#)
    /// AQ.… (google) or eight or more letters and digits, one dot, and sixteen or more in a row after it. Two dots are
    /// a JWT, a host or a version; a short tail is a file name or a host.
    static let dottedKey = try! NSRegularExpression(
        pattern: #"^(?!eyJ)(?:AQ|[A-Za-z0-9]{8,})\.(?!eyJ)(?=[A-Za-z0-9_-]*[A-Za-z0-9]{16})[A-Za-z0-9_-]+$"#)
    private static let word = try! NSRegularExpression(pattern: #"[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*"#)
    private static let uuid = try! NSRegularExpression(pattern: "^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$")
    /// Before a colon these are plain words, not another service's variable, once the line names a provider.
    private static let plainKeyWords: Set<String> = ["key", "api_key", "apikey"]
    /// Where the word after `=` ends: whitespace, one of " ' , ; } or anything else not ASCII but a look-alike letter
    private static let wordEnds: Set<unichar> = Set("\"',;}".utf16)

    /// Each found key with its range in the line, left to right, and whether a key with something hidden in it was passed over.
    private static func rows(in pasted: PasteLine, named: () -> KeyHint?, addresses: PastedAddresses,
                             usedLines: inout Set<Int>) -> (rows: [(range: NSRange, row: Found)], broken: Bool) {
        let line = pasted.text, ns = pasted.folded
        var broken = false
        let whole = NSRange(location: 0, length: ns.length)
        var located: [(range: NSRange, row: Found)] = []
        // One flag per character, never a list of ranges: thousands of keys on one line each looked through all of it.
        var taken = [Bool](repeating: false, count: ns.length)
        func claim(_ r: NSRange) { for i in r.location..<NSMaxRange(r) { taken[i] = true } }
        func isClaimed(_ r: NSRange) -> Bool { (r.location..<NSMaxRange(r)).contains { taken[$0] } }
        func isWhole(_ r: NSRange) -> Bool {
            let whole = !pasted.isBroken(r)
            if !whole { broken = true }
            return whole
        }

        for m in assignment.matches(in: line, range: whole) where !isClaimed(m.range) {
            let name = ns.substring(with: m.range(at: 1))
            let meaning = Self.meaning(of: name)
            guard meaning != nil || looksLikeVariable(name) else { continue }   // "key: …" is prose
            if meaning == nil, isPlainWord(name, value: ns.substring(with: m.range(at: 2)), named: named) { continue }
            let end = wordEnd(ns, from: NSMaxRange(m.range(at: 2)))
            claim(NSRange(location: m.range.location, length: end - m.range.location))
            guard isWhole(m.range(at: 2)) else { continue }
            let value = ns.substring(with: m.range(at: 2))
            let rest = ns.substring(with: NSRange(location: NSMaxRange(m.range(at: 2)), length: end - NSMaxRange(m.range(at: 2))))
            if let row = assigned(name: name, value: value, meaning: meaning, isWhole: !rest.contains(where: \.isKeyAlnum),
                                  addresses: addresses, usedLines: &usedLines) {
                located.append((m.range(at: 2), row))
            }
        }
        for m in dottedRun.matches(in: line, range: whole) where !isClaimed(m.range) {
            let word = ns.substring(with: m.range)
            if isDottedKey(word), let guess = KeyPrefix.guess(word), guess.isDefinite {
                claim(m.range)
                guard isWhole(m.range) else { continue }
                located.append((m.range, Found(key: word, name: nil, verdict: bare(guess))))
            } else if looksLikeHostOrFile(word) {
                claim(m.range)
            }
        }
        for m in keyRun.matches(in: line, range: whole) where !isClaimed(m.range) {
            let token = ns.substring(with: m.range)
            guard token.count >= minBareLength, let guess = KeyPrefix.guess(token), isWhole(m.range) else { continue }
            located.append((m.range, found(token, name: nil, bare(guess))))
        }
        if located.isEmpty, !broken {
            if let lone = loneUnknown(line) { return ([(ns.range(of: lone.key), lone)], false) }
            if let range = unknownBesideAName(ns, line, isClaimed: isClaimed, named: named) {
                guard isWhole(range) else { return ([], true) }
                return ([(range, Found(key: ns.substring(with: range), name: nil, verdict: .unknown))], false)
            }
        }
        return (located.sorted { $0.range.location < $1.range.location }, broken)
    }

    /// `DeepSeek API KEY: sk-…`, `KIMI: sk-…`. Only for a value that would be a question.
    private static func isPlainWord(_ name: String, value: String, named: () -> KeyHint?) -> Bool {
        let guess = KeyPrefix.guess(value)
        guard guess == nil || guess == .askSK, let hint = named() else { return false }
        let word = PastedNames.lowered(name)
        return plainKeyWords.contains(word) || PastedNames.isName(word, of: hint)
    }

    /// `智谱 密钥：xxxxxxxx.yyyy`: the line's one long random word, right after "key", the provider's name or a word in
    /// another script. A hash, a model id or a link beside a provider's name is not a key.
    private static func unknownBesideAName(_ ns: NSString, _ line: String, isClaimed: (NSRange) -> Bool, named: () -> KeyHint?) -> NSRange? {
        let long = word.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range).filter {
            let text = ns.substring(with: $0)
            return !isClaimed($0) && isKeyShaped(text) && looksRandom(text) && (!text.contains(".") || isDottedKey(text))
        }
        guard long.count == 1, KeyPrefix.guess(ns.substring(with: long[0])) == nil, let hint = named() else { return nil }
        var before = ns.substring(to: long[0].location)
        while let last = before.last, !last.isLetter, !last.isNumber { before.removeLast() }
        guard let last = before.last else { return nil }
        if !last.isASCII { return long[0] }
        before = PastedNames.lowered(before)
        let lastWord = String(before.reversed().prefix { $0.isKeyAlnum || $0 == "_" }.reversed())
        return plainKeyWords.contains(lastWord) || PastedNames.ends(before, with: hint) ? long[0] : nil
    }

    private static func looksRandom(_ word: String) -> Bool {
        hasLongRun(word) || uuid.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)) != nil
    }

    /// Sixteen or more letters and digits in a row, a digit among them.
    private static func hasLongRun(_ word: String) -> Bool {
        word.split(whereSeparator: { !$0.isKeyAlnum }).contains { $0.count >= 16 && $0.contains(where: \.isNumber) }
    }

    /// `your-key-here`, `sk-xxxxxxxx`: what a page or an example file has where the key goes. Never offered, saved or sent.
    static func isPlaceholder(_ value: String) -> Bool {
        let words = value.lowercased().split { !$0.isKeyAlnum }.map(String.init)
        if words.contains(where: { placeholderWords.contains($0) || ($0.hasPrefix("your") && $0.contains("key")) }) { return true }
        if words.contains("here"), words.contains("key") { return true }
        if words.contains("me"), words.contains("change") || words.contains("replace") { return true }
        return words.contains { word in
            (word.count >= 4 && word.allSatisfy { $0 == "x" }) || word.contains("xxxxxxxx")
        }
    }
    private static let placeholderWords: Set<String> = ["your", "placeholder", "changeme", "replaceme", "redacted"]

    static func looksLikeVariable(_ name: String) -> Bool {
        name.contains("_") || (name.count >= 2 && name == name.uppercased() && name.contains(where: \.isLetter))
    }

    private static func wordEnd(_ ns: NSString, from start: Int) -> Int {
        var i = start
        while i < ns.length {
            let c = ns.character(at: i)
            if wordEnds.contains(c) || (c > 0x7F && !PasteLine.isLookAlike(c) && c != PasteLine.hiddenInside) { break }
            if let scalar = Unicode.Scalar(c), CharacterSet.whitespacesAndNewlines.contains(scalar) { break }
            i += 1
        }
        return i
    }

    /// One dot, and key-shaped on both sides.
    static func isDottedKey(_ value: String) -> Bool {
        value.count >= minBareLength && value.contains(where: \.isNumber)
            && dottedKey.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
    }

    /// api.sk-static-assets.example.com, hf-model.v2.bin: lower case, and no long run of letters and digits in it.
    private static func looksLikeHostOrFile(_ word: String) -> Bool {
        !word.contains(where: \.isUppercase) && !hasLongRun(word)
    }

    private static func isKeyShaped(_ value: String) -> Bool {
        value.count >= minBareLength && value.contains(where: \.isLetter) && value.contains(where: \.isNumber)
    }

    private static func found(_ key: String, name: String?, _ verdict: Found.Verdict) -> Found {
        if case .notAChatKey = verdict { return Found(key: "", name: name, verdict: verdict) }
        return Found(key: key, name: name, verdict: verdict)
    }

    private static func assigned(name: String, value: String, meaning: NameMeaning?, isWhole: Bool,
                                 addresses: PastedAddresses, usedLines: inout Set<Int>) -> Found? {
        guard value.count >= minNamedLength, !value.contains(".") || isDottedKey(value) else { return nil }
        let guess = KeyPrefix.guess(value)
        if case .notAChatKey? = guess { return found(value, name: name, bare(guess!)) }
        // An unknown FOO_KEY or FOO_TOKEN is some other service's; only FOO_API_KEY takes an address or a question.
        let isAPIKey = isWhole && name.uppercased().hasSuffix("_API_KEY")
        if meaning != nil || isAPIKey, let (address, stem) = addresses.address(forKeyNamed: name),
           let verdict = KeyPairing.verdict(name: name, meaning: meaning, guess: guess, address: address) {
            usedLines.formUnion(addresses.claimLines(stem))
            return Found(key: value, name: name, verdict: verdict)
        }
        switch meaning {
        case .service(let named)?:
            return Found(key: value, name: name, verdict: agree(named: named, guess: guess))
        case .askBrave?:
            if guess == nil || guess == .askBrave { return Found(key: value, name: name, verdict: .askBrave) }
            return Found(key: value, name: name, verdict: .mismatch(looksLike: guess!))
        case .server(let named)?:
            // Many of these give out plain sk- keys, so that says nothing against the name.
            guard guess == nil || (guess == .askSK && !named.onlyItsPrefixes) || guess == .server(named) else {
                return Found(key: value, name: name, verdict: .mismatch(looksLike: guess!))
            }
            return isWhole ? Found(key: value, name: name, verdict: bare(.server(named))) : nil
        case nil:
            // An unknown variable owns its value unless the prefix alone is certain (MY_LLM_KEY=sk-ant-… is Anthropic's).
            if let guess, guess.isDefinite { return Found(key: value, name: name, verdict: bare(guess)) }
            return isAPIKey && isKeyShaped(value) ? Found(key: value, name: name, verdict: .unknown) : nil
        }
    }

    private static func agree(named: KeyService, guess: KeyPrefix.Guess?) -> Found.Verdict {
        switch guess {
        case nil: return .service(named)
        case .service(let s)? where s == named: return .service(named)
        case .askSK? where named == .nearAI: return .service(named)
        case .askBrave? where named == .braveAnswers || named == .braveSearch: return .service(named)
        case let other?: return .mismatch(looksLike: other)
        }
    }

    private static func bare(_ guess: KeyPrefix.Guess) -> Found.Verdict {
        switch guess {
        case .service(let s): .service(s)
        case .askBrave: .askBrave
        case .askSK: .askSK
        case .server(let s): s.asksRegion ? .askRegion(s) : .server(s)
        case .notAChatKey(let never): .notAChatKey(never)
        }
    }

    /// A line that is one key-shaped word and nothing else, with no known prefix.
    private static func loneUnknown(_ line: String) -> Found? {
        var t = line.trimmingCharacters(in: .whitespaces)
        while let last = t.last, ";,\u{3002}\u{FF61}".contains(last) { t.removeLast() }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{FF08}\u{FF09}"))
        guard t.count >= minBareLength,
              t.allSatisfy({ $0.isKeyAlnum || $0 == "_" || $0 == "-" }) || isDottedKey(t),
              t.contains(where: \.isLetter), t.contains(where: \.isNumber),
              KeyPrefix.guess(t) == nil else { return nil }
        return Found(key: t, name: nil, verdict: .unknown)
    }
}
