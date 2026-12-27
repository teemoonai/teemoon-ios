//
//  KeyEntry.swift
//  teemoon
//
//  What a field that takes one provider's key makes of its text, typed or pasted: that provider's key, or nothing. A provider
//  is only ever sent a key entered for it (2026-12-27: a form saved and sent every key of a pasted line). The detector is
//  autodetect's (KeyPaste); every case is conformance/keyentry.json, which Android reads too. formal/KeyEntry.tla.
//

import Foundation

enum KeyEntry {

    /// Whose key a field takes.
    enum Place: Equatable, Sendable {
        case service(KeyService)
        /// A provider of KeyProviderTable, set up at its own address.
        case server(KeyServer)
        /// One of the user's own machines (loopback, LAN, tailnet): any one line is a key, as llama.cpp's --api-key takes it.
        case ownMachine
        /// Any other address: nothing is known of its keys, so any one word is one.
        case anyServer

        /// By the address the key would go to. `api.search.brave.com` is brave answers here: the web search key is no setup's.
        static func at(_ endpoint: String) -> Place {
            guard let host = URL(string: endpoint)?.host?.lowercased() else { return .anyServer }
            return at(host: host)
        }

        static func at(host: String?) -> Place {
            guard let host = host?.lowercased() else { return .anyServer }
            return Provider.isNearAIHost(host) ? .service(.nearAI) : byHost[host] ?? (Provider.isPrivateHost(host) ? .ownMachine : .anyServer)
        }

        private static let byHost: [String: Place] = {
            var places: [String: Place] = [:]
            for service in KeyService.allCases where service != .braveSearch {
                if let host = service.host { places[host] = .service(service) }
            }
            for server in KeyProviderTable.servers {
                for address in server.addresses {
                    if let host = URL(string: address.base)?.host?.lowercased(), places[host] == nil { places[host] = .server(server) }
                }
            }
            return places
        }()

        /// "fireworks takes one key — pick the one to save" names it; an address of the user's own has no name.
        var name: String? {
            switch self {
            case .service(.braveSearch): KeyAddCopy.braveWebSearchName
            case .service(let s): s.displayName
            case .server(let s): s.label
            case .ownMachine, .anyServer: nil
            }
        }
    }

    enum Taken: Equatable, Sendable {
        case key(String)
        case empty
        case refused(Refusal)
    }

    enum Refusal: Equatable, Sendable {
        /// Nothing in it is a key.
        case noKey
        /// Several keys, and not exactly one of them this provider's.
        case several
        /// One key, and it is some other provider's.
        case another
        case notAChatKey(NeverChatKey)
    }

    static func take(_ text: String, for place: Place) -> Taken {
        let trimmed = text.trimmingCharacters(in: ends)
        guard !trimmed.isEmpty else { return .empty }
        let found = KeyPaste.parse(text).found
        guard place != .anyServer, place != .ownMachine else { return takeAny(trimmed, found, spaces: place == .ownMachine) }
        if found.count > 1 {
            let ours = found.filter { isOurs($0, place, isAlone: false, in: text) }
            return ours.count == 1 ? .key(ours[0].key) : .refused(.several)
        }
        if let only = found.first {
            if case .notAChatKey(let never) = only.verdict { return .refused(.notAChatKey(never)) }
            // Key-shaped, and nothing says whose: the user said it, by the field.
            if only.verdict == .unknown, only.hint == nil { return .key(only.key) }
            return isOurs(only, place, isAlone: true, in: text) ? .key(only.key) : .refused(.another)
        }
        // Too short or too plain for the detector, which must tell a key from prose. A field for keys may take it.
        guard let word = named(trimmed, isOurName: { isGeneric($0) || meaning($0) == place }) ?? plainWord(trimmed),
              !KeyPaste.isPlaceholder(word) else { return .refused(.noKey) }
        return agrees(KeyPrefix.guess(word), with: place) ? .key(word) : .refused(.another)
    }

    /// A server teemoon knows nothing of: one word as it is ("user_1:pass", "changeme"), unless it is a key variable. `spaces`: on the
    /// user's own machine one line with spaces is a key too ("my secret"), unless a known provider's key stands among its words.
    private static func takeAny(_ trimmed: String, _ found: [KeyPaste.Found], spaces: Bool) -> Taken {
        let keys = found.filter { !$0.key.isEmpty }
        guard keys.count < 2 else { return .refused(.several) }
        if let value = named(trimmed, isOurName: isKeyVariable) { return .key(value) }
        let ns = trimmed as NSString, whole = NSRange(location: 0, length: ns.length)
        if let m = variable.firstMatch(in: trimmed, range: whole), isKeyVariable(ns.substring(with: m.range(at: 1))) {
            let value = ns.substring(with: m.range(at: 2)), inside = unquoted(value)
            if value.isEmpty { return .refused(.noKey) }
            if isClean(inside) || (spaces && inside != value && isPhrase(inside)) { return .key(inside) }
        }
        let bearer = bearerWord.firstMatch(in: trimmed, range: whole).map { ns.substring(with: $0.range(at: 1)) }
        let word = unquoted(bearer ?? trimmed)
        if isClean(word) { return .key(word) }
        if let value = named(trimmed, isOurName: { _ in true }) { return .key(value) }
        if let only = keys.first { return .key(only.key) }
        return spaces && found.isEmpty && isPhrase(word) ? .key(word) : .refused(.noKey)
    }

    /// `isAlone`: the only key in the text, so the field it was put into says whose it is where nothing else does. Among others
    /// a bare sk- or BSA key is nobody's until its variable or a word beside it names this provider.
    private static func isOurs(_ found: KeyPaste.Found, _ place: Place, isAlone: Bool, in text: String) -> Bool {
        if let hint = found.hint {
            switch hint {
            case .service(let s): guard place == .service(s) else { return false }
            case .server(let s): guard place == .server(s) else { return false }
            }
        }
        return switch found.verdict {
        case .service(let s): place == .service(s)
        case .server(let s), .askRegion(let s): place == .server(s)
        case .askBrave: agrees(.askBrave, with: place) && (isAlone || found.name != nil || saysBrave(beside: found.key, in: text, for: place))
        // Words that name a provider whose keys never start so are no hint, but they say it is not this one's either.
        case .askSK: agrees(.askSK, with: place) && (found.hint != nil || (isAlone && !isAnyoneNamed(beside: found.key, in: text)))
        // The text sends it to an address of its own: only when that is this provider's.
        case .pasted(let to): Place.at(to.base) == place
        // In a list with others a key nobody named is nobody's; alone it may be ours, if the words around it say so.
        case .unknown: found.hint != nil
        case .mismatch, .badAddress, .notAChatKey: false
        }
    }

    /// Whether a key that starts so can be this place's: autodetect's own rule for a key under the provider's name.
    private static func agrees(_ guess: KeyPrefix.Guess?, with place: Place) -> Bool {
        guard let guess else { return true }
        return switch place {
        case .service(let s): guess == .service(s) || (guess == .askSK && s == .nearAI)
            || (guess == .askBrave && (s == .braveAnswers || s == .braveSearch))
        case .server(let s): guess == .server(s) || (guess == .askSK && !s.onlyItsPrefixes)
        case .ownMachine, .anyServer: true
        }
    }

    private static func isAnyoneNamed(beside key: String, in text: String) -> Bool {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { PasteLine(String($0)) }
        guard let at = lines.firstIndex(where: { $0.folded.range(of: key).location != NSNotFound }) else { return false }
        return PastedNames(lines).hint(at) != nil
    }

    private static let brave = try! NSRegularExpression(pattern: "(?<![a-z0-9_])(brave|search|answers)(?![a-z0-9_])", options: .caseInsensitive)

    /// "my brave key: BSA…": the key's own line says brave. One that says search or answers as well means that kind.
    private static func saysBrave(beside key: String, in text: String, for place: Place) -> Bool {
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.contains(key) }) else { return false }
        let words = line.replacingOccurrences(of: key, with: " ")
        let said = Set(brave.matches(in: words, range: NSRange(location: 0, length: (words as NSString).length))
            .map { (words as NSString).substring(with: $0.range).lowercased() })
        guard said.contains("brave") else { return false }
        guard said.contains("search") != said.contains("answers") else { return true }
        return place == .service(said.contains("search") ? .braveSearch : .braveAnswers)
    }

    // MARK: - One word, bare or wrapped

    /// Spaces, line ends, and what has no width: a copied key brings them at its ends.
    private static let ends = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}"))

    /// `export NAME="key"`, `NAME: key,`, `{"name": "key"}`, `Authorization: Bearer key`, all of the text.
    private static let assignment = try! NSRegularExpression(pattern:
        #"^(?:\{\s*)?(?:(?:export|set|setx|const|let|var)\s+|\$env:|-\s+)?["']?([A-Za-z_][A-Za-z0-9_-]*)["']?\s*[:=]\s*["'`]?(?:bearer\s+)?([A-Za-z0-9][^\s"'`,;{}]*)["'`]?\s*[,;]?\s*\}?\s*(?:#.*)?$"#,
        options: .caseInsensitive)
    private static let bare = try! NSRegularExpression(pattern: #"^(?:bearer\s+)?["'`]?([!-~]+?)["'`]?[,;]?$"#, options: .caseInsensitive)

    /// One line that is NAME=… or NAME: …, whatever the value.
    private static let variable = try! NSRegularExpression(
        pattern: #"^(?:(?:export|set|setx|const|let|var)\s+|\$env:)?["']?([A-Za-z_][A-Za-z0-9_-]*)["']?\s*[:=]\s*(.*)$"#, options: .caseInsensitive)
    private static let bearerWord = try! NSRegularExpression(pattern: #"^bearer\s+(\S+)$"#, options: .caseInsensitive)

    /// KEY, token, MY_SERVER_API_KEY, hf_token. "user_1:pass" and "tok_live=abc" are keys, not variables.
    private static func isKeyVariable(_ name: String) -> Bool {
        let upper = name.uppercased()
        return ["KEY", "TOKEN", "APIKEY"].contains(upper) || upper.hasSuffix("_KEY") || upper.hasSuffix("_TOKEN")
    }

    /// Without one pair of quotes around it.
    private static func unquoted(_ text: String) -> String {
        guard text.count > 2, let first = text.first, first == text.last, "\"'`".contains(first) else { return text }
        return String(text.dropFirst().dropLast())
    }

    /// Names that say "a key" and not whose. An unknown FOO_KEY is some other service's, as in autodetect.
    private static let genericNames: Set<String> = ["KEY", "API_KEY", "APIKEY", "X_API_KEY", "TOKEN", "API_TOKEN", "ACCESS_TOKEN", "AUTHORIZATION"]

    private static func isGeneric(_ name: String) -> Bool { genericNames.contains(name.uppercased().replacingOccurrences(of: "-", with: "_")) }

    private static func meaning(_ name: String) -> Place? {
        switch KeyPaste.meaning(of: name) {
        case .service(let s)?: .service(s)
        case .server(let s)?: .server(s)
        case .askBrave?, nil: nil
        }
    }

    private static func named(_ text: String, isOurName: (String) -> Bool) -> String? {
        let ns = text as NSString
        guard let m = assignment.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let name = ns.substring(with: m.range(at: 1)), value = ns.substring(with: m.range(at: 2))
        // "id:secret" and a key that ends in "=" are keys, not variables.
        guard isGeneric(name) || KeyPaste.looksLikeVariable(name), isOurName(name), isClean(value) else { return nil }
        return value
    }

    private static func plainWord(_ text: String) -> String? {
        let ns = text as NSString
        guard let m = bare.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let word = ns.substring(with: m.range(at: 1))
        // Two keys with a comma between them, or a place for one: <your key>.
        guard !word.contains(where: { "\"'`,;{}<>".contains($0) }) else { return nil }
        // NAME=value was not this field's, and NAME= has none.
        if let eq = word.firstIndex(of: "="), eq != word.startIndex {
            let name = String(word[..<eq]), isLast = word.index(after: eq) == word.endIndex
            if isLast ? isGeneric(name) || isKeyVariable(name) : KeyPaste.looksLikeVariable(name) { return nil }
        }
        return word
    }

    // MARK: - The hard stop

    /// Whether this can be a key at all. One with a space, a line break or a control character inside is never stored and never
    /// put into a header, wherever it came from: it is several keys, or text around one. The one exception is a server
    /// teemoon doesn't know (`isClean(_:at:)`, `mayStore`).
    static func isClean(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }
    }

    /// A key as it was stored or handed over, without the space at its ends; nil when what is left is no key.
    static func usable(_ stored: String) -> String? {
        let key = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return isClean(key) ? key : nil
    }

    /// The same for a key on its way to `url`: a server that is no known provider's may get one with spaces inside ("my secret"). At a
    /// public one only an earlier version can have stored it (`mayStore`), and it goes on working. Never a line break or a control
    /// character, and never where a known provider's key is in it.
    static func isClean(_ key: String, at url: URL?) -> Bool {
        if isClean(key) { return true }
        guard let host = url?.host else { return false }
        return [.ownMachine, .anyServer].contains(Place.at(host: host)) && isPhrase(key)
    }

    /// Whether a key may be stored for `url`: one with spaces only for the user's own machine.
    static func mayStore(_ key: String, for url: URL?) -> Bool {
        if isClean(key) { return true }
        guard let host = url?.host else { return false }
        return Place.at(host: host) == .ownMachine && isPhrase(key)
    }

    static func usable(_ stored: String, at url: URL?) -> String? {
        let key = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return isClean(key, at: url) ? key : nil
    }

    /// Words with spaces between them, and no provider's key among them.
    private static func isPhrase(_ text: String) -> Bool {
        isClean(text.replacingOccurrences(of: " ", with: ""))
            && KeyPaste.parse(text).found.allSatisfy { $0.verdict == .unknown && $0.hint == nil }
    }
}
