//
//  ComposeFile.swift
//  teemoon
//
//  What teemoon asks of a Compose file, from its one tree. A form that isn't read refuses the file, with the words
//  Android has (`tools/compose-trial/RULES.md`): a missing value would say "there is none".
//

import Foundation

/// A text as Docker Compose hands it on. `text` is nil when it depends on a variable the file doesn't fill in,
/// or on how Docker writes a number.
struct Said: Sendable {
    let raw: String
    let text: String?

    init(raw: String, text: String?) { self.raw = raw; self.text = text }

    /// Compose's interpolation: `$$`, and `${NAME:-text}` with a text that has no variable, brace or backslash in it. With any
    /// other variable the whole value is unknown.
    init(_ raw: String) {
        let b = Array(raw.utf8), dollar = UInt8(ascii: "$")
        var out: [UInt8]? = [], i = 0
        while i < b.count, out != nil {
            if b[i] != dollar { out?.append(b[i]); i += 1; continue }
            if i + 1 < b.count, b[i + 1] == dollar { out?.append(dollar); i += 2; continue }
            if let (value, end) = Self.defaulted(b, i) { out? += value; i = end } else { out = nil }
        }
        self.raw = raw
        text = out.map { String(decoding: $0, as: UTF8.self) }
    }

    private static func defaulted(_ b: [UInt8], _ start: Int) -> (value: ArraySlice<UInt8>, end: Int)? {
        func isLetter(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c | 0x20) || c == UInt8(ascii: "_") }
        guard start + 2 < b.count, b[start + 1] == UInt8(ascii: "{"), isLetter(b[start + 2]) else { return nil }
        let name = b[(start + 2)...].prefix { isLetter($0) || (0x30...0x39).contains($0) }
        guard b[name.endIndex...].starts(with: ":-".utf8) else { return nil }
        let value = b[(name.endIndex + 2)...].prefix { !"\\\n{}$".utf8.contains($0) }
        return value.endIndex < b.count && b[value.endIndex] == UInt8(ascii: "}") ? (value, value.endIndex + 1) : nil
    }
}

extension String {
    /// Byte for byte: Swift calls two texts equal that differ in how an accent is written.
    func isExactly(_ other: String) -> Bool { utf8.elementsEqual(other.utf8) }
    /// Cut at the first of `characters`; nil without one. Never by `Character`: a mark can join the one looked for.
    func cut(at characters: String) -> (before: String, after: String)? {
        guard let at = utf8.firstIndex(where: characters.utf8.contains) else { return nil }
        return (String(decoding: utf8[..<at], as: UTF8.self), String(decoding: utf8[utf8.index(after: at)...], as: UTF8.self))
    }
}

struct ComposeFile: Sendable {
    struct Mount: Sendable {
        let source: Said?, target: Said
        /// The source is a place of the machine, not a volume's name.
        var isBind = false
    }

    /// Names and values in the order of the file; a nil value is one Compose takes from where it runs.
    typealias Variables = [(name: String, value: Said?)]

    struct Service: Sendable {
        let name: String
        let keys: ComposeKeys
        let image: Said?, pullPolicy: Said?, containerName: Said?, hostname: Said?, networkMode: Said?, pid: Said?, ipc: Said?, runtime: Said?
        let isBuilt: Bool, dockerfile: Said?
        /// Nil when the service doesn't say one.
        let command: [Said]?, entrypoint: [Said]?
        let environment: Variables, labels: Variables
        let hasPorts: Bool, hasEnvFile: Bool, isPrivileged: Bool, hasDevices: Bool
        /// The machine's devices it is given by name.
        let devices: [Said]
        let volumes: [Mount], configs: [Mount], secrets: [Mount]
        let tmpfs: [Said], links: [Said], capabilities: [Said]
        let hosts: [(name: String, address: Said)]
        let networks: [(name: String, aliases: [Said])]
    }

    let services: [Service]
    /// The text of each config that is written in the file.
    let configs: [(name: String, content: Said)]
    /// The networks without a way out.
    let internalNetworks: [String]
    /// The named volumes, configs and secrets that are a place of the machine, and which; an unknown text for a volume whose place the file doesn't say.
    private let volumePlaces: [(name: String, at: Said)], configPlaces: [(name: String, at: Said)], secretPlaces: [(name: String, at: Said)]
    private let text: String
    private let spans: [ComposeOutline.Span]

    private static let topKeys: Set<String> = ["version", "name", "services", "networks", "volumes", "configs", "secrets"]
    /// They bring another file's keys, start another program, change a service after it was read, or let it at the machine in a way
    /// no near.ai file has used (`cgroup`, `userns_mode`, `device_cgroup_rules`).
    private static let refusedKeys: Set<String> = [
        "extends", "volumes_from", "develop", "pre_start", "post_start", "pre_stop", "provider", "use_api_socket", "models", "gpus", "credential_spec",
        "cgroup", "userns_mode", "device_cgroup_rules",
    ]

    init(_ content: String) throws {
        let outline = try ComposeTree.read(content), top = outline.keys
        text = content
        spans = outline.services
        for (name, _) in top.list where !Self.topKeys.contains(name) && !name.hasPrefix("x-") { throw ComposeUnread("a key of the file that isn't read: \(name)") }
        guard let all = top["services"] else { throw ComposeUnread("no services") }
        guard case .keys(let named) = all else { throw ComposeUnread("services is not a mapping") }
        services = try named.list.map { try Service($0.name, $0.value) }
        func each(_ key: String, _ what: String) throws -> [(name: String, keys: ComposeKeys)] {
            guard let value = top[key], !value.isNull else { return [] }
            return try Self.keys(value, key).list.filter { !$0.value.isNull }.map { ($0.name, try Self.keys($0.value, what)) }
        }
        configs = try each("configs", "a config").compactMap { name, keys in try keys["content"].map { (name, try Self.said($0, "a config's content")) } }
        internalNetworks = try each("networks", "a network").filter { try Self.isTrue($0.keys["internal"], "a network's internal") }.map(\.name)
        func files(_ key: String, _ what: String) throws -> [(name: String, at: Said)] {
            try each(key, what).compactMap { name, keys in try keys["file"].flatMap { $0.isNull ? nil : $0 }.map { (name, try Self.said($0, "\(what)'s file")) } }
        }
        configPlaces = try files("configs", "a config")
        secretPlaces = try files("secrets", "a secret")
        volumePlaces = try each("volumes", "a volume").compactMap { name, keys in try Self.machinePlace(ofVolume: keys).map { (name, $0) } }
    }

    func service(_ name: String) -> Service? { services.first { $0.name.isExactly(name) } }

    /// Every place of the machine `service` is given: its binds, and what its volumes, configs and secrets are made of.
    func machinePlaces(_ service: Service) -> [Said] {
        func named(_ mount: Mount, _ places: [(name: String, at: Said)]) -> Said? {
            guard let source = mount.source else { return nil }
            guard let name = source.text else { return source }
            return places.first { $0.name.isExactly(name) }?.at
        }
        return service.volumes.compactMap { $0.isBind ? $0.source ?? Self.unknown : named($0, volumePlaces) }
            + service.configs.compactMap { named($0, configPlaces) } + service.secrets.compactMap { named($0, secretPlaces) }
    }

    /// The service whose network the one at `index` is on: itself, or the one it joins (`network_mode: service:…`). nil on the machine's network, on
    /// one of a container outside the file, and when it isn't known.
    func network(of index: Int) -> Int? {
        var at = index
        for _ in 0...services.count {
            guard let said = services[at].networkMode else { return at }
            guard let mode = said.text, mode != "host" else { return nil }
            guard mode.hasPrefix("service:") || mode.hasPrefix("container:") else { return at }
            let other = mode.cut(at: ":")!.after
            guard let next = services.firstIndex(where: { (mode.hasPrefix("service:") ? $0.name : $0.containerName?.text)?.isExactly(other) == true }) else { return nil }
            at = next
        }
        return nil
    }

    /// The text without the lines of the services `leaves` takes; nil when they don't stand on lines of their own. A service that a
    /// kept one names by an alias stays with it: without the anchor, what is left would be no file.
    func text(without leaves: (Service) -> Bool) -> String? {
        guard spans.count == services.count else { return nil }
        var kept = Set(services.indices.filter { !leaves(services[$0]) }), next = Array(kept)
        while let i = next.popLast() {
            for j in services.indices where !kept.contains(j) && spans[i].named.contains(where: { $0 >= spans[j].first && $0 < spans[j].end ?? .max }) {
                kept.insert(j)
                next.append(j)
            }
        }
        var lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        for i in services.indices.reversed() where !kept.contains(i) { lines.removeSubrange((spans[i].first - 1)..<((spans[i].end ?? lines.count + 1) - 1)) }
        return String(decoding: Array(lines.joined(separator: [UInt8(ascii: "\n")])), as: UTF8.self)
    }

    private static let unknown = Said(raw: "", text: nil)

    /// The place a named volume is, when it is no volume of Docker's own: nil for one that Docker keeps, and for a `tmpfs` one, which is memory.
    private static func machinePlace(ofVolume volume: ComposeKeys) throws -> Said? {
        func given(_ keys: ComposeKeys, _ name: String) throws -> Said? { try keys[name].flatMap { $0.isNull ? nil : $0 }.map { try said($0, "a volume") } }
        if let driver = try given(volume, "driver"), driver.text != "local" { return unknown }
        guard let options = try volume["driver_opts"].flatMap({ $0.isNull ? nil : $0 }).map({ try keys($0, "a volume") }), !options.list.isEmpty else { return nil }
        let device = try given(options, "device"), option = try given(options, "o"), type = try given(options, "type"), isPlace = device?.text?.hasPrefix("/")
        // With `bind` among the options the kernel doesn't look at the type.
        let isBind = option.map { $0.text?.contains("bind") != false } ?? false
        if type?.text == "tmpfs", !isBind, isPlace == false { return nil }
        return isPlace == true ? device : unknown
    }

    // MARK: forms

    fileprivate static func keys(_ value: ComposeValue, _ what: String) throws -> ComposeKeys {
        guard case .keys(let keys) = value else { throw ComposeUnread("\(what) in a form that isn't read") }
        return keys
    }

    fileprivate static func items(_ value: ComposeValue?, _ what: String) throws -> [ComposeValue] {
        guard let value else { return [] }
        guard case .items(let list) = value else { throw ComposeUnread("\(what) in a form that isn't read") }
        return list
    }

    /// A string. A plain number or boolean is one more way to write a string where Docker takes it for one: refused.
    fileprivate static func said(_ value: ComposeValue, _ what: String) throws -> Said {
        guard case .scalar(let text, true) = value else { throw ComposeUnread("\(what) in a form that isn't read") }
        return Said(text)
    }

    fileprivate static func isTrue(_ value: ComposeValue?, _ what: String) throws -> Bool {
        guard let value, !value.isNull else { return false }
        if case .scalar(let text, _) = value {
            if ["true", "True", "TRUE"].contains(text) { return true }
            if ["false", "False", "FALSE"].contains(text) { return false }
        }
        throw ComposeUnread("\(what) in a form that isn't read")
    }

    /// `environment` and `labels`, a mapping or a list; Docker takes the last of a name written twice.
    fileprivate static func variables(_ value: ComposeValue?, _ what: String) throws -> Variables {
        guard let value else { return [] }
        var out: Variables = []
        switch value {
        case .keys(let keys):
            for (name, value) in keys.list { out.append((name, try variable(value, what))) }
        case .items(let list):
            for item in list {
                guard case .scalar(let text, true) = item else { throw ComposeUnread("\(what) in a form that isn't read") }
                let pair = text.cut(at: "="), name = pair?.before ?? text
                out.removeAll { $0.name.isExactly(name) }
                out.append((name, pair.map { Said($0.after) }))
            }
        default: throw ComposeUnread("\(what) in a form that isn't read")
        }
        if out.contains(where: { $0.name.utf8.contains(UInt8(ascii: "$")) }) { throw ComposeUnread("a variable's name") }
        return out
    }

    private static func variable(_ value: ComposeValue, _ what: String) throws -> Said? {
        guard case .scalar(let text, let isString) = value else { throw ComposeUnread("\(what) in a form that isn't read") }
        if isString { return Said(text) }
        if value.isNull { return nil }
        let isNumber = text.utf8.count <= 9 && text.utf8.allSatisfy { (0x30...0x39).contains($0) } && (text == "0" || text.utf8.first != UInt8(ascii: "0"))
        // Docker writes any other number, boolean or date again in its own way: `1.0` is "1", `0x10` is "16".
        return Said(raw: text, text: isNumber || text == "true" || text == "false" ? text : nil)
    }

    /// `command` and `entrypoint`: a list, or one text that Compose splits: quotes and backslashes as in a shell, and nothing else of a shell's.
    fileprivate static func words(_ value: ComposeValue) throws -> [Said] {
        if case .items(let list) = value { return try list.map { try said($0, "a command") } }
        let whole = try said(value, "a command")
        guard let text = whole.text else { return [whole] }
        return try split(text).map { Said(raw: $0, text: $0) }
    }

    static func split(_ text: String) throws -> [String] {
        var out: [String] = [], word: [UInt8] = [], began = false, quote: UInt8?
        let b = Array(text.utf8)
        var i = 0
        while i < b.count {
            let c = b[i]
            i += 1
            if c == UInt8(ascii: "\\"), quote != UInt8(ascii: "'") {
                guard i < b.count else { throw ComposeUnread("a command's end") }
                // the character behind it, whole
                repeat { word.append(b[i]); i += 1 } while i < b.count && b[i] & 0xC0 == 0x80
                began = true
            } else if let open = quote {
                if c == open { quote = nil; began = true } else { word.append(c) }
            } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") { quote = c; began = true }
            else if " \n\r\t".utf8.contains(c) {
                if began || !word.isEmpty { out.append(String(decoding: word, as: UTF8.self)); word = []; began = false }
            } else if "`$();<>|&".utf8.contains(c) { throw ComposeUnread("a command that Compose may split another way") }
            else { word.append(c) }
        }
        if quote != nil { throw ComposeUnread("a command's quote") }
        if began || !word.isEmpty { out.append(String(decoding: word, as: UTF8.self)) }
        return out
    }

    /// A place in a container: written out from its root, without a step back.
    private static func place(_ target: Said) throws -> Said {
        guard var path = target.text else { return target }
        while path.utf8.count > 1, path.utf8.last == UInt8(ascii: "/") { path.removeLast() }
        let steps = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).dropFirst()
        guard path.utf8.first == UInt8(ascii: "/"), path == "/" || !steps.contains(where: { $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }) else { throw ComposeUnread("a place") }
        return Said(raw: target.raw, text: path)
    }

    fileprivate static func volume(_ value: ComposeValue) throws -> Mount {
        if case .keys(let keys) = value {
            guard let target = keys["target"] else { throw ComposeUnread("a volume in a form that isn't read") }
            let type = try keys["type"].flatMap { $0.isNull ? nil : $0 }.map { try said($0, "a volume").text ?? "?" }
            let source = try keys["source"].map { try said($0, "a volume") }
            // A volume and memory are Docker's; without a word for it, as the short form tells them apart.
            return Mount(source: source, target: try place(said(target, "a volume")), isBind: type.map { !["volume", "tmpfs"].contains($0) } ?? source.map { isPlace($0.text) } ?? false)
        }
        let whole = try said(value, "a volume")
        guard let text = whole.text else { return Mount(source: whole, target: whole, isBind: true) }
        let parts = text.utf8.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        // `C:\x` is one part to Docker, and `é:/x` too: a source of exactly one letter, of any script, is a drive's. Which characters
        // beyond ASCII are letters is a table's to say, so one of those is refused whatever it is.
        func isDrive(_ text: String) -> Bool {
            let all = text.unicodeScalars
            return all.count == 1 && (!all.first!.isASCII || (0x61...0x7A).contains(all.first!.value | 0x20))
        }
        guard parts.count <= 3, !parts.contains(""), parts.count == 1 || !isDrive(parts[0]) else { throw ComposeUnread("a volume in a form that isn't read") }
        func known(_ text: String) -> Said { Said(raw: text, text: text) }
        return parts.count == 1 ? Mount(source: nil, target: try place(known(parts[0]))) : Mount(source: known(parts[0]), target: try place(known(parts[1])), isBind: isPlace(parts[0]))
    }

    /// Compose's own rule for a source: a place begins with `/`, `.` or `~`, anything else is a volume's name.
    private static func isPlace(_ source: String?) -> Bool { source.map { $0.utf8.first.map("/.~".utf8.contains) == true } ?? true }

    /// What `configs` and `secrets` put in a container; Docker puts one without a target at `/<source>`, a secret under `/run/secrets`.
    fileprivate static func mounts(_ value: ComposeValue?, _ what: String, at root: String) throws -> [Mount] {
        let out = try items(value, what).map { item in
            var target: Said?, source: Said
            if case .keys(let keys) = item {
                guard let named = keys["source"] else { throw ComposeUnread("\(what) in a form that isn't read") }
                source = try said(named, what)
                target = try keys["target"].map { try said($0, what) }
                if let target, target.text != nil, try place(target).text?.isExactly(target.text!) != true { throw ComposeUnread("a place") }
            } else { source = try said(item, what) }
            return Mount(source: source, target: target ?? Said(raw: source.raw, text: source.text.map { root + $0 }))
        }
        try refuseTwice(out)
        return out
    }

    /// Docker mounts the last of two at one place.
    fileprivate static func refuseTwice(_ mounts: [Mount]) throws {
        let places = mounts.compactMap { $0.target.text.map { Array($0.utf8) } }
        if Set(places).count != places.count || places.count < mounts.count && mounts.count > 1 { throw ComposeUnread("two mounts that may be at one place") }
    }

    fileprivate static func hosts(_ value: ComposeValue?) throws -> [(name: String, address: Said)] {
        func address(_ text: String) -> Said {
            let isBracketed = text.utf8.count > 2 && text.utf8.first == UInt8(ascii: "[") && text.utf8.last == UInt8(ascii: "]")
            let bare = isBracketed ? String(decoding: text.utf8.dropFirst().dropLast(), as: UTF8.self) : text
            return Said(raw: bare, text: bare)
        }
        switch value {
        case nil: return []
        case .keys(let keys):
            return try keys.list.map { name, value in
                let said = try said(value, "extra_hosts")
                guard !name.isEmpty, !name.utf8.contains(where: { "$:=".utf8.contains($0) }) else { throw ComposeUnread("a host") }
                return (name, said.text.map(address) ?? said)
            }
        case .items(let list):
            return try list.map { item in
                // `name=address`, or `name:address` without a `=` anywhere
                guard let text = try said(item, "extra_hosts").text, let pair = text.cut(at: ":="), !pair.before.isEmpty,
                      !text.utf8.contains(UInt8(ascii: ",")), text.utf8.dropFirst(pair.before.utf8.count).first == UInt8(ascii: "=") || !pair.after.utf8.contains(UInt8(ascii: "=")) else { throw ComposeUnread("a host") }
                return (pair.before, address(pair.after))
            }
        default: throw ComposeUnread("extra_hosts in a form that isn't read")
        }
    }
}

extension ComposeFile.Service {
    fileprivate init(_ name: String, _ value: ComposeValue) throws {
        typealias F = ComposeFile
        guard case .keys(let keys) = value else { throw ComposeUnread("a service that is no mapping") }
        for (key, _) in keys.list where F.refusedKeys.contains(key) { throw ComposeUnread("a key that isn't read: \(key)") }
        self.name = name
        self.keys = keys
        /// A null is a key that isn't there.
        func given(_ key: String) -> ComposeValue? { keys[key].flatMap { $0.isNull ? nil : $0 } }
        func said(_ key: String) throws -> Said? { try given(key).map { try F.said($0, key) } }
        func list(_ key: String) throws -> [Said] { try F.items(given(key), key).map { try F.said($0, key) } }
        image = try said("image")
        pullPolicy = try said("pull_policy")
        containerName = try said("container_name")
        hostname = try said("hostname")
        networkMode = try said("network_mode")
        pid = try said("pid")
        ipc = try said("ipc")
        runtime = try said("runtime")
        isBuilt = given("build") != nil
        if case .keys(let build)? = given("build") { dockerfile = try build["dockerfile_inline"].map { try F.said($0, "a dockerfile") } } else { dockerfile = nil }
        command = try given("command").map(F.words)
        entrypoint = try given("entrypoint").map(F.words)
        environment = try F.variables(given("environment"), "a variable")
        labels = try F.variables(given("labels"), "a label")
        hasPorts = try !F.items(given("ports"), "ports").isEmpty
        hasEnvFile = given("env_file") != nil
        isPrivileged = try F.isTrue(keys["privileged"], "privileged")
        var reserved: ComposeValue? = given("deploy")
        for key in ["resources", "reservations", "devices"] { reserved = try reserved.flatMap { try F.keys($0, "deploy")[key] }.flatMap { $0.isNull ? nil : $0 } }
        devices = try F.items(given("devices"), "devices").map { item in
            if case .keys(let keys) = item, let source = keys["source"] { return try F.said(source, "devices") }
            return try F.said(item, "devices")
        }
        hasDevices = try !devices.isEmpty || !F.items(reserved, "devices").isEmpty
        // The one near.ai uses takes a right away; every other one gives one.
        for option in try list("security_opt") where !["no-new-privileges:true", "no-new-privileges"].contains(option.text) { throw ComposeUnread("a security option that isn't read") }
        volumes = try F.items(given("volumes"), "volumes").map(F.volume)
        try F.refuseTwice(volumes)
        configs = try F.mounts(given("configs"), "configs", at: "/")
        secrets = try F.mounts(given("secrets"), "secrets", at: "/run/secrets/")
        if let value = given("tmpfs"), case .scalar = value { tmpfs = [try F.said(value, "tmpfs")] } else { tmpfs = try list("tmpfs") }
        links = try list("links") + list("external_links")
        capabilities = try list("cap_add")
        hosts = try F.hosts(given("extra_hosts"))
        switch given("networks") {
        case nil: networks = []
        case .items(let names): networks = try names.map { item in
            guard let name = try F.said(item, "networks").text else { throw ComposeUnread("a network's name") }
            return (name, [])
        }
        case .keys(let named): networks = try named.list.map { name, value in
            if value.isNull { return (name, []) }
            let aliases = try F.keys(value, "a network")["aliases"]
            return (name, try F.items(aliases.flatMap { $0.isNull ? nil : $0 }, "aliases").map { try F.said($0, "aliases") })
        }
        default: throw ComposeUnread("networks in a form that isn't read")
        }
    }
}

// MARK: images

/// `<name>[:<tag>][@sha256:<digest>]`. `digest` is nil for any other way to write one.
struct ImageName: Equatable, Sendable {
    let name: String, digest: String?
    init?(_ text: String) {
        let pinned = text.cut(at: "@"), hex = pinned.flatMap { $0.after.hasPrefix("sha256:") ? String($0.after.dropFirst(7)) : nil }
        // a colon before a slash is a registry's port
        var parts = (pinned?.before ?? text).utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        let last = parts.removeLast(), bare = last.cut(at: ":")?.before ?? last
        guard !bare.isEmpty else { return nil }
        name = (parts + [bare]).joined(separator: "/")
        digest = hex.flatMap { $0.utf8.count == 64 && $0.utf8.allSatisfy("0123456789abcdef".utf8.contains) ? $0 : nil }
    }
    /// "ghcr.io/nearai/vllm-proxy-rs" → "vllm-proxy-rs".
    var short: String { name.split(separator: "/").last.map(String.init) ?? name }
}

// MARK: questions

extension ComposeFile.Service {
    /// Everything the service says, a variable's default in place.
    var texts: [String] { keys.list.flatMap { [$0.name] + $0.value.texts.map { Said($0).text ?? $0 } } }
    /// Whether one of `needles`, in lower case, is anywhere in it.
    func says(_ needles: String...) -> Bool {
        let all = (texts + [commandLine]).joined(separator: "\n").lowercased()
        return needles.contains(where: all.contains)
    }

    /// What a build that is written in the file ends on: its last FROM. Nothing when the lines may be others to Docker: a directive
    /// above them, an empty line in a continued one, or a text a RUN or a COPY is given (`<<'PY'`, where python's `from … import`
    /// stands) that is begun in another way or never ends.
    var base: ImageName? {
        var last: ImageName?, instruction: String?, goesOn = false, ends: [String] = []
        for line in (dockerfile?.text ?? "").components(separatedBy: "\n") {
            if let end = ends.first { if line.isExactly(end) { ends.removeFirst() }; continue }
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") {
                if instruction == nil, text.range(of: "\\A# *[A-Za-z][A-Za-z0-9-]* *=", options: .regularExpression) != nil { return nil }
                continue
            }
            if text.isEmpty { if goesOn { return nil }; continue }
            let words = text.split(separator: " ").map(String.init)
            if !goesOn {
                instruction = words[0].uppercased()
                if instruction == "FROM" { last = words.dropFirst().first { !$0.hasPrefix("--") }.flatMap(ImageName.init) }
            }
            goesOn = text.hasSuffix("\\")
            for word in words where word.contains("<<") {
                guard ["RUN", "COPY", "ADD"].contains(instruction), !goesOn, word.range(of: "\\A<<(['\"]?)[A-Za-z0-9_]+\\1\\z", options: .regularExpression) != nil else { return nil }
                ends.append(word.trimmingCharacters(in: CharacterSet(charactersIn: "<'\"")))
            }
        }
        return ends.isEmpty && last?.digest != nil ? last : nil
    }

    func variable(_ name: String) -> Said?? { environment.first { $0.name.isExactly(name) }.map(\.value) }

    /// What the program is started with, the entrypoint's words first.
    struct Start {
        /// The words, a shell's script cut into its pieces.
        var flags: [String] = []
        var line = ""
        /// False when a value in it isn't known: `flags` then may name a model, and say nothing of what isn't there.
        var isRead = true
    }

    private static let shells: Set<String> = ["sh", "bash", "ash", "dash", "zsh"]
    /// A word is a word, never cut at a space in it; only the script a shell is given is, with the service's own variables filled in
    /// as the shell does. Any other `$` in a script, or a backquote, is a value nobody can read here.
    var start: Start {
        enum Shell { case none, options, argument, script }
        var out = Start(), line: [String] = [], shell = Shell.none
        for word in (entrypoint ?? []) + (command ?? []) {
            guard let text = word.text else {
                out.isRead = false
                out.flags += Self.pieces(word.raw)
                line.append(word.raw)
                if shell == .script { shell = .none }
                continue
            }
            if shell == .script {
                let script = expanded(text)
                if !script.isRead { out.isRead = false }
                out.flags += Self.pieces(script.text)
                line.append(script.text)
                shell = .none
                continue
            }
            out.flags.append(text)
            line.append(text)
            if Self.shells.contains(text.split(separator: "/").last.map(String.init) ?? "") { shell = .options }
            else if shell == .argument { shell = .options }
            else if shell == .options {
                // `-lc`, `-o pipefail`, `-euo pipefail -c`
                if !text.hasPrefix("-") || text.hasPrefix("--") { shell = text.hasPrefix("--") ? .options : .none }
                else if text.contains("c") { shell = .script }
                else if text.hasSuffix("o") { shell = .argument }
            }
        }
        out.line = line.joined(separator: " ")
        return out
    }
    var flags: [String] { start.flags }
    var commandLine: String { start.line }

    private static func pieces(_ script: String) -> [String] {
        script.split { $0.isWhitespace || ";&|()<>".contains($0) }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }.filter { !$0.isEmpty }
    }

    private func expanded(_ script: String) -> (text: String, isRead: Bool) {
        func isLetter(_ c: UInt8) -> Bool { (0x61...0x7A).contains(c | 0x20) || c == UInt8(ascii: "_") }
        let b = Array(script.utf8)
        var out: [UInt8] = [], isRead = !b.contains(UInt8(ascii: "`")), i = 0
        while i < b.count {
            guard b[i] == UInt8(ascii: "$") else { out.append(b[i]); i += 1; continue }
            let isBraced = i + 1 < b.count && b[i + 1] == UInt8(ascii: "{"), from = i + (isBraced ? 2 : 1)
            let name = b[min(from, b.count)...].prefix { isLetter($0) || (0x30...0x39).contains($0) }
            let end = name.endIndex + (isBraced ? 1 : 0)
            if let first = name.first, isLetter(first), !isBraced || name.endIndex < b.count && b[name.endIndex] == UInt8(ascii: "}"),
               let value = (variable(String(decoding: name, as: UTF8.self)) ?? nil)?.text { out += value.utf8; i = end } else { isRead = false; out.append(b[i]); i += 1 }
        }
        return (String(decoding: out, as: UTF8.self), isRead)
    }

    static func value(of flag: String, in flags: some Collection<String>) -> String? {
        var before = false
        for f in flags {
            if before { return f }
            if f.hasPrefix("\(flag)=") { return String(f.dropFirst(flag.count + 1)) }
            before = f == flag
        }
        return nil
    }
}
