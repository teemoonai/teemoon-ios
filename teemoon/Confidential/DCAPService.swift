//
//  DCAPService.swift
//  teemoon
//
//  Every TDX quote in an attestation record, checked by near.ai's shared SDK (its dcap module over Intel's documents).
//  This is the authoritative quote verdict; the hand-rolled TDXQuoteVerifier stays as the display parser and a
//  cross-check tripwire.
//
//  TCB policy (near.ai inference-sdk's default allow-list): UpToDate and
//  OutOfDate pass; every other status, and a quote that fails, is a hard
//  failure. Intel out of reach is `.unchecked` or `.held`. OutOfDate is genuine
//  hardware behind on Intel updates and is flagged in the sheet.
//

import Foundation
import NearAITrust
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

    /// Some quote couldn't be checked (Intel's collateral didn't arrive, or this phone couldn't run the check).
    var hasUnchecked: Bool {
        all.contains { $0.isUnchecked }
    }

    /// This phone couldn't run the check on some quote. The gate reads `neverSends`, which is wider.
    var hasNotCheckedHere: Bool { all.contains { if case .notCheckedHere = $0 { true } else { false } } }

    /// Some quote is unchecked in a way that never sends: no "send anyway" (`hardwareUncheckedAsks`).
    var neverSends: Bool { all.contains(where: \.neverSends) }

    /// The held send's line for `neverSends`: a load failure, which only a restart clears, first.
    var heldLine: String? {
        let lines = all.compactMap(\.heldLine)
        return lines.contains(NearAIVerifierDraftCopy.restart) ? NearAIVerifierDraftCopy.restart : lines.first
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

    /// Intel's level of the quote that was refused for it; nil when a quote was refused for anything else, or none was.
    var refusedTcbStatus: DCAPTcbStatus? {
        let levels = all.filter(\.isHardFailure).map { outcome -> DCAPTcbStatus? in
            if case .verified(let tcb, _, _) = outcome { return tcb }
            return nil
        }
        return levels.contains(nil) ? nil : levels.first ?? nil
    }

    /// Intel's answers only: the slots AMD's verdict filled are emptied. Every row labelled Intel, TDX or DCAP reads
    /// this, never the whole record; gates read the whole record.
    func intelOnly(for record: AttestationRecord) -> RecordDCAPVerification {
        var intel = self
        if record.snpModelLeg != nil { intel.model = nil }
        if record.snpNodeLeg != nil { intel.gpu = nil }
        let enclaves = record.modelCandidates?.enclaves ?? []
        if enclaves.count == listed.count { intel.listed = zip(enclaves, listed).filter { $0.0.snpLeg == nil }.map(\.1) }
        return intel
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
        case .verifiedByAMD: return false
        case .failed: return true
        case .unchecked, .notCheckedHere, .held: return false
        }
    }
}

/// Intel's answer per quote for one record: its verdicts and its trust scopes share them, in flight included. An answer
/// every asker gave up on is cancelled and forgotten, so its module call stops holding a place in near.ai's verifier queue.
actor DCAPMemo {
    private struct Answer {
        let task: Task<DCAPVerification, Never>
        var waiting: Int
    }
    private var answers: [String: Answer] = [:]

    /// `preset`: answers already given, per quote. Only a fetch's own checks go in (`DCAPService.forOneRecord`).
    init(answers preset: [String: DCAPVerification] = [:]) {
        answers = preset.mapValues { answer in Answer(task: Task { answer }, waiting: 1) }
    }

    func outcome(_ quoteHex: String, _ ask: @escaping @Sendable () async -> DCAPVerification) async -> DCAPVerification {
        let task: Task<DCAPVerification, Never>
        if var answer = answers[quoteHex] {
            answer.waiting += 1
            answers[quoteHex] = answer
            task = answer.task
        } else {
            task = Task { await ask() }
            answers[quoteHex] = Answer(task: task, waiting: 1)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.gaveUp(quoteHex, on: task) }
        }
    }

    private func gaveUp(_ quoteHex: String, on task: Task<DCAPVerification, Never>) {
        guard var answer = answers[quoteHex], answer.task == task else { return }
        answer.waiting -= 1
        if answer.waiting > 0 { answers[quoteHex] = answer; return }
        answers[quoteHex] = nil
        task.cancel()
    }
}

/// The record's quotes, each with the check that has the right to judge it: the gateway's and every listed enclave's came
/// with the fetch (`NearReportCheck`), the direct node's and any compose manager's go through `NearServices.quote`.
struct DCAPService {
    typealias Check = @Sendable (_ quoteHex: String) async -> DCAPVerification
    let check: Check
    /// Never readable: whoever holds the memo can plant Intel's answer for a quote.
    private var memo: DCAPMemo?

    init(services: NearServices = NearAI.services) {
        self.init(check: { hex in
            guard let quote = try? Data(hexString: hex) else { return .failed("quote hex undecodable") }
            return DCAPVerification(await services.quote(quote), quoteHex: hex)
        })
    }

    /// Tests stand in the answer; the app never passes one.
    init(check: @escaping Check) { self.check = check }

    /// A copy whose answers are shared by quote for one record's pass, starting from the checks that came with its fetch: the
    /// gateway's and every listed enclave's quote is judged by its own report's check, never asked about a second time.
    /// Never share one across records.
    /// `front`: a quote Intel couldn't be asked about because the app was away is asked about again on the return.
    func forOneRecord(_ record: AttestationRecord, front: AppFront = AppFront()) -> DCAPService {
        let check = check
        var pass = DCAPService { hex in
            await front.leg(unanswered: { if case .unchecked = $0 { true } else { false } }) { await check(hex) }
        }
        var answers: [String: DCAPVerification] = [:]
        if let check = record.gatewayCheck, !record.intelQuote.isEmpty { answers[record.intelQuote] = DCAPVerification(check, quoteHex: record.intelQuote) }
        for enclave in record.modelCandidates?.enclaves ?? [] {
            guard let check = enclave.check, let quote = enclave.quoteHex, !quote.isEmpty else { continue }
            // One quote listed twice: the copy that didn't pass stands.
            if let first = answers[quote], !first.isVerified { continue }
            answers[quote] = DCAPVerification(check, quoteHex: quote)
        }
        pass.memo = DCAPMemo(answers: answers)
        return pass
    }

    #if DEBUG
    /// Test seam (Debug only): a new pass with Intel's answers already given per quote. Never add a way to reach a pass's memo.
    func forOneRecord(answering answers: [String: DCAPVerification]) -> DCAPService {
        var pass = self
        pass.memo = DCAPMemo(answers: answers)
        return pass
    }
    #endif

    /// What the fetch's own checks (`NearReportCheck`) already refuse in `record`: the gateway's slot and every listed
    /// enclave's, when one of those checks is evidence or never sends. The gate reads it at once; the pass replaces it.
    /// nil: the pass decides. Never return one in which no check refuses: the node's quote is still out, and it would
    /// read as checked.
    static func refusedAtFetch(_ record: AttestationRecord) -> RecordDCAPVerification? {
        var known = RecordDCAPVerification(), refuses = false
        func counted(_ slot: DCAPVerification) -> DCAPVerification {
            if slot.isHardFailure || slot.neverSends { refuses = true }
            return slot
        }
        if let check = record.gatewayCheck {
            if !record.intelQuote.isEmpty { known.gateway = counted(DCAPVerification(check, quoteHex: record.intelQuote)) }
            else if check.outcome != nil { known.gateway = counted(.notCheckedHere("near.ai's gateway report: \(check.codeName ?? "unreadable")")) }
        }
        for enclave in record.modelCandidates?.enclaves ?? [] {
            // Every entry keeps its place; one with no quote, or that no fetch checked, is the pass's and the record's to judge.
            guard let quote = enclave.quoteHex, !quote.isEmpty else {
                known.listed.append(amdSlot(enclave.snpLeg, enclave.snp) ?? .failed("listed enclave carries no quote")); continue
            }
            known.listed.append(enclave.check.map { counted(DCAPVerification($0, quoteHex: quote)) } ?? .unchecked("not checked yet"))
        }
        return refuses ? known : nil
    }

    /// Every quote in `record`, at this phone's clock.
    func verify(record: AttestationRecord) async -> RecordDCAPVerification {
        var result = RecordDCAPVerification()
        result.gateway = await verifyQuote(record.intelQuote, label: "gateway", crossCheck: record.quoteVerification,
                                           advertised: record.gatewayAdvertisedReportData)
            // A gateway answer that is no report the SDK reads: it couldn't be checked, and it blocks.
            ?? record.gatewayCheck.flatMap { $0.outcome == nil ? nil : .notCheckedHere("near.ai's gateway report: \($0.codeName ?? "unreadable")") }
        // A leg with no Intel quote was judged by AMD's root at fetch: its verdict fills the same slot.
        result.model = await verifyQuote(record.modelIntelQuote, label: "model", crossCheck: record.modelQuoteVerification,
                                         advertised: record.modelAdvertisedReportData)
            ?? Self.amdSlot(record.snpModelLeg, record.snp.model)
        result.gpu = await verifyQuote(record.gpuIntelQuote, label: "gpu", crossCheck: record.gpuQuoteVerification,
                                       advertised: record.gpuAdvertisedReportData)
            ?? Self.amdSlot(record.snpNodeLeg, record.snp.node)
        for (i, enclave) in (record.modelCandidates?.enclaves ?? []).enumerated() {
            // A listed enclave with no quote is evidence, never skipped (ModelCandidates.check says so too).
            guard let quote = enclave.quoteHex, !quote.isEmpty else {
                result.listed.append(Self.amdSlot(enclave.snpLeg, enclave.snp) ?? .failed("listed enclave carries no quote")); continue
            }
            let outcome = await verifyQuote(quote, label: "listed \(i + 1)", crossCheck: try? TDXQuoteVerifier.verify(quoteHex: quote),
                                            advertised: enclave.advertisedReportData)
            result.listed.append(outcome ?? .failed("listed enclave carries no quote"))
        }
        return result
    }

    /// An AMD leg with no verdict was never judged: a failure, never a skip.
    static let amdNotJudged = "amd sev-snp attestation was not judged"

    /// AMD's verdict in the slot an Intel quote's would fill; nil when the leg carries no AMD evidence.
    static func amdSlot(_ leg: SNPLeg?, _ verdict: SNPVerification?) -> DCAPVerification? {
        guard leg != nil else { return nil }
        return verdict?.asDCAP ?? .failed(amdNotJudged)
    }

    /// One quote on its own: trust scope (a) checks the compose manager's quote exactly as the node's.
    func verify(quoteHex: String, label: String) async -> DCAPVerification? {
        await verifyQuote(quoteHex, label: label, crossCheck: nil)
    }

    private func verifyQuote(_ quoteHex: String?, label: String, crossCheck: TDXVerificationResult?, advertised: String? = nil) async -> DCAPVerification? {
        guard let quoteHex, !quoteHex.isEmpty else { return nil }
        // teemoon's own evidence first: it must not wait on Intel answering, nor lean on the SDK's policy.
        if let why = QuoteChecks.failure(quoteHex: quoteHex, advertisedReportData: advertised) {
            logger.warning("[dcap] \(label, privacy: .public) quote failed teemoon's own check: \(why, privacy: .public)")
            return .failed(why)
        }
        let check = check
        let outcome = if let memo { await memo.outcome(quoteHex) { await check(quoteHex) } } else { await check(quoteHex) }
        return Self.crossChecked(outcome, label: label, crossCheck: crossCheck, advertised: advertised)
    }

    /// Tripwire: teemoon's parser and near.ai's module must agree on the measurements. A disagreement means one of them is
    /// wrong about security-critical bytes: the quote fails.
    static func crossChecked(_ outcome: DCAPVerification, label: String, crossCheck: TDXVerificationResult?, advertised: String?) -> DCAPVerification {
        guard case .verified(let tcb, let mrConfig, let reportData) = outcome else {
            logger.warning("[dcap] \(label, privacy: .public) quote failed: \(String(describing: outcome), privacy: .public)")
            return outcome
        }
        guard QuoteChecks.advertisedMatches(advertised, quoteReportDataHex: reportData) else {
            logger.fault("[dcap] \(label, privacy: .public) advertised report_data is not the verified quote's")
            return .failed(QuoteChecks.reportDataDisagrees)
        }
        if let parsed = crossCheck?.measurements,
           parsed.mrConfigID.hexString.lowercased() != mrConfig.lowercased() || parsed.reportData.hexString.lowercased() != reportData.lowercased() {
            logger.fault("[dcap] \(label, privacy: .public) CROSS-CHECK MISMATCH: teemoon's parser and near.ai's module disagree on measurements")
            return .failed(QuoteChecks.reportDataDisagrees)
        }
        logger.info("[dcap] \(label, privacy: .public) quote verified, tcb=\(tcb.rawValue, privacy: .public)")
        return outcome
    }
}
