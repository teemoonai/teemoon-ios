import Foundation

/// JSON as Go's `any` holds it, with numbers kept as text.
enum JSONValue: Equatable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array(JSONArray)
    case object(JSONObject)

    var stringOrNil: String? { if case .string(let s) = self { s } else { nil } }
    var objectOrNil: JSONObject? { if case .object(let o) = self { o } else { nil } }
    var arrayOrNil: JSONArray? { if case .array(let a) = self { a } else { nil } }
    var isNull: Bool { if case .null = self { true } else { false } }

    static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case (.bool(let x), .bool(let y)): return x == y
        case (.number(let x), .number(let y)): return sameBytes(x, y)
        case (.string(let x), .string(let y)): return sameBytes(x, y)
        case (.array(let x), .array(let y)): return x.items == y.items
        case (.object(let x), .object(let y)): return x.fields == y.fields
        default: return false
        }
    }
}

extension JSONValue {
    var isContainer: Bool {
        switch self {
        case .array, .object: true
        default: false
        }
    }

    static func releaseInALoop(_ values: inout [JSONValue]) {
        guard values.contains(where: \.isContainer) else { return }
        var pending = values
        values = []
        while !pending.isEmpty { takeChildrenIfLast(pending.removeLast(), into: &pending) }
    }

    private static func takeChildrenIfLast(_ value: consuming JSONValue, into pending: inout [JSONValue]) {
        var array: JSONArray?
        var object: JSONObject?
        switch consume value {
        case .array(let a): array = a
        case .object(let o): object = o
        default: return
        }
        if isKnownUniquelyReferenced(&array), let last = array {
            var children: [JSONValue] = []
            swap(&children, &last.items)
            pending.append(contentsOf: children)
        } else if isKnownUniquelyReferenced(&object), let last = object {
            pending.append(contentsOf: last.fields.values)
            last.fields = [:]
        }
    }
}

func sameBytes(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

final class JSONArray {
    var items: [JSONValue]
    init(_ items: [JSONValue] = []) { self.items = items }
    deinit { JSONValue.releaseInALoop(&items) }
}

final class JSONObject {
    var fields: [[UInt8]: JSONValue]
    init(_ fields: [[UInt8]: JSONValue] = [:]) { self.fields = fields }
    deinit {
        guard fields.values.contains(where: \.isContainer) else { return }
        var children = Array(fields.values)
        fields = [:]
        JSONValue.releaseInALoop(&children)
    }

    subscript(name: String) -> JSONValue? {
        get { fields[Array(name.utf8)] }
        set { fields[Array(name.utf8)] = newValue }
    }

    func has(_ name: String) -> Bool { fields[Array(name.utf8)] != nil }

    func nonNull(_ name: String) -> JSONValue? {
        guard let v = self[name], !v.isNull else { return nil }
        return v
    }
}

enum Utf8 {
    static func sequenceLength(_ b: [UInt8], _ at: Int, end: Int? = nil) -> Int {
        let end = end ?? b.count
        let first = b[at]
        if first < 0x80 { return 1 }
        let length: Int
        var low: UInt8 = 0x80
        var high: UInt8 = 0xbf
        switch first {
        case 0xc2...0xdf: length = 2
        case 0xe0: length = 3; low = 0xa0
        case 0xe1...0xec, 0xee, 0xef: length = 3
        case 0xed: length = 3; high = 0x9f
        case 0xf0: length = 4; low = 0x90
        case 0xf1...0xf3: length = 4
        case 0xf4: length = 4; high = 0x8f
        default: return 0
        }
        if at + length > end { return 0 }
        let second = b[at + 1]
        if second < low || second > high { return 0 }
        if length > 2 {
            for i in 2..<length where b[at + i] < 0x80 || b[at + i] > 0xbf { return 0 }
        }
        return length
    }

    static func isValid(_ b: [UInt8]) -> Bool {
        var at = 0
        while at < b.count {
            let n = sequenceLength(b, at)
            if n == 0 { return false }
            at += n
        }
        return true
    }

    static func codePoint(_ b: [UInt8], _ at: Int, _ length: Int) -> UInt32 {
        switch length {
        case 1: return UInt32(b[at])
        case 2: return UInt32(b[at] & 0x1f) << 6 | UInt32(b[at + 1] & 0x3f)
        case 3: return UInt32(b[at] & 0x0f) << 12 | UInt32(b[at + 1] & 0x3f) << 6 | UInt32(b[at + 2] & 0x3f)
        default:
            return UInt32(b[at] & 0x07) << 18 | UInt32(b[at + 1] & 0x3f) << 12 | UInt32(b[at + 2] & 0x3f) << 6 | UInt32(b[at + 3] & 0x3f)
        }
    }

    static func decode(_ b: [UInt8]) -> String? { isValid(b) ? String(decoding: b, as: UTF8.self) : nil }

    static func isGoSpace(_ codePoint: UInt32) -> Bool {
        switch codePoint {
        case 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000: return true
        default: return codePoint >= 0x2000 && codePoint <= 0x200a
        }
    }

    static func isBlank(_ b: [UInt8]) -> Bool {
        var at = 0
        while at < b.count {
            let n = sequenceLength(b, at)
            if n == 0 || !isGoSpace(codePoint(b, at, n)) { return false }
            at += n
        }
        return true
    }

    static func trimGoSpace(_ s: String) -> String {
        var scalars = Substring.UnicodeScalarView(s.unicodeScalars)
        while let first = scalars.first, isGoSpace(first.value) { scalars.removeFirst() }
        while let last = scalars.last, isGoSpace(last.value) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }
}

protocol JSONOutput {
    mutating func open(isObject: Bool, start: Int)
    mutating func close(end: Int)
    mutating func name(_ name: String, start: Int, end: Int)
    mutating func string(_ value: String, start: Int, end: Int)
    mutating func number(_ text: ArraySlice<UInt8>)
    mutating func literal(_ value: JSONValue, start: Int, end: Int)
}

/// Reads and writes JSON as Go's encoding/json does, so re-encoded bytes match those that were signed.
enum GoJSON {
    static let maxDepth = 512

    @TaskLocal static var onRead: (@Sendable (_ bytes: Int) -> Void)?

    static func parse(_ bytes: [UInt8], coerceInvalidUTF8: Bool = false) -> JSONValue? {
        readInto(TreeOutput(), bytes, coerceInvalidUTF8: coerceInvalidUTF8)?.result
    }

    static func read(_ bytes: [UInt8]) -> RawJSON? {
        readInto(RawJSON.TapeOutput(), bytes, coerceInvalidUTF8: true).map { RawJSON(tape: RawJSON.Tape(text: bytes, $0), node: 0) }
    }

    private static func readInto<Output: JSONOutput>(_ output: Output, _ bytes: [UInt8], coerceInvalidUTF8: Bool) -> Output? {
        var parser = Parser(b: bytes, coerce: coerceInvalidUTF8, out: output)
        do {
            parser.skipSpace()
            try parser.value()
            parser.skipSpace()
            return parser.at == bytes.count ? parser.out : nil
        } catch {
            return nil
        }
    }

    static func parseObject(_ bytes: [UInt8]) -> JSONObject? { parse(bytes)?.objectOrNil }

    static func rawMembers(_ bytes: [UInt8]) -> [(name: String, value: ArraySlice<UInt8>)]? {
        read(bytes)?.members()?.map { ($0.name, $0.value.bytes) }
    }

    static func rawElements(_ bytes: [UInt8]) -> [ArraySlice<UInt8>]? { read(bytes)?.elements()?.map(\.bytes) }

    static func encode(_ value: JSONValue) -> [UInt8] {
        var out: [UInt8] = []
        write(value, &out)
        return out
    }

    private struct Writing {
        var items: [JSONValue] = []
        var keys: [[UInt8]]?
        var fields: [[UInt8]: JSONValue] = [:]
        var written = 0
    }

    // Loop instead of recursing: deep nesting must be writable on a small stack.
    private static func write(_ value: JSONValue, _ out: inout [UInt8]) {
        var writing: [Writing] = []
        var next: JSONValue? = value
        while true {
            if let value = next {
                next = nil
                switch value {
                case .null: out.append(contentsOf: Array("null".utf8))
                case .bool(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
                case .number(let text): out.append(contentsOf: Array(text.utf8))
                case .string(let s): writeString(Array(s.utf8), &out)
                case .array(let a):
                    out.append(UInt8(ascii: "["))
                    writing.append(Writing(items: a.items))
                case .object(let o):
                    out.append(UInt8(ascii: "{"))
                    writing.append(Writing(keys: o.fields.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }), fields: o.fields))
                }
            }
            guard !writing.isEmpty else { return }
            let top = writing.count - 1
            let index = writing[top].written
            if let keys = writing[top].keys {
                if index < keys.count {
                    if index > 0 { out.append(UInt8(ascii: ",")) }
                    writeString(keys[index], &out)
                    out.append(UInt8(ascii: ":"))
                    next = writing[top].fields[keys[index]]
                    writing[top].written += 1
                } else {
                    out.append(UInt8(ascii: "}"))
                    writing.removeLast()
                }
            } else if index < writing[top].items.count {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                next = writing[top].items[index]
                writing[top].written += 1
            } else {
                out.append(UInt8(ascii: "]"))
                writing.removeLast()
            }
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func writeString(_ s: [UInt8], _ out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        var i = 0
        while i < s.count {
            let c = s[i]
            switch c {
            case UInt8(ascii: "\""): out.append(contentsOf: [0x5c, 0x22])
            case UInt8(ascii: "\\"): out.append(contentsOf: [0x5c, 0x5c])
            case 0x08: out.append(contentsOf: [0x5c, UInt8(ascii: "b")])
            case 0x0c: out.append(contentsOf: [0x5c, UInt8(ascii: "f")])
            case 0x0a: out.append(contentsOf: [0x5c, UInt8(ascii: "n")])
            case 0x0d: out.append(contentsOf: [0x5c, UInt8(ascii: "r")])
            case 0x09: out.append(contentsOf: [0x5c, UInt8(ascii: "t")])
            case 0..<0x20, UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "&"):
                out.append(contentsOf: Array("\\u00".utf8))
                out.append(hexDigits[Int(c >> 4)])
                out.append(hexDigits[Int(c & 15)])
            case 0xe2 where i + 2 < s.count && s[i + 1] == 0x80 && (s[i + 2] == 0xa8 || s[i + 2] == 0xa9):
                out.append(contentsOf: Array((s[i + 2] == 0xa8 ? "\\u2028" : "\\u2029").utf8))
                i += 2
            default: out.append(c)
            }
            i += 1
        }
        out.append(UInt8(ascii: "\""))
    }

    private struct Invalid: Error {}

    struct TreeOutput: JSONOutput {
        private struct Open {
            let isObject: Bool
            var items: [JSONValue] = []
            var fields: [[UInt8]: JSONValue] = [:]
            var key: [UInt8] = []
        }

        private var open: [Open] = []

        private(set) var result: JSONValue?

        private mutating func put(_ value: JSONValue) {
            if open.isEmpty {
                result = value
                return
            }
            let top = open.count - 1
            if open[top].isObject {
                open[top].fields[open[top].key] = value
            } else {
                open[top].items.append(value)
            }
        }

        mutating func open(isObject: Bool, start: Int) { open.append(Open(isObject: isObject)) }

        mutating func close(end: Int) {
            let closed = open.removeLast()
            put(closed.isObject ? .object(JSONObject(closed.fields)) : .array(JSONArray(closed.items)))
        }

        mutating func name(_ name: String, start: Int, end: Int) { open[open.count - 1].key = Array(name.utf8) }
        mutating func string(_ value: String, start: Int, end: Int) { put(.string(value)) }
        mutating func number(_ text: ArraySlice<UInt8>) { put(.number(String(decoding: text, as: UTF8.self))) }
        mutating func literal(_ value: JSONValue, start: Int, end: Int) { put(value) }
    }

    private struct Parser<Output: JSONOutput> {
        let b: [UInt8]
        let coerce: Bool
        var out: Output
        var at = 0

        init(b: [UInt8], coerce: Bool, out: Output) {
            self.b = b
            self.coerce = coerce
            self.out = out
            GoJSON.onRead?(b.count)
        }

        mutating func skipSpace() {
            while at < b.count, b[at] == 0x20 || b[at] == 0x09 || b[at] == 0x0a || b[at] == 0x0d { at += 1 }
        }

        // Loop instead of recursing: deep nesting must parse on a small stack.
        mutating func value() throws {
            var open: [Bool] = []
            while true {
                guard at < b.count else { throw Invalid() }
                let start = at
                switch b[at] {
                case UInt8(ascii: "{"):
                    if open.count + 1 > GoJSON.maxDepth { throw Invalid() }
                    out.open(isObject: true, start: start)
                    at += 1
                    skipSpace()
                    if at < b.count, b[at] == UInt8(ascii: "}") {
                        at += 1
                        out.close(end: at)
                    } else {
                        open.append(true)
                        try key()
                        continue
                    }
                case UInt8(ascii: "["):
                    if open.count + 1 > GoJSON.maxDepth { throw Invalid() }
                    out.open(isObject: false, start: start)
                    at += 1
                    skipSpace()
                    if at < b.count, b[at] == UInt8(ascii: "]") {
                        at += 1
                        out.close(end: at)
                    } else {
                        open.append(false)
                        continue
                    }
                case UInt8(ascii: "\""):
                    let text = try string()
                    out.string(text, start: start, end: at)
                case UInt8(ascii: "t"): try literal("true", .bool(true))
                case UInt8(ascii: "f"): try literal("false", .bool(false))
                case UInt8(ascii: "n"): try literal("null", .null)
                default:
                    try number()
                    out.number(b[start..<at])
                }
                while true {
                    guard let isObject = open.last else { return }
                    skipSpace()
                    guard at < b.count else { throw Invalid() }
                    if b[at] == UInt8(ascii: ",") {
                        at += 1
                        if isObject { try key() } else { skipSpace() }
                        break
                    } else if b[at] == (isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")) {
                        at += 1
                        open.removeLast()
                        out.close(end: at)
                    } else {
                        throw Invalid()
                    }
                }
            }
        }

        private mutating func key() throws {
            skipSpace()
            guard at < b.count, b[at] == UInt8(ascii: "\"") else { throw Invalid() }
            let start = at
            let key = try string()
            out.name(key, start: start, end: at)
            skipSpace()
            guard at < b.count, b[at] == UInt8(ascii: ":") else { throw Invalid() }
            at += 1
            skipSpace()
        }

        private mutating func literal(_ text: String, _ value: JSONValue) throws {
            let t = Array(text.utf8)
            guard at + t.count <= b.count, Array(b[at..<(at + t.count)]) == t else { throw Invalid() }
            at += t.count
            out.literal(value, start: at - t.count, end: at)
        }

        private mutating func digits() -> Int {
            let start = at
            while at < b.count, b[at] >= 0x30, b[at] <= 0x39 { at += 1 }
            return at - start
        }

        private mutating func number() throws {
            if at < b.count, b[at] == UInt8(ascii: "-") { at += 1 }
            guard at < b.count else { throw Invalid() }
            if b[at] == UInt8(ascii: "0") {
                at += 1
            } else if digits() == 0 {
                throw Invalid()
            }
            if at < b.count, b[at] == UInt8(ascii: ".") {
                at += 1
                if digits() == 0 { throw Invalid() }
            }
            if at < b.count, b[at] == UInt8(ascii: "e") || b[at] == UInt8(ascii: "E") {
                at += 1
                if at < b.count, b[at] == UInt8(ascii: "+") || b[at] == UInt8(ascii: "-") { at += 1 }
                if digits() == 0 { throw Invalid() }
            }
        }

        private mutating func hex4() -> UInt32? {
            guard at + 4 <= b.count else { return nil }
            var v: UInt32 = 0
            for i in 0..<4 {
                let c = b[at + i]
                let d: UInt8
                switch c {
                case 0x30...0x39: d = c - 0x30
                case 0x61...0x66: d = c - 0x61 + 10
                case 0x41...0x46: d = c - 0x41 + 10
                default: return nil
                }
                v = v << 4 | UInt32(d)
            }
            at += 4
            return v
        }

        private static func append(_ scalar: UInt32, to out: inout [UInt8]) {
            guard let s = Unicode.Scalar(scalar) else {
                out.append(contentsOf: [0xef, 0xbf, 0xbd])
                return
            }
            out.append(contentsOf: Array(String(Character(s)).utf8))
        }

        private mutating func string() throws -> String {
            at += 1
            var out: [UInt8] = []
            while true {
                guard at < b.count else { throw Invalid() }
                let c = b[at]
                if c == UInt8(ascii: "\"") {
                    at += 1
                    return String(decoding: out, as: UTF8.self)
                }
                if c < 0x20 { throw Invalid() }
                if c == UInt8(ascii: "\\") {
                    at += 1
                    guard at < b.count else { throw Invalid() }
                    let e = b[at]
                    at += 1
                    switch e {
                    case UInt8(ascii: "\""): out.append(0x22)
                    case UInt8(ascii: "\\"): out.append(0x5c)
                    case UInt8(ascii: "/"): out.append(0x2f)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0c)
                    case UInt8(ascii: "n"): out.append(0x0a)
                    case UInt8(ascii: "r"): out.append(0x0d)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        guard let unit = hex4() else { throw Invalid() }
                        if unit >= 0xd800 && unit <= 0xdfff {
                            // An unpaired surrogate becomes U+FFFD, as in Go.
                            var paired = false
                            if unit < 0xdc00, at + 6 <= b.count, b[at] == UInt8(ascii: "\\"), b[at + 1] == UInt8(ascii: "u") {
                                let saved = at
                                at += 2
                                if let low = hex4(), low >= 0xdc00, low <= 0xdfff {
                                    Self.append(0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00), to: &out)
                                    paired = true
                                } else {
                                    at = saved
                                }
                            }
                            if !paired { out.append(contentsOf: [0xef, 0xbf, 0xbd]) }
                        } else {
                            Self.append(unit, to: &out)
                        }
                    default: throw Invalid()
                    }
                } else if c < 0x80 {
                    let start = at
                    repeat { at += 1 } while at < b.count && b[at] >= 0x20 && b[at] < 0x80 && b[at] != UInt8(ascii: "\"") && b[at] != UInt8(ascii: "\\")
                    out.append(contentsOf: b[start..<at])
                } else {
                    let n = Utf8.sequenceLength(b, at)
                    if n == 0 {
                        if !coerce { throw Invalid() }
                        out.append(contentsOf: [0xef, 0xbf, 0xbd])
                        at += 1
                    } else {
                        out.append(contentsOf: b[at..<(at + n)])
                        at += n
                    }
                }
            }
        }
    }
}
