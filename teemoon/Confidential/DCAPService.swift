//
//  DCAPService.swift
//  teemoon
//
//  Runs real DCAP verification (DCAPVerifier → dcap-qvl) over every TDX
//  quote in an attestation record — gateway, model TEE, and direct GPU node.
//  This is the authoritative quote verdict; the hand-rolled TDXQuoteVerifier
//  stays as the display parser and a cross-check tripwire: if its parse of
//  MRCONFIGID/report_data ever disagrees with dcap-qvl's, the quote is
//  treated as failed and the disagreement logged loudly.
//
//  TCB policy (near.ai inference-sdk's default allow-list): UpToDate and
//  OutOfDate pass; every other status, and a quote that fails DCAP or whose
//  collateral is unreachable, is a hard failure. OutOfDate is genuine
//  hardware behind on Intel updates and is flagged in the sheet.
//

import DcapQvl
import Foundation
import TDXQuoteVerifier
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "dcap")

/// DCAP outcomes for each quote present in an attestation record.
/// nil per slot = that quote wasn't in the record.
struct RecordDCAPVerification: Equatable, Sendable {
    var gateway: DCAPVerification?
    var model: DCAPVerification?
    var gpu: DCAPVerification?
    /// Every enclave near.ai listed for the model, in list order: each holds the sealed key, so each quote goes
    /// through the same DCAP path as `model` and the same gates read it (audit 1.1.1).
    var listed: [DCAPVerification] = []

    private var all: [DCAPVerification] { [gateway, model, gpu].compactMap { $0 } + listed }

    /// True when any present quote hard-fails DCAP — verification failure
    /// (incl. unavailable collateral) or a TCB status outside the allow-list.
    var hasHardFailure: Bool {
        all.contains { $0.isHardFailure }
    }

    /// Some quote couldn't be checked (Intel's collateral didn't arrive): soft, the send asks.
    var hasUnchecked: Bool {
        all.contains { $0.isUnchecked }
    }

    /// The least-trusted TCB status among verified quotes (for the sheet row).
    var worstTcbStatus: DCAPTcbStatus? {
        let statuses = all.compactMap { outcome -> DCAPTcbStatus? in
            if case .verified(let tcb, _, _) = outcome { return tcb }
            return nil
        }
        if statuses.contains(.revoked) { return .revoked }
        if statuses.contains(.other) { return .other }
        if statuses.contains(.outOfDate) { return .outOfDate }
        if statuses.contains(.configurationNeeded) { return .configurationNeeded }
        return statuses.isEmpty ? nil : .upToDate
    }

    /// All present quotes verified (regardless of TCB status).
    var allPresentVerified: Bool {
        let present = all
        return !present.isEmpty && present.allSatisfy(\.isVerified)
    }

    /// The first hard-failure reason, tagged with which quote failed — surfaced
    /// verbatim in the sheet so a DCAP failure is diagnosable without logs.
    var failureReason: String? {
        let listedLabels = listed.enumerated().map { ("listed enclave \($0.offset + 1)", Optional($0.element)) }
        for (label, outcome) in [("gateway", gateway), ("model", model), ("gpu", gpu)] + listedLabels {
            switch outcome {
            case .failed(let why):            return "\(label) quote — \(why)"
            case .verified(.revoked, _, _):   return "\(label) quote — TCB revoked by Intel"
            case .verified(let tcb, _, _) where !tcb.isAccepted:
                return "\(label) quote — TCB status \(tcb.rawValue) is not accepted (only up to date or out of date)"
            default:                          continue
            }
        }
        return nil
    }
}

extension DCAPVerification {
    /// Hard failure = quote didn't verify (incl. no collateral) or TCB outside the allow-list.
    var isHardFailure: Bool {
        switch self {
        case .verified(let tcb, _, _): return !tcb.isAccepted
        case .failed: return true
        case .unchecked: return false
        }
    }
}

/// Intel's answer per quote for one record: its verdicts and its trust scopes share them, in flight included.
actor DCAPMemo {
    private var answers: [String: Task<DCAPVerification, Never>] = [:]

    func outcome(_ quoteHex: String, _ ask: @escaping @Sendable () async -> DCAPVerification) async -> DCAPVerification {
        if let answer = answers[quoteHex] { return await answer.value }
        let answer = Task { await ask() }
        answers[quoteHex] = answer
        return await answer.value
    }
}

struct DCAPService {
    let verifier: DCAPVerifier
    private var memo: DCAPMemo?

    // IntelPCSCollateralProvider caches the shareable per-FMSPC collateral
    // itself, so a record's gateway/model/GPU quotes cost one PCS round trip
    // while each still verifies against its own PCK chain.
    init(collateral: CollateralProvider = IntelPCSCollateralProvider(disk: .app)) {
        self.verifier = DCAPVerifier(collateral: collateral)
    }

    /// A copy whose dcap-qvl answers are shared by quote for one record's pass. Never share one across records: its
    /// clock (`nowSecs`) is the record's.
    func forOneRecord() -> DCAPService {
        var pass = self
        pass.memo = DCAPMemo()
        return pass
    }

    /// DCAP-verifies every quote in `record`. `nowSecs` defaults to the
    /// record's fetch time — collateral is fetched fresh, so that time is
    /// inside its validity window.
    func verify(record: AttestationRecord, nowSecs: UInt64? = nil) async -> RecordDCAPVerification {
        let now = nowSecs ?? UInt64(record.fetchedAt.timeIntervalSince1970)
        var result = RecordDCAPVerification()
        result.gateway = await verifyQuote(record.intelQuote, label: "gateway", crossCheck: record.quoteVerification,
                                           advertised: record.gatewayAdvertisedReportData, nowSecs: now)
        result.model = await verifyQuote(record.modelIntelQuote, label: "model", crossCheck: record.modelQuoteVerification,
                                         advertised: record.modelAdvertisedReportData, nowSecs: now)
        result.gpu = await verifyQuote(record.gpuIntelQuote, label: "gpu", crossCheck: record.gpuQuoteVerification,
                                       advertised: record.gpuAdvertisedReportData, nowSecs: now)
        for (i, enclave) in (record.modelCandidates?.enclaves ?? []).enumerated() {
            // A listed enclave with no quote is evidence, never skipped (ModelCandidates.check says so too).
            guard let quote = enclave.quoteHex, !quote.isEmpty else {
                result.listed.append(.failed("listed enclave carries no quote")); continue
            }
            let outcome = await verifyQuote(quote, label: "listed \(i + 1)", crossCheck: try? TDXQuoteVerifier.verify(quoteHex: quote),
                                            advertised: enclave.advertisedReportData, nowSecs: now)
            result.listed.append(outcome ?? .failed("listed enclave carries no quote"))
        }
        return result
    }

    /// One quote on its own: trust scope (a) checks the compose manager's quote exactly as the node's.
    func verify(quoteHex: String, label: String, nowSecs: UInt64) async -> DCAPVerification? {
        await verifyQuote(quoteHex, label: label, crossCheck: nil, nowSecs: nowSecs)
    }

    private func verifyQuote(
        _ quoteHex: String?, label: String,
        crossCheck: TDXVerificationResult?, advertised: String? = nil, nowSecs: UInt64
    ) async -> DCAPVerification? {
        guard let quoteHex, !quoteHex.isEmpty else { return nil }
        // teemoon's own evidence first: it must not wait on Intel answering, nor lean on dcap-qvl's policy.
        if let why = QuoteChecks.failure(quoteHex: quoteHex, advertisedReportData: advertised) {
            logger.warning("[dcap] \(label, privacy: .public) quote failed teemoon's own check: \(why, privacy: .public)")
            return .failed(why)
        }
        let verifier = verifier
        let outcome: DCAPVerification
        if let memo {
            outcome = await memo.outcome(quoteHex) { await verifier.verify(quoteHex: quoteHex, nowSecs: nowSecs) }
        } else {
            outcome = await verifier.verify(quoteHex: quoteHex, nowSecs: nowSecs)
        }
        guard case .verified(let tcb, let mrConfig, let reportData) = outcome else {
            logger.warning("[dcap] \(label, privacy: .public) quote failed: \(String(describing: outcome), privacy: .public)")
            return outcome
        }
        guard QuoteChecks.advertisedMatches(advertised, quoteReportDataHex: reportData) else {
            logger.fault("[dcap] \(label, privacy: .public) advertised report_data is not the verified quote's")
            return .failed(QuoteChecks.reportDataDisagrees)
        }
        // Cross-check tripwire: the Swift parser and dcap-qvl must agree on
        // the measurements. A disagreement means one of them is wrong about
        // security-critical bytes — fail the quote and say so.
        if let swiftParse = crossCheck?.measurements {
            let swiftMrConfig = swiftParse.mrConfigID.hexString.lowercased()
            let swiftReportData = swiftParse.reportData.hexString.lowercased()
            if swiftMrConfig != mrConfig.lowercased() || swiftReportData != reportData.lowercased() {
                logger.fault("[dcap] \(label, privacy: .public) CROSS-CHECK MISMATCH — Swift parser and dcap-qvl disagree on measurements")
                return .failed("measurement cross-check mismatch between verifiers")
            }
        }
        logger.info("[dcap] \(label, privacy: .public) quote verified — tcb=\(tcb.rawValue, privacy: .public)")
        return outcome
    }
}
