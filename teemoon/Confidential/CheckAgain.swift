//
//  CheckAgain.swift
//  teemoon
//
//  A check that couldn't be done is made again by itself: after the wait a busy service named, or when the network or the
//  app comes back. Never softer: until the new answers are in, the old state holds the send as it did.
//

import Foundation

/// What a check without evidence ended on because a service didn't answer (`busy` nil) or was busy: it said when to come
/// back, or named no time (zero). What no wait and no network cures is not one: this phone's verifier or its clock, a
/// fault of teemoon's, evidence near.ai didn't send.
struct Unreached: Equatable {
    var busy: Duration?

    /// Read only once the record's evidence is ruled out (`ConfidentialSession.unreached`).
    static func of(_ record: AttestationRecord, dcap: RecordDCAPVerification?, gpu: NRASVerification?, tls: TLSAttestation?,
                   managers: [DCAPVerification] = [], gatewayUnchecked: Bool) -> Unreached? {
        let checks = [record.gatewayCheck].compactMap { $0 } + (record.modelCandidates?.enclaves ?? []).compactMap(\.check)
        if let named = checks.compactMap(\.busyFor).max() { return Unreached(busy: named) }
        let amd = record.snpVerdicts.compactMap { $0 }, tlsLine = tls?.reason
        if amd.contains(where: { if case .amdBusy = $0 { true } else { false } }) || tlsLine == SNPDraftCopy.amdBusy { return Unreached(busy: .zero) }
        let quotes = (dcap.map { [$0.gateway, $0.model, $0.gpu].compactMap { $0 } + $0.listed } ?? []) + managers
        let out = amd.contains { if case .amdUnreachable = $0 { true } else { false } }
            || quotes.contains { Self.intelOut($0) }
            || gpu.map(Self.nvidiaOut) == true || tls.map(Self.probeOut) == true
            || record.modelCandidatesListFailed || record.readReportUnreached || gatewayUnchecked
        return out ? Unreached(busy: nil) : nil
    }

    private static func intelOut(_ verdict: DCAPVerification) -> Bool {
        switch verdict {
        // An AMD leg's slot carries AMD's words here: `amd` above reads the leg itself.
        case .unchecked(let why): why.hasPrefix("collateral: ")
        case .held(_, let line): line == IntelCopy.unreachable
        case .verified, .verifiedByAMD, .failed, .notCheckedHere: false
        }
    }

    private static func nvidiaOut(_ verdict: NRASVerification) -> Bool {
        switch verdict {
        case .inconclusive(let why), .listedInconclusive(let why): ![NRASVerification.teemoonFault, NRASVerification.evidenceAbsent].contains(why)
        case .verified, .failed, .listedFailed, .noSend: false
        }
    }

    private static func probeOut(_ verdict: TLSAttestation) -> Bool {
        switch verdict {
        case .inconclusive(let why): why != NRASVerification.teemoonFault
        case .noSend(let why): [SNPReason.amdUnreachable, IntelCopy.unreachable].contains(why)
        case .verified, .failed, .notPerformed: false
        }
    }
}

/// When a check that ended on a busy service runs again by itself: after the wait it named and never sooner than 10, 20,
/// then 40 s; three times, then not until the network or the app comes back or the person asks. As Android's.
enum CheckAgain {
    static let tries = 3
    static let first: Duration = .seconds(10)
    /// A longer wait is not waited out here.
    static let longest: Duration = .seconds(300)

    static func wait(_ unreached: Unreached, tried: Int) -> Duration? {
        guard let busy = unreached.busy, tried < tries, busy <= longest else { return nil }
        return max(busy, first * (1 << tried))
    }

    /// One session's. Any refresh but the timer's own starts it over.
    struct State {
        /// How often the check has run again by itself since anything else started one.
        var tried = 0
        /// Waits for the running check's verdicts; nil when none is out.
        var end: Task<Void, Never>?
        /// Waits out a busy service.
        var next: Task<Void, Never>?
        /// The network or the app came back while a check was running.
        var returnedMeanwhile = false
        /// Tests hold the wait.
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

        mutating func start() {
            next?.cancel(); end?.cancel()
            next = nil; end = nil; returnedMeanwhile = false; tried = 0
        }
    }
}
