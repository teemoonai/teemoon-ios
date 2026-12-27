import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

enum SDKDigest {
    static func sha256(_ bytes: some DataProtocol) -> [UInt8] { Array(SHA256.hash(data: bytes)) }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Extracts the SubjectPublicKeyInfo that fingerprints are taken over.
public enum SPKI {
    public struct MalformedCertificate: Error, Sendable, Equatable {
        public let reason: String
    }

    public static func sha256(certificateDER: Data) throws -> Data {
        Data(SDKDigest.sha256(try subjectPublicKeyInfo(certificateDER: certificateDER)))
    }

    public static func subjectPublicKeyInfo(certificateDER: Data) throws -> Data {
        Data(try subjectPublicKeyInfo([UInt8](certificateDER)))
    }

    private static func subjectPublicKeyInfo(_ der: [UInt8]) throws -> [UInt8] {
        let certificate = try element(der, 0, der.count, expected: sequence)
        guard certificate.end == der.count else { throw MalformedCertificate(reason: "trailing bytes after the certificate") }
        let tbs = try element(der, certificate.contentStart, certificate.end, expected: sequence)
        var at = tbs.contentStart
        let first = try element(der, at, tbs.end, expected: nil)
        if first.tag == version { at = first.end }
        for tag in [integer, sequence, sequence, sequence, sequence] {
            at = try element(der, at, tbs.end, expected: tag).end
        }
        let spki = try element(der, at, tbs.end, expected: sequence)
        return Array(der[spki.start..<spki.end])
    }

    private static let sequence: UInt8 = 0x30
    private static let integer: UInt8 = 0x02
    private static let version: UInt8 = 0xa0

    private struct Element {
        let tag: UInt8
        let start: Int
        let contentStart: Int
        let end: Int
    }

    private static func element(_ der: [UInt8], _ start: Int, _ limit: Int, expected: UInt8?) throws -> Element {
        guard start + 2 <= limit else { throw MalformedCertificate(reason: "truncated DER") }
        let tag = der[start]
        if let expected, tag != expected { throw MalformedCertificate(reason: "unexpected DER tag") }
        guard tag & 0x1f != 0x1f else { throw MalformedCertificate(reason: "high-tag-number form") }
        var at = start + 1
        let first = Int(der[at])
        at += 1
        let length: Int
        if first < 0x80 {
            length = first
        } else if first == 0x80 {
            throw MalformedCertificate(reason: "indefinite length is not DER")
        } else {
            let count = first & 0x7f
            guard count <= 4, at + count <= limit else { throw MalformedCertificate(reason: "unsupported DER length") }
            var value: Int64 = 0
            for _ in 0..<count {
                value = (value << 8) | Int64(der[at])
                at += 1
            }
            guard value >= 0x80, value >= (Int64(1) << (8 * (count - 1))), value <= Int64(Int32.max) else {
                throw MalformedCertificate(reason: "non-minimal DER length")
            }
            length = Int(value)
        }
        guard length <= limit - at else { throw MalformedCertificate(reason: "DER length past the end") }
        return Element(tag: tag, start: start, contentStart: at, end: at + length)
    }
}
