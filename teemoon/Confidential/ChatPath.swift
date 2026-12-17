//
//  ChatPath.swift
//  teemoon
//
//  Which running services a chat's request passes through on a CVM, per the HOST the app connected to
//  (audit 2026-11-06, conformance/nearai-trust expected.json chat_path): nginx's server_name → its
//  `location /` proxy_pass → the proxy's VLLM_BACKEND_URLS / VLLM_BASE_URL → a pd router's engines, named on its command
//  line (kit exposurescope walkRule). Never per model id: two proxies
//  on one node can declare the same MODEL_NAME. Anything it can't pin down is `.ambiguous`, and the
//  caller then counts every LEAKS page on the CVM.
//

import Foundation

/// Where a record's chat-path trace stands. `.pending` only while this attempt will still walk it; a record it can't be
/// walked from is `.untraceable`, never pending, and a path-scoped finding then applies (pm 2026-12-16).
enum PathTrace: Equatable, Sendable {
    case pending
    case untraceable
    case traced(ChatPath.Result)

    var path: ChatPath.Result? {
        if case .traced(let r) = self { return r }
        return nil
    }
}

enum ChatPath {
    struct Hop: Equatable, Sendable {
        let service: String
        let source: ActionLogReading.Source
        /// The image the service runs: its own `image:`, or a build's last FROM.
        let image: ProvenanceService.ImageRef?
        /// Running services OFF the path that this hop's block names outside a command line the walk followed (an
        /// environment hint), with the image each runs; nil when it can't be read. A drop by image needs these.
        var named: [ProvenanceService.ImageRef?] = []
    }

    enum Result: Equatable, Sendable {
        case path([Hop])
        case ambiguous(String)

        var services: Set<String>? {
            if case .path(let hops) = self { return Set(hops.map(\.service)) }
            return nil
        }
    }

    static func resolve(host: String, running: [ActionLogReading.RunningService],
                        body: (ActionLogReading.Source) -> String?) -> Result {
        var bySource: [String: ActionLogReading.Source] = [:]
        for r in running where !r.service.isEmpty { bySource[r.service] = r.source }
        let host = host.lowercased()

        // (1) Ingress: a running service with published ports whose mounted nginx config serves HOST.
        var matches: [(ingress: String, target: String)] = []
        for source in Set(bySource.values) {
            guard let text = body(source) else { return .ambiguous("a running revision's file is unread") }
            let compose = Compose(text)
            for (name, block) in compose.services where bySource[name] == source && block.hasPorts {
                for config in block.configSources {
                    guard let conf = compose.configs[config] else { continue }
                    // Chat may hit a more specific location than `/`: one that proxies anywhere makes `/` unproven.
                    if Nginx.otherLocationProxies(in: conf, host: host) {
                        return .ambiguous("another location in the server block for \(host) proxies")
                    }
                    if let target = Nginx.proxyTarget(in: conf, host: host) { matches.append((name, target)) }
                }
            }
        }
        guard let first = matches.first else {
            return .ambiguous(unattributedIngress(serving: host, files: Set(bySource.values), bySource: bySource, body: body)
                .map { "\($0) serves \(host) but the log attributes no revision to it" } ?? "no server_name matches \(host)")
        }
        guard matches.allSatisfy({ $0.target == first.target && $0.ingress == first.ingress }) else {
            return .ambiguous("several server blocks match \(host)")
        }
        guard let proxy = serviceName(fromURL: first.target) else { return .ambiguous("unresolvable proxy_pass") }

        // (2) Engines: each hop's backend list (a literal or a ${VAR:-literal} default), followed through routers
        // (3) to an engine; every hop wears its OWN attributing revision and the image it runs.
        guard case let (ingress, _, _)? = hop(first.ingress, bySource: bySource, body: body) else {
            return .ambiguous("\(first.ingress) has no attributed revision")
        }
        var hops = [ingress]
        var seen: Set<String> = [first.ingress, proxy]
        var frontier = [proxy]
        var depth = 1
        while !frontier.isEmpty {
            var next: [String] = []
            for name in frontier {
                guard case let (h, backends, block)? = hop(name, bySource: bySource, body: body) else {
                    return .ambiguous("\(name) has no attributed revision")
                }
                hops.append(h)
                switch backends {
                case .none where name == proxy: return .ambiguous("the proxy has no backend list")
                case .none:
                    // A router: the services its command line names are hops. Match its own file's services too, never
                    // only attributed ones: an engine the log doesn't attribute must make the path ambiguous.
                    let declared = body(h.source).map { Array(Compose($0).services.keys) } ?? []
                    next += commandNamed(block, among: Set(bySource.keys).union(declared)).filter { seen.insert($0).inserted }
                case .unreadable: return .ambiguous("\(name)'s backend list isn't a literal")
                case .urls(let urls):
                    let upstream = urls.compactMap(serviceName(fromURL:))
                    guard !upstream.isEmpty, upstream.count == urls.count else { return .ambiguous("unreadable backend URL") }
                    next += upstream.filter { seen.insert($0).inserted }
                }
            }
            if !next.isEmpty { depth += 1 }
            guard depth <= maxDepth else { return .ambiguous("more than \(maxDepth) hops") }
            frontier = next
        }
        // Services a hop names but the walk didn't follow (outside a router's command line): their images.
        let onPath = Set(hops.map(\.service))
        for i in hops.indices {
            hops[i].named = namedImages(from: hops[i].service, onPath: onPath, bySource: bySource, body: body)
        }
        return .path(hops)
    }

    /// A service with ports in a running revision's file whose nginx config serves `host`, though the log attributes it to
    /// no revision (or another): the walk can't start there, and the reason must say so, not "no server_name matches".
    static func unattributedIngress(serving host: String, files: Set<ActionLogReading.Source>,
                                    bySource: [String: ActionLogReading.Source],
                                    body: (ActionLogReading.Source) -> String?) -> String? {
        for source in files.sorted(by: { $0.fileSHA256 < $1.fileSHA256 }) {
            guard let text = body(source) else { continue }
            let compose = Compose(text)
            for (name, block) in compose.services.sorted(by: { $0.key < $1.key }) where bySource[name] != source && block.hasPorts {
                if block.configSources.contains(where: { compose.configs[$0].flatMap { Nginx.proxyTarget(in: $0, host: host) } != nil }) {
                    return name
                }
            }
        }
        return nil
    }

    /// The images of every off-path service `start` names, and every service those name, until nothing new appears
    /// (audit 2026-12-09: a router naming a router, an engine naming a worker). nil where a block or image can't be read.
    static func namedImages(from start: String, onPath: Set<String>, bySource: [String: ActionLogReading.Source],
                            body: (ActionLogReading.Source) -> String?) -> [ProvenanceService.ImageRef?] {
        var images: [ProvenanceService.ImageRef?] = []
        var visited: Set<String> = [start]
        var work = [start]
        while let name = work.popLast() {
            guard let source = bySource[name], let text = body(source), let block = Compose(text).services[name] else {
                if name != start { images.append(nil) }
                continue
            }
            if name != start { images.append(block.image) }
            for other in bySource.keys.sorted() where !onPath.contains(other) && !visited.contains(other)
                && names(other, in: block.text) {
                visited.insert(other)
                work.append(other)
            }
        }
        return images
    }

    /// `name` as a whole token in a service block (a host in a URL or `host:port`, a word in a command).
    static func names(_ name: String, in text: String) -> Bool { firstMention(of: name, in: text) != nil }

    static func firstMention(of name: String, in text: String) -> String.Index? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return text.range(of: "(?<![A-Za-z0-9_.-])\(escaped)(?![A-Za-z0-9_-])", options: .regularExpression)?.lowerBound
    }

    /// The services among `names` that a block's command line names, in the order it names them.
    static func commandNamed(_ block: Compose.Service, among names: Set<String>) -> [String] {
        let line = block.commandLine
        return names.compactMap { name in firstMention(of: name, in: line).map { (name, $0) } }
            .sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    /// Edges from the ingress to the deepest engine; a longer chain is ambiguous.
    static let maxDepth = 4

    private static func hop(_ name: String, bySource: [String: ActionLogReading.Source],
                            body: (ActionLogReading.Source) -> String?) -> (Hop, Compose.Service.Backends, Compose.Service)? {
        guard let source = bySource[name], let text = body(source), let block = Compose(text).services[name] else { return nil }
        return (Hop(service: name, source: source, image: block.image), block.backends, block)
    }

    /// "http://proxy-qwen38-27b:8000/v1" → "proxy-qwen38-27b".
    static func serviceName(fromURL url: String) -> String? {
        guard let comps = URLComponents(string: url.trimmingCharacters(in: .whitespaces)),
              comps.scheme == "http" || comps.scheme == "https", let host = comps.host, !host.isEmpty else { return nil }
        return host
    }

    // MARK: Compose, as far as the path needs it

    struct Compose {
        struct Service {
            let text: String
            var hasPorts: Bool { text.range(of: "(?m)^\\s+ports:", options: .regularExpression) != nil }
            var configSources: [String] {
                matches(of: "(?m)^\\s*-\\s*source:\\s*([A-Za-z0-9_.-]+)", in: text)
            }
            enum Backends: Equatable { case none, unreadable, urls([String]) }
            /// VLLM_BACKEND_URLS, else VLLM_BASE_URL. `.unreadable` when only an unrecorded override.
            var backends: Backends {
                for key in ["VLLM_BACKEND_URLS", "VLLM_BASE_URL"] {
                    guard let raw = envValue(key) else { continue }
                    guard let value = literal(raw) else { return .unreadable }
                    return .urls(value.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
                }
                return .none
            }
            var backendURLs: [String]? { if case .urls(let u) = backends { u } else { nil } }
            /// `command:` and `entrypoint:`, each with its deeper-indented continuation lines.
            var commandLine: String {
                var out: [String] = []
                var keyIndent: Int?
                for line in text.components(separatedBy: "\n") {
                    let indent = line.prefix { $0 == " " }.count
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if let k = keyIndent, trimmed.isEmpty || indent > k || (indent == k && trimmed.hasPrefix("- ")) {
                        out.append(line); continue
                    }
                    keyIndent = nil
                    if trimmed.hasPrefix("command:") || trimmed.hasPrefix("entrypoint:") { keyIndent = indent; out.append(line) }
                }
                return out.joined(separator: "\n")
            }
            var image: ProvenanceService.ImageRef? {
                if let line = text.components(separatedBy: "\n").first(where: {
                    $0.trimmingCharacters(in: .whitespaces).hasPrefix("image:")
                }), let ref = ProvenanceService.imageRefs(inManifest: line).first { return ref }
                let froms = text.components(separatedBy: "\n").filter {
                    $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("FROM ")
                }
                return froms.last.flatMap { ProvenanceService.imageRefs(inManifest: $0).first }
            }
            /// The MODEL_NAME a proxy declares, when it's a literal.
            var modelName: String? { envValue("MODEL_NAME").flatMap(literal) }
            private func envValue(_ key: String) -> String? {
                let pattern = "(?m)^\\s*(?:-\\s*)?\(key)\\s*[=:]\\s*(.+?)\\s*$"
                return matches(of: pattern, in: text).first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            }
            /// "x" → x; "${VAR:-x}" → x; "${VAR}" → nil (an override the log doesn't record).
            private func literal(_ value: String) -> String? {
                guard value.contains("${") else { return value }
                guard let r = value.range(of: "^\\$\\{[A-Za-z0-9_]+:-(.*)\\}$", options: .regularExpression) else { return nil }
                let inner = String(value[r])
                guard let dash = inner.range(of: ":-") else { return nil }
                let v = String(inner[dash.upperBound...].dropLast())
                return v.contains("${") ? nil : v
            }
        }

        let services: [String: Service]
        let configs: [String: String]

        init(_ input: String) {
            let yaml = PlaintextExposure.dockerComposeYAML(from: input)
            let anchors = PlaintextExposure.anchorBlocks(in: yaml)
            var services: [String: Service] = [:]
            for block in PlaintextExposure.serviceBlocks(in: yaml) {
                let header = block.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
                guard header.hasSuffix(":") else { continue }
                services[String(header.dropLast())] = Service(text: Self.expandFully(block, anchors: anchors))
            }
            self.services = services
            configs = Self.configContents(in: yaml)
        }

        /// Anchors can merge anchors: expand until nothing new appears.
        static func expandFully(_ block: String, anchors: [String: String]) -> String {
            var text = block
            for _ in 0..<8 {
                let next = PlaintextExposure.expand(text, anchors: anchors)
                if next == text { break }
                text = next
            }
            return text
        }

        /// Top-level `configs:` → name → its `content: |` text, compose's `$$` unescaped.
        static func configContents(in yaml: String) -> [String: String] {
            let lines = yaml.components(separatedBy: "\n")
            guard let start = lines.firstIndex(where: { $0.hasPrefix("configs:") }) else { return [:] }
            var out: [String: String] = [:]
            var name: String?
            var body: [String] = []
            var contentIndent: Int?
            func flush() {
                if let name, !body.isEmpty { out[name] = body.joined(separator: "\n").replacingOccurrences(of: "$$", with: "$") }
                body = []; contentIndent = nil
            }
            for line in lines[(start + 1)...] {
                let indent = line.prefix { $0 == " " }.count
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, indent == 0 { break }
                if indent == 2, trimmed.hasSuffix(":"), !trimmed.hasPrefix("#") {
                    flush(); name = String(trimmed.dropLast()); continue
                }
                if contentIndent == nil {
                    if trimmed.hasPrefix("content:") { contentIndent = indent + 2 }
                    continue
                }
                if let ci = contentIndent, trimmed.isEmpty || indent >= ci { body.append(String(line.dropFirst(min(ci, indent)))) }
            }
            flush()
            return out
        }
    }

    // MARK: nginx, as far as the path needs it

    enum Nginx {
        /// The `location /` target of the server block nginx picks for `host`, if any.
        static func proxyTarget(in conf: String, host: String) -> String? {
            guard let server = server(for: host, in: conf) else { return nil }
            for location in blocks(named: "location /", in: server) {
                guard let pass = directive("proxy_pass", in: location) else { continue }
                if pass.hasPrefix("$") {
                    let variable = NSRegularExpression.escapedPattern(for: pass)
                    let set = ChatPath.matches(of: "set\\s+\(variable)\\s+([^;\\s]+)\\s*;", in: location + "\n" + server)
                    return set.first
                }
                return pass
            }
            return nil
        }

        /// A location other than the bare `/` in HOST's server block that passes requests on (any `*_pass`
        /// directive). A `return` or static answer doesn't count (audit 2026-12-09: live recipes have only those).
        static func otherLocationProxies(in conf: String, host: String) -> Bool {
            guard let server = server(for: host, in: conf) else { return false }
            for (argument, body) in locations(in: server) where argument != "/" {
                if body.range(of: "(?m)(^|[;{\\s])[a-z]+_pass\\s", options: .regularExpression) != nil { return true }
            }
            return false
        }

        /// The server block nginx picks for `host`: an exact name, then the longest leading wildcard, then the longest
        /// trailing wildcard, then the first regex in file order. nil when none matches: never assume a default_server.
        static func server(for host: String, in conf: String) -> String? {
            let host = host.lowercased()
            var best: (rank: Int, length: Int, server: String)?
            for server in blocks(named: "server", in: decommented(conf)) {
                for name in serverNames(server) {
                    guard let rank = rank(name, host) else { continue }
                    guard let b = best else { best = (rank, name.count, server); continue }
                    let longer = (rank == 1 || rank == 2) && rank == b.rank && name.count > b.length
                    if rank < b.rank || longer { best = (rank, name.count, server) }
                }
            }
            return best?.server
        }

        /// 0 exact, 1 leading wildcard (`*.x`, `.x`), 2 trailing wildcard (`x.*`), 3 regex; nil when `name` doesn't match.
        static func rank(_ name: String, _ host: String) -> Int? {
            let host = host.lowercased()
            if name.hasPrefix("~") {
                let pattern = String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
                guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
                return re.firstMatch(in: host, range: NSRange(location: 0, length: (host as NSString).length)) != nil ? 3 : nil
            }
            let name = name.lowercased()
            if name.hasPrefix("*.") { return host.hasSuffix(String(name.dropFirst())) ? 1 : nil }
            if name.hasPrefix(".") { return host == String(name.dropFirst()) || host.hasSuffix(name) ? 1 : nil }
            if name.hasSuffix(".*") {
                let prefix = String(name.dropLast())
                return host.hasPrefix(prefix) && host.count > prefix.count ? 2 : nil
            }
            return name == host ? 0 : nil
        }

        static func matches(_ name: String, _ host: String) -> Bool { rank(name, host) != nil }

        /// Every `location <argument> {…}` in a block: its argument, whitespace-collapsed, and its body.
        static func locations(in text: String) -> [(argument: String, body: String)] {
            guard let re = try? NSRegularExpression(pattern: "(?m)(^|[;{\\s])location\\s+([^{;]+?)\\s*\\{") else { return [] }
            let ns = text as NSString
            var out: [(String, String)] = []
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let open = m.range.location + m.range.length - 1
                guard let close = closingBrace(in: ns, open: open) else { continue }
                let argument = ns.substring(with: m.range(at: 2)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                out.append((argument, ns.substring(with: NSRange(location: open + 1, length: close - open - 1))))
            }
            return out
        }

        /// The `{…}` bodies of every `name {` at any depth, braces balanced. "location /" matches only the
        /// bare prefix location, never `location ^~ /x` or `location = /x`.
        static func blocks(named name: String, in text: String) -> [String] {
            let pattern = "(?m)(^|[;{\\s])" + NSRegularExpression.escapedPattern(for: name).replacingOccurrences(of: " ", with: "\\s+") + "\\s*\\{"
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = text as NSString
            var out: [String] = []
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let open = m.range.location + m.range.length - 1
                guard let close = closingBrace(in: ns, open: open) else { continue }
                out.append(ns.substring(with: NSRange(location: open + 1, length: close - open - 1)))
            }
            return out
        }

        /// The `}` closing the `{` at `open`. Braces inside quotes or comments are text, as nginx reads them.
        static func closingBrace(in ns: NSString, open: Int) -> Int? {
            var depth = 0
            var lexer = Lexer()
            for i in open..<ns.length {
                let c = ns.character(at: i)
                guard lexer.isSyntax(c) else { continue }
                if c == 123 { depth += 1 } else if c == 125 { depth -= 1; if depth == 0 { return i } }
            }
            return nil
        }

        /// nginx's lexer, as far as braces and comments need it: a quote or `#` counts only at the start of a token.
        struct Lexer {
            private var quote: unichar?
            private var escaped = false
            private var comment = false
            private var tokenStart = true
            var inComment: Bool { comment }

            /// Feeds one UTF-16 unit; true when it is syntax (not inside a quote or a comment, and not a quote mark).
            mutating func isSyntax(_ c: unichar) -> Bool {
                if comment { if c == 10 { comment = false; tokenStart = true }; return false }
                if let q = quote {
                    if escaped { escaped = false } else if c == 92 { escaped = true } else if c == q { quote = nil; tokenStart = false }
                    return false
                }
                let starts = tokenStart
                tokenStart = c == 32 || c == 9 || c == 10 || c == 13 || c == 59 || c == 123 || c == 125
                if starts && c == 35 { comment = true; return false }
                if starts && (c == 34 || c == 39) { quote = c; return false }
                return true
            }
        }

        /// `text` with nginx comments removed; quoted `#` stays.
        static func decommented(_ text: String) -> String {
            var lexer = Lexer()
            var out: [unichar] = []
            let ns = text as NSString
            for i in 0..<ns.length {
                let c = ns.character(at: i)
                _ = lexer.isSyntax(c)
                if !lexer.inComment { out.append(c) }
            }
            return String(utf16CodeUnits: out, count: out.count)
        }

        static func serverNames(_ server: String) -> [String] {
            guard let value = directive("server_name", in: server, topLevelOnly: true) else { return [] }
            return tokens(value)
        }

        /// Whitespace-separated words, a quoted one unquoted (`"~^a{12}$"` → `~^a{12}$`).
        static func tokens(_ value: String) -> [String] {
            var out: [String] = []
            var word = ""
            var quote: Character?
            var escaped = false
            for c in value {
                if let q = quote {
                    if escaped {
                        if c == q || c == "\\" { word.removeLast() }   // nginx unescapes \" \' \\ and keeps \d, \.
                        word.append(c); escaped = false
                    } else if c == "\\" { word.append(c); escaped = true }
                    else if c == q { quote = nil } else { word.append(c) }
                } else if c.isWhitespace {
                    if !word.isEmpty { out.append(word); word = "" }
                } else if (c == "\"" || c == "'") && word.isEmpty {
                    quote = c
                } else {
                    word.append(c)
                }
            }
            if !word.isEmpty { out.append(word) }
            return out
        }

        /// A directive's value up to its `;`, comments dropped, across lines; quotes kept.
        static func directive(_ name: String, in block: String, topLevelOnly: Bool = false) -> String? {
            var text = decommented(block)
            if topLevelOnly { text = stripNestedBlocks(text) }
            let found = ChatPath.matches(of: "(?:^|[;{\\s])\(name)\\s+([^;]+);", in: text)
            return found.first?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }

        private static func stripNestedBlocks(_ text: String) -> String {
            var out: [unichar] = []
            var depth = 0
            var lexer = Lexer()
            let ns = text as NSString
            for i in 0..<ns.length {
                let c = ns.character(at: i)
                let syntax = lexer.isSyntax(c)
                if syntax && c == 123 { depth += 1; continue }
                if syntax && c == 125 { depth -= 1; continue }
                if depth == 0 { out.append(c) }
            }
            return String(utf16CodeUnits: out, count: out.count)
        }
    }

    static func matches(of pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }
}
