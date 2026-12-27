// Ported from nearai/inference-sdk go/types.go (the CPU and GPU verifier callbacks and what the CPU
// ones return), go/quote.go quoteResult, go/snp.go snpResult and go/verification.go verifyQuote and
// cpuVerificationError (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// An authenticated TDX quote. The TCB policy and the debug bit are still to be checked.
public struct QuoteVerificationResult: Sendable {
    public let bootMeasurements: TDXBootMeasurements
    public let tcbStatus: TCBStatus
    public let advisoryIDs: [String]
    /// A debug TD's memory can be read from outside.
    public let debugEnabled: Bool
    public let reportData: Data
    public let mrConfigID: Data
    public let rtmr3: Data
    let verified: VerifiedReport

    init(verified: VerifiedReport) throws {
        let fields = verified.report
        guard ["TD10", "TD15", "TD15Ex"].contains(where: { sameBytes($0, fields.type) }), let attributes = fields.tdAttributes.flatMap(Hex.decode),
            attributes.count == 8
        else { throw NearAIError(.quoteUnsupportedReportType) }
        func bytes(_ text: String?) -> Data { Data(text.flatMap(Hex.decode) ?? []) }
        bootMeasurements = verified.bootMeasurements
        tcbStatus = verified.status
        advisoryIDs = verified.advisoryIDs
        debugEnabled = attributes[0] & 1 != 0
        reportData = bytes(fields.reportData)
        mrConfigID = bytes(fields.mrConfigID)
        rtmr3 = bytes(fields.rtMr3)
        self.verified = verified
    }

    func accepted(by policy: TCBPolicy) throws -> HardwareClaims {
        do {
            return try HardwareClaims(verifiedTDX: verified, policy: policy)
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
    }
}

/// Authenticated fields of an AMD SEV-SNP report.
public struct SNPReportVerificationResult: Sendable {
    public let reportData: Data
    public let hostData: Data
    public let measurement: Data
    let claims: HardwareClaims

    init(claims: HardwareClaims) {
        func bytes(_ text: String?) -> Data { Data(text.flatMap(Hex.decode) ?? []) }
        reportData = bytes(claims.reportData)
        hostData = bytes(claims.hostData)
        measurement = bytes(claims.measurement)
        self.claims = claims
    }

    func accepted(by policy: TCBPolicy) throws -> HardwareClaims {
        try Self.requireUpToDateAccepted(by: policy)
        guard sameBytes(claims.kind, "sev-snp"), reportData.count == 64, hostData.count == 32, measurement.count == 48 else {
            throw NearAIError(.quoteInvalidResult)
        }
        return claims
    }

    static func requireUpToDateAccepted(by policy: TCBPolicy) throws {
        guard policy.acceptedStatuses.contains(where: { sameBytes($0.rawValue, TCBStatus.upToDate.rawValue) }) else {
            throw NearAIError.detail(.policyTCBStatusNotAllowed, "actual", .string(TCBStatus.upToDate.rawValue))
        }
    }
}

/// Selects the verifier for each CPU vendor. Unset ones are built in.
public struct CPUVerifiers: Sendable {
    public var intel: IntelCPUVerifier?
    public var amd: AMDCPUVerifier?

    public init(intel: IntelCPUVerifier? = nil, amd: AMDCPUVerifier? = nil) {
        self.intel = intel
        self.amd = amd
    }

    var isEmpty: Bool { intel == nil && amd == nil }
}

/// Selects the verifier for each GPU vendor. Unset ones are built in.
public struct GPUVerifiers: Sendable {
    public var nvidia: NVIDIAGPUVerifier?

    public init(nvidia: NVIDIAGPUVerifier? = nil) { self.nvidia = nvidia }
}

enum VerifierCallback {
    static func intel(_ verifier: IntelCPUVerifier, quoteHex: String) async throws -> QuoteVerificationResult {
        if let own = verifier.own { return try await own.verify(quoteHex: quoteHex) }
        return try await cpu { try await verifier(quoteHex) }
    }

    static func amd(_ verifier: AMDCPUVerifier, report: SNPReport) async throws -> SNPReportVerificationResult {
        if let own = verifier.own { return try await own.verify(report: report) }
        return try await cpu { try await verifier(report) }
    }

    private static func cpu<T: Sendable>(_ call: @Sendable () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as NearAIError {
            throw error
        } catch {
            if error is CancellationError { try Task.checkCancellation() }
            throw NearAIError(.quoteVerificationFailed, cause: error)
        }
    }

    static func gpu(_ verifier: NVIDIAGPUVerifier, payload: String, nonce: String) async throws {
        do {
            if let own = verifier.own { try await own.verify(payload: payload, nonce: nonce) } else { try await verifier.verify(payload: payload) }
        } catch let error as CancellationError {
            try Task.checkCancellation()
            throw NearAIError(.gpuNRASRequestFailed, isRetryable: true, cause: error)
        }
    }
}
