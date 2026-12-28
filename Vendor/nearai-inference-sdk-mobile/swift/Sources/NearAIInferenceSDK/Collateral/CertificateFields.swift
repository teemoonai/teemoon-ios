import Foundation
internal import SwiftASN1

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

enum CertificateFields {
    static func pemCertificates(_ pem: String) -> [[UInt8]] {
        let bytes = Array(pem.utf8)
        let begin = Array(beginMarker.utf8), end = Array(endMarker.utf8)
        var certificates: [[UInt8]] = []
        var at = 0
        while let start = index(of: begin, in: bytes, from: at), let stop = index(of: end, in: bytes, from: start + begin.count) {
            if let der = base64(bytes[(start + begin.count)..<stop]), !der.isEmpty { certificates.append(der) }
            at = stop + end.count
        }
        return certificates
    }

    private static func index(of needle: [UInt8], in bytes: [UInt8], from: Int) -> Int? {
        guard bytes.count >= needle.count, from <= bytes.count - needle.count else { return nil }
        return (from...(bytes.count - needle.count)).first { bytes[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    private static func base64(_ text: ArraySlice<UInt8>) -> [UInt8]? {
        var values: [UInt32] = []
        values.reserveCapacity(text.count)
        var padding = 0
        for c in text {
            let value: UInt32
            switch c {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = UInt32(c - UInt8(ascii: "A"))
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt32(c - UInt8(ascii: "a")) + 26
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = UInt32(c - UInt8(ascii: "0")) + 52
            case UInt8(ascii: "+"): value = 62
            case UInt8(ascii: "/"): value = 63
            case UInt8(ascii: "="):
                padding += 1
                continue
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n"): continue
            default: return nil
            }
            if padding > 0 { return nil }
            values.append(value)
        }
        guard padding <= 2, (values.count + padding) % 4 == 0, values.count % 4 != 1 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(values.count * 3 / 4)
        var buffer: UInt32 = 0
        var bits = 0
        for value in values {
            buffer = (buffer << 6 | value) & 0xffff
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
            }
        }
        return out
    }

    static let beginMarker = "-----BEGIN CERTIFICATE-----"
    static let endMarker = "-----END CERTIFICATE-----"

    static func issuerNamesThePlatformCA(_ certificate: [UInt8]) -> Bool? {
        guard let read = try? IntelCertificate(certificate) else { return nil }
        return read.issuer.contains { $0.contains("Platform") }
    }

    static func firstCRLDistributionPoint(_ certificate: [UInt8]) -> String? {
        (try? IntelCertificate(certificate))?.distributionPoints.first
    }
}

private struct IntelCertificate {
    private struct Refused: Error {}

    let issuer: [String]
    let distributionPoints: [String]

    private static let maxBytes = 1 << 16
    private static let ecdsaWithSHA256: ASN1ObjectIdentifier = [1, 2, 840, 10045, 4, 3, 2]

    init(_ der: [UInt8]) throws {
        guard der.count <= Self.maxBytes else { throw Refused() }
        (issuer, distributionPoints) = try DER.sequence(try DER.parse(der), identifier: .sequence) { fields in
            let tbs = try Self.next(&fields), algorithm = try Self.next(&fields)
            guard try ASN1BitString(derEncoded: &fields).paddingBits == 0 else { throw Refused() }
            try DER.sequence(algorithm, identifier: .sequence) { guard try ASN1ObjectIdentifier(derEncoded: &$0) == Self.ecdsaWithSHA256 else { throw Refused() } }
            return try DER.sequence(tbs, identifier: .sequence) { try Self.tbsCertificate(&$0, algorithm: algorithm.encodedBytes) }
        }
    }

    private static func next(_ nodes: inout ASN1NodeCollection.Iterator) throws -> ASN1Node {
        guard let node = nodes.next() else { throw Refused() }
        return node
    }

    private static func context(_ number: UInt) -> ASN1Identifier { .init(tagWithNumber: number, tagClass: .contextSpecific) }

    private static func tbsCertificate(_ fields: inout ASN1NodeCollection.Iterator, algorithm: ArraySlice<UInt8>) throws -> ([String], [String]) {
        guard try DER.optionalExplicitlyTagged(&fields, tagNumber: 0, tagClass: .contextSpecific, { try Int(derEncoded: $0) }) == 2 else {
            throw Refused()
        }
        _ = try ArraySlice<UInt8>(derEncoded: &fields)
        guard try next(&fields).encodedBytes == algorithm else { throw Refused() }
        let issuer = try name(try next(&fields))
        guard !issuer.isEmpty else { throw Refused() }
        try DER.sequence(try next(&fields), identifier: .sequence) { validity in
            for _ in 0..<2 {
                let time = try next(&validity)
                if time.identifier == .utcTime { _ = try UTCTime(derEncoded: time) } else { _ = try GeneralizedTime(derEncoded: time) }
            }
        }
        _ = try name(try next(&fields))
        let key = try next(&fields).encodedBytes
        guard key.count == p256Key.count + 64, key.starts(with: p256Key),
            (try? P256.Signing.PublicKey(x963Representation: key.suffix(65))) != nil
        else { throw Refused() }
        let points = try DER.optionalExplicitlyTagged(&fields, tagNumber: 3, tagClass: .contextSpecific) { list in
            var seen: Set<ASN1ObjectIdentifier> = [], points: [String] = []
            try DER.sequence(list, identifier: .sequence) { while let item = $0.next() { try readExtension(item, &seen, &points) } }
            return points
        }
        return (issuer, points ?? [])
    }

    private static let p256Key: [UInt8] = [
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04,
    ]

    private static func name(_ node: ASN1Node) throws -> [String] {
        try DER.sequence(node, identifier: .sequence) { sets in
            var types: Set<ASN1ObjectIdentifier> = [], values: [String] = []
            while let set = sets.next() {
                try DER.set(set, identifier: .set) { attributes in
                    try DER.sequence(try next(&attributes), identifier: .sequence) { attribute in
                        let type = try ASN1ObjectIdentifier(derEncoded: &attribute), value = try next(&attribute)
                        // Refuse names that Go would print differently.
                        guard usualAttributes.contains(type), types.insert(type).inserted else { throw Refused() }
                        if value.identifier == .utf8String {
                            let bytes = Array(try ASN1UTF8String(derEncoded: value).bytes)
                            guard let text = Utf8.decode(bytes) else { throw Refused() }
                            values.append(text)
                        } else {
                            values.append(String(try ASN1PrintableString(derEncoded: value)))
                        }
                    }
                }
            }
            return values
        }
    }

    private static let usualAttributes = Set([3, 6, 7, 8, 10, 11].map { [2, 5, 4, $0] as ASN1ObjectIdentifier })

    private static func readExtension(_ node: ASN1Node, _ seen: inout Set<ASN1ObjectIdentifier>, _ points: inout [String]) throws {
        let (id, critical, bytes) = try DER.sequence(node, identifier: .sequence) { parts in
            let id = try ASN1ObjectIdentifier(derEncoded: &parts)
            let critical = try DER.decodeDefault(&parts, defaultValue: false)
            return (id, critical, try ASN1OctetString(derEncoded: &parts).bytes)
        }
        guard seen.insert(id).inserted else { throw Refused() }
        switch id {
        case [2, 5, 29, 15]:
            _ = try ASN1BitString(derEncoded: Array(bytes))
        case [2, 5, 29, 19]:
            try DER.sequence(try DER.parse(bytes), identifier: .sequence) { parts in
                _ = try DER.decodeDefault(&parts, defaultValue: false)
                if let length: Int = try DER.optionalImplicitlyTagged(&parts), !(0...255).contains(length) { throw Refused() }
            }
        case [2, 5, 29, 14] where !critical:
            _ = try ASN1OctetString(derEncoded: Array(bytes))
        case [2, 5, 29, 35] where !critical:
            try DER.sequence(try DER.parse(bytes), identifier: .sequence) { parts in
                let id = try next(&parts)
                guard id.identifier == context(0), case .primitive = id.content else { throw Refused() }
            }
        case [2, 5, 29, 31]:
            try DER.sequence(try DER.parse(bytes), identifier: .sequence) { while let point = $0.next() { points += try uris(of: point) } }
            if points.isEmpty { throw Refused() }
        case intelSGX: break
        default: throw Refused()
        }
    }

    private static let intelSGX: ASN1ObjectIdentifier = [1, 2, 840, 113741, 1, 13, 1]

    private static func uris(of point: ASN1Node) throws -> [String] {
        try DER.sequence(point, identifier: .sequence) { fields in
            try DER.sequence(try next(&fields), identifier: context(0)) { name in
                try DER.sequence(try next(&name), identifier: context(0)) { names in
                    var uris: [String] = []
                    while let uri = names.next() {
                        guard uri.identifier == context(6), case .primitive(let bytes) = uri.content, bytes.allSatisfy({ $0 < 0x80 }) else { throw Refused() }
                        uris.append(String(decoding: bytes, as: UTF8.self))
                    }
                    return uris
                }
            }
        }
    }
}
