//
//  SNPReport.swift
//  SEVSNPVerifier
//
//  The 1184-byte AMD SEV-SNP attestation report (SEV-SNP ABI spec, ATTESTATION_REPORT), versions 3 to 5.
//  Parsing proves nothing: only near.ai's SDK, over AMD's documents, says a report is genuine.
//

import Foundation

public enum SEVSNPError: Error, Equatable, Sendable {
    case reportLength(Int)
    case unsupportedReportVersion(UInt32)
    case unsupportedCPU(family: UInt8, model: UInt8)
    case policy(String)
    case certificate(String)
    case chain(String)
    case vcekBinding(String)
    case reportSignature
    case attestation(String)
    case mrConfig(String)
    case launch(String)
    case revocation(String)
}

public enum AMDProduct: String, Equatable, Sendable, CaseIterable {
    case milan = "Milan", genoa = "Genoa", turin = "Turin"
}

/// One TCB_VERSION. `fmc` exists from Turin on; the byte order differs by product, so never decode one without it.
public struct SNPTCB: Equatable, Sendable {
    public let fmc: UInt8?
    public let bootloader: UInt8
    public let tee: UInt8
    public let snp: UInt8
    public let microcode: UInt8

    public init(fmc: UInt8?, bootloader: UInt8, tee: UInt8, snp: UInt8, microcode: UInt8) {
        self.fmc = fmc; self.bootloader = bootloader; self.tee = tee; self.snp = snp; self.microcode = microcode
    }

    init(_ b: ArraySlice<UInt8>, product: AMDProduct) {
        let b = Array(b)
        if product == .turin {
            self.init(fmc: b[0], bootloader: b[1], tee: b[2], snp: b[3], microcode: b[7])
        } else {
            self.init(fmc: nil, bootloader: b[0], tee: b[1], snp: b[6], microcode: b[7])
        }
    }

    /// Every component at or above `minimum`'s. A minimum that names an FMC level fails a TCB that has none.
    public func meets(_ minimum: SNPTCB) -> Bool {
        if let need = minimum.fmc {
            guard let have = fmc, have >= need else { return false }
        }
        return bootloader >= minimum.bootloader && tee >= minimum.tee && snp >= minimum.snp && microcode >= minimum.microcode
    }
}

public struct SNPReport: Equatable, Sendable {
    public static let length = 1184
    static let signedLength = 0x2A0

    public let bytes: [UInt8]
    public let version: UInt32
    public let guestSVN: UInt32
    public let policy: UInt64
    public let vmpl: UInt32
    public let signatureAlgorithm: UInt32
    public let platformInfo: UInt64
    public let keyInfo: UInt32
    public let cpuidFamily: UInt8
    public let cpuidModel: UInt8
    public let cpuidStepping: UInt8
    public let product: AMDProduct

    public var reportData: Data { Data(bytes[0x50..<0x90]) }
    public var measurement: Data { Data(bytes[0x90..<0xC0]) }
    public var hostData: Data { Data(bytes[0xC0..<0xE0]) }
    public var chipID: Data { Data(bytes[0x1A0..<0x1E0]) }
    public var currentTCB: SNPTCB { SNPTCB(bytes[0x38..<0x40], product: product) }
    public var reportedTCB: SNPTCB { SNPTCB(bytes[0x180..<0x188], product: product) }
    public var committedTCB: SNPTCB { SNPTCB(bytes[0x1E0..<0x1E8], product: product) }
    public var launchTCB: SNPTCB { SNPTCB(bytes[0x1F0..<0x1F8], product: product) }

    // Guest policy bits.
    public var smtAllowed: Bool { policy >> 16 & 1 == 1 }
    public var migrationAgentAllowed: Bool { policy >> 18 & 1 == 1 }
    public var debugAllowed: Bool { policy >> 19 & 1 == 1 }
    public var raplDisableRequired: Bool { policy >> 23 & 1 == 1 }
    public var ciphertextHidingRequired: Bool { policy >> 24 & 1 == 1 }
    // Platform info bits.
    public var platformSMTEnabled: Bool { platformInfo & 1 == 1 }
    public var platformRAPLDisabled: Bool { platformInfo >> 3 & 1 == 1 }
    public var platformCiphertextHiding: Bool { platformInfo >> 4 & 1 == 1 }
    // Key info bits.
    public var chipKeyMasked: Bool { keyInfo >> 1 & 1 == 1 }
    /// 0 is the VCEK, 1 the VLEK (a cloud provider's key): only the VCEK is accepted.
    public var signingKey: UInt32 { keyInfo >> 2 & 0b111 }

    var signedBytes: [UInt8] { Array(bytes[0..<Self.signedLength]) }
    /// r ‖ s, each 48 bytes big-endian, or nil when either doesn't fit P-384 (the report stores 72 bytes little-endian).
    var signatureRS: [UInt8]? {
        func component(_ at: Int) -> [UInt8]? {
            let le = bytes[at..<at + 72]
            guard le.suffix(24).allSatisfy({ $0 == 0 }) else { return nil }
            return le.prefix(48).reversed()
        }
        guard let r = component(Self.signedLength), let s = component(Self.signedLength + 72) else { return nil }
        return r + s
    }

    public init(_ data: Data) throws {
        let b = [UInt8](data)
        guard b.count == Self.length else { throw SEVSNPError.reportLength(b.count) }
        func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[at + $1]) << (8 * UInt32($1)) } }
        func u64(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(b[at + $1]) << (8 * UInt64($1)) } }
        bytes = b
        version = u32(0)
        // Version 2 has no CPUID fields, so its product (and its TCB byte order) would be a guess: not accepted.
        guard (3...5).contains(version) else { throw SEVSNPError.unsupportedReportVersion(version) }
        guestSVN = u32(4)
        policy = u64(8)
        vmpl = u32(0x30)
        signatureAlgorithm = u32(0x34)
        platformInfo = u64(0x40)
        keyInfo = u32(0x48)
        cpuidFamily = b[0x188]; cpuidModel = b[0x189]; cpuidStepping = b[0x18A]
        switch (cpuidFamily, cpuidModel) {
        case (0x19, 0x00...0x0F): product = .milan
        case (0x19, 0x10...0x1F), (0x19, 0xA0...0xAF): product = .genoa
        case (0x1A, 0x00...0x11): product = .turin
        default: throw SEVSNPError.unsupportedCPU(family: cpuidFamily, model: cpuidModel)
        }
    }

    /// CPUID Fn0000_0001 EAX as AMD's security bulletins print it, e.g. "00b00f21".
    public var cpuid: String {
        let (family, model, stepping) = (UInt32(cpuidFamily), UInt32(cpuidModel), UInt32(cpuidStepping))
        let eax = (family &- 0xF) << 20 | (model >> 4) << 16 | 0xF << 8 | (model & 0xF) << 4 | stepping
        return String(format: "%08x", eax)
    }

    /// The report's policy fields, as dstack's verifier requires them (sev-snp-qvl validate_amd_snp_report_policy).
    public func checkPolicy() throws {
        if vmpl != 0 { throw SEVSNPError.policy("report was not generated at vmpl0") }
        if debugAllowed { throw SEVSNPError.policy("guest policy allows debug") }
        if migrationAgentAllowed { throw SEVSNPError.policy("guest policy allows a migration agent") }
        if chipKeyMasked { throw SEVSNPError.policy("report masks the chip signing key") }
        if signingKey != 0 { throw SEVSNPError.policy("report is not signed by a vcek (signing key \(signingKey))") }
        if signatureAlgorithm != 1 { throw SEVSNPError.policy("signature algorithm \(signatureAlgorithm) is not ecdsa p-384") }
        if !smtAllowed && platformSMTEnabled { throw SEVSNPError.policy("platform has smt enabled but the guest policy forbids it") }
        if raplDisableRequired && !platformRAPLDisabled { throw SEVSNPError.policy("guest policy requires rapl disabled") }
        if ciphertextHidingRequired && !platformCiphertextHiding { throw SEVSNPError.policy("guest policy requires ciphertext hiding") }
    }
}
