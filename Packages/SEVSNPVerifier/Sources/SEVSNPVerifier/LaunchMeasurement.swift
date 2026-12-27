//
//  LaunchMeasurement.swift
//  SEVSNPVerifier
//
//  Which guest image an SEV-SNP report's MEASUREMENT stands for. dstack ships, with each OS image, a recipe for its
//  launch digest (`measurement.snp.cbor`) listed in the image's `sha256sum.txt`; SHA-256 of that list is the
//  `os_image_hash`. Recomputing the digest from the recipe and comparing it with a VERIFIED report's MEASUREMENT
//  proves the guest booted that image's firmware, kernel, initramfs and command line (which pins the root
//  filesystem), on that many vCPUs. A port of dstack-mr `verify_sev_launch`.
//
//  The recipe arrives unsigned beside the report: it is evidence only through the comparison. Whether the
//  `os_image_hash` is an image anyone reviewed is the caller's question.
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct SNPLaunch: Equatable, Sendable {
    /// SHA-256 of the image's `sha256sum.txt`: the same identity a TDX guest's boot log carries.
    public let osImageHash: Data
    /// `dstack.rootfs_hash` from the measured kernel command line.
    public let rootfsHash: Data
    public let commandLine: String
    public let vcpus: Int
    public let mrConfig: MrConfigV3

    /// The key service the signed launch names (`key_provider_id`); nil when it names none or an empty one.
    public var keyService: Data? { mrConfig.keyProviderID.flatMap { $0.isEmpty ? nil : $0 } }

    /// `vmConfig` is the attestation's config JSON (`sev_snp_measurement`, `os_image_hash`, `mr_config`). Throws unless
    /// the recipe is the one the image lists, recomputes to the report's MEASUREMENT, and HOST_DATA commits to the
    /// app identity. It counts only beside near.ai's verified claims for the same report.
    public init(report: SNPReport, vmConfig: String) throws {
        guard let config = try? JSONSerialization.jsonObject(with: Data(vmConfig.utf8)) as? [String: Any] else {
            throw SEVSNPError.launch("vm_config is not a json object")
        }
        guard let imageHex = config["os_image_hash"] as? String, let image = MrConfigV3.hex(imageHex), image.count == 32 else {
            throw SEVSNPError.launch("vm_config has no os_image_hash")
        }
        guard let documentText = config["sev_snp_measurement"] as? String,
              let document = try? JSONSerialization.jsonObject(with: Data(documentText.utf8)) as? [String: Any] else {
            throw SEVSNPError.launch("vm_config has no sev_snp_measurement document")
        }
        let known: Set<String> = ["checksum_file", "measurement", "vcpus", "vcpu_type", "guest_features"]
        if let unknown = document.keys.first(where: { !known.contains($0) }) {
            throw SEVSNPError.launch("sev_snp_measurement has an unknown field \(unknown)")
        }
        // Decoded strictly typed: a JSON true must never read as the number 1.
        guard let typed = try? JSONDecoder().decode(MeasurementDocument.self, from: Data(documentText.utf8)),
              let checksumFile = Data(base64Encoded: typed.checksum_file), let recipeBytes = Data(base64Encoded: typed.measurement) else {
            throw SEVSNPError.launch("sev_snp_measurement is missing a field")
        }
        let (vcpus, features, vcpuType) = (typed.vcpus, typed.guest_features, typed.vcpu_type)
        guard Data(SHA256.hash(data: checksumFile)) == image else {
            throw SEVSNPError.launch("os_image_hash is not the hash of the image's checksum file")
        }
        guard try ChecksumFile.hash(of: "measurement.snp.cbor", in: checksumFile) == Data(SHA256.hash(data: recipeBytes)) else {
            throw SEVSNPError.launch("the measurement recipe is not the one the image's checksum file lists")
        }
        let recipe = try SNPImageRecipe(cbor: [UInt8](recipeBytes))
        let expected = try recipe.launchDigest(vcpus: vcpus, vcpuType: vcpuType, guestFeatures: features)
        guard Data(expected) == report.measurement else { throw SEVSNPError.launch("the launch measurement is not this image's") }
        guard let mrConfigDocument = config["mr_config"] as? String else { throw SEVSNPError.launch("vm_config has no mr_config") }
        guard MrConfigV3.hostData(ofDocument: mrConfigDocument) == report.hostData else {
            throw SEVSNPError.mrConfig("host_data does not commit to the mr_config document")
        }
        osImageHash = image
        rootfsHash = try recipe.rootfsHash()
        commandLine = recipe.commandLine
        self.vcpus = Int(vcpus)
        mrConfig = try MrConfigV3(document: mrConfigDocument)
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    private struct MeasurementDocument: Decodable {
        let checksum_file: String, measurement: String, vcpus: UInt64, vcpu_type: String, guest_features: UInt64
    }
}

/// `sha256sum.txt`: "<64 lowercase hex>  <name>" per line. A line that doesn't parse, or a name listed twice, is refused.
enum ChecksumFile {
    static func hash(of name: String, in file: Data) throws -> Data {
        guard let text = String(data: file, encoding: .utf8) else { throw SEVSNPError.launch("checksum file is not utf-8") }
        var found: Data?
        var seen = Set<String>()
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.components(separatedBy: "  ")
            guard parts.count == 2, parts[0].count == 64, parts[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let hash = MrConfigV3.hex(parts[0]), validName(parts[1]), seen.insert(parts[1]).inserted else {
                throw SEVSNPError.launch("checksum file has a malformed or repeated line")
            }
            if parts[1] == name { found = hash }
        }
        guard let found else { throw SEVSNPError.launch("checksum file does not list \(name)") }
        return found
    }

    private static func validName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        func alphanumeric(_ b: UInt8) -> Bool { (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) }
        guard let first = bytes.first, alphanumeric(first), name != "sha256sum.txt" else { return false }
        return bytes.allSatisfy { alphanumeric($0) || $0 == 46 || $0 == 95 || $0 == 45 }
    }
}

/// `measurement.snp.cbor`, version 3: what of an OS image SEV-SNP measures at launch.
struct SNPImageRecipe: Equatable {
    struct Section: Equatable { let gpa: UInt64; let size: UInt64; let type: UInt64 }

    let commandLine: String
    let ovmfHash: [UInt8]
    let kernelHash: [UInt8]
    let initrdHash: [UInt8]
    let hashesTableGPA: UInt64
    let resetEIP: UInt64
    let sections: [Section]

    static let maxVCPUs: UInt64 = 512
    static let maxSections = 64
    static let maxPages: UInt64 = 0x1_0000

    init(cbor: [UInt8]) throws {
        var reader = CBORReader(cbor)
        guard case .map(let fields) = try reader.value(), reader.isAtEnd else { throw SEVSNPError.launch("measurement recipe is not one cbor map") }
        let known: Set<String> = ["version", "cmdline", "ovmf_hash", "kernel_hash", "initrd_hash", "hashes_table_gpa", "reset_eip", "ovmf_sections"]
        guard Set(fields.keys) == known else { throw SEVSNPError.launch("measurement recipe has unexpected fields") }
        guard case .unsigned(3)? = fields["version"] else { throw SEVSNPError.launch("measurement recipe is not version 3") }
        guard case .text(let cmdline)? = fields["cmdline"], case .bytes(let ovmf)? = fields["ovmf_hash"], ovmf.count == 48,
              case .bytes(let kernel)? = fields["kernel_hash"], kernel.count == 32,
              case .bytes(let initrd)? = fields["initrd_hash"], initrd.isEmpty || initrd.count == 32,
              case .unsigned(let gpa)? = fields["hashes_table_gpa"], gpa != 0,
              case .unsigned(let eip)? = fields["reset_eip"], eip != 0, eip <= UInt64(UInt32.max),
              case .array(let rawSections)? = fields["ovmf_sections"], !rawSections.isEmpty, rawSections.count <= Self.maxSections else {
            throw SEVSNPError.launch("measurement recipe has a malformed field")
        }
        commandLine = cmdline.trimmingCharacters(in: .whitespaces)
        ovmfHash = ovmf; kernelHash = kernel
        initrdHash = initrd.isEmpty ? Array(SHA256.hash(data: Data())) : initrd
        hashesTableGPA = gpa; resetEIP = eip
        sections = try rawSections.map { raw in
            guard case .map(let s) = raw, Set(s.keys) == ["gpa", "size", "type"], case .unsigned(let gpa)? = s["gpa"],
                  case .unsigned(let size)? = s["size"], size != 0, case .unsigned(let type)? = s["type"], [1, 2, 3, 4, 0x10].contains(type) else {
                throw SEVSNPError.launch("measurement recipe has a malformed section")
            }
            return Section(gpa: gpa, size: size, type: type)
        }
        var pages: UInt64 = 0
        for section in sections {
            let (sum, overflow) = pages.addingReportingOverflow((section.size + 4095) / 4096)
            guard !overflow, sum <= Self.maxPages else { throw SEVSNPError.launch("measurement recipe measures too many pages") }
            pages = sum
        }
        guard sections.contains(where: { $0.type == 0x10 }) else { throw SEVSNPError.launch("measurement recipe has no kernel hashes section") }
        _ = try rootfsHash()
    }

    /// The root filesystem the measured command line pins: exactly one `dstack.rootfs_hash=<64 hex>`.
    func rootfsHash() throws -> Data {
        let values = commandLine.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("dstack.rootfs_hash=") }
        guard values.count == 1, let hash = MrConfigV3.hex(String(values[0].dropFirst("dstack.rootfs_hash=".count))), hash.count == 32 else {
            throw SEVSNPError.launch("the measured command line does not pin exactly one root filesystem")
        }
        return hash
    }

    func launchDigest(vcpus: UInt64, vcpuType: String, guestFeatures: UInt64) throws -> [UInt8] {
        // SNPActive must be set; beyond it dstack launches with at most SecureTSC.
        guard guestFeatures & 1 == 1, guestFeatures & ~UInt64(1 | 1 << 9) == 0 else { throw SEVSNPError.launch("unsupported guest features") }
        guard (1...Self.maxVCPUs).contains(vcpus) else { throw SEVSNPError.launch("unsupported vcpu count") }
        let signature = try Self.cpuSignature(vcpuType)
        var digest = ovmfHash
        func extend(_ type: UInt8, _ gpa: UInt64, _ contents: [UInt8]) {
            var block = [UInt8](repeating: 0, count: 0x70)
            block.replaceSubrange(0..<48, with: digest)
            block.replaceSubrange(48..<96, with: contents)
            block[96] = 0x70
            block[98] = type
            for i in 0..<8 { block[104 + i] = UInt8(truncatingIfNeeded: gpa >> (8 * UInt64(i))) }
            digest = Array(SHA384.hash(data: Data(block)))
        }
        let zeros = [UInt8](repeating: 0, count: 48)
        for section in sections {
            switch section.type {
            case 1, 4: for offset in stride(from: UInt64(0), to: section.size, by: 4096) { extend(0x03, section.gpa + offset, zeros) }
            case 2: extend(0x05, section.gpa, zeros)
            case 3: extend(0x06, section.gpa, zeros)
            default: extend(0x01, section.gpa, Array(SHA384.hash(data: Data(try hashesPage()))))
            }
        }
        let boot = Self.vmsaPage(eip: 0xFFFF_FFF0, signature: signature, features: guestFeatures)
        let other = Self.vmsaPage(eip: resetEIP, signature: signature, features: guestFeatures)
        let bootHash = Array(SHA384.hash(data: Data(boot))), otherHash = Array(SHA384.hash(data: Data(other)))
        for i in 0..<vcpus { extend(0x02, 0x0000_FFFF_FFFF_F000, i == 0 ? bootHash : otherHash) }
        return digest
    }

    /// The page OVMF checks the kernel, initramfs and command line against before booting them.
    private func hashesPage() throws -> [UInt8] {
        func entry(_ guid: [UInt8], _ hash: [UInt8]) -> [UInt8] { guid + [50, 0] + hash }
        let cmdlineHash = Array(SHA256.hash(data: Data(commandLine.utf8) + Data([0])))
        let table: [UInt8] = [0x06, 0xD6, 0x38, 0x94, 0x22, 0x4F, 0xC9, 0x4C, 0xB4, 0x79, 0xA7, 0x93, 0xD4, 0x11, 0xFD, 0x21] + [168, 0]
            + entry([0xD8, 0x2D, 0xD0, 0x97, 0x20, 0xBD, 0x94, 0x4C, 0xAA, 0x78, 0xE7, 0x71, 0x4D, 0x36, 0xAB, 0x2A], cmdlineHash)
            + entry([0x31, 0xF7, 0xBA, 0x44, 0x2F, 0x3A, 0xD7, 0x4B, 0x9A, 0xF1, 0x41, 0xE2, 0x91, 0x69, 0x78, 0x1D], initrdHash)
            + entry([0x37, 0x94, 0xE7, 0x4D, 0xD2, 0xAB, 0x7F, 0x42, 0xB8, 0x35, 0xD5, 0xB1, 0x72, 0xD2, 0x04, 0x5B], kernelHash)
        let offset = Int(hashesTableGPA & 0xFFF)
        guard offset + 176 <= 4096 else { throw SEVSNPError.launch("the hashes table overflows its page") }
        var page = [UInt8](repeating: 0, count: 4096)
        page.replaceSubrange(offset..<offset + table.count, with: table)
        return page
    }

    private static func cpuSignature(_ type: String) throws -> UInt64 {
        func signature(_ family: UInt64, _ model: UInt64, _ stepping: UInt64) -> UInt64 {
            (family - 0xF) << 20 | (model >> 4) << 16 | 0xF << 8 | (model & 0xF) << 4 | stepping
        }
        switch type.trimmingCharacters(in: .whitespaces).lowercased() {
        case "epyc", "epyc-v1", "epyc-v2", "epyc-ibpb", "epyc-v3", "epyc-v4": return signature(23, 1, 2)
        case "epyc-rome", "epyc-rome-v1", "epyc-rome-v2", "epyc-rome-v3": return signature(23, 49, 0)
        case "epyc-milan", "epyc-milan-v1", "epyc-milan-v2": return signature(25, 1, 1)
        case "epyc-genoa", "epyc-genoa-v1": return signature(25, 17, 0)
        default: throw SEVSNPError.launch("unknown vcpu type")
        }
    }

    /// The initial register state QEMU gives a vCPU (VMSA), as SEV-SNP measures it.
    private static func vmsaPage(eip: UInt64, signature: UInt64, features: UInt64) -> [UInt8] {
        var page = [UInt8](repeating: 0, count: 4096)
        func write(_ value: UInt64, at offset: Int, bytes: Int) {
            for i in 0..<bytes { page[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(i))) }
        }
        func segment(_ offset: Int, selector: UInt64, attributes: UInt64, base: UInt64 = 0) {
            write(selector, at: offset, bytes: 2); write(attributes, at: offset + 2, bytes: 2)
            write(0xFFFF, at: offset + 4, bytes: 4); write(base, at: offset + 8, bytes: 8)
        }
        segment(0x000, selector: 0, attributes: 0x93)
        segment(0x010, selector: 0xF000, attributes: 0x9B, base: eip & 0xFFFF_0000)
        for offset in [0x020, 0x030, 0x040, 0x050] { segment(offset, selector: 0, attributes: 0x93) }
        segment(0x060, selector: 0, attributes: 0x00)
        segment(0x070, selector: 0, attributes: 0x82)
        segment(0x080, selector: 0, attributes: 0x00)
        segment(0x090, selector: 0, attributes: 0x8B)
        write(0x1000, at: 0x0D0, bytes: 8)
        write(0x40, at: 0x148, bytes: 8)
        write(0x10, at: 0x158, bytes: 8)
        write(0x400, at: 0x160, bytes: 8)
        write(0xFFFF_0FF0, at: 0x168, bytes: 8)
        write(0x2, at: 0x170, bytes: 8)
        write(eip & 0xFFFF, at: 0x178, bytes: 8)
        write(0x0007_0406_0007_0406, at: 0x268, bytes: 8)
        write(signature, at: 0x310, bytes: 8)
        write(features, at: 0x3B0, bytes: 8)
        write(0x1, at: 0x3E8, bytes: 8)
        write(0x1F80, at: 0x408, bytes: 4)
        write(0x037F, at: 0x410, bytes: 2)
        return page
    }
}

/// The part of CBOR a measurement recipe uses: unsigned integers, byte and text strings, arrays and text-keyed maps,
/// all with definite lengths. Anything else is refused.
enum CBORValue: Equatable {
    case unsigned(UInt64), bytes([UInt8]), text(String), array([CBORValue]), map([String: CBORValue])
}

struct CBORReader {
    private let input: [UInt8]
    private var at = 0
    init(_ input: [UInt8]) { self.input = input }
    var isAtEnd: Bool { at == input.count }

    private mutating func take(_ count: UInt64) throws -> ArraySlice<UInt8> {
        guard count <= UInt64(input.count - at) else { throw SEVSNPError.launch("cbor is truncated") }
        defer { at += Int(count) }
        return input[at..<at + Int(count)]
    }

    mutating func value(depth: Int = 0) throws -> CBORValue {
        guard depth < 8 else { throw SEVSNPError.launch("cbor is nested too deeply") }
        let head = try take(1).first!
        let argument: UInt64
        switch head & 0x1F {
        case 0...23: argument = UInt64(head & 0x1F)
        case 24: argument = try take(1).reduce(0) { $0 << 8 | UInt64($1) }
        case 25: argument = try take(2).reduce(0) { $0 << 8 | UInt64($1) }
        case 26: argument = try take(4).reduce(0) { $0 << 8 | UInt64($1) }
        case 27: argument = try take(8).reduce(0) { $0 << 8 | UInt64($1) }
        default: throw SEVSNPError.launch("unsupported cbor encoding")
        }
        switch head >> 5 {
        case 0: return .unsigned(argument)
        case 2: return .bytes(Array(try take(argument)))
        case 3:
            guard let text = String(bytes: try take(argument), encoding: .utf8) else { throw SEVSNPError.launch("cbor text is not utf-8") }
            return .text(text)
        case 4:
            guard argument <= 4096 else { throw SEVSNPError.launch("cbor array is too long") }
            return .array(try (0..<argument).map { _ in try value(depth: depth + 1) })
        case 5:
            guard argument <= 64 else { throw SEVSNPError.launch("cbor map is too long") }
            var map: [String: CBORValue] = [:]
            for _ in 0..<argument {
                guard case .text(let key) = try value(depth: depth + 1), map[key] == nil else { throw SEVSNPError.launch("cbor map key is not unique text") }
                map[key] = try value(depth: depth + 1)
            }
            return .map(map)
        default: throw SEVSNPError.launch("unsupported cbor type")
        }
    }
}
