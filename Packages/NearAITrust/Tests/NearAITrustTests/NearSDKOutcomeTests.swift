//  protects: every error near.ai's SDK can throw has one meaning at teemoon's gate, chosen here and not by accident: a
//  code nobody decided, one added upstream included, never lets a send through and never becomes "send anyway". An
//  outage is the only thing that asks (docs/SDK_ADOPTION.md, the outcome table).

import Foundation
import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Synchronization
import Testing
@testable import NearAITrust

@Suite("What each of the SDK's refusals means to the gate")
struct NearSDKOutcomeTests {
    typealias Outcome = NearSDK.Outcome

    /// A code with no details: gateway, listed, one quote or report by itself, NVIDIA, a message on its way. nil is
    /// "not named here", which is couldn't-check, or the end of the turn on the send leg.
    static let table: [ErrorCode: [Outcome?]] = {
        let evidence: [Outcome?] = [.hard, .hard, .hard, nil, nil]
        var rows: [ErrorCode: [Outcome?]] = [
            .apiHTTPStatus: [.fetch, .fetch, nil, nil, nil],
            .apiTransportFailed: [.fetch, .fetch, nil, .soft, nil],
            .apiInvalidJSON: [.fetch, .fetch, nil, .soft, nil],
            .apiBodyTooLarge: [.fetch, .fetch, nil, .soft, nil],
            .apiInvalidResponse: [nil, nil, nil, .hard, nil],
            .bindingSPKIFingerprintMismatch: [.hard, .hard, .hard, nil, .pinRefused],
            .gpuNRASRequestFailed: [nil, nil, nil, .soft, nil],
            .gpuNRASResponseInvalid: [nil, nil, nil, .hard, nil],
            .gpuJWTVerificationFailed: [nil, nil, nil, .hard, nil],
            .gpuAttestationRejected: [nil, nil, nil, .hard, nil],
            .e2eeModelPublicKeyInvalid: [nil, .hard, nil, nil, nil],
            .e2eeModelPublicKeyRequired: [nil, .hard, nil, nil, nil],
        ]
        for code in [ErrorCode.bindingNonceMismatch, .bindingReportDataMismatch, .bindingModelPublicKeyMismatch, .bindingComposeManagerActionsMismatch, .bindingComposeManagerBootMismatch,
                     .quoteVerificationFailed, .quoteInvalidResult, .quoteUnsupportedReportType, .policyDebugEnabled, .policyTCBStatusNotAllowed,
                     .measurementAppComposeMRConfigIDMismatch, .measurementEventLogInvalid, .measurementRTMR3Mismatch] { rows[code] = evidence }
        return rows
    }()

    /// Decided to be nothing special on any leg: it couldn't be checked, or the turn ends.
    static let undecided: Set<ErrorCode> = [
        .apiInvalidInput, .inputInvalid, .bindingSPKIFingerprintRequired, .quoteCollateralUnavailable, .verifierEngineUnavailable,
        .e2eeDecryptionFailed, .apiStreamAborted, .apiClientClosed, .apiCompletionNotFound, .apiCompletionSignatureUnavailable, .apiDuplicateCompletionID,
        .apiStaleModelKey, .apiModelAttestationNotFound, .policyGPUEvidenceRequired, .policyModelAttestationRequired, .policyGoldenMeasurements,
        .signatureFormatInvalid, .signatureInvalid, .signatureKindMismatch, .signaturePayloadMismatch, .signatureSignerMismatch,
        .ohttpAttestationRequired, .ohttpKeyConfigInvalid, .ohttpSignatureInvalid, .ohttpSignerMismatch, .ohttpEncryptionFailed, .ohttpDecryptionFailed,
        .provenanceComposeFileHashMismatch, .provenanceComposeFileRequestFailed, .provenanceComposeManagerDeploymentInvalid,
        .provenanceDeploymentImagesInvalid, .provenanceImageRequestFailed, .provenanceVerificationFailed,
    ]

    @Test func everyCodeOfTheSDKHasItsRowOnEveryLeg() {
        #expect(Set(ErrorCode.all) == Set(Self.table.keys).union(Self.undecided), "a code with no row, or a row with no code: decide it")
        for code in ErrorCode.all {
            for (i, leg) in NearSDK.Leg.allCases.enumerated() {
                #expect(NearSDK.outcome(NearAIError(code), on: leg) == (Self.table[code]?[i] ?? NearSDK.unknown(leg)), "\(code) on \(leg)")
            }
        }
    }

    /// protects: a Compose Manager of another boot than the model's is a refusal, never "couldn't check".
    @Test func aComposeManagerOfAnotherBootIsRefused() {
        for leg in [NearSDK.Leg.gateway, .listed, .hardware] {
            let check = NearReports.failed(NearAIError(ErrorCode("binding.compose_manager_boot_mismatch")), on: leg)
            #expect(check.outcome == .hard && check.why == .compose && check.verified == nil, "\(leg)")
        }
    }

    /// protects: a boot log that doesn't replay is a refusal whatever its reason, one that never says where the boot ended included.
    @Test func aBootLogMismatchIsHardWhateverItsReason() {
        for reason in ["no_events", "missing_system_ready", "replay_mismatch", "a_reason_added_upstream", nil] {
            for leg in [NearSDK.Leg.gateway, .listed, .hardware] {
                let error = NearAIError(.measurementRTMR3Mismatch, details: reason.map { ["reason": .string($0)] } ?? [:])
                let check = NearReports.failed(error, on: leg)
                #expect(check.outcome == .hard && check.why == .bootLog, "\(reason ?? "none") on \(leg)")
            }
        }
    }

    @Test func aCodeNobodyKnowsNeverSends() {
        for leg in NearSDK.Leg.allCases {
            #expect(![.soft, .fetch].contains(NearSDK.unknown(leg)))
            for made in ["policy.something_new", "quote.", "", "gpu.new", "QUOTE.COLLATERAL_UNAVAILABLE"] {
                let error = NearAIError(ErrorCode(made), details: ["reason": "unreachable", "service": "intel_pcs"], isRetryable: true)
                #expect(NearSDK.outcome(error, on: leg) == NearSDK.unknown(leg), "\(made) on \(leg)")
            }
        }
        let mayAsk = ErrorCode.all.filter { code in NearSDK.Leg.allCases.contains { [.soft, .fetch].contains(NearSDK.outcome(NearAIError(code), on: $0)) } }
        #expect(Set(mayAsk) == [.apiHTTPStatus, .apiTransportFailed, .apiInvalidJSON, .apiBodyTooLarge, .gpuNRASRequestFailed])
    }

    private func collateral(_ service: String, _ reason: String, _ piece: String?, _ status: Int? = nil) -> NearAIError {
        var details: [String: DetailValue] = ["service": .string(service), "reason": .string(reason)]
        if let piece { details["collateral"] = .string(piece) }
        if let status { details["status"] = .int(status) }
        return NearAIError(.quoteCollateralUnavailable, details: details, isRetryable: true)
    }

    /// Intel not answering asks for the direct node's quote and blocks for the gateway's and a listed report's; what the
    /// quote's own fields caused is evidence; AMD always blocks.
    @Test(arguments: [NearSDK.Leg.gateway, .listed, .hardware])
    func collateralThatCouldNotBeHad(_ leg: NearSDK.Leg) {
        let outage: Outcome = leg == .hardware ? .soft : .cant
        for reason in ["busy", "unreachable", "timeout"] { #expect(NearSDK.outcome(collateral("intel_pcs", reason, "tcb_info"), on: leg) == outage) }
        for piece in ["tcb_info", "pck_crl", "qe_identity", "root_ca_crl"] {
            for status in [400, 401, 403, 404, 408, 422, 500, 503] {
                let quotes = ["tcb_info", "pck_crl"].contains(piece) && [400, 404, 422].contains(status)
                #expect(NearSDK.outcome(collateral("intel_pcs", "http_status", piece, status), on: leg) == (quotes ? .hard : outage), "\(piece) \(status)")
            }
        }
        #expect(NearSDK.outcome(collateral("intel_pcs", "invalid", "tcb_info"), on: leg) == outage)
        #expect(NearSDK.outcome(collateral("intel_pcs", "invalid", nil), on: leg) == .hard, "the quote names no request")
        #expect(NearSDK.outcome(collateral("intel_pcs", "body_too_large", "tcb_info"), on: leg) == .cant)
        for reason in ["busy", "unreachable", "timeout", "http_status", "body_too_large", "invalid"] {
            #expect(NearSDK.outcome(collateral("amd_kds", reason, "vcek", 404), on: leg) == .cant)
        }
        // A bare check's old copy, refused by the SDK, names no service: it couldn't be checked, never an ask.
        #expect(NearSDK.outcome(NearAIError(.quoteCollateralUnavailable, details: ["reason": "stale_only"]), on: leg) == .cant)
    }

    /// The verifier failing here, a request that was never one, and a revocation list outside its window say nothing
    /// against the enclave; a refusal does.
    @Test(arguments: [NearSDK.Leg.gateway, .listed, .hardware])
    func aFailedVerificationIsEvidenceOnlyWhenSomethingWasRefused(_ leg: NearSDK.Leg) {
        func failed(_ cause: VerifierError? = nil, _ details: [String: DetailValue] = [:]) -> Outcome {
            NearSDK.outcome(NearAIError(.quoteVerificationFailed, details: details, cause: cause), on: leg)
        }
        for failure in VerifierFailure.allCases { #expect(NearSDK.outcome(.verifierFailure(failure), on: leg) == .cant, "\(failure)") }
        #expect(failed(nil, ["verifier": "a_failure_added_upstream"]) == .cant)
        #expect(failed(.invalidInput("not one object")) == .cant)
        #expect(failed(.rejected("Failed to verify certificate chain: CrlExpired { time: 1 }")) == .cant)
        #expect(failed(.rejected("CrlExpired { time: 1 }")) == .cant)
        #expect(failed(.rejected("Signature is invalid")) == .hard)
        #expect(failed(.rejected("NotCrlExpired { }")) == .hard)
        for code in RejectionCode.allCases {
            #expect(failed(nil, ["rejectionCode": .string(code.rawValue)]) == (code == .crlOutsideValidity ? .cant : .hard), "\(code)")
        }
    }

    @Test func aRejectedKeyAndNVIDIAsClock() {
        for status in [401, 403] {
            let error = NearAIError.detail(.apiHTTPStatus, "status", .int(status))
            #expect(NearSDK.outcome(error, on: .listed) == .key)
            #expect(NearSDK.outcome(error, on: .gateway) == .fetch, "the gateway's report is asked for without a key")
        }
        func token(_ reason: String, _ cause: (any Error)? = nil) -> NearAIError { NearAIError(.gpuJWTVerificationFailed, details: ["reason": .string(reason)], cause: cause) }
        for reason in ["not_yet_valid", "expired"] {
            #expect(NearSDK.outcome(token(reason), on: .nvidia) == .cant)
            #expect(NearGPUVerdict.refused(token(reason)) == .clock)
        }
        #expect(Set(NVIDIAVerdictFailure.allCases.map(\.rawValue)) == ["not_yet_valid", "expired", "invalid_signature", "invalid_claims", "nonce_mismatch", "key_not_found",
                                                                       "unsupported_algorithm"], "a reason the table has not decided")
        // The words of the SDK before 2026-12-23 are unknown reasons now, and an unknown one is hard.
        for reason in ["invalid_signature", "invalid_claims", "nonce_mismatch", "unsupported_algorithm", "issued_in_future", "signature", "shape", "claims", "a_reason_added_upstream"] {
            #expect(NearSDK.outcome(token(reason), on: .nvidia) == .hard, "\(reason)")
        }
        #expect(NearGPUVerdict.refused(token("invalid_signature")) == .rejected(.signature) && NearGPUVerdict.refused(token("invalid_claims")) == .rejected(.token))
        struct Words: Error, CustomStringConvertible { let description: String }
        #expect(NearSDK.outcome(token("signature", Words(description: "no key for the kid")), on: .nvidia) == .hard, "the old reason with its words")
        // The detail `kid` decides alone, whatever the words say: a key NVIDIA is adding is soft, a token that names none is evidence.
        func named(_ kid: DetailValue, _ words: String) -> NearSDK.Outcome {
            NearSDK.outcome(NearAIError(.gpuJWTVerificationFailed, details: ["reason": .string("key_not_found"), "kid": kid], cause: Words(description: words)), on: .nvidia)
        }
        #expect(named(.string("unknown"), "a library's own words") == .soft)
        for kid in [DetailValue.string("absent"), .string(""), .string("something new"), .int(1)] { #expect(named(kid, "no key for the kid") == .hard, "\(kid)") }
        #expect(NearSDK.outcome(NearAIError(.gpuJWTVerificationFailed, details: ["reason": .string("invalid_signature"), "kid": .string("unknown")]), on: .nvidia) == .hard)
        // No detail: hard, whatever the words.
        for other in [Words(description: "no key for the kid"), Words(description: "no kid"), nil] { #expect(NearSDK.outcome(token("key_not_found", other), on: .nvidia) == .hard) }
    }

    /// teemoon's allow-list is narrower than the SDK's default, and is what every call is given.
    @Test func teemoonAcceptsTwoStatuses() {
        #expect(NearSDK.acceptedTCB == [.upToDate, .outOfDate])
        #expect(!NearSDK.acceptedTCB.contains(.tdRelaunchAdvised))
    }

    /// protects: the check that runs again by itself waits as long as the busy service asked, and only a busy one has a wait.
    @Test func aBusyServicesWaitIsKeptAndNothingElseHasOne() {
        func busy(_ details: [String: DetailValue], _ code: ErrorCode = .quoteCollateralUnavailable) -> Duration? {
            NearReports.failed(NearAIError(code, details: details), on: .listed).busyFor
        }
        #expect(busy(["reason": .string("busy"), "retryAfterMs": .int(30_000)]) == .seconds(30))
        #expect(busy(["reason": .string("busy")]) == .zero && busy(["reason": .string("busy"), "retryAfterMs": .int(-5)]) == .zero)
        #expect(busy(["reason": .string("unreachable"), "retryAfterMs": .int(30_000)]) == nil)
        #expect(busy(["reason": .string("busy"), "retryAfterMs": .int(30_000)], .quoteVerificationFailed) == nil)
    }

    // MARK: conformance/sendgate-legs.json, the package's half; the gate's is SendGateLegsTests in the app

    struct LegRow: Decodable {
        struct Failure: Decodable { let code: String, details: [String: Detail]
            var error: NearAIError { NearAIError(ErrorCode(code), details: details.mapValues(\.value)) } }
        struct Detail: Decodable {
            let value: DetailValue
            init(from decoder: any Decoder) throws {
                let one = try decoder.singleValueContainer()
                if let number = try? one.decode(Int.self) { value = .int(number) } else { value = .string(try one.decode(String.self)) }
            }
        }
        let leg: String, outcome: String, check: String, error: Failure?, kept: Bool, gate: String, offersSend: Bool, evidence: Bool
        var name: String { "\(leg), \(outcome), \(check)" }
        static func all() throws -> [LegRow] {
            struct File: Decodable { let rows: [LegRow] }
            return try JSONDecoder().decode(File.self, from: Repo.data("conformance/sendgate-legs.json")).rows
        }
    }

    /// protects: with Intel or AMD out, a first check never lets a send through or offers one, and only a kept copy passes a later one.
    @Test func everyLegsFailureHasTheTablesOutcome() throws {
        let rows = try LegRow.all()
        #expect(rows.count == 80)
        for row in rows where !row.kept {
            guard let error = row.error?.error else { #expect(row.gate == "allow", "\(row.name)"); continue }
            let leg: NearSDK.Leg = switch row.leg {
            case "gateway quote", "every intel quote": .gateway
            case "listed quote": .listed
            case "nvidia": .nvidia
            default: .hardware
            }
            let outcome = NearSDK.outcome(error, on: leg)
            #expect((outcome == .soft) == (row.gate == "confirm") && (row.gate == "confirm") == row.offersSend, "\(row.name): \(outcome)")
            #expect(outcome != .hard || row.evidence, "\(row.name): \(outcome)")
            if row.leg == "amd" { #expect(NearAMDCheck.refused(error, attached: false).isUnchecked == !row.evidence, "\(row.name)") }
        }
    }

    /// The rows a kept copy passes, through the real transport and modules: Intel's quote and AMD's report, busy and silent.
    @Test func aKeptCopyPassesTheTablesLaterChecks() async throws {
        #expect(try LegRow.all().filter { $0.kept }.allSatisfy { $0.check == "later" && $0.gate == "allow" && ["busy", "no answer"].contains($0.outcome) && $0.leg != "nvidia" })
        let amd = NearKit.amdList.entries[0], info = amd["info"] as! [String: Any], compose = (info["tcb_info"] as! [String: Any])["app_compose"] as! String
        for busy in [true, false] {
            for kept in [true, false] {
                let down = Mutex(!kept), shelf = KeptInMemory(), intelDay = FixedClock(start: NearKit.Intel.day), amdDay = FixedClock(start: NearKit.amdDay)
                let transport = Scripted { request, _ in
                    if down.withLock({ $0 }) { if busy { return TransportResponse(status: 429, headers: ["Retry-After": "600"]) }; throw URLError(.notConnectedToInternet) }
                    return request.url.host == "kdsintf.amd.com" ? NearKit.AMD.answer(request) : try NearKit.Intel.answer(request)
                }
                func intel() async -> NearQuoteVerdict { await NearKit.services(transport, at: intelDay, shelf: shelf).quote(NearKit.Intel.quote) }
                func report() async -> SNPVerdict {
                    await NearKit.services(transport, at: amdDay, shelf: shelf).amdReport(attestation: unhex(amd["dstack_attestation"] as! String), key: unhex(amd["signing_public_key"] as! String),
                                                                                         nonce: unhex(NearKit.amdList.nonce), appCompose: compose)
                }
                if kept {
                    #expect(await intel().isVerified)
                    #expect(await report().isVerified)
                    down.withLock { $0 = true }
                    intelDay.advance(by: .seconds(7200))
                    amdDay.advance(by: .seconds(7200))
                }
                #expect(await intel().isVerified == kept, "intel, busy \(busy), kept \(kept)")
                let verdict = await report()
                #expect(verdict.isVerified == kept && verdict.isUnchecked == !kept, "amd, busy \(busy), kept \(kept)")
            }
        }
    }
}
