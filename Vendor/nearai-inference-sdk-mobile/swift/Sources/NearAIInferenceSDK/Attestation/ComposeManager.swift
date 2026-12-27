// Ported from nearai/inference-sdk go/compose_manager.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// One entry of the Compose Manager's action log.
public struct ComposeManagerAction: Sendable, Equatable {
    public enum Value: Sendable, Equatable {
        case string(String)
        case strings([String])
    }

    private var members: [[UInt8]: Value]

    public var fields: [String: Value] {
        var out: [String: Value] = [:]
        for name in members.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) { out[String(decoding: name, as: UTF8.self)] = members[name] }
        return out
    }

    public init(fields: [String: Value]) {
        members = [:]
        for (name, value) in fields { members[Array(name.utf8)] = value }
    }

    init(members: [[UInt8]: Value]) {
        self.members = members
    }

    public subscript(name: String) -> Value? { members[Array(name.utf8)] }

    private func string(_ name: String) -> String? {
        if case .string(let text)? = self[name] { return text }
        return nil
    }

    public var action: String? { string("action") }
    public var timestamp: String? { string("timestamp") }
    public var image: String? { string("image") }
    public var commit: String? { string("commit") }
    public var file: String? { string("file") }
    public var fileSHA256: String? { string("file_sha256") }
    public var services: [String]? {
        if case .strings(let list)? = self["services"] { return list }
        return nil
    }

    static let stringMembers: Set<[UInt8]> = Set(["action", "timestamp", "image", "commit", "file", "file_sha256"].map { Array($0.utf8) })

    var isWellFormed: Bool {
        for (name, value) in members {
            switch value {
            case .string: if name == Array("services".utf8) { return false }
            case .strings: if ComposeManagerAction.stringMembers.contains(name) { return false }
            }
        }
        return action != nil && timestamp != nil
    }

    static func decode(_ raw: RawJSON) -> ComposeManagerAction? {
        var last: [[UInt8]: RawJSON] = [:]
        if !raw.isNull {
            guard let members = raw.members() else { return nil }
            for (name, value) in members {
                // Go checks every member, including ones that a repeated name replaces.
                if value.holdsNumberOutsideFloat64 { return nil }
                last[Array(name.utf8)] = value
            }
        }
        var fields: [[UInt8]: Value] = [:]
        for (key, value) in last {
            if let text = value.string {
                fields[key] = .string(text)
            } else {
                guard let items = value.elements() else { return nil }
                var strings: [String] = []
                for item in items {
                    guard let text = item.string else { return nil }
                    strings.append(text)
                }
                fields[key] = .strings(strings)
            }
        }
        let action = ComposeManagerAction(members: fields)
        return action.isWellFormed ? action : nil
    }

    static func canonicalString(_ text: String, into out: inout [UInt8]) {
        out.append(0x22)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22, 0x5c: out.append(contentsOf: [0x5c, UInt8(scalar.value)])
            case 0x08: out.append(contentsOf: Array("\\b".utf8))
            case 0x0c: out.append(contentsOf: Array("\\f".utf8))
            case 0x0a: out.append(contentsOf: Array("\\n".utf8))
            case 0x0d: out.append(contentsOf: Array("\\r".utf8))
            case 0x09: out.append(contentsOf: Array("\\t".utf8))
            case 0..<0x20:
                let digits = Array("0123456789abcdef".utf8)
                out.append(contentsOf: Array("\\u00".utf8))
                out.append(digits[Int(scalar.value >> 4)])
                out.append(digits[Int(scalar.value & 15)])
            default: out.append(contentsOf: Array(String(scalar).utf8))
            }
        }
        out.append(0x22)
    }

    static func canonical(_ actions: [ComposeManagerAction]) -> [UInt8]? {
        var out: [UInt8] = [UInt8(ascii: "[")]
        for (i, action) in actions.enumerated() {
            guard action.isWellFormed else { return nil }
            if i > 0 { out.append(UInt8(ascii: ",")) }
            out.append(UInt8(ascii: "{"))
            let names = action.members.keys.sorted { $0.lexicographicallyPrecedes($1) }
            for (j, name) in names.enumerated() {
                if j > 0 { out.append(UInt8(ascii: ",")) }
                canonicalString(String(decoding: name, as: UTF8.self), into: &out)
                out.append(UInt8(ascii: ":"))
                switch action.members[name] {
                case .string(let text)?: canonicalString(text, into: &out)
                case .strings(let list)?:
                    out.append(UInt8(ascii: "["))
                    for (k, text) in list.enumerated() {
                        if k > 0 { out.append(UInt8(ascii: ",")) }
                        canonicalString(text, into: &out)
                    }
                    out.append(UInt8(ascii: "]"))
                case nil: break
                }
            }
            out.append(UInt8(ascii: "}"))
        }
        out.append(UInt8(ascii: "]"))
        return out
    }
}

/// The Compose Manager's actions, authenticated by its own quote.
public struct VerifiedComposeManagerAttestation: Sendable, Equatable {
    public let actions: [ComposeManagerAction]
    public let tcbStatus: TCBStatus
    public let advisoryIDs: [String]
    public let runtimeMeasurements: RuntimeMeasurements

    init(actions: [ComposeManagerAction], tcbStatus: TCBStatus, advisoryIDs: [String], runtimeMeasurements: RuntimeMeasurements) {
        self.actions = actions
        self.tcbStatus = tcbStatus
        self.advisoryIDs = advisoryIDs
        self.runtimeMeasurements = runtimeMeasurements
    }
}
