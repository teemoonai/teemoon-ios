enum Base64Std {
    static func decode(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count % 4 == 0 else { return nil }
        var padding = 0
        if chars.count >= 2, chars[chars.count - 1] == UInt8(ascii: "="), chars[chars.count - 2] == UInt8(ascii: "=") {
            padding = 2
        } else if chars.last == UInt8(ascii: "=") {
            padding = 1
        }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 4 * 3)
        var buffer: UInt32 = 0
        var bits = 0
        for c in chars[..<(chars.count - padding)] {
            let value: UInt32
            switch c {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = UInt32(c - UInt8(ascii: "A"))
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt32(c - UInt8(ascii: "a")) + 26
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = UInt32(c - UInt8(ascii: "0")) + 52
            case UInt8(ascii: "+"): value = 62
            case UInt8(ascii: "/"): value = 63
            default: return nil
            }
            buffer = ((buffer << 6) | value) & 0xffff
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
            }
        }
        if buffer & ((1 << UInt32(bits)) - 1) != 0 { return nil }
        return out
    }

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    static func encode(_ bytes: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity((bytes.count + 2) / 3 * 4)
        var i = 0
        while i < bytes.count {
            let b0 = bytes[i]
            let b1 = i + 1 < bytes.count ? bytes[i + 1] : 0
            let b2 = i + 2 < bytes.count ? bytes[i + 2] : 0
            out.append(alphabet[Int(b0 >> 2)])
            out.append(alphabet[Int(((b0 & 3) << 4) | (b1 >> 4))])
            out.append(i + 1 < bytes.count ? alphabet[Int(((b1 & 15) << 2) | (b2 >> 6))] : UInt8(ascii: "="))
            out.append(i + 2 < bytes.count ? alphabet[Int(b2 & 63)] : UInt8(ascii: "="))
            i += 3
        }
        return String(decoding: out, as: UTF8.self)
    }
}

enum StrictJSON {
    static let maxDepth = 64

    static func parse(_ bytes: [UInt8]) -> JSONValue? {
        guard Utf8.isValid(bytes), let read = GoJSON.read(bytes), isUnique(read, 0) else { return nil }
        return read.value
    }

    private static func isUnique(_ value: RawJSON, _ depth: Int) -> Bool {
        if let members = value.members() {
            // Compare bytes: Swift strings also equate canonically equal text.
            guard depth < maxDepth, Set(members.map { Array($0.name.utf8) }).count == members.count else { return false }
            return members.allSatisfy { isUnique($0.value, depth + 1) }
        }
        if let elements = value.elements() { return depth < maxDepth && elements.allSatisfy { isUnique($0, depth + 1) } }
        return true
    }

    static func members(_ value: JSONValue?, _ allowed: String...) -> JSONObject? {
        guard let object = value?.objectOrNil else { return nil }
        let names = allowed.map { Array($0.utf8) }
        return object.fields.keys.allSatisfy { names.contains($0) } ? object : nil
    }

    static func string(_ value: JSONValue?) -> String? { value?.stringOrNil }

    static func int64(_ value: JSONValue?) -> Int64? {
        let text: String
        switch value {
        case .string(let s)?: text = s
        case .number(let n)?: text = n
        default: return nil
        }
        let digits = Array(text.utf8)
        guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), !(digits.count > 1 && digits[0] == 0x30) else { return nil }
        return digits.reduce(Int64(0)) { $0 * 10 + Int64($1 - 0x30) }
    }

    static func bytes(_ value: JSONValue?) -> [UInt8]? { string(value).flatMap(Base64Std.decode) }
}

enum RFC3339 {
    static func nanoseconds(_ text: String) -> Int64? {
        let c = Array(text.utf8)
        guard c.count >= 20, c[4] == UInt8(ascii: "-"), c[7] == UInt8(ascii: "-"), c[10] == UInt8(ascii: "T"), c[13] == UInt8(ascii: ":"),
            c[16] == UInt8(ascii: ":"), c[c.count - 1] == UInt8(ascii: "Z")
        else { return nil }
        func number(_ from: Int, _ to: Int) -> Int? {
            var n = 0
            for i in from..<to {
                guard c[i] >= 0x30, c[i] <= 0x39 else { return nil }
                n = n * 10 + Int(c[i] - 0x30)
            }
            return n
        }
        guard let year = number(0, 4), let month = number(5, 7), let day = number(8, 10), let hour = number(11, 13), let minute = number(14, 16),
            let second = number(17, 19)
        else { return nil }
        var nanos: Int64 = 0
        if c.count > 20 {
            guard c[19] == UInt8(ascii: "."), c.count <= 30, c.count != 21, let fraction = number(20, c.count - 1) else { return nil }
            nanos = Int64(fraction)
            for _ in 0..<(9 - (c.count - 21)) { nanos *= 10 }
        }
        guard let seconds = CivilTime.seconds(year: year, month: month, day: day, hour: hour, minute: minute, second: second), year >= 1970, year <= 2200
        else { return nil }
        return seconds * 1_000_000_000 + nanos
    }
}

enum CivilTime {
    static func seconds(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Int64? {
        guard (1...12).contains(month), day >= 1, hour <= 23, minute <= 59, second <= 59 else { return nil }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let length = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        guard day <= length else { return nil }
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = Int64((153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1)
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        return days * 86400 + Int64(hour) * 3600 + Int64(minute) * 60 + Int64(second)
    }
}

enum PEM {
    static func certificate(_ pem: [UInt8]) -> [UInt8]? { block(pem, "CERTIFICATE") }

    static func publicKey(_ pem: [UInt8]) -> [UInt8]? { block(pem, "PUBLIC KEY") }

    private static func block(_ pem: [UInt8], _ label: String) -> [UInt8]? {
        let begin = Array("-----BEGIN \(label)-----\n".utf8), end = Array("\n-----END \(label)-----".utf8), newline = UInt8(ascii: "\n")
        let text = pem.last == newline ? pem.dropLast() : pem[...]
        guard text.count > begin.count + end.count, text.starts(with: begin), text.suffix(end.count).elementsEqual(end) else { return nil }
        return Base64Std.decode(String(decoding: text.dropFirst(begin.count).dropLast(end.count).filter { $0 != newline }, as: UTF8.self))
    }
}
