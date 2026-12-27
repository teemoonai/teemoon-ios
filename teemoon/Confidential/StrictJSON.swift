//
//  StrictJSON.swift
//  teemoon
//
//  A dstack manifest, read by Foundation's JSONDecoder. It decodes every value, so that a number, an escape or a control character JSON
//  doesn't have is refused wherever it stands. Three things the decoder lets pass are refused here, for one answer on both apps:
//  - A name twice. The decoder keeps the first. dstack's setup (serde_json) refuses that for the names it knows, and `pre_launch_script`
//    is none of them; `app-compose.sh` then runs what jq reads, the last. An empty script in front would hide the one that runs.
//  - A comma at the end (no dstack reader takes one) and more than 64 levels.
//

import Foundation

indirect enum StrictJSON: Decodable, Sendable {
    case object([String: StrictJSON]), array([StrictJSON]), string(String), number(Double), bool(Bool), null

    struct Refused: Error {}

    /// nil for a text whose first character, after JSON's own white space, is no brace: that is no manifest. Throws for one that isn't read.
    static func manifest(_ text: String) throws -> StrictJSON? {
        try text.utf8.first { !" \t\r\n".utf8.contains($0) } == UInt8(ascii: "{") ? StrictJSON(text) : nil
    }

    init(_ text: String) throws {
        self = try JSONDecoder().decode(StrictJSON.self, from: Data(text.utf8))
        guard Self.membersWritten(text) == members else { throw Refused() }
    }

    init(from decoder: any Decoder) throws {
        guard decoder.codingPath.count <= 64 else { throw Refused() }
        if let object = try? decoder.container(keyedBy: Name.self) {
            self = .object(try Dictionary(uniqueKeysWithValues: object.allKeys.map { ($0.stringValue, try object.decode(StrictJSON.self, forKey: $0)) }))
        } else if var array = try? decoder.unkeyedContainer() {
            var items: [StrictJSON] = []
            while !array.isAtEnd { items.append(try array.decode(StrictJSON.self)) }
            self = .array(items)
        } else {
            let one = try decoder.singleValueContainer()
            if one.decodeNil() { self = .null } else if let bool = try? one.decode(Bool.self) { self = .bool(bool) }
            else if let text = try? one.decode(String.self) { self = .string(text) } else { self = .number(try one.decode(Double.self)) }
        }
    }

    private struct Name: CodingKey {
        let stringValue: String, intValue: Int? = nil
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// How many members the text writes: the colons outside its strings. nil for a comma before a closing bracket, and for a zero byte,
    /// by which the decoder would take the text for UTF-16.
    private static func membersWritten(_ text: String) -> Int? {
        var count = 0, inString = false, escaped = false, before: UInt8 = 0
        for c in text.utf8 {
            if c == 0 { return nil }
            if inString {
                if escaped { escaped = false } else if c == UInt8(ascii: "\\") { escaped = true } else if c == UInt8(ascii: "\"") { inString = false }
            } else if !" \t\r\n".utf8.contains(c) {
                if c == UInt8(ascii: "\"") { inString = true } else if c == UInt8(ascii: ":") { count += 1 }
                if before == UInt8(ascii: ","), "}]".utf8.contains(c) { return nil }
                before = c
            }
        }
        return count
    }

    private var members: Int {
        switch self {
        case .object(let all): all.values.reduce(all.count) { $0 + $1.members }
        case .array(let items): items.reduce(0) { $0 + $1.members }
        default: 0
        }
    }

    /// The object's own member.
    subscript(name: String) -> StrictJSON? { if case .object(let all) = self { all[name] } else { nil } }

    var text: String? { if case .string(let text) = self { text } else { nil } }

    /// Every text in it by the names' order, the names left out; `except` leaves out one member of its own.
    func texts(except: String? = nil) -> [String] {
        switch self {
        case .object(let all): all.filter { $0.key != except }.sorted { $0.key < $1.key }.flatMap { $0.value.texts() }
        case .array(let items): items.flatMap { $0.texts() }
        case .string(let text): [text]
        default: []
        }
    }
}
