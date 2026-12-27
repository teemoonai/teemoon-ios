import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

struct TUFFile {
    enum Role: String, Sendable, CaseIterable { case root, timestamp, snapshot, targets }

    struct Entry: Sendable {
        var version: Int64 = 0
        var length: Int64?
        var hashes: [(name: String, value: [UInt8])] = []

        func fits(_ bytes: [UInt8]) -> Bool {
            if let length, length != Int64(bytes.count) { return false }
            return hashes.allSatisfy { hash in
                switch hash.name {
                case "sha256": Bytes.sha256(bytes) == hash.value
                case "sha512": Array(SHA512.hash(data: bytes)) == hash.value
                default: false
                }
            }
        }
    }

    let role: Role
    let bytes: [UInt8]
    let version: Int64
    let expires: Int64
    let signed: JSONObject
    private let payload: [UInt8]
    private let signatures: [(keyID: String, signature: [UInt8])]

    init(_ bytes: [UInt8], _ role: Role) throws(TrustedRootUpdateError.Reason) {
        guard let top = StrictJSON.parse(bytes)?.objectOrNil, let value = top["signed"], let signed = value.objectOrNil, let list = top["signatures"]?.arrayOrNil?.items,
            let type = signed["_type"]?.stringOrNil, sameBytes(type, role.rawValue), let spec = signed["spec_version"]?.stringOrNil, Self.isKnown(specVersion: spec),
            let version = Self.integer(signed["version"]), version >= 1, let expires = signed["expires"]?.stringOrNil, expires.utf8.count == 20, let expires = RFC3339.nanoseconds(expires),
            let payload = CanonicalJSON.encode(value)
        else { throw .metadataInvalid }
        var signatures: [(keyID: String, signature: [UInt8])] = []
        for item in list {
            guard let fields = item.objectOrNil, let id = fields["keyid"]?.stringOrNil, let signature = fields["sig"]?.stringOrNil.flatMap(Hex.decodePlain),
                !signatures.contains(where: { sameBytes($0.keyID, id) })
            else { throw .metadataInvalid }
            signatures.append((id, signature))
        }
        (self.role, self.bytes, self.version, self.expires, self.signed, self.payload, self.signatures) = (role, bytes, version, expires, signed, payload, signatures)
        try checkForm()
    }

    private func checkForm() throws(TrustedRootUpdateError.Reason) {
        switch role {
        case .root:
            guard case .bool? = signed["consistent_snapshot"], let roles = signed["roles"]?.objectOrNil, Role.allCases.allSatisfy({ roles.has($0.rawValue) }), Self.areKeys(signed["keys"]),
                roles.fields.values.allSatisfy(Self.isRole)
            else { throw .metadataInvalid }
        case .timestamp, .snapshot: _ = try versions()
        case .targets:
            guard let targets = signed["targets"]?.objectOrNil?.fields else { throw .metadataInvalid }
            for value in targets.values { _ = try Self.targetEntry(value) }
            if let value = signed["delegations"] {
                guard let delegations = value.objectOrNil, Self.areKeys(delegations["keys"]),
                    delegations["roles"]?.arrayOrNil?.items.allSatisfy({ $0.objectOrNil?["name"]?.stringOrNil != nil && Self.isRole($0) }) ?? false
                else { throw .metadataInvalid }
            }
        }
    }

    private static func areKeys(_ value: JSONValue?) -> Bool {
        value?.objectOrNil?.fields.values.allSatisfy { key in
            ["keytype", "scheme"].allSatisfy { key.objectOrNil?[$0]?.stringOrNil != nil } && key.objectOrNil?["keyval"]?.objectOrNil?["public"]?.stringOrNil != nil
        } ?? false
    }

    private static func isRole(_ value: JSONValue) -> Bool {
        integer(value.objectOrNil?["threshold"]) != nil && value.objectOrNil?["keyids"]?.arrayOrNil?.items.allSatisfy { $0.stringOrNil != nil } ?? false
    }

    private static func isKnown(specVersion: String) -> Bool {
        let parts = specVersion.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        return (2...3).contains(parts.count) && parts[0].elementsEqual("1".utf8) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }
    }

    func isExpired(at now: Int64) -> Bool { now > expires }

    var isConsistentSnapshot: Bool { signed["consistent_snapshot"] == .bool(true) }

    private static func integer(_ value: JSONValue?) -> Int64? { if case .number? = value { StrictJSON.int64(value) } else { nil } }

    func meta(_ name: String) throws(TrustedRootUpdateError.Reason) -> Entry? {
        guard let value = signed["meta"]?.objectOrNil?[name] else { return nil }
        return try Self.metaEntry(value)
    }

    func versions() throws(TrustedRootUpdateError.Reason) -> [[UInt8]: Int64] {
        guard let meta = signed["meta"]?.objectOrNil else { throw .metadataInvalid }
        var out: [[UInt8]: Int64] = [:]
        for (name, value) in meta.fields { out[name] = try Self.metaEntry(value).version }
        return out
    }

    func target(_ path: String) throws(TrustedRootUpdateError.Reason) -> Entry? {
        guard let value = signed["targets"]?.objectOrNil?[path] else { return nil }
        return try Self.targetEntry(value)
    }

    private static func metaEntry(_ value: JSONValue) throws(TrustedRootUpdateError.Reason) -> Entry {
        guard let fields = value.objectOrNil, let version = integer(fields["version"]), version >= 1 else { throw .metadataInvalid }
        return Entry(version: version, length: fields.has("length") ? try length(fields, from: 1) : nil, hashes: fields.has("hashes") ? try hashes(fields) : [])
    }

    private static func targetEntry(_ value: JSONValue) throws(TrustedRootUpdateError.Reason) -> Entry {
        guard let fields = value.objectOrNil else { throw .metadataInvalid }
        return Entry(length: try length(fields, from: 0), hashes: try hashes(fields))
    }

    private static func length(_ fields: JSONObject, from least: Int64) throws(TrustedRootUpdateError.Reason) -> Int64 {
        guard let length = integer(fields["length"]), length >= least else { throw .metadataInvalid }
        return length
    }

    private static func hashes(_ fields: JSONObject) throws(TrustedRootUpdateError.Reason) -> [(name: String, value: [UInt8])] {
        guard let all = fields["hashes"]?.objectOrNil?.fields, !all.isEmpty else { throw .metadataInvalid }
        var out: [(name: String, value: [UInt8])] = []
        for (name, value) in all {
            guard let text = value.stringOrNil, let hash = Hex.decodePlain(text), sameBytes(Hex.encode(hash), text) else { throw .metadataInvalid }
            out.append((String(decoding: name, as: UTF8.self), hash))
        }
        return out
    }

    func verifySignatures(of file: TUFFile) throws(TrustedRootUpdateError.Reason) {
        guard role == .root, let keys = signed["keys"]?.objectOrNil, let role = signed["roles"]?.objectOrNil?[file.role.rawValue]?.objectOrNil,
            let threshold = Self.integer(role["threshold"]), threshold >= 1, let ids = role["keyids"]?.arrayOrNil?.items, !ids.isEmpty
        else { throw .metadataInvalid }
        var signers: Set<[UInt8]> = []
        for item in ids {
            guard let id = item.stringOrNil, let value = keys[id]?.objectOrNil else { throw .metadataInvalid }
            guard let signature = file.signatures.first(where: { sameBytes($0.keyID, id) })?.signature, !signature.isEmpty else { continue }
            guard let key = Key(value) else { throw .metadataInvalid }
            if key.verifies(signature, file.payload) { signers.insert(key.identity) }
        }
        guard signers.count >= threshold else { throw .signaturesInsufficient }
    }

    private struct Key {
        private enum Material {
            case ecdsa(ECDSA.PublicKey)
            case ed25519(Curve25519.Signing.PublicKey)
        }

        private let material: Material
        let identity: [UInt8]

        init?(_ fields: JSONObject) {
            guard let type = fields["keytype"]?.stringOrNil, let scheme = fields["scheme"]?.stringOrNil, let text = fields["keyval"]?.objectOrNil?["public"]?.stringOrNil else { return nil }
            switch (type, scheme) {
            case ("ecdsa", "ecdsa-sha2-nistp256"), ("ecdsa-sha2-nistp256", "ecdsa-sha2-nistp256"), ("ecdsa", "ecdsa-sha2-nistp384"):
                guard let spki = PEM.publicKey(Array(text.utf8)), let key = ECDSA.publicKey(spki: spki), key.curve == (scheme == "ecdsa-sha2-nistp256" ? .p256 : .p384) else { return nil }
                (material, identity) = (.ecdsa(key), spki)
            case ("ed25519", "ed25519"):
                guard let raw = Hex.decodePlain(text), raw.count == 32, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return nil }
                (material, identity) = (.ed25519(key), raw)
            default: return nil
            }
        }

        func verifies(_ signature: [UInt8], _ message: [UInt8]) -> Bool {
            switch material {
            case .ecdsa(let key): ECDSA.verify(key, message: message, signature: signature)
            case .ed25519(let key): key.isValidSignature(Data(signature), for: Data(message))
            }
        }
    }
}

enum CanonicalJSON {
    static func encode(_ value: JSONValue) -> [UInt8]? {
        var out: [UInt8] = []
        return write(value, &out) ? out : nil
    }

    private static func write(_ value: JSONValue, _ out: inout [UInt8]) -> Bool {
        switch value {
        case .null: out += "null".utf8
        case .bool(let b): out += (b ? "true" : "false").utf8
        case .number(let text):
            guard let n = Int64(text), String(n) == text else { return false }
            out += text.utf8
        case .string(let text): writeString(text.utf8, &out)
        case .array(let array):
            out.append(UInt8(ascii: "["))
            for (i, item) in array.items.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                guard write(item, &out) else { return false }
            }
            out.append(UInt8(ascii: "]"))
        case .object(let object):
            out.append(UInt8(ascii: "{"))
            for (i, member) in object.fields.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }).enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                writeString(member.key, &out)
                out.append(UInt8(ascii: ":"))
                guard write(member.value, &out) else { return false }
            }
            out.append(UInt8(ascii: "}"))
        }
        return true
    }

    private static func writeString(_ bytes: some Sequence<UInt8>, _ out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for b in bytes {
            if b == UInt8(ascii: "\"") || b == UInt8(ascii: "\\") { out.append(UInt8(ascii: "\\")) }
            out.append(b)
        }
        out.append(UInt8(ascii: "\""))
    }
}

struct TrustedMetadata {
    typealias Reason = TrustedRootUpdateError.Reason

    let now: Int64
    private(set) var root: TUFFile
    private(set) var timestamp: TUFFile?
    private(set) var snapshot: TUFFile?
    private(set) var targets: TUFFile?

    init(starting: [UInt8], now: Int64) throws(Reason) {
        root = try TUFFile(starting, .root)
        self.now = now
        try root.verifySignatures(of: root)
    }

    mutating func update(root bytes: [UInt8]) throws(Reason) {
        let next = try TUFFile(bytes, .root)
        try root.verifySignatures(of: next)
        guard next.version == root.version + 1 else { throw .versionInvalid }
        try next.verifySignatures(of: next)
        root = next
    }

    func checkRoot() throws(Reason) { if root.isExpired(at: now) { throw .metadataExpired } }

    mutating func update(timestamp bytes: [UInt8]) throws(Reason) -> Bool {
        let next = try TUFFile(bytes, .timestamp)
        try root.verifySignatures(of: next)
        guard let named = try next.meta("snapshot.json") else { throw .metadataInvalid }
        if let timestamp {
            guard next.version >= timestamp.version else { throw .versionInvalid }
            if next.version == timestamp.version { return false }
            if let before = try timestamp.meta("snapshot.json"), named.version < before.version { throw .versionInvalid }
        }
        timestamp = next
        if next.isExpired(at: now) { throw .metadataExpired }
        return true
    }

    func snapshotEntry() throws(Reason) -> TUFFile.Entry {
        guard let timestamp, let entry = try timestamp.meta("snapshot.json") else { throw .metadataInvalid }
        if timestamp.isExpired(at: now) { throw .metadataExpired }
        return entry
    }

    mutating func update(snapshot bytes: [UInt8], isStored: Bool) throws(Reason) {
        let entry = try snapshotEntry()
        if !isStored, !entry.fits(bytes) { throw .contentMismatch }
        let next = try TUFFile(bytes, .snapshot)
        try root.verifySignatures(of: next)
        let versions = try next.versions()
        if let snapshot {
            for (name, version) in try snapshot.versions() {
                // Versions never go back and files never disappear.
                guard let new = versions[name], new >= version else { throw .versionInvalid }
            }
        }
        snapshot = next
        if next.isExpired(at: now) { throw .metadataExpired }
        guard next.version == entry.version else { throw .versionInvalid }
        guard entry.fits(bytes) else { throw .contentMismatch }
    }

    func targetsEntry() throws(Reason) -> TUFFile.Entry {
        guard let entry = try snapshot?.meta("targets.json") else { throw .metadataInvalid }
        return entry
    }

    mutating func update(targets bytes: [UInt8]) throws(Reason) {
        let entry = try targetsEntry()
        guard entry.fits(bytes) else { throw .contentMismatch }
        let next = try TUFFile(bytes, .targets)
        try root.verifySignatures(of: next)
        guard next.version == entry.version else { throw .versionInvalid }
        if next.isExpired(at: now) { throw .metadataExpired }
        targets = next
    }

    var expires: Int64 { [root, timestamp, snapshot, targets].compactMap { $0?.expires }.min() ?? root.expires }
}
