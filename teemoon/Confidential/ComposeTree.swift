//
//  ComposeTree.swift
//  teemoon
//
//  A Compose file as one tree: Yams reads it, behind the refusals the near.ai SDK's own reader has, in the same words
//  (`ComposeYAML.swift` there; the trial that found each rule is in its engineering notes). What two YAML libraries could
//  read as two files is refused, in the text before the library sees it and in what the library gives.
//  Aliases are followed and merges are done here, so whoever asks the tree never sees either.
//  A change of a rule: `tools/compose-trial/RULES.md` first. Android has the same ones.
//

import Foundation
internal import Yams

/// Why a Compose file isn't read.
struct ComposeUnread: Error { let why: String; init(_ why: String) { self.why = why } }

enum ComposeLimits {
    static let maxBytes = 8 * 1024 * 1024
    static let maxLineBytes = 64 * 1024
    static let maxDepth = 64
    /// Nodes and aliases together.
    static let maxNodes = 50_000
    /// Text that aliases write out again. The largest recorded file has 120 KB; every question asked of a service goes through its text.
    static let maxCopiedBytes = 2_000_000
}

/// One value of the file.
enum ComposeValue: Sendable {
    /// `isString`: a string to YAML 1.1 and 1.2 alike; else a plain null, number, boolean or date.
    case scalar(String, isString: Bool)
    case items([ComposeValue])
    case keys(ComposeKeys)

    var isNull: Bool { if case .scalar(let text, false) = self { ComposeTree.isNull(text) } else { false } }

    /// Every text under this value, keys included, in the order of the file.
    var texts: [String] {
        switch self {
        case .scalar(let text, _): [text]
        case .items(let list): list.flatMap(\.texts)
        case .keys(let keys): keys.list.flatMap { [$0.name] + $0.value.texts }
        }
    }
}

/// A mapping, in the order of the file. Names are compared byte for byte: Swift calls two texts equal that differ in how an accent is written.
struct ComposeKeys: Sendable {
    private(set) var list: [(name: String, value: ComposeValue)] = []
    private var index: [[UInt8]: Int] = [:]

    subscript(name: String) -> ComposeValue? { index[Array(name.utf8)].map { list[$0].value } }
    mutating func add(_ name: String, _ value: ComposeValue) {
        index[Array(name.utf8)] = list.count
        list.append((name, value))
    }
}

/// The refusals in the text itself, before the library sees it.
enum ComposeFront {
    private static let lineFeed = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r"), space = UInt8(ascii: " ")
    private static let hash = UInt8(ascii: "#"), colon = UInt8(ascii: ":"), dash = UInt8(ascii: "-"), dot = UInt8(ascii: ".")

    /// `text` is valid UTF-8 (it came from a `String`), without a byte order mark at its start.
    static func check(_ text: [UInt8]) throws {
        if text.count > ComposeLimits.maxBytes { throw ComposeUnread("a file over the limit") }
        try checkCharacters(text)
        try checkMarkers(text)
        try checkKeys(text)
    }

    /// The libraries end a line at different characters (U+0085, U+2028, U+2029, a lone carriage
    /// return), take a tab for white space in different places, and refuse different control
    /// characters: a second service after a line separator inside a comment is a service to one of
    /// them and part of the comment to another (the review of 2026-12-23).
    private static func checkCharacters(_ b: [UInt8]) throws {
        for (i, c) in b.enumerated() {
            switch c {
            case 0x09: throw ComposeUnread("a tab")
            case carriageReturn: if i + 1 >= b.count || b[i + 1] != lineFeed { throw ComposeUnread("a carriage return") }
            case lineFeed: break
            case 0..<0x20, 0x7F: throw ComposeUnread("a control character")
            case 0xC2 where b[i + 1] < 0xA0: throw ComposeUnread("a control character") // C1, U+0085 among them
            case 0xE2 where b[i + 1] == 0x80 && (b[i + 2] == 0xA8 || b[i + 2] == 0xA9): throw ComposeUnread("a line or paragraph separator")
            case 0xEF where b[i + 1] == 0xBB && b[i + 2] == 0xBF: throw ComposeUnread("a byte order mark inside the text")
            case 0xEF where b[i + 1] == 0xBF && b[i + 2] >= 0xBE: throw ComposeUnread("a noncharacter")
            default: break
            }
        }
    }

    /// One document, with at most a bare `---` before it: upstream reads the first document of a file, Docker
    /// merges them all. No directive: a version or a tag prefix is not the same to every library.
    private static func checkMarkers(_ b: [UInt8]) throws {
        var start = 0, begun = false
        while start < b.count {
            let end = b[start...].firstIndex(of: lineFeed) ?? b.count
            let line = b[start..<end]
            if line.count > ComposeLimits.maxLineBytes { throw ComposeUnread("a line over the limit") }
            if line.first == UInt8(ascii: "%") { throw ComposeUnread("a directive") }
            if line.starts(with: [dash, dash, dash]) || line.starts(with: [dot, dot, dot]) {
                let rest = line.dropFirst(3)
                if rest.isEmpty || rest.first == space || rest.first == carriageReturn {
                    let after = rest.first { $0 != space }
                    let bare = after == nil || after == carriageReturn || after == hash
                    if begun || line.first == dot || !bare { throw ComposeUnread("a document marker") }
                    begun = true
                }
            }
            if let first = line.first(where: { $0 != space }), first != hash, first != carriageReturn { begun = true }
            start = end + 1
        }
    }

    /// No key written with `?`: the libraries do not find its end alike. And no key that is or holds an
    /// alias. Yams hashes every key while it parses, an alias in full, so a key that is or holds an alias
    /// costs what the alias expands to: a file of a kilobyte could hold the check for hours. Such a
    /// key is refused before the parse. A key without `?` ends on the line it begins on, so an alias
    /// in it stands on the line of its colon.
    private static func checkKeys(_ b: [UInt8]) throws {
        func blank(_ c: UInt8) -> Bool { c == space || c == lineFeed || c == carriageReturn }
        let star = UInt8(ascii: "*"), before = Set(" \n\r[{,-?:".utf8), ends = Set(",]}".utf8)
        var i = 0, aliasOnLine = false
        while i < b.count {
            let c = b[i], opens = i == 0 || before.contains(b[i - 1])
            if c == lineFeed { aliasOnLine = false }
            if c == star, opens {
                var end = i + 1
                while end < b.count, !blank(b[end]), !ends.contains(b[end]) { end += 1 }
                if end > i + 1 {
                    var next = end
                    while next < b.count, b[next] == space { next += 1 }
                    if b[end - 1] == colon || next < b.count && b[next] == colon { throw ComposeUnread("an alias as a key") }
                    aliasOnLine = true
                    i = end
                    continue
                }
            }
            if c == UInt8(ascii: "?"), opens, i + 1 == b.count || blank(b[i + 1]) { throw ComposeUnread("a complex key") }
            if aliasOnLine, c == UInt8(ascii: "]") || c == UInt8(ascii: "}") {
                var next = i + 1
                while next < b.count, b[next] == space { next += 1 }
                if next < b.count, b[next] == colon { throw ComposeUnread("a collection as a key") }
            }
            i += 1
        }
    }
}

/// A file's keys, and where each service stands in its text.
struct ComposeOutline: Sendable {
    struct Span: Sendable {
        /// The first line, counted from 1, and the line the next key begins on; nil at the end of the file.
        let first: Int
        var end: Int?
        /// The lines on which what it names by an alias begins.
        let named: Set<Int>
    }
    let keys: ComposeKeys
    /// In the order of the services; empty when two of them stand on one line.
    let services: [Span]
}

/// The walk over what the library read, beside the text: a node does not tell how it was written, and there the libraries differ.
struct ComposeTree {
    /// `size`: how many nodes it is with its aliases written out; `bytes`: how much text.
    private struct Read { let value: ComposeValue; let size: Int; let bytes: Int }
    private enum Place { case file, services, other }

    private var known: [Int: Read] = [:]
    private var anchors = Set<String>()
    /// The aliases in the order they stand in the text, each by what it names.
    private var named: [Int] = []
    private var nodes = 0, expanded = 0, copied = 0
    private var cursor: ComposeCursor

    private var spans: [ComposeOutline.Span] = []
    private var afterServices: Int?

    static func read(_ content: String) throws -> ComposeOutline {
        var bytes = Array(content.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        try ComposeFront.check(bytes)
        do {
            // The plain resolver: what a scalar means is decided here, not by a table of YAML 1.1 or 1.2.
            let parser = try Parser(yaml: String(decoding: bytes, as: UTF8.self), resolver: .basic, encoding: .utf8)
            // A node's anchor is a weak reference to what the parser holds.
            return try withExtendedLifetime(parser) {
                guard let root = try parser.singleRoot(), case .mapping = root else { throw ComposeUnread("not a mapping") }
                var tree = ComposeTree(cursor: ComposeCursor(bytes))
                guard case .keys(let keys) = try tree.visit(root, 0, isKey: false, inFlow: false, .file).value else { throw ComposeUnread("not a mapping") }
                if !tree.spans.isEmpty { tree.spans[tree.spans.count - 1].end = tree.afterServices }
                let isApart = tree.spans.allSatisfy { $0.end.map { [first = $0.first] end in first < end } ?? true }
                return ComposeOutline(keys: keys, services: isApart ? tree.spans : [])
            }
        } catch let error as YamlError {
            if case .duplicatedKeysInMapping = error { throw ComposeUnread("a key twice") }
            throw ComposeUnread("a file the library doesn't read")
        }
    }

    private init(cursor: ComposeCursor) { self.cursor = cursor }

    /// Yams gives an alias as the very node its anchor named, mark and all, so the value of a key is an alias when it stands before the key.
    private static func isAlias(_ value: Node, of key: Node) -> Bool {
        guard let v = value.mark, let k = key.mark else { return true }
        return (v.line, v.column) < (k.line, k.column)
    }

    private static func id(_ node: Node, _ mark: Mark) -> Int {
        let kind = switch node { case .scalar: 0; case .mapping: 1; case .sequence: 2; case .alias: 3 }
        return (mark.line << 32 | mark.column) << 2 | kind
    }

    private mutating func visit(_ node: Node, _ depth: Int, isKey: Bool, inFlow: Bool, _ place: Place = .other) throws -> Read {
        if depth > ComposeLimits.maxDepth { throw ComposeUnread("nesting") }
        guard let mark = node.mark else { throw ComposeUnread("a node without a place") }
        // An alias is a node with an anchor, seen again. (A place alone does not say it: an empty value has that of what follows it.)
        let id = node.anchor == nil ? nil : Self.id(node, mark)
        if let id, let read = known[id] {
            if isKey { throw ComposeUnread("an alias as a key") }
            named.append(id)
            expanded += read.size
            copied += read.bytes
            try limit()
            return read
        }
        nodes += 1
        try limit()
        if let anchor = node.anchor?.rawValue {
            // Go's library knows an anchor from where its value begins, Yams from where it ends: a name given twice can be two things.
            guard anchor.utf8.allSatisfy(ComposeCursor.isName), anchors.insert(anchor).inserted else { throw ComposeUnread("an anchor's name, or one given twice") }
        }
        try cursor.move(to: mark, anchored: node.anchor != nil)
        let read: Read
        switch node {
        case .scalar(let scalar): read = Read(value: try self.scalar(scalar, isKey, inFlow), size: 1, bytes: scalar.string.utf8.count)
        case .sequence(let sequence):
            if !sequence.tag.description.isEmpty { throw ComposeUnread("a tag") }
            let flow = inFlow || cursor.isFlow
            if flow, !inFlow { try cursor.checkFlow() }
            var list: [ComposeValue] = [], size = 1, bytes = 0
            for item in sequence {
                let r = try visit(item, depth + 1, isKey: false, inFlow: flow)
                list.append(r.value)
                size += r.size
                bytes += r.bytes
            }
            read = Read(value: .items(list), size: size, bytes: bytes)
        case .mapping(let mapping): read = try self.mapping(mapping, depth, inFlow, place)
        case .alias: throw ComposeUnread("an alias")
        }
        if let id { known[id] = read }
        return read
    }

    private mutating func scalar(_ scalar: Node.Scalar, _ isKey: Bool, _ inFlow: Bool) throws -> ComposeValue {
        // Hashing gives a plain key the string's tag; one that is written is refused where it stands (`ComposeCursor.move`).
        let tag = scalar.tag.description, plain = scalar.style == .plain, text = scalar.string
        if !tag.isEmpty, tag != "tag:yaml.org,2002:str" || !isKey && plain { throw ComposeUnread("a tag") }
        try cursor.checkScalar(scalar.style)
        // A lone `<<` is the text to one library and nothing to another; Go's libraries end a plain scalar of a flow collection at a
        // `?` and refuse a lone `-`; and a quote in one could not be told from a quoted scalar's (`ComposeCursor.checkFlow`).
        if plain, !isKey || inFlow, text == "<<" && !isKey || text.utf8.first == UInt8(ascii: "?") || inFlow && text == "-" || inFlow && text.utf8.contains(where: { "?\"'".utf8.contains($0) }) {
            throw ComposeUnread("a plain scalar the libraries do not read alike")
        }
        return .scalar(text, isString: !plain || Self.isString(text))
    }

    /// The file and its services take no merge, and neither `services` nor a service is an alias.
    private mutating func mapping(_ mapping: Node.Mapping, _ depth: Int, _ inFlow: Bool, _ place: Place) throws -> Read {
        if !mapping.tag.description.isEmpty { throw ComposeUnread("a tag") }
        let flow = inFlow || cursor.isFlow
        if flow, !inFlow { try cursor.checkFlow() }
        var out = ComposeKeys(), names = Set<[UInt8]>(), size = 1, bytes = 0
        var merged: (from: [ComposeKeys], aliases: Range<Int>)?
        let first = named.count
        for (key, value) in mapping {
            guard case .scalar(let name) = key else { throw ComposeUnread("a complex key") }
            let line = key.mark?.line ?? 0
            if place == .services, !spans.isEmpty { spans[spans.count - 1].end = line }
            if place == .file, !spans.isEmpty, afterServices == nil { afterServices = line }
            guard names.insert(Array(name.string.utf8)).inserted else { throw ComposeUnread("a key twice") }
            size += try visit(key, depth + 1, isKey: true, inFlow: flow).size
            let before = named.count, isServices = place == .file && name.string == "services"
            if place == .services || isServices, Self.isAlias(value, of: key) { throw ComposeUnread(isServices ? "services is an alias" : "a service is an alias") }
            let read = try visit(value, depth + 1, isKey: false, inFlow: flow, isServices ? .services : .other)
            size += read.size
            bytes += name.string.utf8.count + read.bytes
            if place == .services { spans.append(.init(first: line, end: nil, named: Set(named[before...].map { $0 >> 34 }))) }
            if name.string == "<<" {
                guard place == .other else { throw ComposeUnread("a merge key") }
                guard name.style == .plain else { throw ComposeUnread("a quoted merge key") }
                merged = (try Self.sources(read.value, isAlias: Self.isAlias(value, of: key)), before..<named.count)
            } else {
                // Docker's loader refuses it, near.ai's library leaves a null one out
                if name.style == .plain, !Self.isString(name.string) { throw ComposeUnread("a key that is not a string") }
                out.add(name.string, read.value)
            }
        }
        if let merged {
            // Docker's loader takes an alias that a mapping merges and holds a second time for a cycle.
            let twice = Set(named[merged.aliases])
            if named[first...].count(where: { twice.contains($0) }) != twice.count { throw ComposeUnread("an alias merged and used again beside it") }
            for source in merged.from {
                for (name, value) in source.list {
                    guard let mine = out[name] else { out.add(name, value); continue }
                    // Docker's loader lets a merged value stand where the mapping's own is null, near.ai's library does not.
                    if mine.isNull { throw ComposeUnread("a merge key beside a null value") }
                }
            }
        }
        return Read(value: .keys(out), size: size, bytes: bytes)
    }

    /// A mapping, an alias of one, or a list of them written in place; near.ai's library refuses a list behind an alias.
    private static func sources(_ value: ComposeValue, isAlias: Bool) throws -> [ComposeKeys] {
        switch value {
        case .keys(let keys): return [keys]
        case .items(let list) where !isAlias:
            return try list.map { guard case .keys(let keys) = $0 else { throw ComposeUnread("a merge of something else") }; return keys }
        default: throw ComposeUnread("a merge of something else")
        }
    }

    private func limit() throws {
        if nodes + named.count > ComposeLimits.maxNodes { throw ComposeUnread("a file of too many parts") }
        if expanded > 1000 && expanded > 20 * nodes || copied > ComposeLimits.maxCopiedBytes { throw ComposeUnread("aliases that grow") }
    }

    static func isNull(_ plain: String) -> Bool { ["~", "null", "Null", "NULL", ""].contains(plain) }

    /// Whether every YAML library reads the plain scalar `plain` as a string. Not when it is null, a boolean or a special float, nor,
    /// conservatively, when it may be a number, a date or a time: it begins with a sign, a dot or a digit, has a digit, and is spelled
    /// with nothing but digits, `+-._: ` and the letters of one of them (`0x…`, `0o…`, `0b…`; one `e`; the `T` and `Z` of a time).
    /// So `-c`, `--decode`, `0.0.0.0` and a commit's hash are strings.
    static func isString(_ plain: String) -> Bool {
        if isNull(plain) || ["true", "True", "TRUE", "false", "False", "FALSE"].contains(plain) { return false }
        guard let first = plain.utf8.first, "+-.0123456789".utf8.contains(first) else { return true }
        let unsigned = Array((first == UInt8(ascii: "+") || first == UInt8(ascii: "-") ? plain.dropFirst() : Substring(plain)).lowercased().utf8)
        if unsigned.elementsEqual(".inf".utf8) || unsigned.elementsEqual(".nan".utf8) { return false }
        if plain.hasPrefix("--") && plain.utf8.contains(where: { $0 != UInt8(ascii: "-") }) || !unsigned.contains(where: { (0x30...0x39).contains($0) }) { return true }
        let others = unsigned.filter { !"0123456789+-._: ".utf8.contains($0) }
        if others.isEmpty { return unsigned.count(where: { $0 == UInt8(ascii: ".") }) > 1 && unsigned.allSatisfy { "0123456789.".utf8.contains($0) } }
        let isBased = unsigned.count > 1 && unsigned[0] == UInt8(ascii: "0") && "xob".utf8.contains(unsigned[1])
        return !(isBased || others.elementsEqual("e".utf8) || others.allSatisfy { "tz".utf8.contains($0) })
    }
}

/// Reads along in the text.
struct ComposeCursor {
    private let b: [UInt8]
    private var at = 0, line = 1, column = 1
    /// Where the node's own text begins, past its anchor.
    private var start = 0
    init(_ text: [UInt8]) { b = text }

    static func isName(_ c: UInt8) -> Bool { "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-".utf8.contains(c) }
    private static let hash = UInt8(ascii: "#"), quote = UInt8(ascii: "\""), apostrophe = UInt8(ascii: "'"), backslash = UInt8(ascii: "\\")
    private static let misplaced = ComposeUnread("a node that is not where the library says")
    private static let comment = ComposeUnread("a comment without a space before it")

    /// To where a node begins. Nodes come in the order of the text; a mark counts characters.
    mutating func move(to mark: Mark, anchored: Bool) throws {
        while (line, column) < (mark.line, mark.column) {
            guard at < b.count else { throw Self.misplaced }
            if b[at] == 0x0A { line += 1; column = 1 } else { column += 1 }
            at += 1
            while at < b.count, b[at] & 0xC0 == 0x80 { at += 1 }
        }
        guard (line, column) == (mark.line, mark.column) else { throw Self.misplaced }
        start = at
        if start < b.count, b[start] == UInt8(ascii: "!") { throw ComposeUnread("a tag") }
        guard anchored else { return }
        guard start < b.count, b[start] == UInt8(ascii: "&") else { throw Self.misplaced }
        start += 1
        while start < b.count, Self.isName(b[start]) { start += 1 }
        // the libraries end a name at different characters
        if start < b.count, !" \r\n,]}".utf8.contains(b[start]) { throw ComposeUnread("an anchor's name") }
        while start < b.count { // to the value, over white space and comments
            if b[start] == Self.hash { while start < b.count, b[start] != 0x0A { start += 1 } } else if " \r\n".utf8.contains(b[start]) { start += 1 } else { break }
        }
        if start < b.count, b[start] == UInt8(ascii: "!") { throw ComposeUnread("a tag") }
    }

    var isFlow: Bool { start < b.count && (b[start] == UInt8(ascii: "[") || b[start] == UInt8(ascii: "{")) }

    /// What the libraries do not agree on in a quoted or a block scalar: `\/`, which upstream's refuses; `\L` and `\P`,
    /// which the Kotlin binding's refuses; a comment that follows without a space; and blank lines before a block's
    /// text that are indented further than it, an error in YAML 1.2.
    func checkScalar(_ style: Node.Scalar.Style) throws {
        func opens(_ characters: String) throws { guard start < b.count, characters.utf8.contains(b[start]) else { throw Self.misplaced } }
        var i = start + 1
        switch style {
        case .doubleQuoted:
            try opens("\"")
            while i < b.count, b[i] != Self.quote {
                if b[i] == Self.backslash {
                    i += 1
                    if i < b.count, "/LP".utf8.contains(b[i]) { throw ComposeUnread("an escape the libraries do not read alike") }
                }
                i += 1
            }
            i += 1
        case .singleQuoted:
            try opens("'")
            while i < b.count {
                if b[i] == Self.apostrophe { if i + 1 < b.count, b[i + 1] == Self.apostrophe { i += 1 } else { break } }
                i += 1
            }
            i += 1
        case .literal, .folded:
            try opens("|>")
            while i < b.count, "+-0123456789".utf8.contains(b[i]) { i += 1 }
            try checkBlock(from: i)
        default: return
        }
        if i < b.count, b[i] == Self.hash { throw Self.comment }
        // nothing on the line after a closing quote but what may stand there: the Kotlin binding's library reads on over more
        guard style == .doubleQuoted || style == .singleQuoted else { return }
        while i < b.count, b[i] == 0x20 { i += 1 }
        if i < b.count, !"\r\n#,]}:".utf8.contains(b[i]) { throw ComposeUnread("text after a closing quote") }
    }

    private func checkBlock(from header: Int) throws {
        var i = header, deepest = 0
        while i < b.count, b[i] != 0x0A { i += 1 }
        while i < b.count {
            i += 1
            var indent = 0
            while i < b.count, b[i] == 0x20 { indent += 1; i += 1 }
            if i < b.count, b[i] != 0x0A, b[i] != 0x0D {
                if indent < deepest { throw ComposeUnread("blank lines indented further than their block") }
                return
            }
            deepest = max(deepest, indent)
            while i < b.count, b[i] != 0x0A { i += 1 }
        }
    }

    /// A line a flow collection goes on over is indented further than the one it began on, or holds only what closes it.
    /// (Docker's loader does not take a key on another.)
    private func checkIndent(of line: Int, over indent: Int) throws {
        var i = line
        while i < b.count, b[i] == 0x20 { i += 1 }
        if i - line > indent { return }
        while i < b.count, "]}, ".utf8.contains(b[i]) { i += 1 }
        if i < b.count, !"\r\n#".utf8.contains(b[i]) { throw ComposeUnread("a flow collection that goes on at the indentation it began at") }
    }

    /// The same in the outermost flow collection, to its end; a quoted scalar over several lines; and a plain key with nothing between its colon and the value.
    func checkFlow() throws {
        var i = start, depth = 0
        var lineStart = start
        while lineStart > 0, b[lineStart - 1] != 0x0A { lineStart -= 1 }
        let indent = b[lineStart...].prefix { $0 == 0x20 }.count
        while i < b.count {
            if b[i] == 0x0A { try checkIndent(of: i + 1, over: indent) }
            let c = b[i], previous = i == 0 ? 0x20 : b[i - 1]
            switch c {
            case Self.quote, Self.apostrophe:
                if " \n[{,:".utf8.contains(previous) {
                    i += 1
                    while i < b.count, b[i] != c {
                        // Docker's loader does not take a key after one that goes on over lines
                        if b[i] == 0x0A { throw ComposeUnread("a quoted scalar of a flow collection over several lines") }
                        i += c == Self.quote && b[i] == Self.backslash ? 2 : 1
                    }
                }
            case Self.hash:
                if previous == 0x20 || previous == 0x0A { while i < b.count, b[i] != 0x0A { i += 1 }; continue }
                if "[]{},\"'".utf8.contains(previous) { throw Self.comment }
            case UInt8(ascii: ":"):
                if previous != Self.quote, previous != Self.apostrophe, i + 1 < b.count, "[]{},\"'".utf8.contains(b[i + 1]) { throw ComposeUnread("a key without a space after its colon") }
            case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 {
                    if i + 1 < b.count, b[i + 1] == Self.hash { throw Self.comment }
                    return
                }
            default: break
            }
            i += 1
        }
    }
}
