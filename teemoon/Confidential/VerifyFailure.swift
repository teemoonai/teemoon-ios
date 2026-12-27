//
//  VerifyFailure.swift
//  teemoon
//
//  The one check a held send names, and the trust page's re-verify status line. Display only: the send gate reads
//  neither. `ConfidentialSession.verifyFailure` is the only place a failure is chosen; the header and the step under
//  "your message" both show its `plain` sentence, so they cannot name two different checks.
//

import Foundation

struct VerifyFailure: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case nearUnreachable, nodeRefused, nodeMisrouted, noHost, keyRejected, listNotLoaded
        case listedQuote, listedEnclave, readQuote, codeMismatch, notListed
        case gpuEvidence, gatewayCertificate, nodeCertificate, nonce, keyNotBound, keyUnavailable
        /// AMD's root judged the enclave (`SNPReason`): the line is the whole claim, so no `draft`.
        case amdHardware
        /// A running file against a log no hardware confirms, or one that can't be checked again. Never give it a
        /// `draft`: the block's own line is the whole claim (`TrustScopeText.runningMismatch…Banner`).
        case runningUnconfirmed
        /// A check that couldn't run (a third party didn't answer, or it failed inside teemoon): the line says which.
        case checkUnfinished
        /// The last send's own seal failure; the line is the sender's.
        case sendFailed
    }

    let kind: Kind
    /// The send ask's line (kit sendgate reasonLine). Never reword it for the trust page: change `draft`.
    let line: String
    /// The everyday sentence of the SDK's error behind this failure, where it says more than the kind's (`TrustPageErrors.said`).
    /// Set only for the trust page (`ConfidentialSession.shownFailure`): never read it in a gate.
    var said: String? = nil

    init(_ kind: Kind, _ line: String) {
        self.kind = kind
        self.line = line
    }

    /// The everyday sentence for the check. Expected and seen values stay in the expert view.
    var plain: String { said ?? Self.draft(kind) ?? line }

    /// DRAFT wording, 1.2.2 (the maintainer sets the final words). Nil: the ask's line is already one plain sentence.
    /// Each claims only what the failed check shows; none says who is at fault.
    static func draft(_ kind: Kind) -> String? {
        switch kind {
        case .nearUnreachable: return "couldn't reach near.ai to check this model."
        case .nodeRefused: return "near.ai's enclave for this model turned the check away."
        case .nodeMisrouted: return "near.ai answered the check for a different model."
        case .listedQuote: return "an enclave on near.ai's list for this model failed its hardware check."
        case .readQuote: return "this model's enclave failed its hardware check."
        case .codeMismatch: return "what this model's enclave runs doesn't match its own record."
        case .gpuEvidence: return "the GPU evidence near.ai sent failed NVIDIA's check."
        case .nonce: return "the enclave's answer wasn't made for this check, so it may be a replay."
        case .noHost, .keyRejected, .listNotLoaded, .listedEnclave, .notListed, .gatewayCertificate, .nodeCertificate,
             .keyNotBound, .keyUnavailable, .amdHardware, .runningUnconfirmed, .checkUnfinished, .sendFailed: return nil
        }
    }

    /// DRAFT, 1.2.2: the everyday code step when the running code has no trace to public source. Never in the header:
    /// the headline does not speak for the code check.
    static let codeNotTraced = "the running code couldn't be traced to public source."

    static let unreachedLine = "couldn't reach the attestation server."

    /// The GPU-node leg gave no report: the kind it kept picks the sentence. The ask's line is one for all three.
    static func kind(gpuLeg failure: GPULegFailure?) -> Kind {
        switch failure {
        case .some(.rejected): return .nodeRefused
        case .some(.misrouted): return .nodeMisrouted
        case .some(.unreachable), .none: return .nearUnreachable
        }
    }

    /// The first listed entry that failed `ModelCandidates.check`, as `AttestationRecord.candidatesReason` picks it.
    static func kind(candidates record: AttestationRecord) -> Kind {
        let bad = ModelCandidates.instances(record.modelCandidates?.enclaves ?? []).first { $0.result != .clean }
        guard let bad, case .mismatch(let mismatch) = bad.result else { return .listedEnclave }
        let read = record.isReadInstance(bad.instanceID)
        switch mismatch {
        case .quoteInvalid, .quotePolicy: return read ? .readQuote : .listedQuote
        case .keyNotInQuote, .keyDiffers: return read ? .keyNotBound : .listedEnclave
        case .nonce: return read ? .nonce : .listedEnclave
        case .mrConfig, .bootLog: return read ? .codeMismatch : .listedEnclave
        case .keyProviderDiffers: return .listedEnclave
        }
    }
}

/// One finished re-verify tap: when its fetch ended and what the page read when it was tapped.
struct ReverifyAttempt: Equatable, Sendable {
    let at: Date
    let before: VerifyFailure?
}

/// The trust page's status line around a re-verify. DRAFT wording, 1.2.2.
enum ReverifyStatus {
    static let checking = "checking again…"

    /// Nil: the page's usual line stands (no tap yet, or nothing is failing now). `current` is read when the line is
    /// drawn, never stored at the tap: the hardware checks land after the fetch a tap waits for.
    /// `time` is the device's own short time (12 or 24 hour, as the user set it).
    static func line(checking inFlight: Bool, attempt: ReverifyAttempt?, current: VerifyFailure?,
                     time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) -> String? {
        if inFlight { return checking }
        guard let attempt, let current else { return nil }
        let result = current.kind == attempt.before?.kind ? "same result" : trimmed(current.plain)
        return "tried again \(time(attempt.at)) · \(result)"
    }

    /// A sentence inside the status line carries no full stop.
    static func trimmed(_ sentence: String) -> String {
        sentence.hasSuffix(".") ? String(sentence.dropLast()) : sentence
    }
}
