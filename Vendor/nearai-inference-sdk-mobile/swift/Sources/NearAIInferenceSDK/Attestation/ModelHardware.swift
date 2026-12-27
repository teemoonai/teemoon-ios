// Ported from nearai/inference-sdk go/model_hardware.go and go/local_attestation.go
// (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

enum ModelHardware {
    struct MissingEmbeddedChain: Error, CustomStringConvertible {
        var description: String { "missing embedded PCK certificate chain" }
    }

    struct ExpectedTDX: Error, CustomStringConvertible {
        var description: String { "expected TDX evidence" }
    }

    static func prepare(_ model: AttestationReport, limits: VerifierLimits) async throws -> (kind: String, quote: String?, snpReport: SNPReport?, verifier: SNPTDXVerifier?) {
        if model.dstackAttestation.isEmpty { return ("tdx", model.intelQuote, nil, nil) }
        do {
            let verifier = try SNPTDXVerifier(limits: limits)
            let prepared = try await VerifierCall.run { try verifier.prepare(attestation: model.dstackAttestation) }
            return (prepared.kind, prepared.quote, prepared.snpReport, verifier)
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
    }

    static func intelParams(quoteHex: String, limits: VerifierLimits) async throws -> IntelCollateralParams {
        guard let raw = IntelCPUVerifier.unhex(quoteHex) else {
            throw NearAIError(.quoteVerificationFailed, cause: VerifierError.invalidInput("the quote is not hex"))
        }
        let quote: Quote
        do {
            let verifier = try DCAPVerifier(limits: limits)
            quote = try await VerifierCall.run { try verifier.parseQuote(Data(raw)) }
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
        guard let fmspc = quote.fmspc, let ca = quote.ca, !fmspc.isEmpty, !ca.isEmpty else {
            throw NearAIError(.quoteVerificationFailed, cause: MissingEmbeddedChain())
        }
        return IntelCollateralParams(fmspc: fmspc.lowercased(), ca: ca)
    }

    static func cpuParams(_ model: AttestationReport, limits: VerifierLimits) async throws -> CPUCollateralParams {
        let proof = try await prepare(model, limits: limits)
        if proof.kind == "tdx" { return .intel(try await intelParams(quoteHex: proof.quote ?? "", limits: limits)) }
        do {
            guard let report = proof.snpReport, let verifier = proof.verifier else {
                throw VerifierError.invalidOutput("prepare returned no SEV-SNP report")
            }
            let paths = try await VerifierCall.run { try verifier.snpCollateralPaths(report: report) }
            return .amd(AMDSNPCollateralParams(crlPath: paths.crlPath, vcekPath: paths.vcekPath, chainPath: paths.chainPath))
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
    }

    static func params(_ model: AttestationReport, limits: VerifierLimits) async throws -> ModelCollateralParams {
        let cpu = try await cpuParams(model, limits: limits)
        var manager: IntelCollateralParams?
        if let evidence = model.composeManagerAttestation {
            manager = try await intelParams(quoteHex: evidence.intelQuote, limits: limits)
        }
        return ModelCollateralParams(cpu: cpu, composeManager: manager)
    }

    static func intelQuote(_ model: AttestationReport, limits: VerifierLimits) async throws -> String {
        let proof = try await prepare(model, limits: limits)
        guard proof.kind == "tdx", let quote = proof.quote else { throw NearAIError(.inputInvalid, cause: ExpectedTDX()) }
        return quote
    }

    static func verify(
        _ model: AttestationReport, policy: TCBPolicy, tdx: @Sendable (String, TCBPolicy) async throws -> HardwareClaims,
        snp: @Sendable (SNPReport, TCBPolicy) async throws -> HardwareClaims, limits: VerifierLimits
    ) async throws -> (claims: HardwareClaims, measurements: RuntimeMeasurements) {
        let proof = try await prepare(model, limits: limits)
        let claims: HardwareClaims
        if sameBytes(proof.kind, "tdx") {
            claims = try await tdx(proof.quote ?? "", policy)
        } else {
            guard let report = proof.snpReport else {
                throw NearAIError.verifierFailure(.invalidOutput, cause: VerifierError.invalidOutput("prepare returned no SEV-SNP report"))
            }
            guard policy.acceptedStatuses.contains(where: { sameBytes($0.rawValue, TCBStatus.upToDate.rawValue) }) else {
                throw NearAIError.detail(.policyTCBStatusNotAllowed, "actual", .string(TCBStatus.upToDate.rawValue))
            }
            claims = try await snp(report, policy)
        }
        do {
            let verifier = try proof.verifier ?? SNPTDXVerifier(limits: limits)
            let measured = try await VerifierCall.run {
                try verifier.verifyDeployment(attestation: model.dstackAttestation, appCompose: model.appCompose, claims: claims)
            }
            return (claims, measured)
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
    }
}

extension AttestationVerifier {
    public func intelCollateralParams(quoteHex: String) async throws -> IntelCollateralParams {
        try await ModelHardware.intelParams(quoteHex: quoteHex, limits: environment.verifierLimits)
    }

    public func modelCPUCollateralParams(_ model: AttestationReport) async throws -> CPUCollateralParams {
        try await ModelHardware.cpuParams(model, limits: environment.verifierLimits)
    }

    public func modelCollateralParams(_ model: AttestationReport) async throws -> ModelCollateralParams {
        try await ModelHardware.params(model, limits: environment.verifierLimits)
    }

    public func modelIntelQuote(_ model: AttestationReport) async throws -> String {
        try await ModelHardware.intelQuote(model, limits: environment.verifierLimits)
    }
}
