// The structure follows the `rfc3161` and `timestamp` folders of @freedomofpress/sigstore-browser 0.3.1, which are based on sigstore-js.
// Both are under the Apache License 2.0; NOTICE names their holders. Written anew in another language, with the rules of sigstore-go 1.4.2
// (timestamp-authority's `VerifyTimestampResponse`), or stricter ones.

import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

struct TimestampResponse {
    private static let signedData = "2a864886f70d010702"
    private static let tstInfo = "2a864886f70d0109100104"
    private static let contentType = "2a864886f70d010903"
    private static let messageDigest = "2a864886f70d010904"
    private static let signingTime = "2a864886f70d010905"
    private static let postQuantumPolicy = "2b0601040183bf300201"

    private enum Hash: String {
        case sha256 = "608648016503040201"
        case sha384 = "608648016503040202"
        case sha512 = "608648016503040203"

        var ecdsa: String {
            switch self {
            case .sha256: "2a8648ce3d040302"
            case .sha384: "2a8648ce3d040303"
            case .sha512: "2a8648ce3d040304"
            }
        }

        init?(_ element: DERReader.Element) {
            var fields = element.reader()
            guard let oid = fields.next(0x06)?.content else { return nil }
            if let null = fields.next(0x05), !null.content.isEmpty { return nil }
            guard fields.isAtEnd else { return nil }
            self.init(rawValue: Hex.encode(oid))
        }

        func callAsFunction(_ bytes: [UInt8]) -> [UInt8] {
            switch self {
            case .sha256: Bytes.sha256(bytes)
            case .sha384: Array(SHA384.hash(data: bytes))
            case .sha512: Array(SHA512.hash(data: bytes))
            }
        }

        func isSigned(_ message: [UInt8], by key: ECDSA.PublicKey, _ signature: [UInt8]) -> Bool {
            switch self {
            case .sha256: ECDSA.verify(key, digest: SHA256.hash(data: message), signature: signature)
            case .sha384: ECDSA.verify(key, digest: SHA384.hash(data: message), signature: signature)
            case .sha512: ECDSA.verify(key, digest: SHA512.hash(data: message), signature: signature)
            }
        }
    }

    private let status: DERReader.Element
    private let version: DERReader.Element
    private let digestAlgorithms: DERReader.Element
    private let afterContent: DERReader
    private let content: [UInt8]
    private let contentVersion: DERReader.Element
    private let policy: DERReader.Element
    private let imprint: DERReader.Element
    private let serial: DERReader.Element
    private let afterTime: DERReader
    let statedTime: Int64

    init?(_ der: [UInt8]) {
        guard var fields = DERReader.single(der, 0x30)?.reader(), let status = fields.next(0x30), var token = fields.next(0x30)?.reader(), fields.isAtEnd,
            Self.isOID(token.next(0x06), Self.signedData), var data = token.next(0xa0)?.only(0x30)?.reader(), token.isAtEnd,
            let version = data.next(0x02), let algorithms = data.next(0x31), var encapsulated = data.next(0x30)?.reader(),
            Self.isOID(encapsulated.next(0x06), Self.tstInfo), let content = encapsulated.next(0xa0)?.only(0x04)?.content, encapsulated.isAtEnd,
            var parts = DERReader.single(content, 0x30)?.reader(), let contentVersion = parts.next(0x02), let policy = parts.next(0x06),
            let imprint = parts.next(0x30), let serial = parts.next(0x02), let time = parts.next(0x18).flatMap(SigstoreCertificate.time)
        else { return nil }
        (self.status, self.version, digestAlgorithms, afterContent, self.content) = (status, version, algorithms, data, content)
        (self.contentVersion, self.policy, self.imprint, self.serial, afterTime, statedTime) = (contentVersion, policy, imprint, serial, parts, time)
    }

    func time(of signature: [UInt8], by authority: TrustedRootData.TimestampAuthority) -> Int64? {
        guard isContent(about: signature), isSigned(by: authority.leaf, in: authority), authority.vouches(at: statedTime) else { return nil }
        return statedTime
    }

    private func isContent(about signature: [UInt8]) -> Bool {
        // A rejection carries no time.
        guard status.only(0x02)?.content == [0], contentVersion.content == [1], DERReader.unsigned(serial) != nil,
            Self.isOID(policy), !Self.isOID(policy, Self.postQuantumPolicy)
        else { return false }
        var hashed = imprint.reader()
        guard let hash = hashed.next(0x30).flatMap(Hash.init), let digest = hashed.next(0x04)?.content, hashed.isAtEnd, digest == hash(signature) else { return false }
        var rest = afterTime
        if let accuracy = rest.next(0x30), !Self.isAccuracy(accuracy) { return false }
        if let ordering = rest.next(0x01), ordering.content != [0xff] { return false }
        if let nonce = rest.next(0x02), DERReader.unsigned(nonce) == nil { return false }
        _ = rest.next(0xa0)
        return rest.isAtEnd
    }

    private func isSigned(by leaf: SigstoreCertificate, in authority: TrustedRootData.TimestampAuthority) -> Bool {
        var rest = afterContent
        // The root supplies the authority's certificates. A foreign one is refused.
        if let brought = rest.next(0xa0) {
            var list = brought.reader()
            var hasLeaf = false
            while let certificate = list.next() {
                guard authority.chain.contains(where: { $0.der == certificate.encoded }) else { return false }
                if certificate.encoded == leaf.der { hasLeaf = true }
            }
            if !hasLeaf { return false }
        }
        guard version.content == [3], var signer = rest.next(0x31)?.only(0x30)?.reader(), rest.isAtEnd,
            signer.next(0x02)?.content == [1], var name = signer.next(0x30)?.reader(), name.next(0x30)?.encoded == leaf.issuer, name.next(0x02)?.content == leaf.serial, name.isAtEnd,
            let hash = signer.next(0x30).flatMap(Hash.init), let attributes = signer.next(0xa0), var algorithm = signer.next(0x30)?.reader(),
            Self.isOID(algorithm.next(0x06), hash.ecdsa), algorithm.isAtEnd, let signature = signer.next(0x04)?.content, signer.isAtEnd
        else { return false }
        var algorithms = digestAlgorithms.reader()
        guard algorithms.next(0x30).flatMap(Hash.init) == hash, algorithms.isAtEnd else { return false }
        guard isAttributes(attributes, hash, leaf) else { return false }
        // RFC 5652, section 5.4: the attributes are signed as a SET, not under their tag in the token.
        return hash.isSigned([0x31] + attributes.encoded.dropFirst(), by: leaf.key, signature)
    }

    private func isAttributes(_ attributes: DERReader.Element, _ hash: Hash, _ leaf: SigstoreCertificate) -> Bool {
        var list = attributes.reader()
        var values: [String: DERReader.Element] = [:]
        var before: [UInt8] = []
        while !list.isAtEnd {
            guard let attribute = list.next(0x30) else { return false }
            var parts = attribute.reader()
            guard let type = parts.next(0x06), Self.isOID(type), let value = parts.next(0x31), parts.isAtEnd, before.lexicographicallyPrecedes(attribute.encoded),
                values.updateValue(value, forKey: Hex.encode(type.content)) == nil
            else { return false }
            before = attribute.encoded
        }
        guard Self.isOID(values[Self.contentType]?.only(0x06), Self.tstInfo), values[Self.messageDigest]?.only(0x04)?.content == hash(content) else { return false }
        guard let stated = values[Self.signingTime] else { return true }
        var times = stated.reader()
        guard let time = times.next().flatMap(SigstoreCertificate.time), times.isAtEnd else { return false }
        return leaf.isValid(at: time)
    }

    private static func isOID(_ element: DERReader.Element?, _ hex: String) -> Bool { element.map { Hex.encode($0.content) } == hex }

    private static func isOID(_ element: DERReader.Element) -> Bool {
        var length = 0
        for byte in element.content {
            if length == 0, byte == 0x80 { return false }
            length = byte & 0x80 == 0 ? 0 : length + 1
            if length == 4 { return false }
        }
        return length == 0 && !element.content.isEmpty
    }

    private static func isAccuracy(_ element: DERReader.Element) -> Bool {
        var parts = element.reader()
        if let seconds = parts.next(0x02) {
            guard let value = DERReader.unsigned(seconds), value.count <= 4 else { return false }
        }
        for tag in [UInt8(0x80), 0x81] {
            guard let part = parts.next(tag) else { continue }
            let bytes = part.content
            guard (1...2).contains(bytes.count), bytes[0] < 0x80, bytes.count == 1 || bytes[0] > 0 || bytes[1] >= 0x80,
                (1...999).contains(bytes.reduce(0) { $0 << 8 | Int($1) })
            else { return false }
        }
        return parts.isAtEnd
    }
}

extension TrustedRootData.TimestampAuthority {
    func vouches(at seconds: Int64) -> Bool {
        let (nanos, overflows) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflows, start.map({ nanos >= $0 }) ?? true, end.map({ nanos <= $0 }) ?? true else { return false }
        let signs = leaf.keyUsage.map { $0 & (SigstoreCertificate.digitalSignature | SigstoreCertificate.contentCommitment) != 0 } ?? true
        guard !leaf.isCA, signs, leaf.isExtendedKeyUsageCritical, leaf.extendedKeyUsage == [SigstoreCertificate.timeStamping] else { return false }
        return SigstoreCertificate.path(leaf: leaf, intermediates: Array(chain.dropFirst().dropLast()), root: chain[chain.count - 1], at: seconds, for: SigstoreCertificate.timeStamping) != nil
    }
}
