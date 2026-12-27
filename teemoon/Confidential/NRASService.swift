//
//  NRASService.swift
//  teemoon
//
//  The GPU attestation evidence (`nvidia_payload`) of a near.ai model enclave against NVIDIA's Remote Attestation
//  Service (NRAS): the evidence must carry the nonce teemoon sent, and NVIDIA's signed verdict on it must pass.
//  An unreachable NRAS is soft and asks; everything else that is not a pass blocks.
//

import Foundation
import NearAITrust
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "nras")

/// Outcome of NVIDIA NRAS GPU attestation verification.
enum NRASVerification: Equatable, Sendable {
    /// NRAS verdict is PASS and the evidence nonce matches our request nonce.
    case verified
    /// NVIDIA rejected the evidence, the nonce didn't echo, or the evidence or NVIDIA's answer is malformed
    /// (near-gate-nvidia-tls-split). HARD: blocks.
    case failed(String)
    /// A listed enclave's rejection (A10): hard, reads the A10 line everywhere; only the expert GPU row adds NVIDIA's own.
    case listedFailed(nvidia: String)
    /// An outage, or teemoon's own fault (`teemoonFault`). Soft: asks, never blocks.
    case inconclusive(String)
    /// A listed enclave's couldn't-check (A10): soft, reads A7's unfinished line; only the expert GPU row adds NVIDIA's.
    case listedInconclusive(nvidia: String)

    /// NVIDIA's answer couldn't be checked for a reason of this phone's: its clock, or a check that broke off. Never evidence; no send and no "send
    /// anyway", as `TLSAttestation.noSend`. The case decides that, never the line. The phone's, so a listed enclave's reads the same.
    case noSend(String)

    /// trust-verifier-error's approved line, for a check that failed inside teemoon.
    static let teemoonFault = "this check failed inside teemoon, so it proves nothing."
    /// A near.ai model node that answered without GPU evidence (gpu_evidence_required): couldn't check, never verified.
    /// The ask's line for an NVIDIA that gave no answer. Approved: the maintainer 2026-12-26.
    static let unreachable = "teemoon couldn't finish NVIDIA's GPU check."
    static let evidenceAbsent = "the model's hardware attestation is unavailable."

    /// The record's GPU verdict over the model leg and every listed enclave: any failure, else a check that never sends, else any couldn't-check, else
    /// verified; nil with nothing to read. In input order, so the reason shown is stable. The read enclave's own
    /// couldn't-check beats a listed one's.
    static func worst(_ results: [NRASVerification]) -> NRASVerification? {
        results.first(where: \.isHardFailure) ?? results.first(where: \.uncheckedNoSend) ?? results.first { if case .inconclusive = $0 { return true }; return false }
            ?? results.first { if case .listedInconclusive = $0 { return true }; return false }
            ?? (results.isEmpty ? nil : .verified)
    }

    /// One listed enclave's NRAS verdict as the record carries it. The read enclave's own entry keeps its own verdict.
    static func listed(_ verdict: NRASVerification, readInstance: Bool) -> NRASVerification {
        if readInstance { return verdict }
        switch verdict {
        case .failed(let why): return .listedFailed(nvidia: why)
        case .inconclusive(let why): return .listedInconclusive(nvidia: why)
        default: return verdict
        }
    }

    var isVerified: Bool { self == .verified }
    /// Drives the red, blocking tier. `.inconclusive` is soft (confirm-to-proceed), never hard.
    var isHardFailure: Bool {
        switch self { case .failed, .listedFailed: true; case .verified, .inconclusive, .listedInconclusive, .noSend: false }
    }
    /// `.noSend`: the send gate's whole reading of it (`hardwareUncheckedAsks`).
    var uncheckedNoSend: Bool { if case .noSend = self { true } else { false } }
    /// Any non-verified, non-pending outcome — both degrade the session.
    var isUnverified: Bool { self != .verified }
    var reason: String? {
        switch self {
        case .failed(let s), .inconclusive(let s), .noSend(let s): return s
        case .listedInconclusive: return KeyCustodyCopy.listedSentence(.unfinished)
        case .listedFailed: return ListedEnclaveReason.enclaveFailed
        case .verified: return nil
        }
    }
}

/// NVIDIA's answer on one enclave's GPU evidence, through near.ai's shared SDK: the evidence goes to NVIDIA as near.ai served
/// it, and the signed verdict (its key, issuer, nonce, times and overall result) is checked there, with two minutes of
/// leeway for this phone's clock.
struct NRASService {
    /// The one address GPU evidence goes to (the privacy text names its host).
    static let endpoint = URL(string: "https://nras.attestation.nvidia.com/v3/attest/gpu")!

    typealias Ask = @Sendable (_ payload: String) async throws -> NearGPUVerdict
    typealias Verify = @Sendable (_ payloadJSON: String, _ expectedNonceHex: String?) async -> NRASVerification
    private let ask: Ask

    init(services: NearServices = NearAI.services) { self.init(ask: { try await services.gpuEvidence($0) }) }

    /// Tests stand in NVIDIA's answer; the app never passes one.
    init(ask: @escaping Ask) { self.ask = ask }

    /// Verifies one `nvidia_payload` JSON string. `expectedNonceHex` is the nonce teemoon sent with the attestation request
    /// that returned it; without it freshness cannot be proven, so the check fails.
    func verify(payloadJSON: String, expectedNonceHex: String?) async -> NRASVerification {
        // One name, in any capitals, is the nonce; two are none. near.ai's SDK holds NVIDIA's token to the last member of that name,
        // so the one checked here must be the only one (conformance/gpupayload.json).
        guard let payloadNonce = NearGPUEvidence.nonce(of: payloadJSON) else {
            return .failed(Self.unreadable)
        }
        guard let expectedNonceHex else { return .inconclusive(NRASVerification.teemoonFault) }
        guard NearGPUEvidence.sameHex(payloadNonce, expectedNonceHex) else {
            logger.warning("[nras] evidence nonce mismatch, possible replay")
            return .failed(Self.otherNonce)
        }
        // A check the caller gave up is dropped by the caller: never read this as NVIDIA's answer.
        guard let verdict = try? await ask(payloadJSON) else { return .inconclusive(Self.unreachable) }
        let outcome = NRASVerification(verdict)
        logger.info("[nras] \(String(describing: outcome), privacy: .public)")
        return outcome
    }

    static let unreachable = "NVIDIA attestation service unreachable"
    private static let unreadable = "GPU evidence payload unparseable"
    private static let otherNonce = "GPU evidence nonce mismatch (possible replay)"
    /// The reasons of teemoon's own reading, before NVIDIA was asked.
    static let ownRules: Set<String> = [unreadable, otherNonce]
}

extension NRASVerification {
    init(_ verdict: NearGPUVerdict) {
        switch verdict {
        case .verified: self = .verified
        case .rejected(.verdict): self = .failed("NVIDIA attestation verdict: FAIL")
        case .rejected(.signature): self = .failed("NRAS token signature invalid")
        case .rejected(.token): self = .failed("unrecognized NRAS token")
        case .rejected(.response): self = .failed("unrecognized NRAS response")
        // Both block, as they always did; the reason is this phone, not NVIDIA saying no.
        case .clock: self = .noSend(NVIDIADraftCopy.clock)
        case .unreachable: self = .inconclusive(NRASService.unreachable)
        case .notChecked(let why):
            logger.warning("[nras] not checked on this phone: \(why, privacy: .public)")
            self = .noSend(KeyCustodyCopy.listedSentence(.unfinished))
        }
    }
}

/// Approved 2026-12-26. Android shows the same line.
enum NVIDIADraftCopy {
    /// NVIDIA's token doesn't fit this phone's clock, past two minutes.
    static let clock = "this phone's clock doesn't match NVIDIA's timestamp. the GPU check couldn't finish. check date and time in settings."
}
