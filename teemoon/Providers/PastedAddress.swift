//
//  PastedAddress.swift
//  teemoon
//
//  FOO_BASE_URL, FOO_API_BASE, FOO_ENDPOINT or FOO_API_URL in a paste, for the key of the same stem.
//  The text chose this address, not teemoon. Read it strictly: anything unusual is unreadable, never repaired.
//

import Foundation

enum PastedAddress: Equatable, Sendable {
    /// Why a key's pasted address can't be used. The key is then never sent, not even to the provider its name says.
    enum Problem: Equatable, Sendable {
        /// http to a host that is not on a private network.
        case notHTTPS(host: String)
        /// Not a plain web address: a placeholder, a sign-in name, a query.
        case unreadable
        /// Two different addresses for one name.
        case several
    }
    case url(scheme: String, authority: String, path: String)
    case bad(Problem)

    static let suffixes = ["_API_BASE_URL", "_BASE_URL", "_API_BASE", "_API_ENDPOINT", "_ENDPOINT", "_API_URL"]
    static let keySuffixes = ["_API_KEY", "_KEY", "_API_TOKEN", "_TOKEN"]

    static func stem(ofAddressName name: String) -> String? { stem(name, suffixes) }
    static func stem(ofKeyName name: String) -> String? { stem(name, keySuffixes) }

    private static func stem(_ name: String, _ endings: [String]) -> String? {
        let upper = name.uppercased()
        guard let ending = endings.first(where: { upper.hasSuffix($0) }), upper.count > ending.count else { return nil }
        return String(upper.dropLast(ending.count))
    }

    /// Never loosen this to `URL(string:)`: a sign-in name (`https://api.openai.com@evil.example`) must not parse.
    static let shape = try! NSRegularExpression(
        pattern: #"^(https?)://([a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?)(:[0-9]{1,5})?((?:/[a-z0-9._~-]+)*)/*$"#,
        options: [.caseInsensitive])

    init(_ raw: String) {
        let ns = raw as NSString
        // The shape ignores case, and so takes the Kelvin sign and the long s for k and s.
        guard raw.utf8.count == ns.length, let m = Self.shape.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else {
            self = .bad(.unreadable)
            return
        }
        func part(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
        let scheme = part(1).lowercased(), host = part(2).lowercased(), path = part(4)
        var port = part(3)
        guard port.isEmpty || UInt16(port.dropFirst()) != nil, !host.contains(".."),
              !host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") }),   // another script's letters, spelled in ASCII
              !path.split(separator: "/").contains(where: { $0.allSatisfy { $0 == "." } }) else {
            self = .bad(.unreadable)
            return
        }
        if port == (scheme == "https" ? ":443" : ":80") { port = "" }
        guard scheme == "https" || Provider.isPrivateHost(host) else {
            self = .bad(.notHTTPS(host: host + port))
            return
        }
        self = .url(scheme: scheme, authority: host + port, path: path)
    }

    /// The table address this one is: the same https host with the same path, none, or a /v1 where the table has none.
    static func isSame(scheme: String, authority: String, path: String, as base: String) -> Bool {
        guard scheme == "https", authority == Self.host(of: base) else { return false }
        let known = Self.path(of: base), typed = trimmed(path).path
        return typed == known || typed.isEmpty || (known.isEmpty && typed == "/v1")
    }

    static func host(of base: String) -> String { URL(string: base)?.host?.lowercased() ?? "" }
    private static func path(of base: String) -> String { URL(string: base)?.path ?? "" }

    /// The path without the request's own ending, and whether that ending was the Messages one.
    private static func trimmed(_ path: String) -> (path: String, messages: Bool) {
        if path.hasSuffix("/chat/completions") { return (String(path.dropLast("/chat/completions".count)), false) }
        if path.hasSuffix("/v1/messages") { return (String(path.dropLast("/messages".count)), true) }
        return (path, false)
    }

    /// The base a custom server is saved with, as its own form writes it: /v1 for a bare host. A Messages address
    /// (`messages`, or a path that ends in /anthropic) always gets its /v1.
    static func base(scheme: String, authority: String, path: String, messages: Bool) -> (base: String, messages: Bool) {
        var (path, speaksMessages) = trimmed(path)
        let bare = path.hasSuffix("/v1") ? String(path.dropLast(3)) : path
        speaksMessages = speaksMessages || messages || bare.hasSuffix("/anthropic")
        if path.isEmpty || (speaksMessages && !path.hasSuffix("/v1")) { path += "/v1" }
        return ("\(scheme)://\(authority)\(path)", speaksMessages)
    }
}

/// Every pasted address by stem. One answer per stem, made once: 20,000 keys under one stem took 20 s on Android when
/// each looked at every address again.
final class PastedAddresses {
    private var byStem: [String: [(line: Int, address: PastedAddress)]] = [:]
    private var answers: [String: PastedAddress] = [:]
    /// Stems whose lines a key has already claimed: each line is handed out once.
    private var claimed: Set<String> = []

    private static let assignment = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])["']?([A-Za-z_][A-Za-z0-9_]*)["']?[ \t]*[:=][ \t]*["']?(?=[^\s"',;}])"#)

    init(_ lines: [PasteLine]) {
        for (i, line) in lines.enumerated() {
            let ns = line.folded
            let comment = Self.commentStart(ns)
            for m in Self.assignment.matches(in: line.text, range: NSRange(location: 0, length: ns.length)) {
                guard let stem = PastedAddress.stem(ofAddressName: ns.substring(with: m.range(at: 1))),
                      m.range.location < comment else { continue }
                byStem[stem, default: []].append((i, PastedAddress(Self.value(line, from: NSMaxRange(m.range)))))
            }
        }
    }

    private static let ends = CharacterSet(charactersIn: "\"',;}").union(.whitespaces)

    /// The address as it was typed, to the end of its word. A full-width mark ends it too, but where the host could go on
    /// behind one (`https://api.openai。com`) it stays in, and the address is unreadable.
    private static func value(_ line: PasteLine, from start: Int) -> String {
        var i = start
        // The parts between slashes so far: past the second one the host is over. Counted as it goes, never again per mark.
        var parts = 0, inPart = false
        while i < line.plain.length {
            let typed = line.plain.character(at: i), read = line.folded.character(at: i)
            let isMark = typed != read || [0x3002, 0xFF61, 0xFF08, 0xFF09].contains(typed)
            if isMark {
                let next = i + 1 < line.folded.length ? line.plain.character(at: i + 1) : 0x20
                if read == 0x22 || read == 0x27 || next > 0x7F || next == 0x20 || parts > 2 { break }
            } else if let scalar = Unicode.Scalar(read), ends.contains(scalar) {
                break
            }
            if typed == 0x2F { inPart = false } else if !inPart { inPart = true; parts += 1 }
            i += 1
        }
        return line.plain.substring(with: NSRange(location: start, length: i - start))
    }

    /// Where the line's comment starts, or its length when it has none: `# FOO_BASE_URL=…` is an example, not the
    /// address in use. Found once per line, never once per address on it.
    private static func commentStart(_ line: NSString) -> Int {
        var first = 0
        while first < line.length, let scalar = Unicode.Scalar(line.character(at: first)), CharacterSet.whitespaces.contains(scalar) { first += 1 }
        if first < line.length, line.character(at: first) == 0x23 { return first }
        if first + 1 < line.length, line.character(at: first) == 0x2F, line.character(at: first + 1) == 0x2F { return first }
        let inline = [line.range(of: " #").location, line.range(of: "\t#").location].filter { $0 != NSNotFound }.min()
        return inline.map { $0 + 2 } ?? line.length
    }

    /// The address for this key's stem, and its stem for `claimLines`.
    func address(forKeyNamed name: String) -> (address: PastedAddress, stem: String)? {
        guard let stem = PastedAddress.stem(ofKeyName: name), let all = byStem[stem], let first = all.first else { return nil }
        let address: PastedAddress
        if let known = answers[stem] {
            address = known
        } else {
            address = all.allSatisfy { $0.address == first.address } ? first.address : .bad(.several)
            answers[stem] = address
        }
        return (address, stem)
    }

    /// The lines a used address came from, the first time its stem is used; none after (they are already counted).
    func claimLines(_ stem: String) -> [Int] {
        claimed.insert(stem).inserted ? (byStem[stem] ?? []).map(\.line) : []
    }
}
