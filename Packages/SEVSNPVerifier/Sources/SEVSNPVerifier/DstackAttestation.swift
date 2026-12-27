//
//  DstackAttestation.swift
//  SEVSNPVerifier
//
//  dstack's `dstack_attestation` blob for an AMD SEV-SNP guest (dstack-attest VersionedAttestation V0, SCALE) and the
//  MrConfigV3 document its HOST_DATA binds. Decoding proves nothing: check the report first, then `hostDataBinds`.
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct DstackSNPAttestation: Equatable, Sendable {
    public let report: Data
    /// ASK and VCEK when the guest's kernel exposed them; near.ai's hosts send none, so they come from AMD's key server.
    public let certificateChain: [Data]
    public let mrConfigDocument: String
    public let runtimeEventCount: Int
    public let reportData: Data
    public let vmConfig: String

    static let maxBytes = 10 * 1024 * 1024

    public init(_ data: Data) throws {
        var reader = SCALEReader([UInt8](data))
        guard data.count <= Self.maxBytes else { throw SEVSNPError.attestation("attestation is too large") }
        // V0 is the SCALE schema; V1 (MessagePack) is not read here.
        guard try reader.byte() == 0 else { throw SEVSNPError.attestation("unsupported attestation version") }
        let variant = try reader.byte()
        guard variant == 3 else { throw SEVSNPError.attestation("not an amd sev-snp attestation (variant \(variant))") }
        report = Data(try reader.bytes())
        let certificates = try reader.compact()
        guard certificates <= 8 else { throw SEVSNPError.attestation("too many certificates") }
        certificateChain = try (0..<certificates).map { _ in Data(try reader.bytes()) }
        mrConfigDocument = try reader.string()
        runtimeEventCount = try reader.compact()
        for _ in 0..<runtimeEventCount { _ = try reader.string(); _ = try reader.bytes() }
        reportData = Data(try reader.take(64))
        vmConfig = try reader.string()
        guard reader.isAtEnd else { throw SEVSNPError.attestation("trailing bytes after the attestation") }
    }
}

struct SCALEReader {
    private let input: [UInt8]
    private var at = 0
    init(_ input: [UInt8]) { self.input = input }

    var isAtEnd: Bool { at == input.count }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, input.count - at >= count else { throw SEVSNPError.attestation("attestation is truncated") }
        defer { at += count }
        return input[at..<at + count]
    }

    mutating func byte() throws -> UInt8 { try take(1).first! }

    /// A SCALE compact length. The big-integer mode is refused: no field here is that long.
    mutating func compact() throws -> Int {
        let first = try byte()
        let extra: Int
        switch first & 0b11 {
        case 0: return Int(first >> 2)
        case 1: extra = 1
        case 2: extra = 3
        default: throw SEVSNPError.attestation("unsupported length encoding")
        }
        let rest = try take(extra)
        let raw = rest.reversed().reduce(0) { $0 << 8 | Int($1) } << 8 | Int(first)
        return raw >> 2
    }

    mutating func bytes() throws -> ArraySlice<UInt8> { try take(try compact()) }

    mutating func string() throws -> String {
        guard let text = String(bytes: try bytes(), encoding: .utf8) else { throw SEVSNPError.attestation("text is not utf-8") }
        return text
    }
}

/// The app identity a dstack SEV-SNP guest launches with. The host supplies it; SNP's HOST_DATA commits to its bytes.
public struct MrConfigV3: Equatable, Sendable {
    public let composeHash: Data
    public let appID: Data?
    public let instanceID: Data?
    public let keyProvider: String
    public let keyProviderID: Data?
    public let gpuPolicyHash: Data?
    public let appEpoch: Int?

    private static let knownFields: Set<String> = ["version", "app_id", "compose_hash", "gpu_policy_hash", "key_provider",
                                                   "key_provider_id", "instance_id", "init_script_hashes", "app_epoch"]

    public init(document: String) throws {
        guard let object = try? JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any] else {
            throw SEVSNPError.mrConfig("mr_config is not a json object")
        }
        if let unknown = object.keys.first(where: { !Self.knownFields.contains($0) }) {
            throw SEVSNPError.mrConfig("mr_config has an unknown field \(unknown)")
        }
        guard (object["version"] as? NSNumber)?.intValue == 3, !(object["version"] is Bool) else {
            throw SEVSNPError.mrConfig("mr_config is not version 3")
        }
        func hex(_ name: String) throws -> Data? {
            guard let value = object[name], !(value is NSNull) else { return nil }
            guard let text = value as? String, let data = Self.hex(text) else { throw SEVSNPError.mrConfig("mr_config \(name) is not hex") }
            return data
        }
        guard let compose = try hex("compose_hash"), compose.count == 32 else { throw SEVSNPError.mrConfig("mr_config has no 32-byte compose_hash") }
        guard let provider = object["key_provider"] as? String else { throw SEVSNPError.mrConfig("mr_config has no key_provider") }
        composeHash = compose
        appID = try hex("app_id")
        instanceID = try hex("instance_id")
        keyProvider = provider
        keyProviderID = try hex("key_provider_id")
        gpuPolicyHash = try hex("gpu_policy_hash")
        appEpoch = (object["app_epoch"] as? NSNumber)?.intValue
    }

    /// SHA-256("dstack-mr-config-v3:" ‖ 0x00 ‖ document), over the document's exact bytes (dstack-types mr_config.rs).
    public static func hostData(ofDocument document: String) -> Data {
        var hasher = SHA256()
        hasher.update(data: Data("dstack-mr-config-v3:".utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(document.utf8))
        return Data(hasher.finalize())
    }

    static func hex(_ text: String) -> Data? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: c - 48
            case 97...102: c - 87
            case 65...70: c - 55
            default: nil
            }
        }
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
        }
        return out
    }
}

public extension DstackSNPAttestation {
    /// The app identity this attestation's HOST_DATA commits to; throws unless the document hashes to it. Only as good
    /// as the report: it counts beside near.ai's verified claims for the same bytes, never alone.
    func boundMrConfig(report: SNPReport) throws -> MrConfigV3 {
        guard report.bytes == [UInt8](self.report) else { throw SEVSNPError.attestation("not this attestation's report") }
        guard reportData == report.reportData else { throw SEVSNPError.attestation("the attestation's report_data is not the report's") }
        guard MrConfigV3.hostData(ofDocument: mrConfigDocument) == report.hostData else {
            throw SEVSNPError.mrConfig("host_data does not commit to the mr_config document")
        }
        return try MrConfigV3(document: mrConfigDocument)
    }
}
