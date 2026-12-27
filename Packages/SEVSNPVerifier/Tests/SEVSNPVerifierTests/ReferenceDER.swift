//
//  DER.swift
//  SEVSNPVerifier
//
//  The few X.509 fields the AMD chain needs, read strictly: definite lengths, bounds checked, nothing skipped silently.
//

import Foundation
@testable import SEVSNPVerifier

struct DERNode {
    let tag: UInt8
    let content: ArraySlice<UInt8>
    /// Tag, length and content: what a signature covers.
    let whole: ArraySlice<UInt8>

    static func read(_ input: ArraySlice<UInt8>) throws -> (DERNode, rest: ArraySlice<UInt8>) {
        var i = input.startIndex
        guard input.count >= 2 else { throw SEVSNPError.certificate("truncated der") }
        let tag = input[i]; i += 1
        guard tag & 0x1F != 0x1F else { throw SEVSNPError.certificate("multi-byte der tag") }
        var length = Int(input[i]); i += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), input.endIndex - i >= count else { throw SEVSNPError.certificate("bad der length") }
            length = input[i..<i + count].reduce(0) { $0 << 8 | Int($1) }
            i += count
            guard length >= 0x80, count == 1 || length >> (8 * (count - 1)) != 0 else { throw SEVSNPError.certificate("non-minimal der length") }
        }
        guard input.endIndex - i >= length else { throw SEVSNPError.certificate("der length past the end") }
        return (DERNode(tag: tag, content: input[i..<i + length], whole: input[input.startIndex..<i + length]), input[(i + length)...])
    }

    static func only(_ input: ArraySlice<UInt8>, tag: UInt8? = nil) throws -> DERNode {
        let (node, rest) = try read(input)
        guard rest.isEmpty else { throw SEVSNPError.certificate("trailing der data") }
        if let tag, node.tag != tag { throw SEVSNPError.certificate("unexpected der tag") }
        return node
    }

    var children: [DERNode] {
        get throws {
            var out: [DERNode] = []
            var rest = content
            while !rest.isEmpty {
                let (node, next) = try DERNode.read(rest)
                out.append(node); rest = next
            }
            return out
        }
    }

    var oid: String {
        get throws {
            guard tag == 0x06, let first = content.first else { throw SEVSNPError.certificate("not an oid") }
            var parts = [Int(first) / 40, Int(first) % 40]
            var value = 0
            for byte in content.dropFirst() {
                guard value < 1 << 40 else { throw SEVSNPError.certificate("oid too large") }
                value = value << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 { parts.append(value); value = 0 }
            }
            guard content.last.map({ $0 & 0x80 == 0 }) == true else { throw SEVSNPError.certificate("truncated oid") }
            return parts.map(String.init).joined(separator: ".")
        }
    }

    /// A non-negative INTEGER that fits in an Int.
    var smallInteger: Int {
        get throws {
            guard tag == 0x02, !content.isEmpty, content.count <= 4, content.first! & 0x80 == 0 else {
                throw SEVSNPError.certificate("not a small integer")
            }
            return content.reduce(0) { $0 << 8 | Int($1) }
        }
    }

    /// A BIT STRING with no unused bits.
    var bitString: ArraySlice<UInt8> {
        get throws {
            guard tag == 0x03, content.first == 0 else { throw SEVSNPError.certificate("unexpected bit string") }
            return content.dropFirst()
        }
    }
}

struct X509Certificate {
    struct Extension { let critical: Bool; let value: ArraySlice<UInt8> }
    enum PublicKey: Equatable {
        /// The PKCS#1 RSAPublicKey DER.
        case rsa([UInt8])
        /// The uncompressed P-384 point, 04 ‖ X ‖ Y.
        case p384([UInt8])
    }

    let der: [UInt8]
    let tbs: [UInt8]
    let signatureAlgorithm: [UInt8]
    let tbsSignatureAlgorithm: [UInt8]
    let signature: [UInt8]
    let serial: [UInt8]
    let issuer: [UInt8]
    let subject: [UInt8]
    let notBefore: Date
    let notAfter: Date
    let publicKey: PublicKey
    let extensions: [(oid: String, ext: Extension)]

    init(der: [UInt8]) throws {
        self.der = der
        let cert = try DERNode.only(der[...], tag: 0x30).children
        guard cert.count == 3, cert[0].tag == 0x30, cert[1].tag == 0x30 else { throw SEVSNPError.certificate("not a certificate") }
        tbs = Array(cert[0].whole)
        signatureAlgorithm = Array(cert[1].whole)
        signature = Array(try cert[2].bitString)
        var fields = try cert[0].children[...]
        guard fields.first?.tag == 0xA0 else { throw SEVSNPError.certificate("certificate has no version") }
        fields = fields.dropFirst()
        guard fields.count >= 6 else { throw SEVSNPError.certificate("certificate is missing fields") }
        let f = Array(fields)
        guard f[0].tag == 0x02, f[1].tag == 0x30, f[2].tag == 0x30, f[3].tag == 0x30, f[4].tag == 0x30, f[5].tag == 0x30 else {
            throw SEVSNPError.certificate("unexpected certificate layout")
        }
        serial = Array(f[0].content)
        tbsSignatureAlgorithm = Array(f[1].whole)
        issuer = Array(f[2].whole)
        let validity = try f[3].children
        guard validity.count == 2 else { throw SEVSNPError.certificate("bad validity") }
        notBefore = try Self.time(validity[0]); notAfter = try Self.time(validity[1])
        subject = Array(f[4].whole)
        publicKey = try Self.key(f[5])
        var found: [(String, Extension)] = []
        for field in f.dropFirst(6) where field.tag == 0xA3 {
            for entry in try DERNode.only(field.content, tag: 0x30).children {
                let parts = try entry.children
                guard entry.tag == 0x30, (2...3).contains(parts.count), let value = parts.last, value.tag == 0x04 else {
                    throw SEVSNPError.certificate("bad extension")
                }
                var critical = false
                if parts.count == 3 {
                    guard parts[1].tag == 0x01, parts[1].content.count == 1 else { throw SEVSNPError.certificate("bad extension") }
                    critical = parts[1].content.first != 0
                }
                found.append((try parts[0].oid, Extension(critical: critical, value: value.content)))
            }
        }
        extensions = found
    }

    init(pemOrDER data: Data) throws {
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN CERTIFICATE-----") {
            let body = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
            guard let der = Data(base64Encoded: body), text.components(separatedBy: "-----BEGIN CERTIFICATE-----").count == 2 else {
                throw SEVSNPError.certificate("bad pem")
            }
            try self.init(der: [UInt8](der))
        } else {
            try self.init(der: [UInt8](data))
        }
    }

    /// The one extension with this OID; missing or repeated is an error.
    func uniqueExtension(_ oid: String) throws -> Extension {
        let matches = extensions.filter { $0.oid == oid }
        guard matches.count == 1 else {
            throw SEVSNPError.certificate(matches.isEmpty ? "missing extension \(oid)" : "duplicate extension \(oid)")
        }
        return matches[0].ext
    }

    var isCA: Bool {
        guard let ext = try? uniqueExtension("2.5.29.19"), let fields = try? DERNode.only(ext.value, tag: 0x30).children,
              let first = fields.first, first.tag == 0x01, first.content.count == 1 else { return false }
        return first.content.first == 0xFF
    }

    private static func key(_ spki: DERNode) throws -> PublicKey {
        let parts = try spki.children
        guard parts.count == 2, parts[0].tag == 0x30 else { throw SEVSNPError.certificate("bad public key") }
        let algorithm = try parts[0].children
        guard let first = algorithm.first else { throw SEVSNPError.certificate("bad public key") }
        let bits = Array(try parts[1].bitString)
        switch try first.oid {
        case "1.2.840.113549.1.1.1", "1.2.840.113549.1.1.10":
            let rsa = try DERNode.only(bits[...], tag: 0x30).children
            guard rsa.count == 2, rsa.allSatisfy({ $0.tag == 0x02 }) else { throw SEVSNPError.certificate("bad rsa key") }
            return .rsa(bits)
        case "1.2.840.10045.2.1":
            guard algorithm.count == 2, try algorithm[1].oid == "1.3.132.0.34", bits.count == 97, bits[0] == 4 else {
                throw SEVSNPError.certificate("ec key is not uncompressed p-384")
            }
            return .p384(bits)
        case let other:
            throw SEVSNPError.certificate("unsupported key algorithm \(other)")
        }
    }

    static func time(_ node: DERNode) throws -> Date {
        guard let text = String(bytes: node.content, encoding: .ascii), text.hasSuffix("Z") else { throw SEVSNPError.certificate("bad time") }
        let digits = text.dropLast()
        let full: String
        switch (node.tag, digits.count) {
        case (0x17, 12): full = (digits.prefix(2) >= "50" ? "19" : "20") + digits
        case (0x18, 14): full = String(digits)
        default: throw SEVSNPError.certificate("bad time")
        }
        guard full.allSatisfy(\.isNumber) else { throw SEVSNPError.certificate("bad time") }
        let n = full.map { Int(String($0))! }
        var c = DateComponents()
        c.year = n[0] * 1000 + n[1] * 100 + n[2] * 10 + n[3]
        c.month = n[4] * 10 + n[5]; c.day = n[6] * 10 + n[7]
        c.hour = n[8] * 10 + n[9]; c.minute = n[10] * 10 + n[11]; c.second = n[12] * 10 + n[13]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: c) else { throw SEVSNPError.certificate("bad time") }
        return date
    }
}
