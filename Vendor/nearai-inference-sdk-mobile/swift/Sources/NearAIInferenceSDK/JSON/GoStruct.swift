import Foundation

/// Reads members into fields by Go's rules for names, case and repetition.
enum GoStruct {
    struct Mismatch: Error, CustomStringConvertible {
        let description: String
        init(_ description: String = "the JSON does not have the shape of the type") { self.description = description }
    }

    static func fold(_ name: String) -> [UInt8] {
        let bytes = Array(name.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if c >= 0x41 && c <= 0x5a {
                out.append(c + 0x20)
                i += 1
            } else if c == 0xc5, i + 1 < bytes.count, bytes[i + 1] == 0xbf {
                out.append(UInt8(ascii: "s"))
                i += 2
            } else if c == 0xe2, i + 2 < bytes.count, bytes[i + 1] == 0x84, bytes[i + 2] == 0xaa {
                out.append(UInt8(ascii: "k"))
                i += 3
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }

    @discardableResult
    static func decode(_ raw: RawJSON?, fields: [String], assign: (String, RawJSON) throws -> Void) throws -> Bool {
        guard let raw else { throw Mismatch() }
        if raw.isNull { return false }
        guard let members = raw.members() else { throw Mismatch() }
        let folded = fields.map(fold)
        for (name, value) in members {
            let field: String
            if let exact = fields.first(where: { sameBytes($0, name) }) {
                field = exact
            } else if let at = folded.firstIndex(of: fold(name)) {
                field = fields[at]
            } else {
                continue
            }
            try assign(field, value)
        }
        return true
    }

    static func string(_ raw: RawJSON, _ target: inout String) throws {
        if let text = raw.string { target = text } else if !raw.isNull { throw Mismatch() }
    }

    static func optionalString(_ raw: RawJSON, _ target: inout String?) throws {
        guard raw.string != nil || raw.isNull else { throw Mismatch() }
        target = raw.string
    }

    static func optionalBool(_ raw: RawJSON, _ target: inout Bool?) throws {
        guard raw.bool != nil || raw.isNull else { throw Mismatch() }
        target = raw.bool
    }

    private static func uint32(_ raw: RawJSON) throws -> UInt32? {
        if raw.isNull { return nil }
        guard let text = raw.number, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), text.utf8.count <= 20, let wide = UInt64(text), wide <= UInt64(UInt32.max)
        else { throw Mismatch() }
        return UInt32(wide)
    }

    static func uint32(_ raw: RawJSON, _ target: inout UInt32) throws {
        if let value = try uint32(raw) { target = value }
    }

    static func optionalUInt32(_ raw: RawJSON, _ target: inout UInt32?) throws {
        target = try uint32(raw)
    }
}
