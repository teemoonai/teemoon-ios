#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

enum Hex {
    private static let digits = Array("0123456789abcdef".utf8)

    static func encode(_ bytes: some Sequence<UInt8>) -> String {
        var out: [UInt8] = []
        for b in bytes {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func decode(_ text: String) -> [UInt8]? {
        let s = ArraySlice(withoutPrefix(text).utf8)
        if s.isEmpty || s.count % 2 != 0 { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            guard let hi = digit(s[i]), let lo = digit(s[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    static func withoutPrefix(_ text: String) -> String {
        let first = Array(text.utf8.prefix(2))
        guard first.count == 2, first[0] == UInt8(ascii: "0"), first[1] == UInt8(ascii: "x") || first[1] == UInt8(ascii: "X") else { return text }
        return String(decoding: text.utf8.dropFirst(2), as: UTF8.self)
    }

    static func decodePlain(_ text: String) -> [UInt8]? {
        if text.isEmpty { return [] }
        let first = Array(text.utf8.prefix(2))
        if first.count == 2, first[0] == UInt8(ascii: "0"), first[1] == UInt8(ascii: "x") || first[1] == UInt8(ascii: "X") { return nil }
        return decode(text)
    }

    static func foldASCII(_ name: String) -> String {
        String(decoding: name.utf8.map { $0 >= 0x41 && $0 <= 0x5a ? $0 + 0x20 : $0 }, as: UTF8.self)
    }

    private static func digit(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}

enum Bytes {
    static func sha256(_ bytes: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: bytes)) }
}
