import Foundation
internal import Yams

/// Refuses what two YAML readers could read differently.
enum ComposeYAML {
    struct Unsupported: Error {
        let what: String
        init(_ what: String) { self.what = what }
    }

    struct Invalid: Error {
        let reason: String?
    }

    static let maxBytes = 8 * 1024 * 1024
    static let maxLineBytes = 64 * 1024
    static let maxDepth = 64
    static let maxNodes = 50_000

    enum ServiceImage: Equatable {
        case none
        case image(String)
        case invalid
        // An alias stands where the image is read.
        case notRead(String)
    }

    static func services(_ content: String) throws -> [(name: String, image: ServiceImage)] {
        var content = content
        content.makeContiguousUTF8()
        var bytes = Array(content.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        try ComposeText.check(bytes)
        let text = String(decoding: bytes, as: UTF8.self)
        do {
            // Use the plain resolver, and decide here what a scalar means.
            let parser = try Parser(yaml: text, resolver: .basic, encoding: .utf8)
            return try withExtendedLifetime(parser) {
                guard let root = try parser.singleRoot() else { throw Invalid(reason: nil) }
                return try services(root, bytes)
            }
        } catch let error as YamlError {
            throw Unsupported("\(error)")
        }
    }

    private static func services(_ root: Node, _ bytes: [UInt8]) throws -> [(name: String, image: ServiceImage)] {
        var tree = ComposeTree(bytes)
        try tree.check(root)
        let top: Node.Mapping
        switch root {
        case .mapping(let mapping): top = mapping
        case .scalar(let scalar) where !(scalar.style == .plain && isNull(scalar.string)): throw Unsupported("not a mapping")
        default: throw Invalid(reason: nil)
        }
        try refuseMerge(top)
        guard let entry = own(top, "services") else { throw Invalid(reason: nil) }
        if ComposeTree.isAlias(entry.value, of: entry.key) { throw Unsupported("services is an alias") }
        guard case .mapping(let services) = entry.value else { throw Invalid(reason: nil) }
        try refuseMerge(services)
        var out: [(name: String, image: ServiceImage)] = []
        for (key, value) in services {
            guard case .scalar(let name) = key else { throw Unsupported("a complex key") }
            out.append((name.string, serviceImage(key, value, lastLineEnds: bytes.last == UInt8(ascii: "\n"))))
        }
        return out.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    private static func serviceImage(_ key: Node, _ value: Node, lastLineEnds: Bool) -> ServiceImage {
        if ComposeTree.isAlias(value, of: key) { return .notRead("a service is an alias") }
        guard case .mapping(let service) = value else { return .invalid }
        return image(of: service, lastLineEnds) ?? .none
    }

    private static func image(of mapping: Node.Mapping, _ lastLineEnds: Bool) -> ServiceImage? {
        let merged = own(mapping, "<<")?.value
        if let entry = own(mapping, "image") {
            if ComposeTree.isAlias(entry.value, of: entry.key) { return .notRead("an image is an alias") }
            guard case .scalar(let image) = entry.value else { return .invalid }
            if image.style == .literal || image.style == .folded, !lastLineEnds { return .notRead("a block scalar in a file whose last line does not end") }
            guard image.style == .plain else { return .image(image.string) }
            if isNull(image.string) { return merged == nil ? ServiceImage.none : .notRead("a merge key beside a null image") }
            return isString(image.string) ? .image(image.string) : .invalid
        }
        guard let merged else { return nil }
        let sources: [Node] = if case .sequence(let list) = merged { Array(list) } else { [merged] }
        for source in sources { if case .mapping(let m) = source, let found = image(of: m, lastLineEnds) { return found } }
        return nil
    }

    private static func own(_ mapping: Node.Mapping, _ name: String) -> (key: Node, value: Node)? {
        for (key, value) in mapping { if case .scalar(let s) = key, s.string.utf8.elementsEqual(name.utf8) { return (key, value) } }
        return nil
    }

    private static func refuseMerge(_ mapping: Node.Mapping) throws {
        if own(mapping, "<<") != nil { throw Unsupported("a merge key") }
    }

    static func isNull(_ plain: String) -> Bool { ["~", "null", "Null", "NULL", ""].contains(plain) }

    static func isString(_ plain: String) -> Bool {
        if isNull(plain) || ["true", "True", "TRUE", "false", "False", "FALSE"].contains(plain) { return false }
        guard let first = plain.utf8.first, "+-.0123456789".utf8.contains(first) else { return true }
        let unsigned = first == UInt8(ascii: "+") || first == UInt8(ascii: "-") ? plain.dropFirst() : Substring(plain)
        if [".inf", ".nan"].contains(Hex.foldASCII(String(unsigned))) { return false }
        return !plain.utf8.allSatisfy { "0123456789+-._:xXoObBeEtTzZ abcdefABCDEF".utf8.contains($0) }
    }
}

enum ComposeText {
    private static let lineFeed = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r"), space = UInt8(ascii: " ")
    private static let hash = UInt8(ascii: "#"), colon = UInt8(ascii: ":"), dash = UInt8(ascii: "-"), dot = UInt8(ascii: ".")

    static func check(_ text: [UInt8]) throws {
        if text.count > ComposeYAML.maxBytes { throw ComposeYAML.Unsupported("a file over the limit") }
        try checkCharacters(text)
        try checkMarkers(text)
        try checkKeys(text)
    }

    private static func checkCharacters(_ b: [UInt8]) throws {
        for (i, c) in b.enumerated() {
            switch c {
            case 0x09: throw ComposeYAML.Unsupported("a tab")
            case carriageReturn: if i + 1 >= b.count || b[i + 1] != lineFeed { throw ComposeYAML.Unsupported("a carriage return") }
            case lineFeed: break
            case 0..<0x20, 0x7F: throw ComposeYAML.Unsupported("a control character")
            case 0xC2 where b[i + 1] < 0xA0: throw ComposeYAML.Unsupported("a control character")
            case 0xE2 where b[i + 1] == 0x80 && (b[i + 2] == 0xA8 || b[i + 2] == 0xA9): throw ComposeYAML.Unsupported("a line or paragraph separator")
            case 0xEF where b[i + 1] == 0xBB && b[i + 2] == 0xBF: throw ComposeYAML.Unsupported("a byte order mark inside the text")
            case 0xEF where b[i + 1] == 0xBF && b[i + 2] >= 0xBE: throw ComposeYAML.Unsupported("a noncharacter")
            default: break
            }
        }
    }

    private static func checkMarkers(_ b: [UInt8]) throws {
        var start = 0, begun = false
        while start < b.count {
            let end = b[start...].firstIndex(of: lineFeed) ?? b.count
            let line = b[start..<end]
            if line.count > ComposeYAML.maxLineBytes { throw ComposeYAML.Unsupported("a line over the limit") }
            if line.first == UInt8(ascii: "%") { throw ComposeYAML.Unsupported("a directive") }
            if line.starts(with: [dash, dash, dash]) || line.starts(with: [dot, dot, dot]) {
                let rest = line.dropFirst(3)
                if rest.isEmpty || rest.first == space || rest.first == carriageReturn {
                    let after = rest.first { $0 != space }
                    let bare = after == nil || after == carriageReturn || after == hash
                    if begun || line.first == dot || !bare { throw ComposeYAML.Unsupported("a document marker") }
                    begun = true
                }
            }
            if let first = line.first(where: { $0 != space }), first != hash, first != carriageReturn { begun = true }
            start = end + 1
        }
    }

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
                    if b[end - 1] == colon || next < b.count && b[next] == colon { throw ComposeYAML.Unsupported("an alias as a key") }
                    aliasOnLine = true
                    i = end
                    continue
                }
            }
            if c == UInt8(ascii: "?"), opens, i + 1 == b.count || blank(b[i + 1]) { throw ComposeYAML.Unsupported("a complex key") }
            if aliasOnLine, c == UInt8(ascii: "]") || c == UInt8(ascii: "}") {
                var next = i + 1
                while next < b.count, b[next] == space { next += 1 }
                if next < b.count, b[next] == colon { throw ComposeYAML.Unsupported("a collection as a key") }
            }
            i += 1
        }
    }
}

struct ComposeTree {
    private var sizes: [Int: Int] = [:]
    private var anchors = Set<String>()
    private var named: [Int] = []
    private var nodes = 0, expanded = 0
    private var cursor: Cursor

    init(_ text: [UInt8]) { cursor = Cursor(text) }

    mutating func check(_ root: Node) throws {
        _ = try visit(root, 0, isKey: false, inFlow: false)
    }

    static func isAlias(_ value: Node, of key: Node) -> Bool {
        guard let v = value.mark, let k = key.mark else { return true }
        return (v.line, v.column) < (k.line, k.column)
    }

    private static func id(_ node: Node, _ mark: Mark) -> Int {
        let kind = switch node { case .scalar: 0; case .mapping: 1; case .sequence: 2; case .alias: 3 }
        return (mark.line << 32 | mark.column) << 2 | kind
    }

    private mutating func visit(_ node: Node, _ depth: Int, isKey: Bool, inFlow: Bool) throws -> Int {
        if depth > ComposeYAML.maxDepth { throw ComposeYAML.Unsupported("nesting") }
        guard let mark = node.mark else { throw ComposeYAML.Unsupported("a node without a place") }
        let id = node.anchor == nil ? nil : Self.id(node, mark)
        if let id, let size = sizes[id] {
            if isKey { throw ComposeYAML.Unsupported("an alias as a key") }
            named.append(id)
            expanded += size
            try limit()
            return size
        }
        nodes += 1
        try limit()
        if let anchor = node.anchor?.rawValue {
            // Refuse a repeated anchor: YAML readers bind it differently.
            guard anchor.utf8.allSatisfy(Cursor.isName), anchors.insert(anchor).inserted else { throw ComposeYAML.Unsupported("an anchor's name, or one given twice") }
        }
        try cursor.move(to: mark, anchored: node.anchor != nil)
        var size = 1
        switch node {
        case .scalar(let scalar):
            let tag = scalar.tag.description
            if !tag.isEmpty, tag != "tag:yaml.org,2002:str" || !isKey && scalar.style == .plain { throw ComposeYAML.Unsupported("a tag") }
            try cursor.checkScalar(scalar.style)
            if scalar.style == .plain, !isKey || inFlow { try checkPlain(scalar.string, inFlow) }
        case .sequence(let sequence):
            if !sequence.tag.description.isEmpty { throw ComposeYAML.Unsupported("a tag") }
            let flow = inFlow || cursor.isFlow
            if flow, !inFlow { try cursor.checkFlow() }
            for item in sequence { size += try visit(item, depth + 1, isKey: false, inFlow: flow) }
        case .mapping(let mapping):
            if !mapping.tag.description.isEmpty { throw ComposeYAML.Unsupported("a tag") }
            let flow = inFlow || cursor.isFlow
            if flow, !inFlow { try cursor.checkFlow() }
            var names = Set<[UInt8]>(), merged: Range<Int>?
            let first = named.count
            for (key, value) in mapping {
                guard case .scalar(let name) = key else { throw ComposeYAML.Unsupported("a complex key") }
                guard names.insert(Array(name.string.utf8)).inserted else { throw ComposeYAML.Unsupported("a key twice") }
                size += try visit(key, depth + 1, isKey: true, inFlow: flow)
                let before = named.count
                size += try visit(value, depth + 1, isKey: false, inFlow: flow)
                if name.string == "<<" {
                    try checkMerge(name, key, value)
                    merged = before..<named.count
                } else if name.style == .plain, !ComposeYAML.isString(name.string) {
                    throw ComposeYAML.Unsupported("a key that is not a string")
                }
            }
            if let merged { try checkMergedOnce(merged, in: first..<named.count) }
        case .alias: throw ComposeYAML.Unsupported("an alias")
        }
        if let id { sizes[id] = size }
        return size
    }

    private func limit() throws {
        if nodes + named.count > ComposeYAML.maxNodes { throw ComposeYAML.Unsupported("a file of too many parts") }
        if expanded > 1000, expanded > 20 * nodes { throw ComposeYAML.Unsupported("aliases that grow") }
    }

    private func checkPlain(_ text: String, _ inFlow: Bool) throws {
        if text == "<<" || text.utf8.first == UInt8(ascii: "?") || inFlow && text.utf8.contains(where: { "?\"'".utf8.contains($0) }) {
            throw ComposeYAML.Unsupported("a plain scalar the libraries do not read alike")
        }
    }

    private func checkMergedOnce(_ merged: Range<Int>, in mapping: Range<Int>) throws {
        let names = Set(named[merged])
        if named[mapping].count(where: { names.contains($0) }) != names.count { throw ComposeYAML.Unsupported("an alias merged and used again beside it") }
    }

    private func checkMerge(_ name: Node.Scalar, _ key: Node, _ value: Node) throws {
        guard name.style == .plain else { throw ComposeYAML.Unsupported("a quoted merge key") }
        switch value {
        case .mapping: return
        case .sequence(let list) where !Self.isAlias(value, of: key):
            for item in list { guard case .mapping = item else { throw ComposeYAML.Unsupported("a merge of something else") } }
        default: throw ComposeYAML.Unsupported("a merge of something else")
        }
    }

    private struct Cursor {
        private let b: [UInt8]
        private var at = 0, line = 1, column = 1
        private var start = 0
        init(_ text: [UInt8]) { b = text }

        static func isName(_ c: UInt8) -> Bool { "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-".utf8.contains(c) }
        private static let hash = UInt8(ascii: "#"), quote = UInt8(ascii: "\""), apostrophe = UInt8(ascii: "'"), backslash = UInt8(ascii: "\\")
        private static let misplaced = ComposeYAML.Unsupported("a node that is not where the library says")
        private static let comment = ComposeYAML.Unsupported("a comment without a space before it")

        mutating func move(to mark: Mark, anchored: Bool) throws {
            while (line, column) < (mark.line, mark.column) {
                guard at < b.count else { throw Self.misplaced }
                if b[at] == 0x0A { line += 1; column = 1 } else { column += 1 }
                at += 1
                while at < b.count, b[at] & 0xC0 == 0x80 { at += 1 }
            }
            guard (line, column) == (mark.line, mark.column) else { throw Self.misplaced }
            start = at
            if start < b.count, b[start] == UInt8(ascii: "!") { throw ComposeYAML.Unsupported("a tag") }
            guard anchored else { return }
            guard start < b.count, b[start] == UInt8(ascii: "&") else { throw Self.misplaced }
            start += 1
            while start < b.count, Self.isName(b[start]) { start += 1 }
            if start < b.count, !" \r\n,]}".utf8.contains(b[start]) { throw ComposeYAML.Unsupported("an anchor's name") }
            while start < b.count {
                if b[start] == Self.hash { while start < b.count, b[start] != 0x0A { start += 1 } } else if " \r\n".utf8.contains(b[start]) { start += 1 } else { break }
            }
            if start < b.count, b[start] == UInt8(ascii: "!") { throw ComposeYAML.Unsupported("a tag") }
        }

        var isFlow: Bool { start < b.count && (b[start] == UInt8(ascii: "[") || b[start] == UInt8(ascii: "{")) }

        func checkScalar(_ style: Node.Scalar.Style) throws {
            func opens(_ characters: String) throws { guard start < b.count, characters.utf8.contains(b[start]) else { throw Self.misplaced } }
            var i = start + 1
            switch style {
            case .doubleQuoted:
                try opens("\"")
                while i < b.count, b[i] != Self.quote {
                    if b[i] == Self.backslash {
                        i += 1
                        if i < b.count, "/LP".utf8.contains(b[i]) { throw ComposeYAML.Unsupported("an escape the libraries do not read alike") }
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
            guard style == .doubleQuoted || style == .singleQuoted else { return }
            while i < b.count, b[i] == 0x20 { i += 1 }
            if i < b.count, !"\r\n#,]}:".utf8.contains(b[i]) { throw ComposeYAML.Unsupported("text after a closing quote") }
        }

        private func checkBlock(from header: Int) throws {
            var i = header, deepest = 0
            while i < b.count, b[i] != 0x0A { i += 1 }
            while i < b.count {
                i += 1
                var indent = 0
                while i < b.count, b[i] == 0x20 { indent += 1; i += 1 }
                if i < b.count, b[i] != 0x0A, b[i] != 0x0D {
                    if indent < deepest { throw ComposeYAML.Unsupported("blank lines indented further than their block") }
                    return
                }
                deepest = max(deepest, indent)
                while i < b.count, b[i] != 0x0A { i += 1 }
            }
        }

        private func checkIndent(of line: Int, over indent: Int) throws {
            var i = line
            while i < b.count, b[i] == 0x20 { i += 1 }
            if i - line > indent { return }
            while i < b.count, "]}, ".utf8.contains(b[i]) { i += 1 }
            if i < b.count, !"\r\n#".utf8.contains(b[i]) { throw ComposeYAML.Unsupported("a flow collection that goes on at the indentation it began at") }
        }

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
                            if b[i] == 0x0A { throw ComposeYAML.Unsupported("a quoted scalar of a flow collection over several lines") }
                            i += c == Self.quote && b[i] == Self.backslash ? 2 : 1
                        }
                    }
                case Self.hash:
                    if previous == 0x20 || previous == 0x0A { while i < b.count, b[i] != 0x0A { i += 1 }; continue }
                    if "[]{},\"'".utf8.contains(previous) { throw Self.comment }
                case UInt8(ascii: ":"):
                    if previous != Self.quote, previous != Self.apostrophe, i + 1 < b.count, "[]{},\"'".utf8.contains(b[i + 1]) { throw ComposeYAML.Unsupported("a key without a space after its colon") }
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
}
