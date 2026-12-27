//
//  ChatPath.swift
//  teemoon
//
//  Which running services a chat's request passes through on a CVM, per the HOST the app connected to
//  (audit 2026-11-06, conformance/nearai-trust expected.json chat_path): nginx's server_name → its
//  `location /` proxy_pass (`NginxText`) → the proxy's VLLM_BACKEND_URLS / VLLM_BASE_URL → a pd router's engines, named on its command
//  line (kit exposurescope walkRule). Never per model id: two proxies
//  on one node can declare the same MODEL_NAME. Anything it can't pin down is `.ambiguous`, and the
//  caller then counts every LEAKS page on the CVM.
//

import Foundation

/// Where a record's chat-path trace stands. `.pending` only while this attempt will still walk it; a record it can't be
/// walked from is `.untraceable`, never pending, and a path-scoped finding then applies (2026-12-16).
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
            guard let file = body(source).flatMap(ComposeText.file) else { return .ambiguous("a running revision's file is unread") }
            for service in file.services where bySource[service.name] == source && service.isReached {
                switch ingress(file, service, host: host) {
                case .notServed: break
                case .to(let target): matches.append((service.name, target))
                case .unread(let why): return .ambiguous(why)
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
        guard let proxy = called(first.target, bySource) else { return .ambiguous("unresolvable proxy_pass") }

        // (2) Engines: each hop's backend list (a literal or a ${VAR:-literal} default), followed through routers
        // (3) to an engine; every hop wears its OWN attributing revision and the image it runs.
        guard case let (ingress, _, _)? = hop(first.ingress, bySource: bySource, body: body) else {
            return .ambiguous("\(first.ingress) has no attributed revision")
        }
        var hops = [ingress]
        let names = Names(bySource: bySource, body: body)
        if let why = names.trouble(from: first.ingress, [proxy]) { return .ambiguous(why) }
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
                // What it is told there could be another program, or another file with one.
                if !block.start.isRead { return .ambiguous("\(name)'s command has a value that isn't known") }
                switch backends {
                case .none where name == proxy: return .ambiguous("the proxy has no backend list")
                case .none:
                    // A router: the services its command line names are hops. Match its own file's services too, never
                    // only attributed ones: an engine the log doesn't attribute must make the path ambiguous.
                    let declared = body(h.source).flatMap(ComposeText.file)?.services.map(\.name) ?? []
                    let named = commandNamed(block, among: Set(bySource.keys).union(declared))
                    if let why = names.trouble(from: name, named) { return .ambiguous(why) }
                    next += named.filter { seen.insert($0).inserted }
                case .unreadable: return .ambiguous("\(name)'s backend list isn't a literal")
                case .urls(let urls):
                    let upstream = called(urls, bySource)
                    guard !upstream.isEmpty, upstream.count == urls.count else { return .ambiguous("unreadable backend URL") }
                    if let why = names.trouble(from: name, upstream) { return .ambiguous(why) }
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

    /// The files the official nginx image reads: its main file, and what that one includes.
    private static let nginxFile = whole("/etc/nginx/(?:nginx|conf\\.d/[A-Za-z0-9_-]+)\\.conf")

    /// Where `service`'s nginx passes a chat for `host`. Its configuration is the one config mounted where nginx reads it: a
    /// second one beside it, or one the service doesn't show in full, could be the one that decides, so then the path isn't read.
    private static func ingress(_ file: ComposeFile, _ service: ComposeFile.Service, host: String) -> NginxText.Read {
        var read: [Said] = [], others: [String] = []
        for mount in service.configs {
            guard let target = mount.target.text, let source = mount.source?.text else { return .unread("a service's configs in a form that isn't read") }
            let content = file.configs.first { $0.name.isExactly(source) }?.content
            if matches(nginxFile, target) {
                guard let content else { return .unread("an nginx configuration whose text isn't in the file") }
                read.append(content)
            } else if target.contains("nginx") || content?.raw.contains("server_name") == true { return .unread("an nginx configuration in a place that isn't read") }
            else { others.append(target) }
        }
        guard let conf = read.first else { return service.mayBeNginx ? .unread("an nginx whose configuration isn't in the file") : .notServed }
        if read.count > 1 { return .unread("several nginx configurations in one service") }
        if let why = otherFiles(service, others) { return .unread(why) }
        return NginxText.read(filledIn(conf.raw), host: host)
    }

    /// Compose's `$$` is a `$`; any other `$` it replaces with a variable's value, which stays marked (`NginxText.filledIn`).
    static func filledIn(_ raw: String) -> String {
        var out = String.UnicodeScalarView(), escaped = false
        let all = Array(raw.unicodeScalars)
        for (i, c) in all.enumerated() {
            if escaped { escaped = false } else if c == "$" {
                if i + 1 < all.count, all[i + 1] == "$" { escaped = true; continue }
                out.append(NginxText.filledIn)
            }
            out.append(c)
        }
        return String(out)
    }

    /// Whether anything in `service` can make nginx read another file than its one config: nil when nothing can. Its keys are the
    /// ones known to leave that alone; its command is one near.ai's recorded files have, whole; every place something is mounted
    /// is written out and away from nginx.
    private static func otherFiles(_ service: ComposeFile.Service, _ configs: [String]) -> String? {
        let changes = "a service that changes its nginx files", started = "an nginx started in a way that isn't read"
        func words(_ said: [Said]) -> [String] { said.map { $0.text ?? "?" } }
        guard service.keys.list.allSatisfy({ plainKeys.contains($0.name) || readKeys.contains($0.name) }) else { return changes }
        if let command = service.command, !commands.contains(words(command)) { return started }
        // near.ai's relay has the same words as its entrypoint; any other is refused.
        if let entrypoint = service.entrypoint, words(entrypoint) != nginxAlone { return started }
        // A volume without a source is one the image fills or Docker makes empty.
        guard service.volumes.allSatisfy({ $0.source != nil }) else { return changes }
        let places = configs + words(service.volumes.map(\.target)) + words(service.tmpfs).map { String($0.prefix { $0 != ":" }) }
        let named = service.secrets.map { $0.target.text.map { $0.hasPrefix("/run/secrets/") ? String($0.dropFirst("/run/secrets/".count)) : "?" } ?? "?" }
        guard places.allSatisfy(isAwayFromNginx), named.allSatisfy({ matches(plainName, $0) }), service.environment.allSatisfy({ name, _ in
            matches(variableName, name) && !["PATH", "ENV"].contains(name) && !name.hasPrefix("NGINX") && !name.hasPrefix("LD_")
        }) else { return changes }
        return nil
    }

    private static let plainName = whole("[A-Za-z0-9_-]+")
    private static let variableName = whole("[A-Z][A-Z0-9_]*")
    private static let place = whole("(?:/[A-Za-z0-9_][A-Za-z0-9_.-]*)+/?")
    private static let nginxsOwn: Set<String> = ["etc", "usr", "bin", "sbin", "lib", "lib32", "lib64", "libx32", "proc", "sys", "dev"]
    private static func isAwayFromNginx(_ target: String) -> Bool {
        guard matches(place, target) else { return false }
        if ["/etc/letsencrypt/", "/etc/ssl/"].contains(where: "\(target)/".hasPrefix) { return true }
        let top = String(target.dropFirst().prefix { $0 != "/" })
        return !nginxsOwn.contains(top) && !top.hasPrefix("docker-entrypoint")
    }

    /// Keys of an nginx service that change neither what it runs nor what it reads. One that isn't here or in `readKeys` is
    /// refused, so a new one is not missed.
    private static let plainKeys: Set<String> = [
        "image", "ports", "expose", "container_name", "restart", "labels", "logging", "depends_on", "profiles", "runtime", "platform", "pull_policy", "init",
        "cap_add", "cap_drop", "security_opt", "read_only", "ulimits", "cpus", "cpuset", "mem_limit", "memswap_limit", "pids_limit", "shm_size", "deploy",
        "stop_grace_period", "stop_signal", "configs",
    ]
    private static let readKeys: Set<String> = ["command", "entrypoint", "volumes", "tmpfs", "secrets", "networks", "environment"]
    private static let nginxAlone = ["nginx", "-g", "daemon off;"]
    /// The commands of near.ai's recorded files, word for word: nginx on its own files, alone or told to read them again when the
    /// certificate changes.
    private static let commands: Set<[String]> = {
        let reloads = #"while :; do sleep 6h; nginx -s reload; done & nginx -g "daemon off;""#
        let watches = "while :; do sleep 60; cur=", changed = #"if [ -n "$cur" ] && [ "$cur" != "$last" ]; then last=$cur; echo ""#
        let cert = "/etc/letsencrypt/live/completions.near.ai/fullchain.pem"
        let one = #"$(stat -L -c %Y "$cert" 2>/dev/null); "#, all = "$(stat -L -c %Y $certs 2>/dev/null); "
        let end = #"changed, reloading nginx"; nginx -s reload; fi; done & "#
        return Set([
            reloads,
            "cert=\(cert); last=\(one)\(watches)\(one)\(changed)$cert \(end)\(reloads)",
            "certs=\"\(cert)\"; last=\(all)\(watches)\(all)\(changed)certs \(end)\(reloads)",
        ].map { ["/bin/sh", "-c", $0] } + [nginxAlone])
    }()

    /// Whether a program's name leads to that program from another service. Docker answers a name with the service of that name,
    /// and with any container that has it as its own name or as an alias; a service may also be told another address for it, or
    /// not ask Docker at all.
    private struct Names {
        private let bySource: [String: ActionLogReading.Source]
        private let files: [ActionLogReading.Source: ComposeFile]
        init(bySource: [String: ActionLogReading.Source], body: (ActionLogReading.Source) -> String?) {
            self.bySource = bySource
            files = Dictionary(uniqueKeysWithValues: Set(bySource.values).compactMap { source in body(source).flatMap(ComposeText.file).map { (source, $0) } })
        }
        private func service(_ name: String) -> ComposeFile.Service? { bySource[name].flatMap { files[$0]?.service(name) } }

        /// Why one of `names` may be another program to the service `from`; nil when none is.
        func trouble(from: String, _ names: [String]) -> String? {
            guard let asker = service(from), !names.isEmpty else { return nil }   // the walk says so itself when the service isn't there
            let why = "\(from) may know another program by a name on this path"
            if !asker.links.isEmpty || asker.otherNetwork != nil { return why }
            for name in names {
                let asked = name.lowercased(), mode = service(name)?.otherNetwork
                func isAsked(_ said: Said) -> Bool { said.text.map { $0.lowercased() == asked } ?? true }
                // near.ai's engines on the machine's own network are reached this way, and Docker has no name for them.
                if asker.hosts.contains(where: { $0.name.lowercased() == asked && !($0.address.text == "host-gateway" && mode == "host") }) { return why }
                for other in files.values.flatMap(\.services) where !other.name.isExactly(name) {
                    if other.name.lowercased() == asked || other.containerName.map(isAsked) == true || other.hostname.map(isAsked) == true { return why }
                    // A service inside another's network has no name of its own: the alias on that one is how it is reached.
                    if mode == "service:\(other.name)" { continue }
                    if other.networks.flatMap(\.aliases).contains(where: isAsked) { return why }
                }
            }
            return nil
        }
    }

    /// A service with ports in a running revision's file whose nginx config serves `host`, though the log attributes it to
    /// no revision (or another): the walk can't start there, and the reason must say so, not "no server_name matches".
    static func unattributedIngress(serving host: String, files: Set<ActionLogReading.Source>,
                                    bySource: [String: ActionLogReading.Source],
                                    body: (ActionLogReading.Source) -> String?) -> String? {
        for source in files.sorted(by: { $0.fileSHA256 < $1.fileSHA256 }) {
            guard let file = body(source).flatMap(ComposeText.file) else { continue }
            for service in file.services.sorted(by: { $0.name < $1.name }) where bySource[service.name] != source && service.isReached {
                if case .to = ingress(file, service, host: host) { return service.name }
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
            guard let service = bySource[name].flatMap(body).flatMap(ComposeText.file)?.service(name) else {
                if name != start { images.append(nil) }
                continue
            }
            if name != start { images.append(service.runs) }
            let text = service.texts.joined(separator: "\n")
            for other in bySource.keys.sorted() where !onPath.contains(other) && !visited.contains(other) && names(other, in: text) {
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
    static func commandNamed(_ service: ComposeFile.Service, among names: Set<String>) -> [String] {
        let line = service.commandLine
        return names.compactMap { name in firstMention(of: name, in: line).map { (name, $0) } }
            .sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    /// Edges from the ingress to the deepest engine; a longer chain is ambiguous.
    static let maxDepth = 4

    private static func hop(_ name: String, bySource: [String: ActionLogReading.Source],
                            body: (ActionLogReading.Source) -> String?) -> (Hop, ComposeFile.Service.Backends, ComposeFile.Service)? {
        guard let source = bySource[name], let service = body(source).flatMap(ComposeText.file)?.service(name) else { return nil }
        return (Hop(service: name, source: source, image: service.runs), service.backends, service)
    }

    /// "http://proxy-qwen38-27b:8000/v1" → "proxy-qwen38-27b": the host a client connects to, as the platform's URL parser finds it, told not
    /// to repair anything. In `engine:pw@other` that is `other`, where a person reads `engine`. nil without a host, for another scheme,
    /// for an address the parser doesn't take, and for a host with a `%`: clients don't agree what it names. In lower case and without the dot a
    /// full name may end in, as a client asks for it and Docker answers. nil for a number or an IPv6 address too: whose it is the file doesn't say.
    static func serviceName(fromURL url: String) -> String? {
        guard let host = host(ofURL: url), !host.contains(":"), let last = host.split(separator: ".", omittingEmptySubsequences: false).last,
              !last.utf8.allSatisfy({ (0x30...0x39).contains($0) }), !last.hasPrefix("0x") else { return nil }
        return host
    }

    /// The host of `url` as `serviceName` reads it, a number or an IPv6 address (without its brackets) among them.
    static func host(ofURL url: String) -> String? {
        guard let parts = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines), encodingInvalidCharacters: false),
              ["http", "https"].contains(parts.scheme?.lowercased()), var host = parts.percentEncodedHost?.lowercased(), !host.contains("%") else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        // Brackets are an IPv6 address's; the parser takes a name in them too, which no client does.
        if url.contains("[") || host.contains(":") { return host.contains(":") && host.utf8.allSatisfy("0123456789abcdef:.".utf8.contains) ? host : nil }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty || host.hasSuffix(".") ? nil : host
    }

    /// Whether `host` is the machine or container that asks.
    static func isLoopback(_ host: String) -> Bool {
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        return ["localhost", "::1", "::", "0.0.0.0"].contains(bare) || matches(loopback, bare)
    }
    private static let loopback = whole("127(?:\\.[0-9]{1,3}){3}")

    /// The service `url` names, as its file writes it: Docker answers in any case.
    private static func called(_ url: String, _ bySource: [String: ActionLogReading.Source]) -> String? {
        serviceName(fromURL: url).map { host in bySource[host] != nil ? host : bySource.keys.sorted().first { $0.lowercased() == host } ?? host }
    }
    private static func called(_ urls: [String], _ bySource: [String: ActionLogReading.Source]) -> [String] { urls.compactMap { called($0, bySource) } }

    /// The white space nginx and YAML know, for a character class: ASCII's. A pattern's `\s` is every script's space on a phone.
    private static let blanks = " \\t\\r\\n"

    /// A pattern for a whole text.
    private static func whole(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "\\A(?:\(pattern))\\z") }
    private static func matches(_ re: NSRegularExpression, _ text: String) -> Bool { re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil }
}

// MARK: - What the path asks of a service

extension ComposeFile.Service {
    /// `network_mode:`, as far as it is another network's; what can't be read counts as one.
    var otherNetwork: String? { networkMode.map { $0.text ?? "?" }.flatMap { $0 == "bridge" || $0 == "none" ? nil : $0 } }
    /// Published ports, or another network than its own: the machine's, on which every port is open, or another container's.
    var isReached: Bool { hasPorts || otherNetwork != nil }
    var mayBeNginx: Bool { shortImage == "nginx" || texts.contains { $0.contains("/etc/nginx") } }

    /// The image it runs by its digest: its own, or what its build ends on. A digest beside a build is of nothing that runs.
    var runs: ProvenanceService.ImageRef? {
        let own = image?.text.flatMap(ImageName.init)
        if isBuilt, own?.digest != nil { return nil }
        return (own?.digest == nil ? base : own).map { ProvenanceService.ImageRef(image: $0.name, digest: $0.digest!) }
    }

    enum Backends: Equatable { case none, unreadable, urls([String]) }
    /// VLLM_BACKEND_URLS, else VLLM_BASE_URL. `.unreadable` when a file outside or an unrecorded override may say it.
    var backends: Backends {
        if hasEnvFile { return .unreadable }
        guard let said = variable("VLLM_BACKEND_URLS") ?? variable("VLLM_BASE_URL") else { return .none }
        guard let text = said?.text else { return .unreadable }
        return .urls(text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) })
    }
    var backendURLs: [String]? { if case .urls(let u) = backends { u } else { nil } }
    /// The MODEL_NAME a proxy declares, when it's a literal.
    var modelName: String? { (variable("MODEL_NAME") ?? nil)?.text }
}
