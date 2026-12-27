//
//  SNPEvidence.swift
//  teemoon
//
//  AMD SEV-SNP beside Intel TDX (formal/HardwareRoot.tla). An entry or leg that carries an Intel quote is judged as
//  TDX and never reaches this file. One with no quote and a dstack SEV-SNP attestation is judged by
//  `NearServices.amdReport` (near.ai's SDK, then teemoon's policy): every check, or it is not verified. The
//  verdicts are made once, at fetch, and ride on the record. Never add a path that reads an AMD entry as checked
//  without one.
//

import Foundation
import NearAITrust
import SEVSNPVerifier

/// One report's AMD evidence as served, and what REPORT_DATA must be for the leg it came from.
struct SNPLeg: Equatable, Sendable {
    let attestation: Data
    /// The 32 bytes REPORT_DATA must start with (`SNPBinding`): the leg's key, address or TLS binding.
    let prefix: Data
    let nonce: Data
    let appCompose: String
    /// What the attestation says about itself, before AMD's signature is checked.
    let described: SNPSelfDescription

    /// nil unless `attestationHex` is a dstack SEV-SNP attestation. A missing key, nonce or compose still makes a
    /// leg: it then fails its binding. It must never be skipped.
    init?(attestationHex: String?, prefix: Data?, nonceHex: String?, appCompose: String?) {
        guard let hex = attestationHex?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty,
              let attestation = try? Data(hexString: hex),
              let described = try? SNPSelfDescription(attestation: attestation) else { return nil }
        self.attestation = attestation
        self.described = described
        self.prefix = prefix ?? Data()
        self.nonce = nonceHex.flatMap { try? Data(hexString: $0) } ?? Data()
        self.appCompose = appCompose ?? ""
    }

    /// From a report as served (a listed entry, the node's report, the TLS probe's). nil when it carries an Intel
    /// quote: that report is TDX's to judge, whatever else it carries (HardwareRoot QuoteChoosesTheRoot).
    init?(report: [String: Any], prefix: Data?, nonceHex: String?) {
        guard Self.blank(report["intel_quote"]) else { return nil }
        self.init(attestationHex: report["dstack_attestation"] as? String, prefix: prefix, nonceHex: nonceHex,
                  appCompose: Self.appCompose(in: report))
    }

    /// The checks that need nothing from AMD, as `ModelCandidates.check` runs them on a TDX entry.
    var local: ModelCandidates.Result {
        if !described.startsWith(prefix) { return .mismatch(.keyNotInQuote) }
        if !described.echoes(nonce: nonce) { return .mismatch(.nonce) }
        return described.commits(toCompose: appCompose) ? .clean : .mismatch(.mrConfig)
    }

    /// The launch document stands where a TDX guest's boot log does: it commits to the compose the entry served.
    var scope: TrustScope {
        TrustScope(binding: .notBound, boot: described.commits(toCompose: appCompose) ? .matches : .mismatch(.composeHash))
    }

    /// The instance a quoteless report names in its launch document; nil for a TDX report or an unreadable one.
    static func instanceID(inReport report: [String: Any]) -> String? {
        SNPLeg(report: report, prefix: nil, nonceHex: nil)?.described.instanceID
    }

    static func address(_ hex: String?) -> Data? {
        guard let hex else { return nil }
        return try? Data(hexString: hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex)
    }

    private static func blank(_ value: Any?) -> Bool {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    private static func appCompose(in report: [String: Any]) -> String? {
        let info = report["info"] as? [String: Any]
        if let tcb = info?["tcb_info"] as? [String: Any] { return tcb["app_compose"] as? String }
        guard let text = info?["tcb_info"] as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["app_compose"] as? String
    }
}

/// AMD's root's answer for one enclave or leg. Only `.verified` lets a send count it as checked.
enum SNPVerification: Equatable, Sendable {
    struct Launch: Equatable, Sendable {
        let instanceID: String
        /// The OS image the verified launch measurement recomputes to.
        let osImageHash: String
        /// The key service the signed launch names, hex; nil when it names none. nil is still verified: the limit is
        /// shown (`AttestationRecord.snpKeyServiceUnnamed`), never hidden and never a block.
        var keyService: String? = nil
    }

    case verified(Launch)
    case evidence(SNPEnclavePolicy.Evidence)
    /// No minimum firmware level is listed for this CPU. Blocks.
    case tcbNotJudged
    /// AMD's certificates or revocation list could not be had and nothing valid was cached. Not evidence, and no send.
    case amdUnreachable(String)
    /// AMD's key server answered 429 (after the one retry, or inside the pause) and nothing kept still counts. No send,
    /// exactly as `amdUnreachable`; only the words differ. Never word a network failure this way.
    case amdBusy(String)
    /// This phone could not finish the check (near.ai's verifier did not load, failed to run, or the pass ran out of
    /// time while computing). Not evidence, and no send, exactly as `amdUnreachable`; only the words differ.
    case notCheckedHere(String)
    /// What AMD's key server sent couldn't be used (its revocation list or a certificate), or the list is out of its window.
    /// Not evidence against the enclave, and no send, exactly as `amdUnreachable`; only the words differ.
    case listRefused(String)

    init(_ verdict: SNPEnclavePolicy.Verdict) {
        func launch(_ l: SNPLaunch) -> Launch {
            Launch(instanceID: l.mrConfig.instanceID?.hexString ?? "", osImageHash: l.osImageHash.hexString,
                   keyService: l.keyService?.hexString)
        }
        switch verdict {
        case .verified(let l): self = .verified(launch(l))
        case .evidence(let evidence): self = .evidence(evidence)
        case .tcbNotJudged: self = .tcbNotJudged
        case .couldntCheck(let why) where why.hasPrefix(NearAMDWords.unusable) || why == NearAMDWords.outOfDate: self = .listRefused(why)
        case .keyServerBusy(let why): self = .amdBusy(why)
        case .couldntCheck(let why): self = .amdUnreachable(why)
        case .couldntCheckHere(let why): self = .notCheckedHere(why)
        }
    }

    var isVerified: Bool { if case .verified = self { return true }; return false }
    var isUnchecked: Bool {
        switch self {
        case .amdUnreachable, .amdBusy, .notCheckedHere, .listRefused: true
        case .verified, .evidence, .tcbNotJudged: false
        }
    }

    /// The image AMD's signature vouches for; nil until the launch measurement verified.
    var measuredOSImageHash: String? { if case .verified(let launch) = self { launch.osImageHash } else { nil } }

    /// The same slot a TDX quote's verdict fills, so every gate that reads Intel's answer reads AMD's: not verified is
    /// a hard failure, AMD unreachable is unchecked (and `hardwareUncheckedAsks` turns that ask into no send). A pass is
    /// `.verifiedByAMD`: never give it an Intel TCB status.
    var asDCAP: DCAPVerification {
        switch self {
        case .verified: .verifiedByAMD
        case .evidence(let evidence): .failed("amd sev-snp: \(evidence)")
        case .tcbNotJudged: .failed("amd sev-snp: no minimum firmware level is listed for this cpu")
        case .amdUnreachable(let why), .amdBusy(let why), .notCheckedHere(let why), .listRefused(let why): .unchecked(why)
        }
    }

    /// Why a send is held.
    var reasonLine: String? {
        switch self {
        case .verified: nil
        case .evidence(.notAListedGuest): ReadEnclaveReason.notListed
        case .evidence(.keyServiceDiffers): ListedEnclaveReason.otherKeyService
        case .evidence(.keyServicePartlyNamed), .evidence(.keyServiceNotComparable): SNPReason.keyServicesDisagree
        case .evidence: SNPReason.failed
        case .tcbNotJudged: SNPReason.tcbNotJudged
        case .amdUnreachable: SNPReason.amdUnreachable
        case .amdBusy: SNPDraftCopy.amdBusy
        case .listRefused: SNPDraftCopy.listRefused
        case .notCheckedHere(let why): ModuleLoadFailure.names(why) ? NearAIVerifierDraftCopy.restart : SNPDraftCopy.notCheckedHere
        }
    }
}

/// Approved wording (the maintainer, 2026-12-17), verbatim. Never edit it here without a new sign-off.
enum SNPApprovedCopy {
    /// The expert view's key-service row for a verified AMD model whose signed launch names no key service.
    static let keyServiceLimit = "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this enclave its key."
}

/// Draft wording, not yet signed off by the maintainer ( round 2). Android has no line for it yet.
enum SNPDraftCopy {
    /// A local failure or a pass that ran out of time while this phone computed: never blames AMD's key server.
    static let notCheckedHere = "teemoon couldn't check AMD's hardware report."
    /// DRAFT; Android's line. What AMD sent, or the list's dates against this phone's clock: never blames the enclave.
    static let listRefused = "couldn't check this AMD hardware report: AMD's revocation list or certificates couldn't be used on this phone."
    /// AMD's key server answered 429: never put what the send waits for here, and never use this line for a network failure.
    static let amdBusy = "teemoon couldn't check this hardware. AMD's server is busy."
}

/// Approved wording (the maintainer, 2026-12-17), verbatim; Android shows the same lines. Never edit it here without a
/// new sign-off.
enum SNPReason {
    static let amdUnreachable = "teemoon couldn't reach AMD to check the hardware."
    static let failed = "AMD's hardware report failed teemoon's check."
    static let tcbNotJudged = "this model runs on an AMD processor teemoon has no minimum firmware level for."
    /// A list whose AMD reports name the key service on some entries only, or sit beside Intel entries.
    static let keyServicesDisagree = "near.ai's hardware reports don't agree on which key service gave this enclave its key."
    /// The expert rows' title for AMD's verdict.
    static let reportTitle = "amd hardware report"
    /// The expert rows' detail when AMD's root verified every AMD leg.
    static let verifiedDetail = "AMD's root key verified this report: a genuine AMD chip, with firmware at or above teemoon's minimum."
    /// The verify step while AMD's verdict is pending.
    static let checking = "checking the AMD hardware report…"
    /// The expert key step while the model key's AMD report is checked.
    static let keyBoundChecking = "checking the model's AMD hardware report…"
    /// The TLS probe's AMD failure, ahead of the reason in brackets.
    static let tlsReportFailed = "AMD hardware report failed verification"

    /// The everyday step under a header that shows `line`: the same sentence, so the two can't disagree.
    static func step(_ line: String) -> String { "\(line) nothing was sealed to it." }
}

/// The read legs' AMD verdicts; a listed enclave's rides on its `ModelCandidates.Enclave`.
struct RecordSNPVerification: Equatable, Sendable {
    var model: SNPVerification?
    var node: SNPVerification?
}

enum SNPRecordCheck {
    /// The whole pass may hold a record this long; past it every AMD leg reads "not finished on this phone", never
    /// verified. It must hold the SDK's download of AMD's documents (15 s, its wait and retry included) plus near.ai's
    /// module runs; never cut it below that.
    static let budget: UInt64 = 45_000_000_000

    struct Verdicts: Equatable, Sendable {
        var model: SNPVerification?
        var node: SNPVerification?
        var listed: [SNPVerification?] = []
    }

    /// near.ai's SDK over AMD's documents, then teemoon's policy, at this phone's clock.
    typealias Check = @Sendable (SNPLeg) async -> SNPEnclavePolicy.Verdict

    static func verdict(_ leg: SNPLeg, services: NearServices = NearAI.services) async -> SNPEnclavePolicy.Verdict {
        await services.amdReport(attestation: leg.attestation, key: leg.prefix, nonce: leg.nonce, appCompose: leg.appCompose)
    }

    /// Verdicts the list's own check already gave: by position, and the entry the model leg is.
    struct Known: Sendable {
        var listed: [SNPEnclavePolicy.Verdict?] = []
        var model: SNPEnclavePolicy.Verdict?
        fileprivate func at(_ i: Int) -> SNPEnclavePolicy.Verdict? { i == 0 ? model : i > 1 && listed.indices.contains(i - 2) ? listed[i - 2] : nil }
    }

    /// Every AMD leg of one record. `listed` is in list order, nil where the entry is TDX's. What `known` holds isn't asked again.
    static func verdicts(model: SNPLeg?, node: SNPLeg?, listed: [SNPLeg?], besideIntelEntries: Bool = false, known: Known = Known(),
                         check: @escaping Check = { await verdict($0) }) async -> Verdicts {
        let raw = await withTaskGroup(of: (Int, SNPEnclavePolicy.Verdict?).self) { group in
            // 0 and 1 are the read legs; the list follows.
            for (i, leg) in ([model, node] + listed).enumerated() {
                group.addTask {
                    guard let leg else { return (i, nil) }
                    if let answer = known.at(i) { return (i, answer) }
                    return (i, await check(leg))
                }
            }
            var out = [SNPEnclavePolicy.Verdict?](repeating: nil, count: listed.count + 2)
            for await (i, verdict) in group { out[i] = verdict }
            return out
        }
        return judge(model: raw[0], node: raw[1], listed: Array(raw.dropFirst(2)), besideIntelEntries: besideIntelEntries)
    }

    /// The list's rule and the legs' rule over what `evaluate` answered: one key service for the list (the same name
    /// on every AMD entry or on none, and no Intel entry beside them), and a read leg is worth no more than the listed
    /// guest it is. A leg read beside a list with no AMD entry is no listed guest.
    static func judge(model: SNPEnclavePolicy.Verdict?, node: SNPEnclavePolicy.Verdict?,
                      listed: [SNPEnclavePolicy.Verdict?], besideIntelEntries: Bool = false) -> Verdicts {
        let amd = SNPEnclavePolicy.sameKeyService(listed.compactMap { $0 }, besideIntelEntries: besideIntelEntries)
        var next = amd.makeIterator()
        let listedVerdicts = listed.map { $0 == nil ? nil : next.next() }
        func leg(_ verdict: SNPEnclavePolicy.Verdict?) -> SNPVerification? {
            guard let verdict else { return nil }
            if amd.isEmpty, !listed.isEmpty, verdict.launch != nil { return .evidence(.notAListedGuest) }
            return SNPVerification(SNPEnclavePolicy.leg(verdict, among: amd))
        }
        return Verdicts(model: leg(model), node: leg(node), listed: listedVerdicts.map { $0.map(SNPVerification.init) })
    }

    /// What every AMD leg reads when the pass ran out of time: never evidence, and never AMD's fault. Its documents have
    /// a shorter limit of their own, so what was left was this phone's work.
    static func unfinished(model: SNPLeg?, node: SNPLeg?, listed: [SNPLeg?]) -> Verdicts {
        let late = SNPVerification.notCheckedHere("this phone did not finish checking the report in time")
        return Verdicts(model: model.map { _ in late }, node: node.map { _ in late }, listed: listed.map { $0.map { _ in late } })
    }
}

extension ModelCandidates {
    /// The list with AMD's verdict on each quoteless entry, by position.
    static func adopting(_ verdicts: [SNPVerification?], in listed: Listed) -> Listed {
        guard verdicts.count == listed.enclaves.count else { return listed }
        return Listed(enclaves: zip(listed.enclaves, verdicts).map { enclave, verdict in
            var enclave = enclave
            enclave.snp = verdict
            return enclave
        }, nonce: listed.nonce)
    }
}

extension AttestationRecord {
    /// AMD's verdict for every AMD leg this record carries, the read legs then the list; nil for a leg nobody judged.
    var snpVerdicts: [SNPVerification?] {
        (snpModelLeg == nil ? [] : [snp.model]) + (snpNodeLeg == nil ? [] : [snp.node])
            + (modelCandidates?.enclaves ?? []).filter { $0.snpLeg != nil }.map(\.snp)
    }

    /// An Intel entry is on the list: no AMD entry beside it is verified (`SNPEnclavePolicy.sameKeyService`).
    var listCarriesIntelQuote: Bool {
        modelCandidates?.enclaves.contains { !($0.quoteHex ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    }

    /// An AMD leg that is not verified, for any reason: never ok, never sealed-as-verified.
    var snpUnproven: Bool { snpVerdicts.contains { $0?.isVerified != true } }

    /// Evidence, an unjudged CPU, or a leg nobody judged: blocks like a failed quote.
    var snpHardBlock: Bool { snpVerdicts.contains { $0?.isVerified != true && $0?.isUnchecked != true } }

    /// An AMD leg nothing proved either way (key server, list, or this phone). Never evidence; `hardwareUncheckedAsks`
    /// makes it no send.
    var amdUnreached: Bool { snpVerdicts.contains { $0?.isUnchecked == true } }

    /// The hard line: evidence first, so an outage never hides it.
    var snpHardReason: String? {
        let verdicts = snpVerdicts.compactMap { $0 }
        if let evidence = verdicts.first(where: { if case .evidence = $0 { true } else { false } }) { return evidence.reasonLine }
        return verdicts.contains(.tcbNotJudged) ? SNPReason.tcbNotJudged : nil
    }

    /// Every AMD leg verified and the signed launches name no key service: verified, with the limit the expert view
    /// states (`SNPApprovedCopy.keyServiceLimit`). Never read this in a gate.
    var snpKeyServiceUnnamed: Bool {
        guard !snpVerdicts.isEmpty, !snpUnproven else { return false }
        return snpVerdicts.contains { if case .verified(let launch)? = $0 { launch.keyService == nil } else { false } }
    }

    /// Why an unchecked AMD leg holds the send: AMD's key server (unreachable, then busy), then its list, then a load
    /// only a restart clears, then this phone; nil when none is unchecked.
    var snpUncheckedReason: String? {
        let lines = Set(snpVerdicts.compactMap { $0?.isUnchecked == true ? $0?.reasonLine : nil })
        return [SNPReason.amdUnreachable, SNPDraftCopy.amdBusy, SNPDraftCopy.listRefused, NearAIVerifierDraftCopy.restart, SNPDraftCopy.notCheckedHere]
            .first { lines.contains($0) }
    }

    /// The header's AMD line, hard before unreachable; nil when no AMD leg holds the send.
    var snpReason: String? { snpHardReason ?? (amdUnreached ? snpUncheckedReason : nil) }

    /// Whether the guest-OS row may name a recorded release for `hash`. On a TDX record the boot log carries the hash
    /// (unchanged). On an AMD record only a launch measurement AMD's root verified does: the report's own
    /// `os_image_hash` field is unsigned.
    func osImageIsMeasured(_ hash: String) -> Bool {
        guard snpModelLeg != nil || snpNodeLeg != nil else { return true }
        return launchRecomputed(forOSImageHash: hash)
    }

    /// AMD's root verified the model's report, and with it that its launch measurement recomputes for the guest image it names.
    var modelLaunchRecomputed: Bool { snpModelLeg != nil && snp.model?.measuredOSImageHash != nil }

    /// A launch measurement AMD's root verified recomputes for `hash`. Never on an Intel record.
    func launchRecomputed(forOSImageHash hash: String) -> Bool {
        let bare = hash.replacingOccurrences(of: "sha256:", with: "", options: [.caseInsensitive]).lowercased()
        return [snp.model, snp.node].contains { $0?.measuredOSImageHash == bare }
    }
}
