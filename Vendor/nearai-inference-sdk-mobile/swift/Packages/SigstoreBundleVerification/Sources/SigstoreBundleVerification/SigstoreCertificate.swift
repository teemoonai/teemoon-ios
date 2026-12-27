import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif
internal import SwiftASN1

/// Strict DER.
struct DERReader {
    struct Element {
        let node: ASN1Node

        var tag: UInt8 { node.encodedBytes.first ?? 0 }
        var encoded: [UInt8] { Array(node.encodedBytes) }
        var content: [UInt8] { if case .primitive(let bytes) = node.content { Array(bytes) } else { [] } }
        func reader() -> DERReader { DERReader(node) }

        func only(_ tag: UInt8) -> Element? {
            var inside = reader()
            guard let element = inside.next(tag), inside.isAtEnd else { return nil }
            return element
        }
    }

    private var following: ASN1NodeCollection.Iterator?
    private var ahead: ASN1Node?

    private init(_ node: ASN1Node) {
        if case .constructed(let nodes) = node.content { following = nodes.makeIterator() }
        ahead = following?.next()
    }

    var isAtEnd: Bool { ahead == nil }

    mutating func next() -> Element? {
        guard let node = ahead else { return nil }
        ahead = following?.next()
        return Element(node: node)
    }

    mutating func next(_ tag: UInt8) -> Element? { ahead.map { Element(node: $0).tag } == tag ? next() : nil }

    static func single(_ bytes: [UInt8], _ tag: UInt8) -> Element? {
        guard let node = try? DER.parse(bytes), hasShortTags(node) else { return nil }
        let element = Element(node: node)
        return element.tag == tag ? element : nil
    }

    private static func hasShortTags(_ node: ASN1Node) -> Bool {
        guard node.identifier.tagNumber < 31 else { return false }
        if case .constructed(let nodes) = node.content { return nodes.allSatisfy(hasShortTags) }
        return true
    }

    static func unsigned(_ element: Element) -> [UInt8]? {
        guard let bytes = try? ArraySlice<UInt8>(derEncoded: element.node) else { return nil }
        return Array(bytes)
    }
}

enum ECDSA {
    enum Curve: Sendable {
        case p256, p384
        var coordinateBytes: Int { self == .p256 ? 32 : 48 }
        var oid: [UInt8] { self == .p256 ? [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07] : [0x2b, 0x81, 0x04, 0x00, 0x22] }
    }

    enum PublicKey: Sendable {
        case p256(P256.Signing.PublicKey)
        case p384(P384.Signing.PublicKey)

        var curve: Curve {
            switch self {
            case .p256: .p256
            case .p384: .p384
            }
        }
    }

    private static let ecPublicKey: [UInt8] = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01]

    static func publicKey(spki: [UInt8]) -> PublicKey? {
        guard var fields = DERReader.single(spki, 0x30)?.reader(), var algorithm = fields.next(0x30)?.reader(), let bits = fields.next(0x03)?.content,
            fields.isAtEnd, algorithm.next(0x06)?.content == ecPublicKey, let named = algorithm.next(0x06)?.content, algorithm.isAtEnd
        else { return nil }
        guard let curve = [Curve.p256, .p384].first(where: { $0.oid == named }) else { return nil }
        guard bits.count == 2 + 2 * curve.coordinateBytes, bits[0] == 0, bits[1] == 4 else { return nil }
        switch curve {
        case .p256: return (try? P256.Signing.PublicKey(x963Representation: bits.dropFirst())).map(PublicKey.p256)
        case .p384: return (try? P384.Signing.PublicKey(x963Representation: bits.dropFirst())).map(PublicKey.p384)
        }
    }

    private static func raw(_ signature: [UInt8], for curve: Curve) -> [UInt8]? {
        guard var parts = DERReader.single(signature, 0x30)?.reader(), let r = parts.next(0x02).flatMap(DERReader.unsigned),
            let s = parts.next(0x02).flatMap(DERReader.unsigned), parts.isAtEnd
        else { return nil }
        let size = curve.coordinateBytes
        guard r.count <= size, s.count <= size else { return nil }
        return [UInt8](repeating: 0, count: size - r.count) + r + [UInt8](repeating: 0, count: size - s.count) + s
    }

    private struct GivenSHA256: Digest {
        static let byteCount = 32
        let bytes: [UInt8]
        var description: String { Hex.encode(bytes) }
        func makeIterator() -> Array<UInt8>.Iterator { bytes.makeIterator() }
        func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
    }

    static func verify(_ key: PublicKey, sha256Digest: [UInt8], signature: [UInt8]) -> Bool {
        guard key.curve == .p256, sha256Digest.count == GivenSHA256.byteCount else { return false }
        return verify(key, digest: GivenSHA256(bytes: sha256Digest), signature: signature)
    }

    static func verify(_ key: PublicKey, message: [UInt8], signature: [UInt8]) -> Bool {
        switch key.curve {
        case .p256: verify(key, digest: SHA256.hash(data: message), signature: signature)
        case .p384: verify(key, digest: SHA384.hash(data: message), signature: signature)
        }
    }

    static func verify(_ key: PublicKey, digest: some Digest, signature: [UInt8]) -> Bool {
        guard let raw = raw(signature, for: key.curve) else { return false }
        switch key {
        case .p256(let k):
            guard let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
            return k.isValidSignature(parsed, for: digest)
        case .p384(let k):
            guard let parsed = try? P384.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
            return k.isValidSignature(parsed, for: digest)
        }
    }
}

/// Strict DER. Name constraints and unknown critical extensions are refused.
struct SigstoreCertificate: Sendable {
    let der: [UInt8]
    let tbs: [UInt8]
    private let tbsHead: [UInt8]
    private let extensionList: [(oid: String, encoded: [UInt8])]
    let signatureCurveHash: ECDSA.Curve
    let signature: [UInt8]
    let serial: [UInt8]
    let issuer: [UInt8]
    let subject: [UInt8]
    let notBefore: Int64
    let notAfter: Int64
    let spki: [UInt8]
    let key: ECDSA.PublicKey
    private let extensions: [String: [UInt8]]
    let isCA: Bool
    let maxPathLength: Int?
    let keyUsage: Int?
    let extendedKeyUsage: [String]?
    let isExtendedKeyUsageCritical: Bool
    let uris: [String]?

    static let keyUsageOID = "551d0f"
    static let basicConstraints = "551d13"
    static let subjectAltName = "551d11"
    static let extendedKeyUsageOID = "551d25"
    static let nameConstraints = "551d1e"
    static let codeSigning = "2b06010505070303"
    static let timeStamping = "2b06010505070308"
    static let anyExtendedKeyUsage = "551d2500"
    static let sctList = "2b06010401d679020402"
    static let ctPrecertificateSigning = "2b06010401d679020404"

    static func fulcio(_ n: UInt8) -> String { "2b0601040183bf3001" + Hex.encode([n]) }

    private static let criticalKnown: Set<String> = [keyUsageOID, basicConstraints, subjectAltName, extendedKeyUsageOID]

    var hasNameConstraints: Bool { extensions[Self.nameConstraints] != nil }

    func `extension`(_ oidHex: String) -> [UInt8]? { extensions[oidHex] }

    func isValid(at seconds: Int64) -> Bool { seconds >= notBefore && seconds <= notAfter }

    func isSigned(by issuer: SigstoreCertificate) -> Bool {
        issuer.key.curve == signatureCurveHash && ECDSA.verify(issuer.key, message: tbs, signature: signature)
    }

    func tbs(without oidHex: String) -> [UInt8] {
        let kept = extensionList.filter { $0.oid != oidHex }.flatMap(\.encoded)
        var out = DER.Serializer()
        out.appendConstructedNode(identifier: .sequence) { tbs in
            tbs.serializeRawBytes(tbsHead)
            tbs.appendConstructedNode(identifier: .init(tagWithNumber: 3, tagClass: .contextSpecific)) { wrapper in
                wrapper.appendConstructedNode(identifier: .sequence) { $0.serializeRawBytes(kept) }
            }
        }
        return out.serializedBytes
    }

    private static func signatureAlgorithm(_ element: DERReader.Element) -> ECDSA.Curve? {
        var fields = element.reader()
        guard let oid = fields.next(0x06)?.content, fields.isAtEnd else { return nil }
        switch Hex.encode(oid) {
        case "2a8648ce3d040302": return .p256
        case "2a8648ce3d040303": return .p384
        default: return nil
        }
    }

    static func time(_ element: DERReader.Element) -> Int64? {
        let text = element.content
        var digits: [UInt8]
        switch element.tag {
        case 0x17:
            guard text.count == 13 else { return nil }
            let yy = Int(text[0] &- 0x30) * 10 + Int(text[1] &- 0x30)
            digits = (yy >= 50 ? [0x31, 0x39] : [0x32, 0x30]) + text
        case 0x18:
            guard text.count == 15 else { return nil }
            digits = text
        default: return nil
        }
        guard digits.removeLast() == UInt8(ascii: "Z"), digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        func n(_ from: Int, _ count: Int) -> Int { digits[from..<(from + count)].reduce(0) { $0 * 10 + Int($1 - 0x30) } }
        return CivilTime.seconds(year: n(0, 4), month: n(4, 2), day: n(6, 2), hour: n(8, 2), minute: n(10, 2), second: n(12, 2))
    }

    init?(der: [UInt8]) {
        guard var outer = DERReader.single(der, 0x30)?.reader(), let tbsElement = outer.next(0x30), let outerAlgorithm = outer.next(0x30),
            let signatureBits = outer.next(0x03)?.content, outer.isAtEnd, !signatureBits.isEmpty, signatureBits[0] == 0,
            let curveHash = Self.signatureAlgorithm(outerAlgorithm)
        else { return nil }
        var fields = tbsElement.reader()
        guard let version = fields.next(0xa0), version.only(0x02)?.content == [2] else { return nil }
        guard let serial = fields.next(0x02), DERReader.unsigned(serial) != nil, serial.content.count <= 21 else { return nil }
        guard let innerAlgorithm = fields.next(0x30), innerAlgorithm.encoded == outerAlgorithm.encoded else { return nil }
        guard let issuer = fields.next(0x30), var validity = fields.next(0x30)?.reader(), let notBefore = validity.next().flatMap(Self.time),
            let notAfter = validity.next().flatMap(Self.time), validity.isAtEnd
        else { return nil }
        guard let subject = fields.next(0x30), let spki = fields.next(0x30), let key = ECDSA.publicKey(spki: spki.encoded) else { return nil }
        guard let wrapper = fields.next(0xa3), fields.isAtEnd, var list = wrapper.only(0x30)?.reader() else { return nil }

        var order: [(oid: String, encoded: [UInt8])] = []
        var values: [String: [UInt8]] = [:]
        var isExtendedKeyUsageCritical = false
        while !list.isAtEnd {
            guard let ext = list.next(0x30) else { return nil }
            var parts = ext.reader()
            guard let oid = parts.next(0x06)?.content else { return nil }
            var critical = false
            if let flag = parts.next(0x01) {
                guard flag.content == [0xff] else { return nil }
                critical = true
            }
            guard let value = parts.next(0x04)?.content, parts.isAtEnd else { return nil }
            let name = Hex.encode(oid)
            if values[name] != nil || (critical && !Self.criticalKnown.contains(name)) { return nil }
            values[name] = value
            if critical, name == Self.extendedKeyUsageOID { isExtendedKeyUsageCritical = true }
            order.append((name, ext.encoded))
        }
        if values.isEmpty { return nil }

        var isCA = false
        var maxPath: Int?
        if let raw = values[Self.basicConstraints] {
            guard var parts = DERReader.single(raw, 0x30)?.reader() else { return nil }
            if let flag = parts.next(0x01) {
                guard flag.content == [0xff] else { return nil }
                isCA = true
            }
            if let length = parts.next(0x02) {
                guard let n = DERReader.unsigned(length), isCA, n.count <= 2 else { return nil }
                maxPath = n.reduce(0) { ($0 << 8) | Int($1) }
            }
            guard parts.isAtEnd else { return nil }
        }
        var keyUsage: Int?
        if let raw = values[Self.keyUsageOID] {
            guard let bits = DERReader.single(raw, 0x03)?.content, bits.count >= 2, bits.count <= 3, bits[0] <= 7 else { return nil }
            keyUsage = (Int(bits[1]) << 8) | (bits.count > 2 ? Int(bits[2]) : 0)
        }
        var purposes: [String]?
        if let raw = values[Self.extendedKeyUsageOID] {
            guard var parts = DERReader.single(raw, 0x30)?.reader() else { return nil }
            var all: [String] = []
            while !parts.isAtEnd {
                guard let oid = parts.next(0x06)?.content else { return nil }
                all.append(Hex.encode(oid))
            }
            if all.isEmpty { return nil }
            purposes = all
        }
        var uris: [String]?
        if let raw = values[Self.subjectAltName] {
            guard var parts = DERReader.single(raw, 0x30)?.reader() else { return nil }
            var all: [String] = []
            while !parts.isAtEnd {
                guard let uri = parts.next(0x86)?.content, !uri.isEmpty, uri.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e }) else { return nil }
                all.append(String(decoding: uri, as: UTF8.self))
            }
            if all.isEmpty { return nil }
            uris = all
        }
        self.der = der
        self.tbs = tbsElement.encoded
        self.tbsHead = Array(der[version.node.encodedBytes.startIndex..<wrapper.node.encodedBytes.startIndex])
        self.extensionList = order
        self.signatureCurveHash = curveHash
        self.signature = Array(signatureBits.dropFirst())
        self.serial = serial.content
        self.issuer = issuer.encoded
        self.subject = subject.encoded
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.spki = spki.encoded
        self.key = key
        self.extensions = values
        self.isCA = isCA
        self.maxPathLength = maxPath
        self.keyUsage = keyUsage
        self.extendedKeyUsage = purposes
        self.isExtendedKeyUsageCritical = isExtendedKeyUsageCritical
        self.uris = uris
    }

    static let digitalSignature = 0x8000
    static let contentCommitment = 0x4000
    private static let keyCertSign = 0x0400

    static func path(
        leaf: SigstoreCertificate, intermediates: [SigstoreCertificate], root: SigstoreCertificate, at seconds: Int64, for purpose: String = codeSigning
    ) -> [SigstoreCertificate]? {
        func mayIssue(_ issuer: SigstoreCertificate, _ below: [SigstoreCertificate]) -> Bool {
            let child = below[below.count - 1]
            guard issuer.subject == child.issuer, issuer.isValid(at: seconds), issuer.isCA else { return false }
            if let usage = issuer.keyUsage, usage & keyCertSign == 0 { return false }
            if let limit = issuer.maxPathLength, below.count - 1 > limit { return false }
            return child.isSigned(by: issuer)
        }
        func allowsPurpose(_ c: SigstoreCertificate) -> Bool {
            c.extendedKeyUsage.map { $0.contains(purpose) || $0.contains(anyExtendedKeyUsage) } ?? true
        }
        func extend(_ chain: [SigstoreCertificate], _ used: [Int]) -> [SigstoreCertificate]? {
            if mayIssue(root, chain) { return chain + [root] }
            if chain.count > intermediates.count { return nil }
            for (i, candidate) in intermediates.enumerated() where !used.contains(i) && mayIssue(candidate, chain) {
                if let found = extend(chain + [candidate], used + [i]) { return found }
            }
            return nil
        }
        guard leaf.isValid(at: seconds), let found = extend([leaf], []) else { return nil }
        if found.contains(where: { !allowsPurpose($0) || $0.hasNameConstraints }) { return nil }
        return found
    }
}
