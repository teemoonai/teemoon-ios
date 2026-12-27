import Foundation
import NearAIVerifier
import Testing

@testable import NearAIInferenceSDK

@Suite struct NearAIErrorTests {
    static let upstreamCodes = [
        "api.body_too_large", "api.client_closed", "api.completion_not_found", "api.completion_signature_unavailable",
        "api.duplicate_completion_id", "api.http_status", "api.invalid_input", "api.invalid_json", "api.invalid_response",
        "api.model_attestation_not_found", "api.stale_model_key", "api.stream_aborted", "api.transport_failed",
        "binding.compose_manager_actions_mismatch", "binding.compose_manager_boot_mismatch", "binding.model_public_key_mismatch", "binding.nonce_mismatch",
        "binding.report_data_mismatch", "binding.spki_fingerprint_mismatch", "binding.spki_fingerprint_required",
        "e2ee.decryption_failed", "e2ee.model_public_key_invalid", "e2ee.model_public_key_required",
        "gpu.attestation_rejected", "gpu.jwt_verification_failed", "gpu.nras_request_failed", "gpu.nras_response_invalid",
        "input.invalid",
        "measurement.app_compose_mrconfigid_mismatch", "measurement.event_log_invalid", "measurement.rtmr3_mismatch",
        "ohttp.attestation_required", "ohttp.decryption_failed", "ohttp.encryption_failed", "ohttp.key_config_invalid",
        "ohttp.signature_invalid", "ohttp.signer_mismatch",
        "policy.debug_enabled", "policy.golden_measurements", "policy.gpu_evidence_required",
        "policy.model_attestation_required", "policy.tcb_status_not_allowed",
        "provenance.compose_file_hash_mismatch", "provenance.compose_file_request_failed",
        "provenance.compose_manager_deployment_invalid", "provenance.deployment_images_invalid",
        "provenance.image_request_failed", "provenance.verification_failed",
        "quote.collateral_unavailable", "quote.invalid_result", "quote.unsupported_report_type", "quote.verification_failed",
        "signature.format_invalid", "signature.invalid", "signature.kind_mismatch", "signature.payload_mismatch",
        "signature.signer_mismatch",
    ]

    @Test func carriesEveryUpstreamCodeUnchangedPlusTheMobileOne() {
        #expect(ErrorCode.all.map(\.rawValue).sorted() == (Self.upstreamCodes + ["verifier.engine_unavailable"]).sorted())
        #expect(Set(ErrorCode.all).count == ErrorCode.all.count)
        #expect(ErrorCode.all.count == 58)
    }

    @Test func sameCodesAsKotlin() throws {
        let kotlin = Repo.text("kotlin/sdk/src/main/kotlin/ai/teemoon/nearai/NearAIException.kt")
        let regex = try Regex(#"val [A-Z0-9_]+: ErrorCode = ErrorCode\("([a-z0-9_]+\.[a-z0-9_]+)"\)"#)
        let codes = kotlin.matches(of: regex).map { String($0.output[1].substring!) }
        #expect(codes == ErrorCode.all.map(\.rawValue))
    }

    @Test func messageIsUpstreamsAndCauseIsKept() {
        struct Cause: Error {}
        let e = NearAIError(.quoteCollateralUnavailable, isRetryable: true, cause: Cause())
        #expect(e.description == "nearai: quote.collateral_unavailable")
        #expect(e.isRetryable)
        #expect(e.cause is Cause)
        #expect(e.details.isEmpty)
    }

    @Test func defaultsAreNotRetryableAndNoDetails() {
        let e = NearAIError(.inputInvalid)
        #expect(!e.isRetryable)
        #expect(e.details.isEmpty)
        #expect(e.cause == nil)
    }

    @Test func detailHelperIsUpstreamsDetail() {
        let e = NearAIError.detail(.apiInvalidInput, "field", "MaxRetries")
        #expect(e.details == ["field": .string("MaxRetries")])
        #expect(!e.isRetryable)
    }

    @Test func familyFollowsPythonsSplit() {
        for code in ErrorCode.all {
            #expect(NearAIError(code).family == (code.rawValue.hasPrefix("api.") ? .api : .verification))
        }
        #expect(NearAIError("future.code").family == .verification)
    }

    @Test func unknownCodesAreCarriedNotRejected() {
        #expect(NearAIError(ErrorCode("future.code")).code.rawValue == "future.code")
    }

    @Test func engineUnavailableIsItsOwnCodeWithAReasonAndNeverRetryable() throws {
        #expect(EngineUnavailableReason.allCases.map(\.rawValue) == ["no_sandbox", "wasm_unsupported", "self_test_failed", "asset_hash_mismatch"])
        for reason in EngineUnavailableReason.allCases {
            let e = NearAIError.engineUnavailable(reason)
            #expect(e.code == .verifierEngineUnavailable)
            #expect(e.details == ["reason": .string(reason.rawValue)])
            #expect(!e.isRetryable)
        }
        let core = VerifierError.engineUnavailable(reason: .selfTestFailed, detail: "drift")
        let mapped = try #require(NearAIError.engineUnavailable(core))
        #expect(mapped.code == .verifierEngineUnavailable)
        #expect(mapped.details == ["reason": .string("self_test_failed")])
        #expect(!mapped.isRetryable)
        #expect(mapped.cause as? VerifierError == core)
        #expect(NearAIError.engineUnavailable(VerifierError.trap("x")) == nil)
        #expect(NearAIError.engineUnavailable(VerifierError.rejected("x")) == nil)
    }

    @Test func couldNotRunIsVerificationFailedWithTheVerifierCase() {
        #expect(VerifierFailure.allCases.map(\.rawValue) == [
            "deadline_exceeded", "memory_limit_exceeded", "trap", "invalid_output", "unavailable",
            "module_hash_mismatch", "input_too_large", "output_too_large", "called_on_main_thread",
        ])
        let e = NearAIError.verifierFailure(.unavailable)
        #expect(e.code == .quoteVerificationFailed)
        #expect(e.details == ["verifier": "unavailable"])
        #expect(!e.isRetryable)
        #expect(e.code != NearAIError.engineUnavailable(.noSandbox).code)
    }

    @Test func codesAndReasonsAreUsableInASwitch() throws {
        func describe(_ e: NearAIError) -> String {
            switch e.code {
            case .apiHTTPStatus: return "status"
            case .quoteVerificationFailed:
                switch e.verifierFailure {
                case .deadlineExceeded?: return "too slow"
                case nil: return "refused" + (e.rejectionCode.map { ": \($0.rawValue)" } ?? "")
                default: return "could not run"
                }
            case .verifierEngineUnavailable: return "no engine: \(e.engineUnavailableReason.map(\.rawValue) ?? "")"
            default: return "other"
            }
        }
        #expect(describe(NearAIError(.apiHTTPStatus)) == "status")
        #expect(describe(NearAIError("api.http_status")) == "status")
        #expect(describe(NearAIError.verifierFailure(.deadlineExceeded)) == "too slow")
        #expect(describe(NearAIError.verifierFailure(.trap)) == "could not run")
        #expect(describe(NearAIError(.quoteVerificationFailed)) == "refused")
        let rejection = try #require(RejectionCode.allCases.first)
        #expect(describe(NearAIError(.quoteVerificationFailed, details: [NearAIError.rejectionCodeDetailKey: .string(rejection.rawValue)])) == "refused: \(rejection.rawValue)")
        #expect(describe(NearAIError.engineUnavailable(.noSandbox)) == "no engine: no_sandbox")
        #expect(describe(NearAIError(ErrorCode("future.code"))) == "other")
        let unknown = NearAIError(.quoteVerificationFailed, details: [NearAIError.verifierDetailKey: "something_new"])
        #expect(unknown.verifierFailure == nil && unknown.couldNotCheck)
        #expect(NearAIError(.apiHTTPStatus, details: ["reason": "no_sandbox"]).engineUnavailableReason == nil)
        for failure in VerifierFailure.allCases { #expect(NearAIError.verifierFailure(failure).verifierFailure == failure) }
        #expect(NearAIError(.apiHTTPStatus, isRetryable: true).isRetryable && !NearAIError(.apiHTTPStatus).isRetryable)
    }

    @Test func detailValuesCoverUpstreamsKinds() {
        let d: [String: DetailValue] = ["s": "x", "i": 503, "b": true, "l": .list(["a", 1])]
        #expect(d["i"] == .int(503))
        #expect(d["l"] == .list([.string("a"), .int(1)]))
    }
}

@Suite struct VerifierErrorMappingTests {
    @Test func couldNotCheckIsToldApartFromRefused() throws {
        let couldNot: [(VerifierError, String)] = [
            (.deadlineExceeded, "deadline_exceeded"), (.memoryLimitExceeded, "memory_limit_exceeded"), (.trap("x"), "trap"),
            (.invalidOutput("x"), "invalid_output"), (.moduleHashMismatch(module: "m", expected: "a", actual: "b"), "module_hash_mismatch"),
            (.inputTooLarge(limit: 1, actual: 2), "input_too_large"), (.outputTooLarge(limit: 1), "output_too_large"),
            (.unexpectedImports(["x"]), "unavailable"),
        ]
        #expect(VerifierFailure.calledOnMainThread.rawValue == "called_on_main_thread")
        for (failure, name) in couldNot {
            let error = try #require(NearAIError.verifier(failure) as? NearAIError)
            #expect(error.code == .quoteVerificationFailed && error.details == ["verifier": .string(name)] && error.couldNotCheck && !error.isRetryable)
            #expect(error.cause as? VerifierError == failure)
        }
        #expect(Set(couldNot.map(\.1)).isSubset(of: Set(VerifierFailure.allCases.map(\.rawValue))))
        #expect(NearAIError.verifierDetailKey == "verifier" && NearAIError.rejectionCodeDetailKey == "rejectionCode")
        let refused = try #require(NearAIError.verifier(.rejected("AMD CRL outside validity period")) as? NearAIError)
        #expect(refused.code == .quoteVerificationFailed && refused.details == ["rejectionCode": "amd.crl_outside_validity"] && !refused.couldNotCheck)
        let unnamed = try #require(NearAIError.verifier(.rejected("something else")) as? NearAIError)
        #expect(unnamed.code == .quoteVerificationFailed && unnamed.details.isEmpty && !unnamed.couldNotCheck)
        let input = try #require(NearAIError.verifier(.invalidInput("x")) as? NearAIError)
        #expect(input.code == .quoteVerificationFailed && !input.couldNotCheck)
        let check = try #require(NearAIError.verifier(.check(code: "policy.tcb_status_not_allowed", details: ["actual": "OutOfDate"])) as? NearAIError)
        #expect(check.code == .policyTCBStatusNotAllowed && check.details == ["actual": "OutOfDate"] && !check.couldNotCheck)
        let engine = try #require(NearAIError.verifier(.engineUnavailable(reason: .selfTestFailed, detail: "d")) as? NearAIError)
        #expect(engine.code == .verifierEngineUnavailable && engine.details["reason"] == "self_test_failed" && engine.couldNotCheck)
        #expect(NearAIError.verifier(.cancelled) is CancellationError)
        struct Other: Error {}
        #expect((NearAIError.fromVerifierCall(Other()) as? NearAIError)?.couldNotCheck == true)
        #expect(NearAIError.fromVerifierCall(CancellationError()) is CancellationError)
    }

    @Test func everyErrorThatDecidedNothingSaysSo() {
        #expect(NearAIError(.quoteCollateralUnavailable, details: ["reason": "busy"], isRetryable: true).couldNotCheck)
        #expect(NearAIError(.quoteCollateralUnavailable).couldNotCheck)
        #expect(NearAIError.engineUnavailable(.noSandbox).couldNotCheck)
        #expect(NearAIError.verifierFailure(.deadlineExceeded).couldNotCheck)
        for code in [ErrorCode.quoteVerificationFailed, .policyTCBStatusNotAllowed, .inputInvalid, .apiInvalidInput] {
            #expect(!NearAIError(code).couldNotCheck, "\(code)")
        }
    }
}
