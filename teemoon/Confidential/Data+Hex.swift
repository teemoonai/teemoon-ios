//
//  Data+Hex.swift
//  teemoon
//
//  Hex encoding/decoding used by the E2EE wire format and attestation parsing.
//
//  : both run inside the trust verdict, which views read many times a frame (`nonceMatches` alone encoded three
//  nonces per `attestationState` read with a string formatter call per byte, about 12 ms of a 58 ms send hitch). The
//  output is byte for byte what the old code gave (HexCodecTests compares them on every byte and on odd, signed and
//  invalid input); only the cost changed.
//

import Foundation

extension Data {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    var hexString: String {
        let digits = Self.hexDigits
        return String(unsafeUninitializedCapacity: count * 2) { out in
            var i = 0
            for byte in self {
                out[i] = digits[Int(byte >> 4)]
                out[i + 1] = digits[Int(byte & 0x0F)]
                i += 2
            }
            return i
        }
    }

    init(hexString hex: String) throws {
        // Fast path: only hex digits. Anything else ("+f", "-0", spaces, non-ASCII) takes the old path, so what it
        // accepts and refuses stays exactly the same.
        let utf8 = hex.utf8
        var data = Data(capacity: utf8.count / 2 + 1)
        var high: UInt8?
        var fast = true
        for c in utf8 {
            guard let n = Self.nibble(c) else { fast = false; break }
            if let h = high { data.append(h << 4 | n); high = nil } else { high = n }
        }
        if fast {
            if let h = high { data.append(h) }   // a trailing single digit is one byte, as before
            self = data
            return
        }
        self = try Self.slowHex(hex)
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    /// The decoder before, kept for input with anything but hex digits in it.
    static func slowHex(_ hex: String) throws -> Data {
        var data = Data(capacity: hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard next != i, let byte = UInt8(hex[i..<next], radix: 16) else {
                throw E2EEError.invalidHex
            }
            data.append(byte)
            i = next
        }
        return data
    }
}
