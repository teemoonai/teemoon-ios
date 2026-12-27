import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

struct TrustedRootData: Sendable {
    struct Authority: Sendable {
        let root: SigstoreCertificate
        let intermediates: [SigstoreCertificate]
        let start: Int64?
        let end: Int64?
    }

    struct TimestampAuthority: Sendable {
        let chain: [SigstoreCertificate]
        let start: Int64?
        let end: Int64?
        var leaf: SigstoreCertificate { chain[0] }
    }

    enum LogKey: Sendable {
        case ecdsa(ECDSA.PublicKey)
        case ed25519([UInt8])

        func verifies(_ signature: [UInt8], _ message: [UInt8]) -> Bool {
            switch self {
            case .ecdsa(let key): ECDSA.verify(key, message: message, signature: signature)
            case .ed25519(let key): (try? Curve25519.Signing.PublicKey(rawRepresentation: key))?.isValidSignature(Data(signature), for: Data(message)) ?? false
            }
        }
    }

    struct Log: Sendable {
        let key: LogKey?
        let spki: [UInt8]
        let baseURL: String
        let start: Int64
        let end: Int64?
    }

    let authorities: [Authority]
    let logs: [String: Log]
    let ctLogs: [String: Log]
    let timestampAuthorities: [TimestampAuthority]
    let skipped: [TrustedRoot.SkippedEntry]

    var isUsable: Bool { !authorities.isEmpty && [logs, ctLogs].allSatisfy { $0.values.contains { $0.key != nil } } }

    static let mediaType = "application/vnd.dev.sigstore.trustedroot+json;version=0.1"
    static let maxBytes = 1 << 20

    private static func period(_ value: JSONValue?) -> (start: Int64?, end: Int64?)? {
        guard let value else { return (nil, nil) }
        guard let fields = StrictJSON.members(value, "start", "end") else { return nil }
        var out: (start: Int64?, end: Int64?) = (nil, nil)
        if let start = fields["start"] {
            guard let text = start.stringOrNil, let nanos = RFC3339.nanoseconds(text) else { return nil }
            out.start = nanos
        }
        if let end = fields["end"] {
            guard let text = end.stringOrNil, let nanos = RFC3339.nanoseconds(text) else { return nil }
            out.end = nanos
        }
        return out
    }

    private static func logs(_ value: JSONValue?, _ kind: TrustedRoot.SkippedEntry.Kind, _ skipped: inout [TrustedRoot.SkippedEntry]) -> [String: Log]? {
        guard let value else { return [:] }
        guard let items = value.arrayOrNil?.items else { return nil }
        var out: [String: Log] = [:]
        for item in items {
            guard let fields = StrictJSON.members(item, "baseUrl", "hashAlgorithm", "publicKey", "logId", "checkpointKeyId", "operator"),
                let algorithm = StrictJSON.string(fields["hashAlgorithm"]), sameBytes(algorithm, "SHA2_256"),
                let id = StrictJSON.bytes(StrictJSON.members(fields["logId"], "keyId")?["keyId"]),
                let key = StrictJSON.members(fields["publicKey"], "rawBytes", "keyDetails", "validFor"), let raw = StrictJSON.bytes(key["rawBytes"]),
                let details = StrictJSON.string(key["keyDetails"]), let validFor = key["validFor"], let valid = period(validFor),
                let start = valid.start
            else { return nil }
            var usable: LogKey?
            if sameBytes(details, "PKIX_ECDSA_P256_SHA_256") {
                guard let parsed = ECDSA.publicKey(spki: raw), parsed.curve == .p256 else { return nil }
                usable = .ecdsa(parsed)
            } else if sameBytes(details, "PKIX_ED25519") {
                let head: [UInt8] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]
                guard raw.count == 44, raw.starts(with: head) else { return nil }
                usable = .ed25519(Array(raw.dropFirst(head.count)))
            }
            let url = StrictJSON.string(fields["baseUrl"]) ?? ""
            if usable == nil { skipped.append(.init(kind: kind, url: url)) }
            out[Hex.encode(id)] = Log(key: usable, spki: raw, baseURL: url, start: start, end: valid.end)
        }
        return out
    }

    init?(json: [UInt8]) {
        guard json.count <= Self.maxBytes,
            let top = StrictJSON.members(StrictJSON.parse(json), "mediaType", "tlogs", "certificateAuthorities", "ctlogs", "timestampAuthorities"),
            let mediaType = StrictJSON.string(top["mediaType"]), sameBytes(mediaType, Self.mediaType)
        else { return nil }
        var skipped: [TrustedRoot.SkippedEntry] = []
        guard let authorities = Self.authorities(top["certificateAuthorities"], .certificateAuthority, atLeast: 1, &skipped),
            let logs = Self.logs(top["tlogs"], .log, &skipped), let ctLogs = Self.logs(top["ctlogs"], .certificateTransparencyLog, &skipped),
            let timestampAuthorities = Self.authorities(top["timestampAuthorities"], .timestampAuthority, atLeast: 2, &skipped)
        else { return nil }
        self.skipped = skipped
        self.authorities = authorities.map { Authority(root: $0.chain[$0.chain.count - 1], intermediates: Array($0.chain.dropLast()), start: $0.start, end: $0.end) }
        self.timestampAuthorities = timestampAuthorities.map { TimestampAuthority(chain: $0.chain, start: $0.start, end: $0.end) }
        self.logs = logs
        self.ctLogs = ctLogs
    }

    private static func authorities(
        _ value: JSONValue?, _ kind: TrustedRoot.SkippedEntry.Kind, atLeast: Int, _ skipped: inout [TrustedRoot.SkippedEntry]
    ) -> [(chain: [SigstoreCertificate], start: Int64?, end: Int64?)]? {
        guard let value else { return [] }
        guard let items = value.arrayOrNil?.items else { return nil }
        var out: [(chain: [SigstoreCertificate], start: Int64?, end: Int64?)] = []
        for item in items {
            guard let fields = StrictJSON.members(item, "subject", "uri", "certChain", "validFor", "operator"),
                let chain = StrictJSON.members(fields["certChain"], "certificates")?["certificates"]?.arrayOrNil?.items, !chain.isEmpty
            else { return nil }
            var ders: [[UInt8]] = []
            for entry in chain {
                guard let der = StrictJSON.bytes(StrictJSON.members(entry, "rawBytes")?["rawBytes"]) else { return nil }
                ders.append(der)
            }
            guard let valid = period(fields["validFor"]) else { return nil }
            let certificates = ders.compactMap { SigstoreCertificate(der: $0) }
            if certificates.count == ders.count, certificates.count >= atLeast {
                out.append((certificates, valid.start, valid.end))
            } else {
                skipped.append(.init(kind: kind, url: StrictJSON.string(fields["uri"]) ?? ""))
            }
        }
        return out
    }
}

enum BundleVerifier {
    static let maxBundleBytes = 1 << 20
    private static let maxSubjects = 1024
    private static let maxSubjectDigests = 32
    private static let maxProofHashes = 64
    private static let mediaTypes = ["application/vnd.dev.sigstore.bundle.v0.3+json", "application/vnd.dev.sigstore.bundle+json;version=0.3"]
    static let inToto = "application/vnd.in-toto+json"

    struct Parsed: Sendable {
        let certificate: SigstoreCertificate
        let signed: Signed
        let signature: [UInt8]
        let entry: Entry
        let timestamp: [UInt8]?
        let statedTime: Int64?
    }

    enum Signed: Sendable {
        case statement([UInt8])
        case artifact(sha256: [UInt8])
    }

    struct Entry: Sendable {
        let logIndex: Int64
        let logID: [UInt8]
        let integratedTime: Int64
        let signedEntryTimestamp: [UInt8]?
        let isV2: Bool
        let proofIndex: Int64
        let rootHash: [UInt8]
        let treeSize: Int64
        let hashes: [[UInt8]]
        let checkpoint: String
        let body: [UInt8]
    }

    private static func isOneOf(_ name: [UInt8], _ allowed: String...) -> Bool { allowed.contains { Array($0.utf8) == name } }

    static func parse(_ json: [UInt8]) throws(BundleRefusal) -> Parsed {
        guard json.count <= maxBundleBytes, let top = StrictJSON.parse(json)?.objectOrNil, let mediaType = StrictJSON.string(top["mediaType"]) else {
            throw .bundleInvalid
        }
        guard mediaTypes.contains(where: { sameBytes($0, mediaType) }) else { throw .bundleUnsupported }
        let isArtifact = top.has("messageSignature")
        guard top.fields.keys.allSatisfy({ isOneOf($0, "mediaType", "verificationMaterial", "dsseEnvelope", "messageSignature") }), !(isArtifact && top.has("dsseEnvelope")),
            let material = top["verificationMaterial"]?.objectOrNil
        else { throw .bundleInvalid }
        if material.has("publicKey") || material.has("x509CertificateChain") { throw .bundleUnsupported }
        var stamps: [JSONValue] = []
        if let data = material["timestampVerificationData"] {
            guard let fields = StrictJSON.members(data, "rfc3161Timestamps") else { throw .bundleInvalid }
            if let list = fields["rfc3161Timestamps"] {
                guard let items = list.arrayOrNil?.items, items.count <= 1 else { throw .bundleUnsupported }
                stamps = items
            }
        }
        guard material.fields.keys.allSatisfy({ isOneOf($0, "certificate", "tlogEntries", "timestampVerificationData") }),
            let der = StrictJSON.bytes(StrictJSON.members(material["certificate"], "rawBytes")?["rawBytes"]),
            let entries = material["tlogEntries"]?.arrayOrNil?.items
        else { throw .bundleInvalid }
        if entries.count != 1 { throw entries.isEmpty ? .logEntryInvalid : .bundleUnsupported }
        var timestamp: [UInt8]?
        if let stamp = stamps.first {
            guard let response = StrictJSON.bytes(StrictJSON.members(stamp, "signedTimestamp")?["signedTimestamp"]) else { throw .bundleInvalid }
            timestamp = response
        }

        if isArtifact {
            guard let message = StrictJSON.members(top["messageSignature"], "messageDigest", "signature"), let sig = StrictJSON.bytes(message["signature"]),
                let named = StrictJSON.members(message["messageDigest"], "algorithm", "digest"), let digest = StrictJSON.bytes(named["digest"])
            else { throw .bundleInvalid }
            guard let algorithm = StrictJSON.string(named["algorithm"]), sameBytes(algorithm, "SHA2_256") else { throw .bundleUnsupported }
            guard let certificate = SigstoreCertificate(der: der) else { throw .certificateInvalid }
            let entry = try entry(entries[0], kind: "hashedrekord", hasTimestamp: timestamp != nil)
            var statedTime: Int64?
            if entry.signedEntryTimestamp != nil, let timestamp {
                guard let time = TimestampResponse(timestamp)?.statedTime else { throw .bundleUnsupported }
                statedTime = time
            }
            return Parsed(certificate: certificate, signed: .artifact(sha256: digest), signature: sig, entry: entry, timestamp: timestamp, statedTime: statedTime)
        }
        guard let envelope = StrictJSON.members(top["dsseEnvelope"], "payload", "payloadType", "signatures"), let payload = StrictJSON.bytes(envelope["payload"])
        else { throw .bundleInvalid }
        guard let payloadType = StrictJSON.string(envelope["payloadType"]), sameBytes(payloadType, inToto) else { throw .statementInvalid }
        guard let signatures = envelope["signatures"]?.arrayOrNil?.items else { throw .bundleInvalid }
        if signatures.count != 1 { throw .signatureInvalid }
        guard let signature = StrictJSON.members(signatures[0], "sig", "keyid"), signature["keyid"].map({ $0.stringOrNil != nil }) ?? true,
            let sig = StrictJSON.bytes(signature["sig"])
        else { throw .bundleInvalid }
        guard let certificate = SigstoreCertificate(der: der) else { throw .certificateInvalid }
        let entry = try entry(entries[0], kind: "dsse", hasTimestamp: timestamp != nil)
        if entry.signedEntryTimestamp != nil, timestamp != nil { throw .bundleUnsupported }
        return Parsed(certificate: certificate, signed: .statement(payload), signature: sig, entry: entry, timestamp: timestamp, statedTime: nil)
    }

    private static func entry(_ value: JSONValue, kind wanted: String, hasTimestamp: Bool) throws(BundleRefusal) -> Entry {
        guard let fields = StrictJSON.members(value, "logIndex", "logId", "kindVersion", "integratedTime", "inclusionPromise", "inclusionProof", "canonicalizedBody"),
            let kind = StrictJSON.members(fields["kindVersion"], "kind", "version"), let kindName = StrictJSON.string(kind["kind"]),
            let kindVersion = StrictJSON.string(kind["version"])
        else { throw .bundleInvalid }
        let isV2 = sameBytes(kindName, "hashedrekord") && sameBytes(kindVersion, "0.0.2")
        guard isV2 || (sameBytes(kindName, wanted) && sameBytes(kindVersion, "0.0.1")) else { throw .bundleUnsupported }
        guard let logID = StrictJSON.bytes(StrictJSON.members(fields["logId"], "keyId")?["keyId"]), let body = StrictJSON.bytes(fields["canonicalizedBody"]),
            let logIndex = StrictJSON.int64(fields["logIndex"])
        else { throw .bundleInvalid }
        var set: [UInt8]?
        if let promiseValue = fields["inclusionPromise"] {
            guard let promise = StrictJSON.members(promiseValue, "signedEntryTimestamp"), let bytes = StrictJSON.bytes(promise["signedEntryTimestamp"]) else {
                throw .bundleInvalid
            }
            set = bytes
        }
        var integratedTime: Int64 = 0
        if let timeValue = fields["integratedTime"] {
            guard let time = StrictJSON.int64(timeValue) else { throw .bundleInvalid }
            integratedTime = time
        }
        guard set.map({ !$0.isEmpty && integratedTime != 0 && !isV2 }) ?? hasTimestamp else { throw .bundleUnsupported }
        guard let proofValue = fields["inclusionProof"], let proof = StrictJSON.members(proofValue, "logIndex", "rootHash", "treeSize", "hashes", "checkpoint") else {
            throw .bundleInvalid
        }
        var hashes: [[UInt8]] = []
        if let list = proof["hashes"] {
            guard let items = list.arrayOrNil?.items else { throw .bundleInvalid }
            for item in items {
                guard let hash = StrictJSON.bytes(item) else { throw .bundleInvalid }
                hashes.append(hash)
            }
        }
        if hashes.count > maxProofHashes { throw .inclusionProofInvalid }
        guard let checkpoint = StrictJSON.string(StrictJSON.members(proof["checkpoint"], "envelope")?["envelope"]),
            let proofIndex = StrictJSON.int64(proof["logIndex"]), let rootHash = StrictJSON.bytes(proof["rootHash"]), let treeSize = StrictJSON.int64(proof["treeSize"])
        else { throw .bundleInvalid }
        return Entry(
            logIndex: logIndex, logID: logID, integratedTime: integratedTime, signedEntryTimestamp: set, isV2: isV2, proofIndex: proofIndex, rootHash: rootHash,
            treeSize: treeSize, hashes: hashes, checkpoint: checkpoint, body: body)
    }

    static func verify(_ parsed: Parsed, root: TrustedRootData, digest: [UInt8], identity: String, issuer: String) throws(BundleRefusal) {
        let certificate = parsed.certificate
        let entry = parsed.entry
        guard certificate.key.curve == .p256 else { throw .bundleUnsupported }

        guard let log = root.logs[Hex.encode(entry.logID)] else { throw .logUnknown }
        guard let logKey = log.key else { throw .bundleUnsupported }
        let time: Int64
        if entry.signedEntryTimestamp != nil {
            time = entry.integratedTime
        } else {
            guard let response = parsed.timestamp.flatMap(TimestampResponse.init),
                let vouched = root.timestampAuthorities.lazy.compactMap({ response.time(of: parsed.signature, by: $0) }).first
            else { throw .timestampInvalid }
            time = vouched
        }
        let (timeNanos, overflows) = time.multipliedReportingOverflow(by: 1_000_000_000)
        if overflows { throw .logEntryInvalid }
        if log.start > timeNanos { throw .logEntryInvalid }
        if let end = log.end, end < timeNanos { throw .logEntryInvalid }
        if let promise = entry.signedEntryTimestamp, !logKey.verifies(promise, Rekor.signedEntryTimestampPayload(entry)) { throw .logEntryInvalid }
        try Rekor.verifyInclusion(entry, log: log, key: logKey)
        if entry.isV2 {
            guard entry.body == Rekor.bodyV2(signed: parsed.signed, signature: parsed.signature, certificateDER: certificate.der) else { throw .logEntryInvalid }
        } else {
            try Rekor.verifyBody(entry.body, signed: parsed.signed, signature: parsed.signature, certificateDER: certificate.der)
        }
        guard certificate.isValid(at: time) else { throw .certificateUntrusted }
        // A time the log did not sign decides nothing.
        if entry.signedEntryTimestamp == nil, entry.integratedTime != 0, !certificate.isValid(at: entry.integratedTime) { throw .certificateUntrusted }

        // This time can only refuse: the certificate must be valid then too.
        var statedNanos: Int64?
        if let stated = parsed.statedTime {
            let (nanos, overflows) = stated.multipliedReportingOverflow(by: 1_000_000_000)
            guard !overflows else { throw .certificateUntrusted }
            statedNanos = nanos
        }

        var chain: [SigstoreCertificate]?
        for authority in root.authorities {
            if let start = authority.start, timeNanos < start { continue }
            if let end = authority.end, timeNanos > end { continue }
            if let stated = parsed.statedTime, let nanos = statedNanos {
                if let start = authority.start, nanos < start { continue }
                if let end = authority.end, nanos > end { continue }
                if SigstoreCertificate.path(leaf: certificate, intermediates: authority.intermediates, root: authority.root, at: stated) == nil { continue }
            }
            if let found = SigstoreCertificate.path(leaf: certificate, intermediates: authority.intermediates, root: authority.root, at: time) {
                chain = found
                break
            }
        }
        guard let chain else { throw .certificateUntrusted }

        try SCT.verify(leaf: certificate, issuer: chain[1], logs: root.ctLogs)

        switch parsed.signed {
        case .statement(let payload):
            guard ECDSA.verify(certificate.key, message: pae(inToto, payload), signature: parsed.signature) else { throw .signatureInvalid }

            var matched = false
            for subject in try statement(payload)["subject"]?.arrayOrNil?.items ?? [] {
                for (algorithm, value) in subject.objectOrNil?["digest"]?.objectOrNil?.fields ?? [:] {
                    guard let text = value.stringOrNil, let bytes = Hex.decodePlain(text) else { throw .statementInvalid }
                    if algorithm == Array("sha256".utf8), bytes == digest { matched = true }
                }
            }
            guard matched else { throw .subjectMismatch }
        case .artifact(let signedDigest):
            // The digest in the bundle is unverified until it is compared with the artifact's.
            guard signedDigest == digest else { throw .subjectMismatch }
            guard ECDSA.verify(certificate.key, sha256Digest: digest, signature: parsed.signature) else { throw .signatureInvalid }
        }

        guard let first = certificate.uris?.first, sameBytes(first, identity), isPlainURI(identity) else { throw .identityMismatch }
        guard let certified = Fulcio.issuer(certificate), sameBytes(certified, issuer), !issuer.isEmpty else { throw .identityMismatch }
    }

    static func host(of url: String) -> String? {
        guard isPlainURI(url), !url.utf8.contains(UInt8(ascii: "@")), let start = url.range(of: "://")?.upperBound else { return nil }
        let host = url[start...].prefix { $0 != "/" && $0 != ":" }
        return host.isEmpty || host.utf8.contains(UInt8(ascii: "+")) ? nil : String(host)
    }

    static func isPlainURI(_ uri: String) -> Bool {
        let c = Array(uri.utf8)
        guard let at = (0..<max(0, c.count - 2)).first(where: { c[$0] == UInt8(ascii: ":") && c[$0 + 1] == UInt8(ascii: "/") && c[$0 + 2] == UInt8(ascii: "/") }),
            at >= 1, c[..<at].allSatisfy({ $0 >= 0x61 && $0 <= 0x7a }), at + 3 < c.count, c[at + 3] != UInt8(ascii: "/")
        else { return false }
        return c[(at + 3)...].allSatisfy { ($0 >= 0x61 && $0 <= 0x7a) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x30 && $0 <= 0x39) || "-._~/:@+".utf8.contains($0) }
    }

    static func pae(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let typeBytes = Array(type.utf8)
        return Array("DSSEv1 \(typeBytes.count) ".utf8) + typeBytes + Array(" \(payload.count) ".utf8) + payload
    }

    static func statement(_ payload: [UInt8]) throws(BundleRefusal) -> JSONObject {
        guard let top = StrictJSON.members(StrictJSON.parse(payload), "_type", "subject", "predicateType", "predicate") else { throw .statementInvalid }
        for name in ["_type", "predicateType"] {
            if let value = top[name], value.stringOrNil == nil { throw .statementInvalid }
        }
        if let predicate = top["predicate"], predicate.objectOrNil == nil { throw .statementInvalid }
        var subjects: [JSONValue] = []
        if let list = top["subject"] {
            guard let items = list.arrayOrNil?.items else { throw .statementInvalid }
            subjects = items
        }
        if subjects.count > maxSubjects { throw .statementInvalid }
        for subject in subjects {
            guard let fields = StrictJSON.members(subject, "name", "uri", "digest", "content", "downloadLocation", "mediaType", "annotations") else {
                throw .statementInvalid
            }
            for name in ["name", "uri", "content", "downloadLocation", "mediaType"] {
                if let value = fields[name], value.stringOrNil == nil { throw .statementInvalid }
            }
            if let annotations = fields["annotations"], annotations.objectOrNil == nil { throw .statementInvalid }
            if let digest = fields["digest"] {
                guard let digests = digest.objectOrNil?.fields, digests.count <= maxSubjectDigests, digests.values.allSatisfy({ $0.stringOrNil != nil }) else {
                    throw .statementInvalid
                }
            }
        }
        return top
    }
}

enum Fulcio {
    private static func utf8String(_ value: [UInt8]) -> String? { DERReader.single(value, 0x0c).flatMap { Utf8.decode($0.content) } }

    static func claim(_ certificate: SigstoreCertificate, modern: UInt8, legacy: UInt8, legacyPrefix: String) -> String? {
        if let value = certificate.extension(SigstoreCertificate.fulcio(modern)) { return utf8String(value) }
        if let value = certificate.extension(SigstoreCertificate.fulcio(legacy)) { return Utf8.decode(value).map { legacyPrefix + $0 } }
        return nil
    }

    static func issuer(_ certificate: SigstoreCertificate) -> String? {
        for n in UInt8(8)...22 {
            if let value = certificate.extension(SigstoreCertificate.fulcio(n)), utf8String(value) == nil { return nil }
        }
        var legacy: String?
        if let value = certificate.extension(SigstoreCertificate.fulcio(1)) {
            guard let text = Utf8.decode(value) else { return nil }
            legacy = text
        }
        let modern = certificate.extension(SigstoreCertificate.fulcio(8)).flatMap(utf8String)
        if let legacy, let modern, !sameBytes(legacy, modern) { return nil }
        return modern ?? legacy
    }
}

enum Rekor {
    static func signedEntryTimestampPayload(_ entry: BundleVerifier.Entry) -> [UInt8] {
        Array(
            ("{\"body\":\"\(Base64Std.encode(entry.body))\",\"integratedTime\":\(entry.integratedTime),"
                + "\"logID\":\"\(Hex.encode(entry.logID))\",\"logIndex\":\(entry.logIndex)}").utf8)
    }

    static func verifyInclusion(_ entry: BundleVerifier.Entry, log: TrustedRootData.Log, key: TrustedRootData.LogKey) throws(BundleRefusal) {
        if entry.isV2, entry.proofIndex != entry.logIndex { throw .inclusionProofInvalid }
        guard entry.proofIndex < entry.treeSize, entry.rootHash.count == 32, entry.hashes.allSatisfy({ $0.count == 32 }) else { throw .inclusionProofInvalid }
        let index = UInt64(entry.proofIndex)
        let size = UInt64(entry.treeSize)
        let inner = 64 - (index ^ (size - 1)).leadingZeroBitCount
        let border = inner >= 64 ? 0 : (index >> UInt64(inner)).nonzeroBitCount
        guard entry.hashes.count == inner + border else { throw .inclusionProofInvalid }
        var hash = Bytes.sha256([0] + entry.body)
        for (i, sibling) in entry.hashes.enumerated() {
            hash = i < inner && (index >> UInt64(i)) & 1 == 0 ? Bytes.sha256([1] + hash + sibling) : Bytes.sha256([1] + sibling + hash)
        }
        guard hash == entry.rootHash else { throw .inclusionProofInvalid }

        let text = Array(entry.checkpoint.utf8)
        let newline = UInt8(ascii: "\n")
        guard let split = (0..<max(0, text.count - 1)).last(where: { text[$0] == newline && text[$0 + 1] == newline }), text.last == newline else {
            throw .inclusionProofInvalid
        }
        let note = Array(text[...split])
        let lines = note.split(separator: newline, omittingEmptySubsequences: false).map(Array.init)
        guard lines.count >= 4 else { throw .inclusionProofInvalid }
        let origin = lines[0]
        var host: String?
        if entry.isV2 {
            host = BundleVerifier.host(of: log.baseURL)
            guard let host, origin == Array(host.utf8), text.allSatisfy({ $0 >= 0x20 || $0 == newline }) else { throw .inclusionProofInvalid }
        } else {
            let marker = Array(" - ".utf8)
            guard let dash = (0..<max(0, origin.count - 2)).last(where: { Array(origin[$0..<($0 + 3)]) == marker }), dash + 3 < origin.count,
                origin[(dash + 3)...].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 })
            else { throw .bundleUnsupported }
        }
        guard !lines[1].isEmpty, lines[1].count <= 18, lines[1].allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
            let noteRoot = Base64Std.decode(String(decoding: lines[2], as: UTF8.self))
        else { throw .inclusionProofInvalid }
        let noteSize = lines[1].reduce(UInt64(0)) { $0 * 10 + UInt64($1 - 0x30) }
        // The proof's tree size must match, not only its root.
        guard noteRoot == entry.rootHash, noteSize == size else { throw .inclusionProofInvalid }
        let signatureLines = Array(text[(split + 2)...].dropLast()).split(separator: newline, omittingEmptySubsequences: false)
        guard signatureLines.count <= maxCheckpointSignatures else { throw .inclusionProofInvalid }
        let keyHint = Array(Bytes.sha256(noteKey(key, log, host)).prefix(4))
        let emDash: [UInt8] = [0xe2, 0x80, 0x94]
        var isSigned = false
        for line in signatureLines {
            let parts = line.split(separator: UInt8(ascii: " "), omittingEmptySubsequences: false).map(Array.init)
            guard parts.count == 3, parts[0] == emDash, !parts[1].isEmpty, let blob = Base64Std.decode(String(decoding: parts[2], as: UTF8.self)), blob.count >= 5
            else { throw .inclusionProofInvalid }
            if let host {
                // Witnesses may sign too. Only the log's own signature counts.
                guard parts[1].allSatisfy({ $0 > 0x20 && $0 < 0x7f && $0 != UInt8(ascii: "+") }) else { throw .inclusionProofInvalid }
                if parts[1] != Array(host.utf8) || Array(blob[0..<4]) != keyHint { continue }
            }
            guard Array(blob[0..<4]) == keyHint, key.verifies(Array(blob[4...]), note) else { throw .inclusionProofInvalid }
            isSigned = true
        }
        guard isSigned else { throw .inclusionProofInvalid }
    }

    private static let maxCheckpointSignatures = 100

    private static func noteKey(_ key: TrustedRootData.LogKey, _ log: TrustedRootData.Log, _ host: String?) -> [UInt8] {
        switch key {
        case .ecdsa: log.spki
        case .ed25519(let raw): Array((host ?? "").utf8) + [0x0a, 0x01] + raw
        }
    }

    static func bodyV2(signed: BundleVerifier.Signed, signature: [UInt8], certificateDER: [UInt8]) -> [UInt8] {
        let digest =
            switch signed {
            case .statement(let payload): Bytes.sha256(BundleVerifier.pae(BundleVerifier.inToto, payload))
            case .artifact(let sha256): sha256
            }
        return Array(
            ("{\"apiVersion\":\"0.0.2\",\"kind\":\"hashedrekord\",\"spec\":{\"hashedRekordV002\":{\"data\":{\"algorithm\":\"SHA2_256\",\"digest\":\"\(Base64Std.encode(digest))\"},"
                + "\"signature\":{\"content\":\"\(Base64Std.encode(signature))\",\"verifier\":{\"keyDetails\":\"PKIX_ECDSA_P256_SHA_256\","
                + "\"x509Certificate\":{\"rawBytes\":\"\(Base64Std.encode(certificateDER))\"}}}}}}").utf8)
    }

    static func verifyBody(_ body: [UInt8], signed: BundleVerifier.Signed, signature: [UInt8], certificateDER: [UInt8]) throws(BundleRefusal) {
        let wantedKind: String, digest: [UInt8]
        switch signed {
        case .statement(let payload): (wantedKind, digest) = ("dsse", Bytes.sha256(payload))
        case .artifact(let sha256): (wantedKind, digest) = ("hashedrekord", sha256)
        }
        guard let top = StrictJSON.members(StrictJSON.parse(body), "apiVersion", "kind", "spec") else { throw .logEntryInvalid }
        guard let kind = StrictJSON.string(top["kind"]), sameBytes(kind, wantedKind), let version = StrictJSON.string(top["apiVersion"]), sameBytes(version, "0.0.1")
        else { throw .bundleUnsupported }
        func hash(_ value: JSONValue?) throws(BundleRefusal) -> [UInt8] {
            guard let fields = StrictJSON.members(value, "algorithm", "value"), let algorithm = StrictJSON.string(fields["algorithm"]),
                sameBytes(algorithm, "sha256"), let value = StrictJSON.string(fields["value"]).flatMap(Hex.decodePlain)
            else { throw .logEntryInvalid }
            return value
        }
        let namedDigest: [UInt8], namedSignature: JSONValue?, namedCertificate: JSONValue?
        switch signed {
        case .statement:
            guard let spec = StrictJSON.members(top["spec"], "envelopeHash", "payloadHash", "signatures") else { throw .logEntryInvalid }
            _ = try hash(spec["envelopeHash"])
            namedDigest = try hash(spec["payloadHash"])
            guard let signatures = spec["signatures"]?.arrayOrNil?.items, signatures.count == 1, let named = StrictJSON.members(signatures[0], "signature", "verifier")
            else { throw .logEntryInvalid }
            (namedSignature, namedCertificate) = (named["signature"], named["verifier"])
        case .artifact:
            guard let spec = StrictJSON.members(top["spec"], "data", "signature"), let data = StrictJSON.members(spec["data"], "hash"),
                let named = StrictJSON.members(spec["signature"], "content", "publicKey"), let key = StrictJSON.members(named["publicKey"], "content")
            else { throw .logEntryInvalid }
            namedDigest = try hash(data["hash"])
            (namedSignature, namedCertificate) = (named["content"], key["content"])
        }
        guard namedDigest == digest, StrictJSON.bytes(namedSignature) == signature, let pem = StrictJSON.bytes(namedCertificate), PEM.certificate(pem) == certificateDER
        else { throw .logEntryInvalid }
    }
}

enum SCT {
    private struct Reader {
        let b: [UInt8]
        var at = 0

        mutating func take(_ n: Int) throws(BundleRefusal) -> [UInt8] {
            guard n >= 0, b.count - at >= n else { throw .sctInvalid }
            at += n
            return Array(b[(at - n)..<at])
        }

        mutating func uint(_ n: Int) throws(BundleRefusal) -> Int { try take(n).reduce(0) { ($0 << 8) | Int($1) } }
        var isAtEnd: Bool { at == b.count }
    }

    static func verify(leaf: SigstoreCertificate, issuer: SigstoreCertificate, logs: [String: TrustedRootData.Log]) throws(BundleRefusal) {
        // A pre-certificate signer would change what was signed.
        if issuer.extendedKeyUsage?.contains(SigstoreCertificate.ctPrecertificateSigning) == true { throw .bundleUnsupported }
        guard let ext = leaf.extension(SigstoreCertificate.sctList), let wrapped = DERReader.single(ext, 0x04)?.content else { throw .sctInvalid }
        var list = Reader(b: wrapped)
        var all = Reader(b: try list.take(try list.uint(2)))
        guard list.isAtEnd else { throw .sctInvalid }
        let precertificate = leaf.tbs(without: SigstoreCertificate.sctList)
        let issuerKeyHash = Bytes.sha256(issuer.spki)
        var verified = false
        while !all.isAtEnd {
            var sct = Reader(b: try all.take(try all.uint(2)))
            let version = try sct.uint(1)
            let logID = try sct.take(32)
            let timestamp = try sct.take(8)
            let extensions = try sct.take(try sct.uint(2))
            let hashAlgorithm = try sct.uint(1)
            let signatureAlgorithm = try sct.uint(1)
            let signature = try sct.take(try sct.uint(2))
            guard sct.isAtEnd, version == 0 else { throw .sctInvalid }
            if verified { continue }
            guard let log = logs[Hex.encode(logID)] else { continue }
            let millis = timestamp.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard millis <= UInt64(Int64.max / 1_000_000) else { continue }
            let nanos = Int64(millis) * 1_000_000
            if nanos < log.start { continue }
            if let end = log.end, nanos > end { continue }
            guard case .ecdsa(let key)? = log.key, hashAlgorithm == 4, signatureAlgorithm == 3 else { continue }
            let n = precertificate.count
            let signed: [UInt8] =
                [0, 0] + timestamp + [0, 1] + issuerKeyHash + [UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)] + precertificate
                + [UInt8((extensions.count >> 8) & 0xff), UInt8(extensions.count & 0xff)] + extensions
            if ECDSA.verify(key, message: signed, signature: signature) { verified = true }
        }
        guard verified else { throw .sctInvalid }
    }
}
