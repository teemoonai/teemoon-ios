// Ported from nearai/inference-sdk go/errors.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier
import NearAIVerifier

/// A structured API or verification failure. `code` is the contract.
public struct NearAIError: Error, Sendable, CustomStringConvertible {
    public let code: ErrorCode
    public let details: [String: DetailValue]
    public let isRetryable: Bool
    public let cause: (any Error)?

    public init(_ code: ErrorCode, details: [String: DetailValue] = [:], isRetryable: Bool = false, cause: (any Error)? = nil) {
        self.code = code
        self.details = details
        self.isRetryable = isRetryable
        self.cause = cause
    }

    public var family: Family { code.rawValue.hasPrefix("api.") ? .api : .verification }

    public enum Family: Sendable, Equatable { case api, verification }

    public var description: String { "nearai: \(code.rawValue)" }

    public static func detail(_ code: ErrorCode, _ key: String, _ value: DetailValue) -> NearAIError {
        NearAIError(code, details: [key: value])
    }

    public static func engineUnavailable(_ reason: EngineUnavailableReason, cause: (any Error)? = nil) -> NearAIError {
        NearAIError(.verifierEngineUnavailable, details: ["reason": .string(reason.rawValue)], isRetryable: false, cause: cause)
    }

    public static func engineUnavailable(_ failure: VerifierError) -> NearAIError? {
        guard case .engineUnavailable(let reason, _) = failure else { return nil }
        return engineUnavailable(reason, cause: failure)
    }

    public static func verifierFailure(_ failure: VerifierFailure, cause: (any Error)? = nil) -> NearAIError {
        NearAIError(.quoteVerificationFailed, details: [verifierDetailKey: .string(failure.rawValue)], isRetryable: false, cause: cause)
    }

    public static let verifierDetailKey = "verifier"

    public static let rejectionCodeDetailKey = "rejectionCode"

    /// Set when the verifier could not run. The evidence was then not judged.
    public var verifierFailure: VerifierFailure? {
        guard case .string(let name)? = details[NearAIError.verifierDetailKey] else { return nil }
        return VerifierFailure(rawValue: name)
    }

    /// The verifier's name for a refusal, when it has one.
    public var rejectionCode: RejectionCode? {
        guard case .string(let name)? = details[NearAIError.rejectionCodeDetailKey] else { return nil }
        return RejectionCode(rawValue: name)
    }

    public var engineUnavailableReason: EngineUnavailableReason? {
        guard code == .verifierEngineUnavailable, case .string(let name)? = details["reason"] else { return nil }
        return EngineUnavailableReason(rawValue: name)
    }

    static func verifier(_ failure: VerifierError) -> any Error {
        switch failure {
        case .cancelled:
            return CancellationError()
        case .check(let code, _, let details):
            return NearAIError(ErrorCode(code), details: details.mapValues { .string($0) }, cause: failure)
        case .rejected:
            var details: [String: DetailValue] = [:]
            if let code = failure.rejectionCode { details[rejectionCodeDetailKey] = .string(code.rawValue) }
            return NearAIError(.quoteVerificationFailed, details: details, cause: failure)
        case .invalidInput:
            return NearAIError(.quoteVerificationFailed, cause: failure)
        case .engineUnavailable(let reason, _):
            return engineUnavailable(reason, cause: failure)
        case .deadlineExceeded: return verifierFailure(.deadlineExceeded, cause: failure)
        case .memoryLimitExceeded: return verifierFailure(.memoryLimitExceeded, cause: failure)
        case .trap: return verifierFailure(.trap, cause: failure)
        case .invalidOutput: return verifierFailure(.invalidOutput, cause: failure)
        case .moduleHashMismatch: return verifierFailure(.moduleHashMismatch, cause: failure)
        case .unexpectedImports: return verifierFailure(.unavailable, cause: failure)
        case .inputTooLarge: return verifierFailure(.inputTooLarge, cause: failure)
        case .outputTooLarge: return verifierFailure(.outputTooLarge, cause: failure)
        }
    }

    static func isRefusal(_ failure: VerifierError) -> Bool {
        switch failure {
        case .rejected, .check, .invalidInput: true
        default: false
        }
    }

    static func fromVerifierCall(_ error: any Error) -> any Error {
        if let failure = error as? VerifierError { return verifier(failure) }
        if error is NearAIError || error is CancellationError { return error }
        return verifierFailure(.unavailable, cause: error)
    }
}

public enum DetailValue: Sendable, Equatable, Hashable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral {
    case string(String)
    case int(Int)
    case bool(Bool)
    case list([DetailValue])

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

/// Why the verifier reached no verdict.
public enum VerifierFailure: String, Sendable, CaseIterable {
    case deadlineExceeded = "deadline_exceeded"
    case memoryLimitExceeded = "memory_limit_exceeded"
    case trap
    case invalidOutput = "invalid_output"
    case unavailable
    case moduleHashMismatch = "module_hash_mismatch"
    case inputTooLarge = "input_too_large"
    case outputTooLarge = "output_too_large"
    case calledOnMainThread = "called_on_main_thread"
}

public struct ErrorCode: RawRepresentable, Hashable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let apiBodyTooLarge = ErrorCode("api.body_too_large")
    public static let apiClientClosed = ErrorCode("api.client_closed")
    public static let apiCompletionNotFound = ErrorCode("api.completion_not_found")
    public static let apiCompletionSignatureUnavailable = ErrorCode("api.completion_signature_unavailable")
    public static let apiDuplicateCompletionID = ErrorCode("api.duplicate_completion_id")
    public static let apiHTTPStatus = ErrorCode("api.http_status")
    public static let apiInvalidInput = ErrorCode("api.invalid_input")
    public static let apiInvalidJSON = ErrorCode("api.invalid_json")
    public static let apiInvalidResponse = ErrorCode("api.invalid_response")
    public static let apiModelAttestationNotFound = ErrorCode("api.model_attestation_not_found")
    public static let apiStaleModelKey = ErrorCode("api.stale_model_key")
    public static let apiStreamAborted = ErrorCode("api.stream_aborted")
    public static let apiTransportFailed = ErrorCode("api.transport_failed")

    public static let inputInvalid = ErrorCode("input.invalid")

    public static let bindingNonceMismatch = ErrorCode("binding.nonce_mismatch")
    public static let bindingReportDataMismatch = ErrorCode("binding.report_data_mismatch")
    public static let bindingSPKIFingerprintMismatch = ErrorCode("binding.spki_fingerprint_mismatch")
    public static let bindingSPKIFingerprintRequired = ErrorCode("binding.spki_fingerprint_required")
    public static let bindingModelPublicKeyMismatch = ErrorCode("binding.model_public_key_mismatch")
    public static let bindingComposeManagerActionsMismatch = ErrorCode("binding.compose_manager_actions_mismatch")
    public static let bindingComposeManagerBootMismatch = ErrorCode("binding.compose_manager_boot_mismatch")

    public static let quoteCollateralUnavailable = ErrorCode("quote.collateral_unavailable")
    public static let quoteVerificationFailed = ErrorCode("quote.verification_failed")
    public static let quoteInvalidResult = ErrorCode("quote.invalid_result")
    public static let quoteUnsupportedReportType = ErrorCode("quote.unsupported_report_type")

    public static let policyDebugEnabled = ErrorCode("policy.debug_enabled")
    public static let policyTCBStatusNotAllowed = ErrorCode("policy.tcb_status_not_allowed")
    public static let policyGPUEvidenceRequired = ErrorCode("policy.gpu_evidence_required")
    public static let policyModelAttestationRequired = ErrorCode("policy.model_attestation_required")
    public static let policyGoldenMeasurements = ErrorCode("policy.golden_measurements")

    public static let measurementAppComposeMRConfigIDMismatch = ErrorCode("measurement.app_compose_mrconfigid_mismatch")
    public static let measurementEventLogInvalid = ErrorCode("measurement.event_log_invalid")
    public static let measurementRTMR3Mismatch = ErrorCode("measurement.rtmr3_mismatch")

    public static let gpuNRASRequestFailed = ErrorCode("gpu.nras_request_failed")
    public static let gpuNRASResponseInvalid = ErrorCode("gpu.nras_response_invalid")
    public static let gpuJWTVerificationFailed = ErrorCode("gpu.jwt_verification_failed")
    public static let gpuAttestationRejected = ErrorCode("gpu.attestation_rejected")

    public static let signatureFormatInvalid = ErrorCode("signature.format_invalid")
    public static let signatureInvalid = ErrorCode("signature.invalid")
    public static let signatureKindMismatch = ErrorCode("signature.kind_mismatch")
    public static let signaturePayloadMismatch = ErrorCode("signature.payload_mismatch")
    public static let signatureSignerMismatch = ErrorCode("signature.signer_mismatch")

    public static let e2eeDecryptionFailed = ErrorCode("e2ee.decryption_failed")
    public static let e2eeModelPublicKeyInvalid = ErrorCode("e2ee.model_public_key_invalid")
    public static let e2eeModelPublicKeyRequired = ErrorCode("e2ee.model_public_key_required")

    public static let ohttpAttestationRequired = ErrorCode("ohttp.attestation_required")
    public static let ohttpKeyConfigInvalid = ErrorCode("ohttp.key_config_invalid")
    public static let ohttpSignatureInvalid = ErrorCode("ohttp.signature_invalid")
    public static let ohttpSignerMismatch = ErrorCode("ohttp.signer_mismatch")
    public static let ohttpEncryptionFailed = ErrorCode("ohttp.encryption_failed")
    public static let ohttpDecryptionFailed = ErrorCode("ohttp.decryption_failed")

    public static let provenanceComposeFileHashMismatch = ErrorCode("provenance.compose_file_hash_mismatch")
    public static let provenanceComposeFileRequestFailed = ErrorCode("provenance.compose_file_request_failed")
    public static let provenanceComposeManagerDeploymentInvalid = ErrorCode("provenance.compose_manager_deployment_invalid")
    public static let provenanceDeploymentImagesInvalid = ErrorCode("provenance.deployment_images_invalid")
    public static let provenanceImageRequestFailed = ErrorCode("provenance.image_request_failed")
    public static let provenanceVerificationFailed = ErrorCode("provenance.verification_failed")

    public static let verifierEngineUnavailable = ErrorCode("verifier.engine_unavailable")

    public static let all: [ErrorCode] = [
        apiBodyTooLarge, apiClientClosed, apiCompletionNotFound, apiCompletionSignatureUnavailable,
        apiDuplicateCompletionID, apiHTTPStatus, apiInvalidInput, apiInvalidJSON, apiInvalidResponse,
        apiModelAttestationNotFound, apiStaleModelKey, apiStreamAborted, apiTransportFailed, inputInvalid,
        bindingNonceMismatch, bindingReportDataMismatch, bindingSPKIFingerprintMismatch,
        bindingSPKIFingerprintRequired, bindingModelPublicKeyMismatch, bindingComposeManagerActionsMismatch, bindingComposeManagerBootMismatch,
        quoteCollateralUnavailable, quoteVerificationFailed, quoteInvalidResult, quoteUnsupportedReportType,
        policyDebugEnabled, policyTCBStatusNotAllowed, policyGPUEvidenceRequired,
        policyModelAttestationRequired, policyGoldenMeasurements, measurementAppComposeMRConfigIDMismatch,
        measurementEventLogInvalid, measurementRTMR3Mismatch, gpuNRASRequestFailed, gpuNRASResponseInvalid,
        gpuJWTVerificationFailed, gpuAttestationRejected, signatureFormatInvalid, signatureInvalid,
        signatureKindMismatch, signaturePayloadMismatch, signatureSignerMismatch, e2eeDecryptionFailed,
        e2eeModelPublicKeyInvalid, e2eeModelPublicKeyRequired, ohttpAttestationRequired, ohttpKeyConfigInvalid,
        ohttpSignatureInvalid, ohttpSignerMismatch, ohttpEncryptionFailed, ohttpDecryptionFailed,
        provenanceComposeFileHashMismatch, provenanceComposeFileRequestFailed,
        provenanceComposeManagerDeploymentInvalid, provenanceDeploymentImagesInvalid,
        provenanceImageRequestFailed, provenanceVerificationFailed, verifierEngineUnavailable,
    ]
}
