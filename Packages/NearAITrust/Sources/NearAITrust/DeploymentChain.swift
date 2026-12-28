import Foundation
import NearAIInferenceSDK
import NearAIVerifier

/// One dstack attestation as every step of the chain is handed it: its bytes, the hex the modules take, and its
/// SHA-256, which each later step compares with the step before.
public struct DstackAttestationInput: Sendable, Equatable {
    public let bytes: Data
    public let hex: String
    public let sha256: Data

    public init(bytes: Data) {
        self.bytes = bytes
        hex = lowerHex(bytes)
        sha256 = NearAITrust.sha256(bytes)
    }
}

/// What `prepare` read from one attestation. Unverified: it only says which hardware check comes next.
public struct PreparedAttestation: Sendable {
    public let input: DstackAttestationInput
    public let evidence: PreparedEvidence
    /// AMD: the collateral the module says this report needs. nil for Intel.
    public let snpPaths: SNPCollateralPaths?

    fileprivate init(input: DstackAttestationInput, evidence: PreparedEvidence, snpPaths: SNPCollateralPaths?) {
        self.input = input
        self.evidence = evidence
        self.snpPaths = snpPaths
    }
}

/// Claims a module verified, tied to the attestation they were verified from. Only `DeploymentChain` builds one.
public struct VerifiedHardware: Sendable {
    public let input: DstackAttestationInput
    public let claims: HardwareClaims

    fileprivate init(input: DstackAttestationInput, claims: HardwareClaims) {
        self.input = input
        self.claims = claims
    }
}

public enum ChainFailure: Error, Equatable, Sendable {
    /// The SDK or a module refused: a verify, a check, a limit, or a load.
    case verifier(VerifierError)
    case modules(ModuleLoadFailure)
    /// `prepare` read another kind of hardware than the step asked for.
    case wrongKind(expected: String, actual: String)
    /// A step was handed something the step before it did not produce.
    case mispaired(String)

    /// This phone could not run the check (load, pin, limit, trap, unreadable output): says nothing about the evidence.
    public var isLocal: Bool {
        switch self {
        case .modules: true
        case .verifier(let error): error.isLocal
        case .wrongKind, .mispaired: false
        }
    }
}

extension VerifierError {
    /// A failure of this phone's run, not a refusal of the evidence: not checked, never a pass. `invalidInput` is the
    /// caller's input (collateral).
    public var isLocal: Bool {
        switch self {
        case .moduleHashMismatch, .unexpectedImports, .inputTooLarge, .outputTooLarge, .deadlineExceeded, .cancelled,
             .memoryLimitExceeded, .trap, .invalidOutput, .engineUnavailable: true
        case .check, .rejected, .invalidInput: false
        }
    }
}

/// prepare → (verify_snp_report | dcap verify) → verify_deployment, each step's input bound to the step before.
///
/// `verify_deployment` trusts the claims it is given. Never call `SNPTDXVerifier.verifyDeployment` outside this type,
/// and never loosen a binding below: a genuine quote beside another deployment is the failure they rule out.
public enum DeploymentChain {
    public static func prepare(_ input: DstackAttestationInput, modules: NearAIModules) throws(ChainFailure) -> PreparedAttestation {
        let evidence = try sdk { try modules.snp.prepare(attestation: input.hex) }
        let paths = try evidence.snpReport.map { report throws(ChainFailure) in try sdk { try modules.snp.snpCollateralPaths(report: report) } }
        return PreparedAttestation(input: input, evidence: evidence, snpPaths: paths)
    }

    /// AMD: the report in the prepared attestation, against AMD KDS collateral at `now` (Unix seconds).
    public static func verifySNP(_ prepared: PreparedAttestation, collateral: SNPCollateral, now: UInt64,
                                 modules: NearAIModules) throws(ChainFailure) -> VerifiedHardware {
        guard prepared.evidence.kind == "sev-snp", prepared.evidence.quote == nil, let report = prepared.evidence.snpReport else {
            throw ChainFailure.wrongKind(expected: "sev-snp", actual: prepared.evidence.kind)
        }
        let claims = try sdk {
            try modules.snp.verifySNPReport(report: report, collateral: collateral, now: now)
        }
        guard claims.kind == "sev-snp" else { throw ChainFailure.wrongKind(expected: "sev-snp", actual: claims.kind) }
        return VerifiedHardware(input: prepared.input, claims: claims)
    }

    /// AMD: the report in the prepared attestation, against AMD's documents as `services` gets and keeps them; near.ai's
    /// module holds each to its own end date. Throws `NearAIError`, or `CancellationError`.
    static func verifySNP(_ prepared: PreparedAttestation, services: NearServices) async throws -> VerifiedHardware {
        guard prepared.evidence.kind == "sev-snp", prepared.evidence.quote == nil, let report = prepared.evidence.snpReport, let paths = prepared.snpPaths else {
            throw ChainFailure.wrongKind(expected: "sev-snp", actual: prepared.evidence.kind)
        }
        let claims = try await services.checked(KeptDocuments.ofAMD(paths)) {
            try await AMDCPUVerifier.default(environment: services.environment).verify(report: report, policy: NearSDK.tcbPolicy)
        }
        guard claims.kind == "sev-snp" else { throw ChainFailure.wrongKind(expected: "sev-snp", actual: claims.kind) }
        return VerifiedHardware(input: prepared.input, claims: claims)
    }

    /// Intel: dcap verifies exactly the quote `prepare` read from this attestation; there is no way to hand it another.
    public static func verifyTDX(_ prepared: PreparedAttestation, collateral: QuoteCollateralV3, now: UInt64,
                                 policy: TCBPolicy, modules: NearAIModules) throws(ChainFailure) -> VerifiedHardware {
        guard prepared.evidence.kind == "tdx", let quote = prepared.evidence.quoteBytes, !quote.isEmpty else {
            throw ChainFailure.wrongKind(expected: "tdx", actual: prepared.evidence.kind)
        }
        let report = try sdk { try modules.dcap.verify(quote: quote, collateral: collateral, now: now) }
        let claims = try sdk { try HardwareClaims(verifiedTDX: report, policy: policy) }
        return VerifiedHardware(input: prepared.input, claims: claims)
    }

    /// The deployment `attestation` describes, checked against claims verified from that same attestation whose
    /// report_data is `expectedReportData` (the leg's key or address binding, then its nonce).
    public static func verifyDeployment(_ verified: VerifiedHardware, attestation: DstackAttestationInput,
                                        expectedReportData: Data, appCompose: String,
                                        modules: NearAIModules) throws(ChainFailure) -> RuntimeMeasurements {
        guard attestation.sha256 == verified.input.sha256, attestation.bytes == verified.input.bytes else {
            throw ChainFailure.mispaired("the claims were verified from another attestation")
        }
        guard expectedReportData.count == 64, bytes(ofHex: verified.claims.reportData) == expectedReportData else {
            throw ChainFailure.mispaired("the verified report_data is not this leg's binding")
        }
        return try sdk {
            try modules.snp.verifyDeployment(attestation: verified.input.hex, appCompose: appCompose, claims: verified.claims)
        }
    }

    static func sdk<T>(_ body: () throws -> T) throws(ChainFailure) -> T {
        do {
            return try body()
        } catch let error as VerifierError {
            throw ChainFailure.verifier(error)
        } catch {
            throw ChainFailure.verifier(.invalidOutput("\(error)"))
        }
    }
}
