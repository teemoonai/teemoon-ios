#if canImport(CryptoKit)
internal import CryptoKit
let sha256Library = "CryptoKit"
#else
internal import Crypto
let sha256Library = "swift-crypto"
#endif

func sha256Hex(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
import Foundation

/// The verifier modules, pinned by SHA-256.
public enum VerifierModule: CaseIterable, Sendable {
    case snpTDXVerifier
    case dcap

    public var fileName: String {
        switch self {
        case .snpTDXVerifier: "snp-tdx-verifier.wasm"
        case .dcap: "dcap.wasm"
        }
    }

    public var pinnedSHA256: String {
        switch self {
        case .snpTDXVerifier: "8530ddabda45fe16136783576d2510f93042fba938acda8abfbb640ad6842bc3"
        case .dcap: "754c950896785f37bc64a50f84da5f3dbccd1675cea3f1d9386c1036f8e1b65e"
        }
    }

    var shape: Shape {
        switch self {
        case .snpTDXVerifier: .allocRun
        case .dcap: .wasiCommand
        }
    }

    func bundledBytes() throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: fileName, withExtension: nil),
            let data = try? Data(contentsOf: url)
        else {
            throw VerifierError.trap("\(fileName) is missing from the package resources")
        }
        return [UInt8](data)
    }

    func checkPin(_ bytes: [UInt8]) throws {
        let actual = sha256Hex(bytes)
        guard actual == pinnedSHA256 else {
            throw VerifierError.moduleHashMismatch(module: fileName, expected: pinnedSHA256, actual: actual)
        }
    }
}

extension VerifierModule {
    @_spi(EngineSelfTest) public func engineReproduces(request: Data, requestSHA256: String, replySHA256: String, limits: VerifierLimits = .init()) throws -> Bool {
        let request = [UInt8](request)
        guard sha256Hex(request) == requestSHA256.lowercased() else { return false }
        let loaded = try WasmKitEngine.shared.load(self)
        let reply: [UInt8]
        switch shape {
        case .allocRun: reply = try loaded.callAllocRun(input: request, limits: limits)
        case .wasiCommand: reply = try loaded.runCommand(stdin: request, limits: limits)
        }
        return sha256Hex(reply) == replySHA256.lowercased()
    }
}

/// Bounds on every module call.
public struct VerifierLimits: Sendable, Equatable {
    public let maxInputBytes: Int
    public let maxOutputBytes: Int
    public let maxMemoryPages: Int
    public let deadline: Duration

    public init(
        maxInputBytes: Int = 4 << 20,
        maxOutputBytes: Int = 4 << 20,
        maxMemoryPages: Int = 512,
        deadline: Duration = .seconds(120)
    ) {
        let (floor, ceiling) = (Self.floorValues, Self.ceilingValues)
        self.maxInputBytes = min(max(maxInputBytes, floor.input), ceiling.input)
        self.maxOutputBytes = min(max(maxOutputBytes, floor.output), ceiling.output)
        self.maxMemoryPages = min(max(maxMemoryPages, floor.pages), ceiling.pages)
        self.deadline = min(max(deadline, floor.deadline), ceiling.deadline)
    }

    private typealias Bounds = (input: Int, output: Int, pages: Int, deadline: Duration)
    private static let floorValues: Bounds = (0, 0, 1, .milliseconds(1))
    private static let ceilingValues: Bounds = (64 << 20, 64 << 20, 65536, .seconds(3600))

    public static var mobile: VerifierLimits { VerifierLimits(deadline: .seconds(15)) }

    public static var floor: VerifierLimits { VerifierLimits(maxInputBytes: 0, maxOutputBytes: 0, maxMemoryPages: 0, deadline: .zero) }
    public static var ceiling: VerifierLimits {
        VerifierLimits(maxInputBytes: .max, maxOutputBytes: .max, maxMemoryPages: .max, deadline: .seconds(Int64.max))
    }
}

/// Why a call returned no result.
public enum VerifierError: Error, Equatable, Sendable {
    case moduleHashMismatch(module: String, expected: String, actual: String)
    case unexpectedImports([String])
    case inputTooLarge(limit: Int, actual: Int)
    case outputTooLarge(limit: Int)
    case deadlineExceeded
    case cancelled
    case memoryLimitExceeded
    case engineUnavailable(reason: EngineUnavailableReason, detail: String)
    case trap(String)
    case invalidOutput(String)
    case check(code: String, reason: String? = nil, details: [String: String] = [:])
    /// The module refused its input. The message is the module's own.
    case rejected(String)
    case invalidInput(String)
}

/// Why the engine cannot run on this device.
public enum EngineUnavailableReason: String, Sendable, CaseIterable {
    case noSandbox = "no_sandbox"
    case wasmUnsupported = "wasm_unsupported"
    case selfTestFailed = "self_test_failed"
    case assetHashMismatch = "asset_hash_mismatch"
}

extension VerifierError {
    public var rejectionCode: RejectionCode? {
        guard case .rejected(let message) = self else { return nil }
        return RejectionCode(message: message)
    }
}

/// Stable codes for refusals that callers tell apart.
public enum RejectionCode: String, Sendable, CaseIterable {
    /// Fetch the CRL again, then retry.
    case crlOutsideValidity = "amd.crl_outside_validity"
    case certificateOutsideValidity = "amd.certificate_outside_validity"
    case vcekChipMismatch = "amd.vcek_chip_mismatch"
    case vcekTCBMismatch = "amd.vcek_tcb_mismatch"
    case revoked = "amd.revoked"
    case vlekOrMaskedReport = "amd.vlek_or_masked_report"
    case reportSignatureInvalid = "amd.report_signature_invalid"
    case certificateSignatureInvalid = "amd.certificate_signature_invalid"

    private var messages: [String] {
        switch self {
        case .crlOutsideValidity: ["AMD CRL outside validity period"]
        case .certificateOutsideValidity:
            ["ARK-Turin outside validity period", "SEV-Turin outside validity period", "SEV-VCEK outside validity period"]
        case .vcekChipMismatch: ["VCEK chip ID mismatch"]
        case .vcekTCBMismatch: ["VCEK TCB mismatch"]
        case .revoked: ["revoked AMD signing certificate"]
        case .vlekOrMaskedReport: ["expected an unmasked SNP VCEK report"]
        case .reportSignatureInvalid: ["invalid SNP report signature"]
        case .certificateSignatureInvalid: ["invalid AMD signature", "invalid RSA signature"]
        }
    }

    public init?(message: String) {
        guard let code = Self.allCases.first(where: { code in
            code.messages.contains { message == $0 || message.hasPrefix($0 + ": ") }
        }) else { return nil }
        self = code
    }
}
