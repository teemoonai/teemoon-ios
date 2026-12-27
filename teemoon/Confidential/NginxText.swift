//
//  NginxText.swift
//  teemoon
//
//  Which program nginx passes a chat to, read from the attested configuration by nginx's own rules. Two steps: the text is split
//  as nginx splits it (`Splitter`, from `ngx_conf_read_token`); then the servers that take the host are read directive by
//  directive, and only directives known to leave the path alone (`neutral`) are passed over. Anything else is `.unread`, which the
//  walk shows as a path teemoon couldn't trace, never as a good one: a new nginx feature is refused, not missed.
//
//  Never loosen a rule without running nginx on the new spelling: the table is teemoonTests/Fixtures/nginx/paths.json, and Android's
//  NginxText.kt has the same rules. Compare bytes here, never `String` or `Character`: Swift reads CR LF as one character, joins a
//  letter with the mark behind it, and calls two different texts equal.
//
//  What the file can't say: which of the machine's published ports the host's connections reach (near.ai's balancer decides).
//  Every port with a server that names the host must lead to one program. A port where none does is taken for another model's.
//

import Foundation

enum NginxText {
    enum Read: Equatable, Sendable {
        /// No server's name matches the host. A default server might take it; that is never assumed.
        case notServed
        /// The one address every server that takes the host passes chats to.
        case to(String)
        case unread(String)
    }

    /// nginx takes one dot off the end of a host before it looks for the server; whether what stands before it (the balancer, the certificate
    /// check) does too isn't known here.
    static func read(_ conf: String, host: String) -> Read {
        if host.hasSuffix(".") { return .unread("a host that ends in a dot") }
        do { return try served(Array(conf.utf8), lower(Word(host))) } catch { return .unread((error as? Refused)?.why ?? "\(error)") }
    }

    /// Stands before a `$` that Compose replaces with a variable's value before nginx sees the text (`ChatPath.filledIn`): teemoon
    /// doesn't know the value.
    static let filledIn: Unicode.Scalar = "\u{E000}"
    private static let filledInBytes = Array(String(filledIn).utf8)

    private struct Refused: Error { let why: String }

    // MARK: words, as nginx splits them

    /// One word of the configuration, compared byte for byte.
    fileprivate struct Word: Hashable, ExpressibleByStringLiteral {
        var bytes: [UInt8]
        init(_ bytes: some Sequence<UInt8>) { self.bytes = Array(bytes) }
        init(_ text: String) { bytes = Array(text.utf8) }
        init(stringLiteral text: String) { bytes = Array(text.utf8) }

        var text: String { String(decoding: bytes, as: UTF8.self) }
        /// For a reason shown to a person.
        var short: String { String(decoding: bytes.prefix(40), as: UTF8.self) }
        var count: Int { bytes.count }
        func starts(_ with: Word) -> Bool { bytes.starts(with: with.bytes) }
        func ends(_ with: Word) -> Bool { bytes.count >= with.count && bytes[(bytes.count - with.count)...].elementsEqual(with.bytes) }
        func has(_ c: UInt8) -> Bool { bytes.contains(c) }
        func dropping(first: Int = 0, last: Int = 0) -> Word { Word(bytes.dropFirst(first).dropLast(last)) }
        func contains(_ part: [UInt8]) -> Bool {
            guard let first = part.first, bytes.count >= part.count else { return part.isEmpty }
            return (0...(bytes.count - part.count)).contains { bytes[$0] == first && bytes[$0..<($0 + part.count)].elementsEqual(part) }
        }
        func upTo(_ c: UInt8) -> Word { Word(bytes.prefix { $0 != c }) }
    }

    private final class Directive {
        let words: [Word], block: [Directive]?
        init(_ words: [Word], _ block: [Directive]?) { self.words = words; self.block = block }
        var name: Word { words[0] }
        func word(_ i: Int) -> Word? { i < words.count ? words[i] : nil }
        /// Whether `test` holds for this directive or one in it.
        func holds(_ test: (Directive) -> Bool) -> Bool { test(self) || (block ?? []).contains { $0.holds(test) } }
    }

    private static let space = UInt8(ascii: " "), dollar = UInt8(ascii: "$"), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":")
    private static let semicolon = UInt8(ascii: ";"), openBrace = UInt8(ascii: "{"), closeBrace = UInt8(ascii: "}"), newline = UInt8(ascii: "\n")
    private static let quotes = [UInt8(ascii: "\""), UInt8(ascii: "'")]
    private static func isSpace(_ c: UInt8) -> Bool { c == space || c == 9 || c == 13 || c == 10 }

    /// nginx's `ngx_conf_read_token`: a space is one of four characters; a quote or a `#` counts only where a word starts; a
    /// backslash takes the next character with it, inside quotes and outside; `${` opens no block; a `}` inside a word is a
    /// letter; what follows a closing quote must be a space, `;`, `{` or `)`.
    private struct Splitter {
        private let text: [UInt8]
        private var at = 0
        init(_ text: [UInt8]) { self.text = text }
        private var here: UInt8? { at < text.count ? text[at] : nil }

        /// The words up to the next `;`, `{` or `}`, and which it was; nil in its place at the end of the text.
        mutating func next() throws -> (words: [Word], end: UInt8?) {
            var words: [Word] = []
            while true {
                guard let c = here else {
                    if words.isEmpty { return (words, nil) }
                    throw Refused(why: "nginx text that ends in a directive")
                }
                if isSpace(c) { at += 1 }
                else if c == UInt8(ascii: "#") { while let c = here, c != newline { at += 1 } }
                else if c == semicolon || c == openBrace || c == closeBrace {
                    if words.isEmpty != (c == closeBrace) { throw Refused(why: "an nginx directive in a form that isn't read") }
                    at += 1
                    return (words, c)
                }
                else if quotes.contains(c) { words.append(try quoted(c)) }
                else { words.append(try plain()) }
            }
        }

        private mutating func quoted(_ quote: UInt8) throws -> Word {
            at += 1
            let start = at
            while true {
                guard let c = here else { throw Refused(why: "nginx text that ends in a quoted word") }
                if c == quote { break }
                at += c == backslash ? 2 : 1
            }
            let word = Self.unescaped(text[start..<at])
            at += 1
            guard let after = here, isSpace(after) || after == semicolon || after == openBrace || after == UInt8(ascii: ")") else {
                throw Refused(why: "nginx text right behind a quoted word")
            }
            return word
        }

        private mutating func plain() throws -> Word {
            let start = at
            var variable = false
            while true {
                guard let c = here else { throw Refused(why: "nginx text that ends in a word") }
                if c == openBrace, variable { at += 1; continue }
                variable = c == dollar
                if isSpace(c) || c == semicolon || c == openBrace { break }
                at += c == backslash ? 2 : 1
            }
            return Self.unescaped(text[start..<at])
        }

        private static func unescaped(_ word: ArraySlice<UInt8>) -> Word {
            guard word.contains(backslash) else { return Word(word) }
            var out: [UInt8] = []
            out.reserveCapacity(word.count)
            var i = word.startIndex
            while i < word.endIndex {
                var c: UInt8?
                if word[i] == backslash, i + 1 < word.endIndex {
                    switch word[i + 1] {
                    case UInt8(ascii: "\""), UInt8(ascii: "'"), backslash: c = word[i + 1]
                    case UInt8(ascii: "t"): c = 9
                    case UInt8(ascii: "r"): c = 13
                    case UInt8(ascii: "n"): c = 10
                    default: break
                    }
                }
                out.append(c ?? word[i])
                i += c == nil ? 1 : 2
            }
            return Word(out)
        }
    }

    private static let maxDepth = 16

    private static func parsed(_ words: inout Splitter, _ depth: Int) throws -> [Directive] {
        if depth > maxDepth { throw Refused(why: "nginx blocks too deep") }
        var out: [Directive] = []
        while true {
            let (line, end) = try words.next()
            if end == semicolon { out.append(Directive(line, nil)) }
            else if end == openBrace {
                // Its body is Lua, which nginx splits by other rules.
                if line[0].ends("_by_lua_block") { throw Refused(why: "a program inside the nginx configuration") }
                out.append(Directive(line, try parsed(&words, depth + 1)))
            }
            else if (end == nil) == (depth == 0) { return out }
            else { throw Refused(why: "nginx braces that don't pair") }
        }
    }

    // MARK: which server takes the host

    private struct Server {
        let directives: [Directive], names: [Word]
        /// The names as nginx compares them. A pattern keeps its capitals: they say how it is read (`namePattern`).
        let written: [Word]
        init(_ directives: [Directive]) {
            self.directives = directives
            names = directives.filter { $0.name == "server_name" }.flatMap { $0.words.dropFirst() }
            written = names.map { $0.starts("~") ? $0 : lower($0) }
        }
    }

    /// More names than any file of near.ai's asks about by a factor of a hundred, over all ports; past it a file is one made to
    /// keep the phone busy.
    private static let maxNames = 200_000

    private static func served(_ conf: [UInt8], _ host: Word) throws -> Read {
        // Compose writes the value in before nginx splits the text, and a value may have braces and line ends in it: wherever it
        // stands, a comment or a word of a `map` included, it can be a server for the host. Never "not served" either.
        if Word(conf).contains(filledInBytes) { throw Refused(why: "an nginx configuration with a variable of Compose's") }
        var words = Splitter(conf)
        let root = try parsed(&words, 0)
        if root.contains(where: { $0.holds { $0.name == "include" } }) { throw Refused(why: "an nginx include") }
        // The main file has an `http` block; a file of conf.d is what stands inside one.
        let https = root.filter { $0.name == "http" }
        if https.count > 1 || !https.isEmpty && root.contains(where: { $0.name == "server" }) { throw Refused(why: "an nginx file in a form that isn't read") }
        let level = https.isEmpty ? root : https[0].block ?? []
        let servers = try level.filter { $0.name == "server" }.map { d -> Server in
            guard let block = d.block else { throw Refused(why: "an nginx server in a form that isn't read") }
            return Server(block)
        }

        var listeners: [[Int]] = []   // for each port, of IPv4 or IPv6, its servers in the file's order
        var place: [String: Int] = [:]
        for (n, server) in servers.enumerated() {
            for port in try ports(server) {
                let i = place[port] ?? listeners.count
                if i == listeners.count { listeners.append([]); place[port] = i }
                if listeners[i].last != n { listeners[i].append(n) }
            }
        }
        var takes: [Int] = []
        // Ports with the same servers choose alike: never choose again for each, or many ports and many names take minutes.
        var asked = Set<[Int]>(), taken = Set<Int>()
        let different = listeners.filter { asked.insert($0).inserted }
        if different.reduce(0, { $0 + $1.reduce(0) { $0 + servers[$1].names.count } }) > maxNames { throw Refused(why: "an nginx configuration with too many names") }
        var matched: [Word: Bool] = [:]   // a pattern is made and asked once, whatever the number of ports
        for listener in different {
            if let n = try pick(listener.map { ($0, servers[$0]) }, host, &matched), taken.insert(n).inserted { takes.append(n) }
        }
        if takes.isEmpty { return .notServed }

        if !https.isEmpty, let odd = root.first(where: { $0 !== https[0] && !main.contains($0.name) }) { throw notRead(odd) }
        for d in level where d.name != "server" && !defines.contains(d.name) { try checkNeutral(d) }
        let around = Around(level)
        let targets = try takes.map { try target(servers[$0].directives, around, host) }
        if targets.contains(where: { $0.program != targets[0].program }) { throw Refused(why: "ports that lead to different programs for \(host.text)") }
        return .to(targets[0].address.text)
    }

    private static func notRead(_ d: Directive) -> Refused { Refused(why: "an nginx directive that isn't read: \(d.name.short)") }

    /// Where a server listens. An address only this machine reaches (loopback, a socket file) is no way in; any other single
    /// address isn't read.
    private static func ports(_ server: Server) throws -> [String] {
        let listens = server.directives.filter { $0.name == "listen" }
        if listens.isEmpty { return ["80"] }
        return try listens.compactMap { d in
            guard let address = d.word(1), d.words.dropFirst(2).allSatisfy({ listen.contains($0) || isListenOption($0) }) else { throw Refused(why: "an nginx listen that isn't read") }
            if address.starts("unix:") || isOnlyThisMachine(address) { return nil }
            let v6 = address.starts("[::]")
            var port: Word = ""
            if v6 {
                let rest = address.dropping(first: 4)
                if rest.bytes.isEmpty { port = "80" } else if rest.bytes[0] == colon { port = rest.dropping(first: 1) }
            } else if let at = address.bytes.lastIndex(of: colon) {
                if everyAddress.contains(Word(address.bytes[..<at])) { port = address.dropping(first: at + 1) }
            } else { port = everyAddress.contains(address) ? "80" : address }
            guard (1...5).contains(port.count), port.bytes.allSatisfy(isDigit), let number = Int(port.text) else { throw Refused(why: "an nginx listen that isn't read") }
            return (v6 ? "v6 " : "") + "\(number)"
        }
    }
    private static let everyAddress: Set<Word> = ["*", "0.0.0.0"]
    /// `127.0.0.1` in numbers and whole, or `[::1]`, with a port or none: `127.box` is a name, which a hosts file may give any address.
    private static func isOnlyThisMachine(_ address: Word) -> Bool {
        func isNumber(_ b: ArraySlice<UInt8>, digits: Int) -> Bool { (1...digits).contains(b.count) && b.allSatisfy(isDigit) }
        var rest = address.bytes[...]
        if address.starts("[::1]") { rest = rest.dropFirst(5) }
        else {
            let host = rest.prefix { $0 != colon }
            let parts = host.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0].elementsEqual("127".utf8),
                  parts.allSatisfy({ isNumber($0, digits: 3) && Int(String(decoding: $0, as: UTF8.self))! <= 255 }) else { return false }
            rest = rest[host.endIndex...]
        }
        return rest.isEmpty || rest.first == colon && isNumber(rest.dropFirst(), digits: 5)
    }
    private static let listen: Set<Word> = ["ssl", "http2", "default_server", "default", "deferred", "reuseport", "proxy_protocol"]
    private static func isListenOption(_ w: Word) -> Bool {
        (["backlog=", "rcvbuf=", "sndbuf=", "so_keepalive="] as [Word]).contains {
            w.starts($0) && w.count > $0.count && w.bytes[$0.count...].allSatisfy { isLetter($0) || isDigit($0) || $0 == colon }
        }
    }

    /// nginx's choice on one port: an exact name, then the longest `*.x` or `.x`, then the longest `x.*`, then the first regular
    /// expression in the file's order; of two equal names the first. `.x` is both `x` and `*.x`, and nginx drops it whole when
    /// either was taken before it, though `x` then counts as taken (`ngx_hash_add_key`). nil when none matches.
    private static func pick(_ servers: [(n: Int, server: Server)], _ host: Word, _ matched: inout [Word: Bool]) throws -> Int? {
        let written = servers.flatMap { s in s.server.written.map { (name: $0, server: s.n) } }
        if written.contains(where: { $0.name == "$hostname" }) { throw Refused(why: "an nginx server named by its machine") }
        func odd(_ n: Word) -> Bool {
            let stars = n.bytes.count { $0 == UInt8(ascii: "*") }
            return stars > 1 || stars == 1 && !(n.starts("*.") || n.ends(".*") && !n.starts("."))
        }
        if written.contains(where: { !$0.name.starts("~") && odd($0.name) }) { throw Refused(why: "an nginx name in a form that isn't read") }
        var plain = Set<Word>(), wild = Set<Word>()
        let names = written.filter { n, _ in
            if n.starts(".") { return plain.insert(n.dropping(first: 1)).inserted && wild.insert(n.dropping(first: 1)).inserted }
            if n.starts("*.") { return wild.insert(n.dropping(first: 2)).inserted }
            return n.starts("~") || plain.insert(n).inserted
        }
        if let exact = names.first(where: { $0.name == host || $0.name.starts(".") && $0.name.dropping(first: 1) == host }) { return exact.server }
        func longest(_ length: (Word) -> Int?) -> Int? {
            var best: (length: Int, server: Int)?
            for (n, server) in names { if let l = length(n), l > best?.length ?? -1 { best = (l, server) } }
            return best?.server
        }
        if let leading = longest({ n in
            let tail = n.starts("*") ? n.dropping(first: 1) : n
            return tail.starts(".") && host.ends(tail) && host.count > tail.count ? tail.count : nil
        }) { return leading }
        if let trailing = longest({ n in
            n.ends(".*") && host.starts(n.dropping(last: 1)) && host.count > n.count - 1 ? n.count - 1 : nil
        }) { return trailing }
        for s in servers {
            for n in s.server.names where n.starts("~") {
                let takes = try matched[n] ?? matches(namePattern(n.dropping(first: 1)), host.text)
                matched[n] = takes
                if takes { return s.n }
            }
        }
        return nil
    }

    /// The regular expressions read: letters, digits, `\d`, `\.`, `.`, plain classes and groups, which PCRE (nginx) and the
    /// phone's engine read alike. Others are refused: `[[:alpha:]]` and `\K` are other things to each. Few choices, so no name
    /// can keep the phone busy. nginx asks for any case only of a pattern with a capital in it (`ngx_http_core_server_name`):
    /// `[9-a]` holds the capitals, and no small letter.
    private static func namePattern(_ pattern: Word) throws -> NSRegularExpression {
        let refused = Refused(why: "an nginx name pattern that isn't read")
        guard pattern.count <= 200, pattern.bytes.allSatisfy({ $0 < 0x80 && $0 != newline && $0 != 13 }) else { throw refused }
        let text = pattern.text
        let choices = text.replacingOccurrences(of: "(?:", with: "(").utf8.count { "?*+|,".utf8.contains($0) }
        guard choices <= 4, !text.contains(")*"), !text.contains(")+"), !text.contains("){"), matches(readable, text),
              let made = try? NSRegularExpression(pattern: text, options: pattern.bytes.contains { $0 >= 0x41 && $0 <= 0x5A } ? [.caseInsensitive] : []) else { throw refused }
        return made
    }
    private static let readable = try! NSRegularExpression(
        pattern: #"\A\^?(?:[A-Za-z0-9_-]|\\[.d-]|\[\^?(?:[A-Za-z0-9]-[A-Za-z0-9]|[A-Za-z0-9_.])+-?\]|[.?*+|)]|\((?:\?:)?|\{[0-9]{1,3}(?:,[0-9]{0,3})?\})*\$?\z"#)
    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    private static func isLetter(_ c: UInt8) -> Bool { c | 0x20 >= 0x61 && c | 0x20 <= 0x7A }
    private static func isNamed(_ c: UInt8) -> Bool { isLetter(c) || isDigit(c) || c == UInt8(ascii: "_") }

    /// ASCII's letters alone, as nginx lowers them. Swift's `lowercased` also turns the Kelvin sign into a k.
    private static func lower(_ w: Word) -> Word { Word(w.bytes.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }) }

    // MARK: where that server passes the chat

    /// Directives that neither pass a request on nor send it to another location. Only what is listed is passed over.
    private static let neutral: Set<Word> = [
        "access_log", "error_log", "log_format", "log_not_found", "add_header", "default_type", "types", "charset", "etag", "server_tokens",
        "keepalive_timeout", "keepalive_requests", "keepalive_time", "send_timeout", "sendfile", "tcp_nopush", "tcp_nodelay", "http2",
        "client_max_body_size", "client_body_buffer_size", "client_body_timeout", "client_header_timeout", "client_header_buffer_size", "large_client_header_buffers",
        "gzip", "gzip_types", "gzip_proxied", "gzip_vary", "gzip_min_length", "gzip_comp_level",
        "server_names_hash_bucket_size", "server_names_hash_max_size", "map_hash_bucket_size", "map_hash_max_size", "types_hash_max_size", "types_hash_bucket_size",
        "variables_hash_max_size", "variables_hash_bucket_size", "proxy_headers_hash_max_size", "proxy_headers_hash_bucket_size",
        "proxy_http_version", "proxy_set_header", "proxy_hide_header", "proxy_pass_header", "proxy_redirect", "proxy_buffering", "proxy_request_buffering",
        "proxy_buffer_size", "proxy_buffers", "proxy_busy_buffers_size", "proxy_max_temp_file_size", "proxy_cache", "proxy_socket_keepalive",
        "proxy_connect_timeout", "proxy_read_timeout", "proxy_send_timeout", "proxy_next_upstream", "proxy_next_upstream_tries", "proxy_next_upstream_timeout",
        "limit_req", "limit_req_zone", "limit_req_status", "limit_conn", "limit_conn_zone", "limit_conn_status", "limit_rate", "limit_rate_after",
        "allow", "deny", "satisfy", "internal", "resolver_timeout",
        "ssl_certificate", "ssl_certificate_key", "ssl_protocols", "ssl_ciphers", "ssl_prefer_server_ciphers", "ssl_session_cache", "ssl_session_timeout",
        "ssl_session_tickets", "ssl_dhparam", "ssl_ecdh_curve", "ssl_early_data", "ssl_stapling", "ssl_stapling_verify", "ssl_trusted_certificate", "ssl_buffer_size",
    ]
    /// Of the main file, beside `http`.
    private static let main: Set<Word> = ["user", "worker_processes", "worker_rlimit_nofile", "worker_shutdown_timeout", "pid", "error_log", "events", "daemon", "pcre_jit"]
    /// They name something a server may use; `target` looks at what it uses.
    private static let defines: Set<Word> = ["map", "geo", "split_clients", "upstream"]
    private static let dockersNames: Word = "127.0.0.11"

    private static func checkNeutral(_ d: Directive) throws {
        let said = d.words.dropFirst()
        let fine = switch d.name {
        // Another resolver may give any address for a program's name.
        case "resolver": said.allSatisfy { $0 == dockersNames || $0.has(UInt8(ascii: "=")) }
        case "proxy_cache": Array(said) == ["off"]
        // A log sent to a program may carry the request.
        case "access_log", "error_log": !said.contains { $0.starts("syslog:") }
        default: neutral.contains(d.name)
        }
        if !fine || d.block != nil && d.name != "types" { throw notRead(d) }
    }

    /// `return` with an answer of its own. A redirect isn't one: a client may follow it with the chat.
    private static func answers(_ d: Directive) -> Bool {
        guard d.name == "return", d.block == nil, (2...3).contains(d.words.count) else { return false }
        let code = d.words[1].bytes
        return code.count == 3 && code.allSatisfy(isDigit) && code[0] != UInt8(ascii: "3")
    }
    private static func onlyRefuses(_ d: Directive) -> Bool { d.name == "if" && (d.block ?? []).allSatisfy(answers) }
    private static func onlyLimits(_ d: Directive) -> Bool { d.name == "limit_except" && (d.block ?? []).allSatisfy { $0.name == "deny" || $0.name == "allow" } }

    /// A chat may hit a more specific location than `/`: one that does anything but answer makes `/` unproven.
    private static func checkOther(_ location: Directive, _ host: Word) throws {
        guard let inside = location.block else { throw Refused(why: "an nginx location that isn't read") }
        if location.holds({ $0.name.ends("_pass") }) { throw Refused(why: "another location in the server block for \(host.text) proxies") }
        for d in inside {
            if d.name == "location" { try checkOther(d, host) }
            else if !(answers(d) || onlyRefuses(d) || onlyLimits(d) || d.name == "set") { try checkNeutral(d) }
        }
    }

    /// `$name` or `${name}` and nothing else: the name.
    private static func variable(_ w: Word) -> Word? {
        guard w.bytes.first == dollar else { return nil }
        let braced = w.count > 1 && w.bytes[1] == openBrace && w.bytes.last == closeBrace
        let name = braced ? w.dropping(first: 2, last: 1) : w.dropping(first: 1)
        return !name.bytes.isEmpty && name.bytes.allSatisfy(isNamed) ? name : nil
    }

    /// The one name in `http(s)://name[:port][/…]`; nil for any other form.
    private static func program(_ address: Word) -> Word? {
        guard !address.has(dollar), let scheme = (["http://", "https://"] as [Word]).first(where: address.starts) else { return nil }
        let rest = address.bytes[scheme.count...]
        let name = rest.prefix { isNamed($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
        guard let first = name.first, isNamed(first) else { return nil }
        var after = rest[name.endIndex...]
        if after.first == colon {
            let port = after.dropFirst().prefix(while: isDigit)
            guard (1...5).contains(port.count) else { return nil }
            after = after[port.endIndex...]
        }
        // A line's end in the path is no path.
        guard after.isEmpty || after.first == UInt8(ascii: "/") && !String(decoding: after, as: UTF8.self).unicodeScalars.contains(where: lineEnds.contains) else { return nil }
        return Word(name)
    }
    private static let lineEnds: Set<Unicode.Scalar> = ["\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]

    /// What stands around a server and can decide where its `proxy_pass` goes, lowered. Read once for all the servers that take the host.
    private struct Around {
        /// Words of a `map` and the like; one that is a variable is written there.
        var defined = Set<Word>()
        /// Words, anywhere, with a named group in them: it writes a variable too.
        var grouped: [Word] = []
        var upstreams = Set<Word>()
        static let groups = ["(?<", "(?p<", "(?'"].map { Array($0.utf8) }

        init(_ level: [Directive]) {
            for d in level where defines.contains(d.name) {
                defined.formUnion(d.words.map(lower))
                if d.name == "upstream" { upstreams.insert(lower(d.word(1) ?? "").upTo(colon)) }
            }
            for d in level {
                _ = d.holds { d in
                    grouped += d.words.map(lower).filter { w in Self.groups.contains { w.contains($0) } }
                    return false
                }
            }
        }
    }

    private static func target(_ server: [Directive], _ around: Around, _ host: Word) throws -> (address: Word, program: Word) {
        let locations = server.filter { $0.name == "location" }
        let bare = locations.filter { $0.words == ["location", "/"] }
        for l in locations where l.words != ["location", "/"] { try checkOther(l, host) }
        for l in bare { for d in l.block ?? [] where d.name == "location" { try checkOther(d, host) } }
        guard bare.count == 1, let inside = bare[0].block else { throw Refused(why: "no single location / for \(host.text)") }
        for d in server where !["server_name", "listen", "location", "set"].contains(d.name) && !onlyRefuses(d) { try checkNeutral(d) }
        for d in inside where !["proxy_pass", "location", "set"].contains(d.name) && !onlyRefuses(d) && !onlyLimits(d) { try checkNeutral(d) }
        let passes = inside.filter { $0.name == "proxy_pass" }
        guard passes.count == 1, passes[0].words.count == 2 else { throw Refused(why: "no single proxy_pass for \(host.text)") }

        var to = passes[0].words[1]
        if let set = variable(to).map(lower) {
            // `$1` is what the last pattern asked took (an `if`'s, the server's own name), whatever a `set` wrote there.
            if set.bytes.first.map(isDigit) == true { throw Refused(why: "a proxy_pass variable that a pattern writes") }
            // nginx knows a variable's name in any case, takes the last `set`, and lets a map or a named group write it too.
            let written = Word([dollar] + set.bytes)
            let elsewhere = around.defined.contains(written) || around.grouped.contains { w in Around.groups.contains { w.contains($0 + set.bytes) } }
            if elsewhere { throw Refused(why: "a proxy_pass variable that is written elsewhere") }
            let sets = (server + inside).filter { $0.name == "set" && $0.word(1).map(lower) == written }
            guard sets.count == 1, sets[0].words.count == 3 else { throw Refused(why: "a proxy_pass variable without a single value") }
            to = sets[0].words[2]
        }
        guard let program = program(to) else { throw Refused(why: "a proxy_pass address that isn't read") }
        // An upstream block of that name is what nginx takes, whatever its servers are.
        if around.upstreams.contains(lower(program)) { throw Refused(why: "an nginx upstream named like the program") }
        return (to, program)
    }
}
