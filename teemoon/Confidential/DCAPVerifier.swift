//
//  DCAPVerifier.swift
//  teemoon
//
//  What Intel's check of a TDX quote ended in, in the shape every gate and row reads. The check itself is near.ai's
//  shared SDK's (`NearServices.quote`, `NearReports`): Intel's documents, near.ai's dcap module and teemoon's two
//  accepted TCB statuses.
//

import Foundation
import NearAITrust
import TDXQuoteVerifier

/// The outcome of real DCAP quote verification.
enum DCAPVerification: Sendable, Equatable {
    /// Quote verified; `tcbStatus` is Intel's TCB verdict ("UpToDate", "OutOfDate", …).
    case verified(tcbStatus: DCAPTcbStatus, mrConfigIdHex: String, reportDataHex: String)
    /// The leg carried no Intel quote and AMD's root verified its SEV-SNP report (`SNPVerification.asDCAP`). It has no
    /// Intel TCB status: never map it to one, and never show it under an Intel, TDX or DCAP label.
    case verifiedByAMD
    /// Evidence against the quote: it is malformed, unsigned, chained wrong, or rejected by near.ai's dcap module.
    case failed(String)
    /// Couldn't check: Intel's collateral didn't arrive or couldn't be read. Not evidence; soft
    /// (near-send-gate-rule, the maintainer 2026-11-06).
    case unchecked(String)
    /// This phone couldn't run the check (deadline, trap, memory, or modules that did not load). Not evidence, and no
    /// send with no "send anyway", exactly as AMD's `SNPVerification.notCheckedHere`. Never word it as the node's fault.
    case notCheckedHere(String, modulesNotLoaded: Bool = false)
    /// Couldn't check, and `line` says why: Intel can't be reached with nothing kept (the gateway's or a listed enclave's
    /// quote), or its revocation list is outside its window. Not evidence, and no send with no "send anyway" (the
    /// maintainer's call, 2026-12-22).
    case held(String, line: String)

    var isVerified: Bool {
        switch self {
        case .verified, .verifiedByAMD: true
        case .failed, .unchecked, .notCheckedHere, .held: false
        }
    }
    /// Nothing proven either way. `neverSends` is the part of it with no "send anyway".
    var isUnchecked: Bool {
        switch self {
        case .unchecked, .notCheckedHere, .held: true
        case .verified, .verifiedByAMD, .failed: false
        }
    }
    var neverSends: Bool {
        switch self {
        case .notCheckedHere, .held: true
        case .verified, .verifiedByAMD, .failed, .unchecked: false
        }
    }

    /// The quote passed, or near.ai's SDK refused the report for its files, boot log or compose manager, which it reads only once the quote passed.
    /// That the key is in it: `AttestationRecord.listedKeysStand`. Display only: the gate reads `isHardFailure`.
    var keyStands: Bool {
        if case .failed(let why) = self { NearReportCheck.pastTheKey.contains(why) } else { isVerified && !isHardFailure }
    }

    /// The line a send held by `neverSends` shows; nil for every other outcome.
    var heldLine: String? {
        switch self {
        case .notCheckedHere(_, let modulesNotLoaded): modulesNotLoaded ? NearAIVerifierDraftCopy.restart : DCAPDraftCopy.notCheckedHere
        case .held(_, let line): line
        case .verified, .verifiedByAMD, .failed, .unchecked: nil
        }
    }

    /// near.ai's SDK's answer on `quoteHex`. A status it refuses keeps the fields teemoon reads, so the row can name it.
    init(_ verdict: NearQuoteVerdict, quoteHex: String) {
        switch verdict {
        case .verified(let status, let mrConfigID, let reportData):
            self = .verified(tcbStatus: DCAPTcbStatus(rawStatus: status), mrConfigIdHex: mrConfigID, reportDataHex: reportData)
        case .statusNotAccepted(let raw):
            let status = DCAPTcbStatus(rawStatus: raw)
            guard !status.isAccepted, let body = try? QuoteParser.parse(hex: quoteHex).body else {
                self = .failed("tcb status \(raw) is judged differently by teemoon's two allow-lists")
                return
            }
            self = .verified(tcbStatus: status, mrConfigIdHex: body.mrConfigID.hexString, reportDataHex: body.reportData.hexString)
        case .failed(let why): self = .failed(why)
        case .unreachable(let why, let blocks): self = blocks ? .held(why, line: IntelCopy.unreachable) : .unchecked(why)
        case .revocationUnchecked(let why): self = .held(why, line: DCAPDraftCopy.revocationListStale)
        case .notCheckedHere(let why, let modulesNotLoaded): self = .notCheckedHere(why, modulesNotLoaded: modulesNotLoaded)
        }
    }
}

extension DCAPVerification {
    /// A fetched report's check: its quote's verdict. Never a pass unless the whole report passed.
    init(_ check: NearReportCheck, quoteHex: String) {
        guard let quote = check.quote else { self = .notCheckedHere("near.ai's report carries no Intel quote"); return }
        let verdict = DCAPVerification(quote, quoteHex: quoteHex)
        if verdict.isVerified, check.outcome != nil { self = .failed(check.codeName ?? "near.ai's report did not verify"); return }
        self = verdict
    }
}

enum IntelCopy {
    static let unreachable = "teemoon couldn't reach Intel to check the hardware."
}

/// Draft wording, not yet signed off by the maintainer ( review round 7).
enum DCAPDraftCopy {
    /// DRAFT; Android shows the same line. Intel's revocation list is outside its window: this phone's clock, or an old list.
    static let revocationListStale = "couldn't check Intel's revocation list (check this phone's date and time)."
    /// DRAFT. An Intel quote this phone could not check: names the phone, never the node, Intel or the enclave.
    static let notCheckedHere = "couldn't check this quote on this phone."
    /// DRAFT ( review round 8). The read enclave's compose-manager quote this phone could not check: never the
    /// "service unreachable" line, never the node's fault.
    static let composeManagerNotCheckedHere = "couldn't check the compose manager's hardware quote on this phone."
    /// DRAFT ( review round 8). The same for a listed enclave's compose manager.
    static let listedComposeManagerNotCheckedHere = "couldn't check a listed enclave's compose manager hardware quote on this phone."
}

/// Draft wording, not yet signed off by the maintainer ( review round 7). Android has no line for it yet.
enum NearAIVerifierDraftCopy {
    /// DRAFT. near.ai's verifier modules did not load: that sticks until relaunch, so it never offers re-verify as the fix.
    static let restart = "near.ai's verifier didn't load on this phone, so checking again won't help. restart teemoon."
}

/// Intel TCB status, as near.ai's dcap module names it. Only `upToDate` and `outOfDate` are
/// accepted (`isAccepted`); `OutOfDateConfigurationNeeded` maps to
/// `configurationNeeded` and fails with the rest.
enum DCAPTcbStatus: String, Sendable, Equatable {
    case upToDate
    case outOfDate
    case configurationNeeded
    case revoked
    case other

    /// Whether this status should count as fully trusted (green) vs. degraded.
    var isFullyTrusted: Bool { self == .upToDate }
    /// The SDK's default allow-list. Anything else fails the quote.
    var isAccepted: Bool { self == .upToDate || self == .outOfDate }

    init(rawStatus: String) {
        switch rawStatus.lowercased().replacingOccurrences(of: "_", with: "") {
        case "uptodate": self = .upToDate
        case let s where s.contains("revoked"): self = .revoked
        case let s where s.contains("configuration"): self = .configurationNeeded
        case let s where s.contains("outofdate"): self = .outOfDate
        default: self = .other
        }
    }
}
