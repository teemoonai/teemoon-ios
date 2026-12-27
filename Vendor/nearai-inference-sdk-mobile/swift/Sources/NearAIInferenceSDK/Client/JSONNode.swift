import Foundation

/// A JSON value for request and reply members the typed API does not name.
public enum JSONNode: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(JSONNumber)
    case string(String)
    case array([JSONNode])
    case object([String: JSONNode])

    public static let maxDepth = 64

    public init(data: Data) throws {
        guard let value = GoJSON.parse([UInt8](data)) else { throw NearAIError(.apiInvalidJSON) }
        try self.init(checked: value)
    }

    init(checked value: JSONValue) throws {
        guard Self.fits(value) else { throw NearAIError(.apiInvalidJSON, details: ["reason": .string("nested deeper than \(Self.maxDepth)")]) }
        self.init(value)
    }

    static func fits(_ value: JSONValue, levels: Int = maxDepth) -> Bool {
        var level = [value]
        var depth = 0
        while true {
            var next: [JSONValue] = []
            var containers = false
            for item in level {
                switch item {
                case .array(let a): containers = true; next.append(contentsOf: a.items)
                case .object(let o): containers = true; next.append(contentsOf: o.fields.values)
                default: break
                }
            }
            if !containers { return true }
            depth += 1
            if depth > levels { return false }
            level = next
        }
    }

    init?(_ value: JSONValue, levels: Int) {
        guard Self.fits(value, levels: levels) else { return nil }
        self.init(value)
    }

    public func data() -> Data { Data(GoJSON.encode(goValue)) }

    public var stringValue: String? { if case .string(let s) = self { s } else { nil } }
    public var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var intValue: Int? { if case .number(let n) = self { n.intValue } else { nil } }
    public var doubleValue: Double? { if case .number(let n) = self { n.doubleValue } else { nil } }
    public var arrayValue: [JSONNode]? { if case .array(let a) = self { a } else { nil } }
    public var objectValue: [String: JSONNode]? { if case .object(let o) = self { o } else { nil } }
    public var isNull: Bool { self == .null }

    public subscript(name: String) -> JSONNode? { objectValue?[name] }

    public subscript(index: Int) -> JSONNode? {
        guard let items = arrayValue, items.indices.contains(index) else { return nil }
        return items[index]
    }

    private init(_ value: JSONValue) {
        switch value {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .number(let text): self = .number(JSONNumber(unchecked: text))
        case .string(let s): self = .string(s)
        case .array(let a): self = .array(a.items.map(JSONNode.init))
        case .object(let o):
            var members: [String: JSONNode] = [:]
            for (name, member) in o.fields { members[String(decoding: name, as: UTF8.self)] = JSONNode(member) }
            self = .object(members)
        }
    }

    var goValue: JSONValue {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .number(let n): return .number(n.text)
        case .string(let s): return .string(s)
        case .array(let a): return .array(JSONArray(a.map(\.goValue)))
        case .object(let o):
            let object = JSONObject()
            for (name, member) in o { object[name] = member.goValue }
            return .object(object)
        }
    }
}

/// A JSON number, kept as its text.
public struct JSONNumber: Sendable, Hashable, CustomStringConvertible {
    public let text: String

    public init?(text: String) {
        guard case .number? = GoJSON.parse(Array(text.utf8)) else { return nil }
        self.text = text
    }

    public init(_ value: Int) { text = String(value) }

    public init(_ value: Double) {
        if !value.isFinite {
            text = "0"
        } else if value == value.rounded(), abs(value) < 1e15 {
            text = String(Int64(value))
        } else {
            text = "\(value)"
        }
    }

    init(unchecked text: String) { self.text = text }

    public var intValue: Int? { Int(text) }
    public var doubleValue: Double? { Double(text) }
    public var description: String { text }
}

extension JSONNode: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(JSONNumber(value)) }
    public init(floatLiteral value: Double) { self = .number(JSONNumber(value)) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONNode...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONNode)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

extension JSONNode {
    func string(_ name: String) -> String? { self[name]?.stringValue }
    func int(_ name: String) -> Int? { self[name]?.intValue }
    func list(_ name: String) -> [JSONNode] { self[name]?.arrayValue ?? [] }
}

struct RequestBody {
    var members: [String: JSONNode] = [:]

    mutating func set(_ name: String, _ value: JSONNode?) {
        if let value { members[name] = value }
    }
    mutating func set(_ name: String, _ value: String?) { set(name, value.map(JSONNode.string)) }
    mutating func set(_ name: String, _ value: Int?) { set(name, value.map { JSONNode.number(JSONNumber($0)) }) }
    mutating func set(_ name: String, _ value: Double?) { set(name, value.map { JSONNode.number(JSONNumber($0)) }) }
    mutating func set(_ name: String, _ value: Bool?) { set(name, value.map(JSONNode.bool)) }
    mutating func set(_ name: String, _ value: [JSONNode]?) { set(name, value.map(JSONNode.array)) }
    mutating func set(_ name: String, _ value: [String]?) { set(name, value.map { JSONNode.array($0.map(JSONNode.string)) }) }

    func data(extra: [String: JSONNode]) -> Data {
        JSONNode.object(members.merging(extra, uniquingKeysWith: { _, extra in extra })).data()
    }
}
