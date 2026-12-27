//
//  TrustPageErrors.swift
//  teemoon
//
//  Every error behind the checks of the record in hand, under the expert row it belongs to, and the everyday sentence for the
//  one that holds a send. Display only: the send gate reads none of it (`NearFailureTests.noGateReadsAFailure`).
//  conformance/sdkerrors.json holds the words; Android reads the same file.
//

import Foundation
import NearAITrust

/// The everyday words for `NearFailure.Sentence`. A sentence that already had words keeps them, from where they live.
enum NearFailureCopy {
    static func text(_ sentence: NearFailure.Sentence) -> String {
        switch sentence {
        case .gatewayUnread: GatewayNoEvidence.reasonLine
        case .listUnread: ListedEnclaveReason.listFailed
        case .keyRejected: KeyRejectedCopy.reason
        case .intelUnreachable: IntelCopy.unreachable
        case .intelBusy: intelBusy
        case .intelRevocation: DCAPDraftCopy.revocationListStale
        case .quoteHere: DCAPDraftCopy.notCheckedHere
        case .amdUnreachable: SNPReason.amdUnreachable
        case .amdBusy: SNPDraftCopy.amdBusy
        case .amdUnusable, .amdRevocation: SNPDraftCopy.listRefused
        case .amdHere: SNPDraftCopy.notCheckedHere
        case .amdNotJudged: SNPReason.tcbNotJudged
        case .amdRefused: SNPReason.failed
        case .nvidiaUnreachable: nvidiaUnreachable
        case .nvidiaBusy: nvidiaBusy
        case .nvidiaUnusable: nvidiaUnusable
        case .nvidiaClock: NVIDIADraftCopy.clock
        case .gpuRefused: VerifyFailure.draft(.gpuEvidence) ?? ""
        case .nvidiaAnswer: nvidiaAnswer
        case .notLoaded: NearAIVerifierDraftCopy.restart
        case .unfinished: unfinished
        case .gatewayQuote: gatewayQuote
        case .gatewayCertificate: GatewayTLSBinding.reasonLine
        case .gatewayBootLog: GatewayBootLog.reasonLine
        case .listedQuote: VerifyFailure.draft(.listedQuote) ?? ""
        case .listedFailed: ListedEnclaveReason.enclaveFailed
        case .listedBootLog: ListedEnclaveReason.bootLog
        case .readQuote: VerifyFailure.draft(.readQuote) ?? ""
        case .code: ReadEnclaveReason.code
        case .codeMismatch: VerifyFailure.draft(.codeMismatch) ?? ""
        case .keyNotBound: ReadEnclaveReason.keyNotBound
        case .nodeCertificate: "the model node's tls certificate doesn't match its attestation."
        case .nonce: VerifyFailure.draft(.nonce) ?? ""
        }
    }

    /// The ask's line for an NVIDIA that gave no answer (`verifyFailure`).
    static let nvidiaUnreachable = NRASVerification.unreachable

    // Approved: the maintainer 2026-12-26 ("Use this text").
    static let intelBusy = "teemoon couldn't check this hardware. Intel's server is busy."
    static let nvidiaBusy = "teemoon couldn't check this GPU. NVIDIA's server is busy."
    static let nvidiaUnusable = "teemoon couldn't check NVIDIA's GPU reply."
    static let nvidiaAnswer = "NVIDIA's GPU reply failed teemoon's check."
    static let unfinished = "teemoon couldn't finish this check."
    static let gatewayQuote = "near.ai's gateway failed its hardware check."
    /// Over the ids of Intel's notices, under a quote that passed.
    static let notices = "Intel's notices for this hardware"
    /// The key step's title whenever the key isn't proven bound: "key in …" is said only of one that is, and "key not found" only of one looked for.
    static let keyUnproven = "key not confirmed"
    static let sourceWaits = "the running code wasn't checked"

    /// What a step that depends on the section calls its check.
    static func check(_ home: NearHome) -> String {
        switch home {
        case .target: "the model's key"
        case .key: "the key check"
        case .intel: "Intel's hardware check"
        case .amd: "AMD's hardware check"
        case .gpu: "NVIDIA's GPU check"
        case .modelEnclave: "the model enclave's check"
        case .gatewayEnclave: "the gateway enclave's check"
        case .tls: "the model node's certificate check"
        }
    }

    /// What a step that depends on the section says once that check found evidence.
    private static func refused(_ home: NearHome) -> String {
        switch home {
        case .target: "near.ai's list failed its check"
        case .key: "the key failed its check"
        case .intel: "the hardware failed Intel's check"
        case .amd: "the hardware failed AMD's check"
        case .gpu: "the GPU failed NVIDIA's check"
        case .modelEnclave: "the model enclave failed its check"
        case .gatewayEnclave: "the gateway enclave failed its check"
        case .tls: "the model node's certificate failed its check"
        }
    }

    /// The link's words to a section, and what it scrolls to.
    static func link(_ home: NearHome) -> (title: String, target: String) {
        switch home {
        case .target: ("public key", "chain")
        case .key: ("key check", "chain")
        case .intel, .amd, .gpu: ("genuine hardware", "hardware")
        case .modelEnclave, .gatewayEnclave: ("known code", "known code")
        case .tls: (AttestationSummary.transportTitle, "tls")
        }
    }

    /// The word for a row whose own check found nothing against it and didn't end.
    static let notConfirmed = "not confirmed"

    static func waits(_ home: NearHome) -> String { "waiting for \(check(home))." }

    /// A row or step that only depends on another's check: the one line in place of its own text. `resolves`: that check is running, or asking
    /// again may still end it. `isRefused`: it has evidence; only then does the line say "failed", and of that check.
    static func depends(on home: NearHome, resolves: Bool, isRefused: Bool) -> String {
        if resolves { return waits(home) }
        return "\(notConfirmed), because \(isRefused ? refused(home) : unended(home))."
    }

    /// The key's own line where the key is proven and another check holds the send: never "not confirmed", which is said of the key. `isRefused`: that
    /// check has evidence. `offersSend`: the question over the hold still sends. `probe`: what the direct node's probe refused.
    /// DRAFT (2026-12-26).
    static func holds(_ home: NearHome, resolves: Bool, isRefused: Bool, offersSend: Bool, probe: NearFailure.Sentence? = nil) -> String {
        if resolves { return waits(home) }
        if !isRefused { return offersSend ? "\(unended(home))." : "\(unended(home)), so nothing is sent." }
        let who = switch probe {
        case .some(.readQuote) where home == .tls: "the model node failed its hardware check"
        case .some(let said) where home == .tls && said != .nodeCertificate && said != .keyNotBound: "the model node failed its check"
        default: refused(home)
        }
        return "\(who), so nothing is sent."
    }

    private static func unended(_ home: NearHome) -> String { "\(home == .target ? "the check of near.ai's list" : check(home)) didn't finish" }

    /// The check a held send names ended on a service that gave no answer.
    static func isOutage(_ failure: VerifyFailure) -> Bool {
        failure.kind == .nearUnreachable || failure.kind == .listNotLoaded || NearFailure.outages.contains { text($0) == failure.line }
    }
}

/// One expert row's errors each, in near.ai's list order.
struct TrustPageErrors: Equatable {
    var intel: [NearFailureEntry] = []
    var amd: [NearFailureEntry] = []
    var gpu: [NearFailureEntry] = []
    var probe: [NearFailureEntry] = []
    /// What no row shows: near.ai gave no report of its gateway's, or no list.
    var fetch: [NearFailureEntry] = []
    /// Intel's notices for the machines that passed.
    var notices: [IntelNotice] = []

    static let none = TrustPageErrors()
}

extension TrustPageErrors {
    struct Input {
        let record: AttestationRecord?
        let dcap: RecordDCAPVerification?
        let gpu: NRASVerification?
        let tls: TLSAttestation?
        let managerUnchecked: Bool
        let fetchFailed: Bool
        let base: URL?
        let model: String
        let log: NearFailureLog
    }

    init(_ input: Input) {
        let log = input.log
        if let base = input.base, input.fetchFailed || input.record != nil {
            var missing: [(NearReportPlace, NearFailure)] = []
            if input.record?.gatewayCheck == nil { missing += log.failures(.gateway(base)).map { (.gateway, $0) } }
            if input.record.map(\.modelCandidatesListFailed) ?? true { missing += log.failures(.list(base, model: input.model)).map { (.list, $0) } }
            fetch = NearFailureEntry.entries(missing, of: 0, passed: nil)
        }
        guard let record = input.record else { return }
        let enclaves = record.modelCandidates?.enclaves ?? [], machines = enclaves.count

        var intelFound: [(NearReportPlace, NearFailure)] = [], amdFound: [(NearReportPlace, NearFailure)] = []
        intelFound += Self.found(record.gatewayCheck?.failures ?? [], slot: input.dcap?.gateway, sentence: .gatewayQuote).map { (.gateway, $0) }
        for (i, enclave) in enclaves.enumerated() {
            let place = NearReportPlace.machine(i + 1), said = enclave.check?.failures ?? []
            if enclave.snpLeg == nil {
                let slot = input.dcap.flatMap { $0.listed.count == machines ? $0.listed[i] : nil }
                intelFound += Self.found(said, slot: slot, sentence: .listedQuote).map { (place, $0) }
            } else {
                amdFound += (said.isEmpty ? Self.listRule(enclave.snp) : said).map { (place, $0) }
            }
        }
        // The node's quote is often a listed machine's own: that one's check spoke for it, and nothing is noted twice.
        let node = record.gpuIntelQuote.flatMap { try? Data(hexString: $0) }
        intelFound += Self.found(node.map { log.failures(.evidence($0)) } ?? [], slot: input.dcap?.gpu, sentence: .readQuote).map { (.node, $0) }
        if input.managerUnchecked, let quote = Self.managersQuote(record) { intelFound += log.failures(.evidence(quote)).map { (.nodeManager, $0) } }
        if let leg = record.snpNodeLeg { amdFound += log.failures(.evidence(leg.attestation)).map { (.node, $0) } }

        let passed = enclaves.filter { $0.check?.verified != nil && ($0.snpLeg == nil || $0.snp?.isVerified == true) }.count
        intel = NearFailureEntry.entries(intelFound, of: machines, passed: passed)
        amd = NearFailureEntry.entries(amdFound, of: machines, passed: passed)
        let theirs: [String] = record.gatewayCheck?.notices ?? [], listed: [String] = enclaves.flatMap { $0.check?.notices ?? [] }
        let nodes: [String] = node.map { log.notices(.evidence($0)) } ?? []
        notices = IntelNotice.notices(theirs + listed + nodes)

        if let verdict = input.gpu, !verdict.isVerified { gpu = Self.gpu(record, verdict, log) }
        if case .failed(let why)? = input.tls {
            let said = record.gpuNodeHost.map { log.failures(.probe($0)) } ?? []
            probe = NearFailureEntry.entries((said.isEmpty ? [NearFailure(teemoons: why, sentence: .nodeCertificate)] : said).map { (.probe, $0) }, of: 0, passed: nil)
        } else if input.tls?.isUnverified == true {
            probe = NearFailureEntry.entries((record.gpuNodeHost.map { log.failures(.probe($0)) } ?? []).map { (.probe, $0) }, of: 0, passed: nil)
        }
    }

    /// The reasons teemoon's own reading of a quote gives (`QuoteChecks`, `DCAPService`): no error of the SDK's is behind them.
    private static let quoteRules: Set<String> = [QuoteChecks.debugTD, QuoteChecks.reportDataDisagrees, "quote hex undecodable", "listed enclave carries no quote"]

    private static func found(_ said: [NearFailure], slot: DCAPVerification?, sentence: NearFailure.Sentence) -> [NearFailure] {
        guard said.isEmpty, case .failed(let why)? = slot, quoteRules.contains(why) else { return said }
        return [NearFailure(teemoons: why, sentence: sentence, maker: .intel)]
    }

    /// The list's own rule on an AMD entry whose check passed: one key service, and only guests it names (`SNPRecordCheck.judge`).
    private static func listRule(_ verdict: SNPVerification?) -> [NearFailure] {
        guard case .evidence(let evidence)? = verdict else { return [] }
        let home: NearHome? = switch evidence {
        case .keyServiceDiffers, .keyServicePartlyNamed, .keyServiceNotComparable, .notAListedGuest: .key
        default: nil
        }
        return [NearFailure(teemoons: NearFailure.told(evidence), sentence: .amdRefused, maker: .amd, home: home)]
    }

    private static func managersQuote(_ record: AttestationRecord) -> Data? {
        guard let json = record.gpuNodeReportJSON, let report = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let quote = (report["compose_manager_attestation"] as? [String: Any])?["quote"] as? String else { return nil }
        return try? Data(hexString: quote)
    }

    private static func gpu(_ record: AttestationRecord, _ verdict: NRASVerification, _ log: NearFailureLog) -> [NearFailureEntry] {
        // teemoon compared the nonce itself, before NVIDIA was asked.
        let own: String? = switch verdict {
        case .failed(let why), .listedFailed(let why): NRASService.ownRules.contains(why) ? why : nil
        default: nil
        }
        func said(_ payload: String, nonce: String?) -> [NearFailure] {
            let theirs = log.failures(.gpu(payload))
            guard theirs.isEmpty, let own, let nonce, NearGPUEvidence.nonce(of: payload).map({ NearGPUEvidence.sameHex($0, nonce) }) != true else { return theirs }
            return [NearFailure(teemoons: own, sentence: .gpuRefused, maker: .nvidia)]
        }
        let enclaves = record.modelCandidates?.enclaves ?? []
        guard !enclaves.isEmpty else {
            return NearFailureEntry.entries((record.nvidiaPayload.map { said($0, nonce: record.modelNonce) } ?? []).map { (.node, $0) }, of: 0, passed: nil)
        }
        var found: [(NearReportPlace, NearFailure)] = [], unpassed = 0
        for (i, enclave) in enclaves.enumerated() {
            guard let payload = enclave.nvidiaPayload, !payload.isEmpty else { unpassed += 1; continue }
            let failures = said(payload, nonce: record.modelCandidates?.nonce)
            if !failures.isEmpty { unpassed += 1 }
            found += failures.map { (.machine(i + 1), $0) }
        }
        return NearFailureEntry.entries(found, of: enclaves.count, passed: enclaves.count - unpassed)
    }

    var all: [NearFailureEntry] { intel + amd + gpu + probe + fetch }

    /// The errors about the report the card of `home` stands on, whichever section has their words: the gateway's own, or the read enclave's.
    func about(_ home: NearHome, record: AttestationRecord?) -> [NearFailureEntry] {
        let enclaves = record?.modelCandidates?.enclaves ?? []
        return (intel + amd).filter { entry in
            switch entry.at {
            case .gateway: home == .gatewayEnclave
            case .node, .nodeManager: home == .modelEnclave
            case .machine: home == .modelEnclave && enclaves.enumerated().contains { i, enclave in entry.machines.contains(i + 1) && record?.isReadEntry(enclave) == true }
            case .list, .probe: false
            }
        }
    }

    /// The everyday sentence where the SDK's error says more than the kind of `failure` does; nil keeps the words it has. A sentence
    /// is taken only when every error that could be behind `failure` says the same.
    func said(_ failure: VerifyFailure) -> String? {
        func agreed(_ entries: [NearFailureEntry], _ isUnfinished: Bool, _ allowed: Set<NearFailure.Sentence>) -> String? {
            let sentences = Set(entries.map(\.failure).filter { $0.isUnfinished == isUnfinished }.map(\.sentence))
            guard sentences.count == 1, let one = sentences.first, allowed.contains(one) else { return nil }
            return NearFailureCopy.text(one)
        }
        switch failure.kind {
        case .readQuote where failure.line == ReadEnclaveReason.dcap:
            return agreed(intel, false, [.gatewayQuote, .gatewayCertificate, .gatewayBootLog, .code, .nonce])
        case .listedQuote: return agreed(intel + amd, false, [.listedFailed, .listedBootLog])
        // A listed AMD guest refused for its key or its boot log: its hardware report stood.
        case .amdHardware where failure.line == SNPReason.failed: return agreed(amd, false, [.listedFailed, .listedBootLog])
        // The probe refused the node's quote, code or nonce: its certificate is not what failed. A key its report doesn't hold is the
        // node's own, never the chat's.
        case .nodeCertificate: return agreed(probe, false, [.readQuote, .code, .codeMismatch, .nonce])
        case .gpuEvidence: return agreed(gpu, false, [.nvidiaAnswer])
        case .checkUnfinished:
            switch failure.line {
            case IntelCopy.unreachable: return agreed(intel, true, [.intelBusy])
            case DCAPDraftCopy.notCheckedHere: return agreed(intel, true, [.gatewayUnread, .unfinished])
            case NearFailureCopy.nvidiaUnreachable: return agreed(gpu, true, [.nvidiaBusy, .nvidiaUnusable])
            default: return nil
            }
        default: return nil
        }
    }

}

/// What one section of the expert view says in place of its general text: a sentence, the check's own line where that is another
/// one, and the errors.
struct SectionError: Equatable {
    var state: StepState
    var sentence: String
    var line: String? = nil
    var entries: [NearFailureEntry] = []
    /// Asking again may still end it.
    var mayResolve = false
}

/// Every error in the one section of the expert view whose check raised it, and what the rows and steps that only depend on it say.
struct ExpertErrors {
    struct Row: Equatable {
        var state: StepState?
        var detail: String
        var line: String? = nil
        var errors: [NearFailureEntry] = []
        /// The section whose check this row waits for, or that failed first.
        var jump: NearHome? = nil
    }

    struct Input {
        let errors: TrustPageErrors
        let record: AttestationRecord?
        let failure: VerifyFailure?
        /// What holds the send is evidence.
        let evidence: Bool
        /// Each row's own state and words, before its errors. A row that isn't drawn is absent.
        let rows: [NearHome: Row]
        /// The model enclave's own lines (its boot log, its action log, its recipe) already say what is wrong there.
        let scopeSays: Bool
        /// The hardware's verdicts, and what the model enclave's boot and action logs say, for the cards.
        var dcap: RecordDCAPVerification? = nil
        var scope: StepState? = nil
        /// Every check runs, or runs again, now.
        var isRunning = false
    }

    let input: Input
    private(set) var sections: [NearHome: SectionError] = [:]
    private(set) var rows: [NearHome: Row] = [:]
    /// The checks that failed or didn't finish, for the key's step, which depends on them.
    private(set) var raised: [NearHome: StepState] = [:]
    /// The checks that run now, or that asking again may still end: only for one of these does another row wait.
    private(set) var resolving: Set<NearHome> = []

    private static let hardware: [NearHome] = [.intel, .amd, .gpu]
    private static func isFine(_ state: StepState?) -> Bool { state == nil || state == .done || state == .pending || state == .live }

    /// "real, tamper-resistant chips" is said of chips that passed.
    var hardwarePassed: Bool { Self.hardware.allSatisfy { Self.isFine(rows[$0]?.state) } }

    init(_ input: Input) {
        self.input = input
        let errors = input.errors.all, failure = input.failure
        // With no record there is no enclave to speak of: what near.ai didn't answer is why there is no key.
        func drawn(_ home: NearHome) -> NearHome { input.record == nil && home == .gatewayEnclave ? .target : home }
        // The section of the check a held send names: the one whose error says the same, else by what the check is.
        let own: NearHome? = failure.map { f in
            let same = errors.first { $0.failure.isUnfinished != input.evidence && [f.plain, f.line].contains(NearFailureCopy.text($0.failure.sentence)) }
            return drawn(same?.home ?? Self.home(f, input))
        }
        for (home, entries) in Dictionary(grouping: errors, by: { drawn($0.home) }) {
            guard let deciding = NearFailureEntry.deciding(entries) else { continue }
            // The header's sentence where this is the check it names; elsewhere the machine may be that very one, and is never called "another".
            let sentence: NearFailure.Sentence = switch deciding.sentence {
            case .listedBootLog: .listedFailed
            case .keyNotBound where home == .tls: .nodeCertificate
            default: deciding.sentence
            }
            let words = NearFailureCopy.text(sentence)
            // The probe's row says its own: the header's kind there is the certificate, whatever the probe refused.
            let isHeaders = own == home && deciding.isUnfinished != input.evidence && failure?.kind != .nodeCertificate
            sections[home] = SectionError(state: deciding.isUnfinished ? .unchecked : .stuck, sentence: (isHeaders ? failure?.plain : nil) ?? words, entries: entries,
                                          mayResolve: deciding.isUnfinished && entries.contains { $0.failure.mayResolve })
        }
        if let failure, let own, sections[own] == nil, !Self.isSaid(own, failure, input) {
            let isRule = Self.isRule(failure)
            let entry = NearFailureEntry(NearFailure(teemoons: failure.line, sentence: .unfinished, isUnfinished: !input.evidence, home: own), place: "")
            sections[own] = SectionError(state: input.evidence ? .stuck : .unchecked, sentence: failure.plain,
                                         line: isRule || failure.line == failure.plain ? nil : failure.line, entries: isRule ? [entry] : [],
                                         mayResolve: !input.evidence && NearFailureCopy.isOutage(failure))
        }
        if let failure, let own, !input.evidence, NearFailureCopy.isOutage(failure) { resolving.insert(own) }
        for home in NearHome.allCases where input.isRunning || sections[home]?.mayResolve == true { resolving.insert(home) }
        for home in NearHome.allCases {
            guard var row = input.rows[home] ?? (sections[home] != nil && (Self.hardware + [.tls]).contains(home) ? Row(state: nil, detail: "") : nil) else { continue }
            if let error = sections[home] {
                row = Row(state: error.state, detail: error.sentence, line: error.line, errors: error.entries)
            } else if !Self.isFine(row.state), let first = first(behind: home) {
                // Nothing was decided about this maker's report, because another check of it failed or broke off first: that one has the error.
                // Never red: nothing was found against the report itself.
                row = Row(state: .unchecked, detail: NearFailureCopy.depends(on: first, resolves: resolving.contains(first), isRefused: sections[first]?.state == .stuck), jump: first)
            } else if !Self.isFine(row.state), home == own, let failure, row.detail != NRASVerification.teemoonFault {
                // No error behind it: the header's sentence, over the row's own words. teemoon's own fault reads its approved line alone.
                row = Row(state: row.state, detail: failure.plain, line: [failure.plain, failure.line].contains(row.detail) ? nil : row.detail)
            }
            rows[home] = row
            if row.jump == nil, let state = row.state, !Self.isFine(state) { raised[home] = state }
        }
        for (home, error) in sections where raised[home] == nil { raised[home] = error.state }
        if input.scopeSays, failure != nil, raised[.modelEnclave] == nil { raised[.modelEnclave] = input.evidence ? .stuck : .unchecked }
    }

    private func first(behind home: NearHome) -> NearHome? {
        guard home == .intel || home == .amd else { return nil }
        let maker: NearFailure.Maker = home == .amd ? .amd : .intel
        for other in [NearHome.key, .modelEnclave, .gatewayEnclave, .target] {
            if let error = sections[other], error.entries.contains(where: { $0.failure.maker == maker }) { return other }
        }
        return nil
    }

    /// Whether the section already says it without an error: a row has its own state and words, and so have the steps and lines below.
    private static func isSaid(_ home: NearHome, _ failure: VerifyFailure, _ input: Input) -> Bool {
        // "an enclave near.ai lists failed" names no check: the error behind it is in its own section.
        if failure.line == ListedEnclaveReason.enclaveFailed, input.errors.all.contains(where: { !$0.failure.isUnfinished }) { return true }
        switch home {
        case .intel, .amd, .gpu, .tls: return !isFine(input.rows[home]?.state)
        case .modelEnclave: return input.scopeSays
        case .key: return input.record.map { $0.e2eeKeyBoundToModelTEE == false || ($0.modelEd25519PubKey != nil && $0.modelLegVerified == nil) } ?? false
        case .target, .gatewayEnclave: return false
        }
    }

    /// What teemoon found by a rule of its own: marked so.
    private static func isRule(_ failure: VerifyFailure) -> Bool {
        switch failure.kind {
        case .notListed, .runningUnconfirmed, .noHost, .listedEnclave, .codeMismatch, .nonce, .keyNotBound, .gatewayCertificate, .amdHardware: true
        default: false
        }
    }

    /// The section of the check a held send names, where no error says it.
    private static func home(_ failure: VerifyFailure, _ input: Input) -> NearHome {
        /// The first row that isn't fine; the enclave's own lines where every row is.
        func row(_ homes: NearHome...) -> NearHome { homes.first { !isFine(input.rows[$0]?.state) } ?? .modelEnclave }
        let record = input.record, line = failure.line
        switch failure.kind {
        case .nearUnreachable, .nodeRefused, .nodeMisrouted: return record?.readReportUnreached == true && record?.modelEd25519PubKey != nil ? .key : .target
        case .noHost, .keyRejected, .listNotLoaded, .keyUnavailable, .notListed, .sendFailed: return .target
        case .listedQuote: return row(.intel, .amd)
        case .readQuote: return line == ReadEnclaveReason.quoteFailed ? .key : row(.intel, .tls)
        case .listedEnclave:
            switch line {
            case ListedEnclaveReason.otherKey, ListedEnclaveReason.otherKeyService: return .key
            case ListedEnclaveReason.noIntelQuote: return row(.intel)
            case ListedEnclaveReason.bootLog: return .modelEnclave
            default: return row(.gpu)
            }
        case .amdHardware:
            switch line {
            case ReadEnclaveReason.notListed: return .target
            case ListedEnclaveReason.otherKeyService, SNPReason.keyServicesDisagree: return .key
            default: return .amd
            }
        case .codeMismatch:
            let isGateways = line == GatewayBootLog.reasonLine || line == ReadEnclaveReason.code && record?.modelNodesBootedTheirCompose != false
            return isGateways ? .gatewayEnclave : .modelEnclave
        case .gpuEvidence: return .gpu
        case .gatewayCertificate: return .gatewayEnclave
        case .nodeCertificate: return .tls
        case .nonce, .keyNotBound: return .key
        case .runningUnconfirmed: return .modelEnclave
        case .checkUnfinished:
            switch line {
            case GatewayNoEvidence.reasonLine: return .gatewayEnclave
            case VerdictDeadline.tierReason: return .target
            default: return record == nil ? .target : row(.intel, .amd, .gpu, .tls)
            }
        }
    }

    // MARK: The chain

    /// The key's step where the key isn't proven bound: its own error, or the check it waits for or that failed. nil: the step's own
    /// words stand. `status`: the mark the step has by itself. `isHeld`: a held page's step is never grey. `proven`, `refused`, `unfinished`: the quotes that
    /// prove the key (`AttestationSummary`).
    func keyStep(_ status: TrustClaim.Status, hasKey: Bool, hasOwnWords: Bool, isVerifying: Bool, isHeld: Bool = false, proven: Bool = false, refused: Bool = false, unfinished: NearHome? = nil,
                 offersSend: Bool = false) -> KeyStep? {
        if let error = sections[.key] { return KeyStep(error: error, state: error.state, title: Self.notFound(error)) }
        if hasOwnWords { return nil }
        if !hasKey, !isVerifying { return KeyStep(dependsOn: .target) }
        if isHeld, refused, let home = [NearHome.intel, .amd].first(where: { refusedKeyQuote(at: $0) }) {
            // A quote that proves the key was refused: red, as in the everyday view.
            let entries = evidence(home), chain = !entries.isEmpty && entries.allSatisfy { $0.failure.code == "quote.verification_failed" }
            return KeyStep(dependsOn: home, title: KeyCustodyCopy.quoteFailedTitle(amd: home == .amd), detail: KeyCustodyCopy.quoteFailed(amd: home == .amd, chain: chain), isRed: true)
        }
        // Its hardware check is out, or couldn't end: nothing calls it bound, and nothing was found against it.
        if isHeld, let unfinished {
            let resolves = resolving.contains(unfinished) || raised[unfinished] != .unchecked
            return KeyStep(dependsOn: unfinished, detail: NearFailureCopy.depends(on: unfinished, resolves: resolves, isRefused: false))
        }
        guard status == .fail || status == .alert || isHeld && proven else { return nil }
        if proven {
            let holding = worst(.stuck) ?? (raised[.gatewayEnclave] == .stuck ? .gatewayEnclave : nil) ?? worst(.unchecked) ?? (raised[.gatewayEnclave] == .unchecked ? .gatewayEnclave : nil)
            let probe = holding == .tls ? sections[.tls].flatMap { NearFailureEntry.deciding($0.entries)?.sentence } : nil
            let detail = holding.map {
                NearFailureCopy.holds(named($0), resolves: resolving.contains($0), isRefused: raised[$0] == .stuck, offersSend: offersSend, probe: probe)
            }
            return KeyStep(dependsOn: holding, named: holding.map(named), detail: detail, keepsTitle: true)
        }
        return KeyStep(dependsOn: worst(status == .fail ? .stuck : .unchecked))
    }

    /// What the key's step shows in place of its own words. One that depends on another check is orange, never red.
    struct KeyStep: Equatable {
        var error: SectionError? = nil
        var dependsOn: NearHome? = nil
        var state: StepState = .unchecked
        /// The enclave the line names in place of the hardware row it links to.
        var named: NearHome? = nil
        var title: String? = nil
        var detail: String? = nil
        /// The step's own evidence, though its error is in another section.
        var isRed = false
        var keepsTitle = false
    }

    /// The title over a listed machine's quote or report that holds another key; nil for every other error of the key's.
    private static func notFound(_ error: SectionError) -> String? {
        let found = error.entries.first {
            guard !$0.failure.isUnfinished, $0.failure.code == "binding.report_data_mismatch", case .machine = $0.at else { return false }
            return true
        }
        return found.map { KeyCustodyCopy.keyNotFoundTitle(amd: $0.failure.maker == .amd) }
    }

    private func evidence(_ home: NearHome) -> [NearFailureEntry] { (sections[home]?.entries ?? []).filter { !$0.failure.isUnfinished } }

    /// Whether the row's evidence is a quote that proves the key, a listed machine's.
    private func refusedKeyQuote(at home: NearHome) -> Bool {
        let entries = evidence(home)
        return raised[home] == .stuck && (entries.isEmpty || entries.contains { if case .machine = $0.at { true } else { false } })
    }

    /// The enclave a hardware row's evidence is all about: the step names it, and the link still goes to the row.
    private func named(_ home: NearHome) -> NearHome {
        guard home == .intel || home == .amd else { return home }
        let about = evidence(home).map { entry -> NearHome in
            switch entry.at {
            case .gateway: .gatewayEnclave
            case .node, .nodeManager: .modelEnclave
            default: home
            }
        }
        return Set(about).count == 1 ? about[0] : home
    }

    private func worst(_ state: StepState) -> NearHome? {
        // near.ai's own machines before its gateway, which proves nothing of the key
        let order: [NearHome] = [.modelEnclave, .amd, .gpu, .intel, .target, .tls]
        return order.first { raised[$0] == state }
    }
}

extension AttestationSummary {
    /// The expert view's rows as they stand by themselves (`ExpertErrors`).
    var ownRows: [NearHome: ExpertErrors.Row] {
        var rows: [NearHome: ExpertErrors.Row] = [:]
        if let state = dcapState { rows[.intel] = .init(state: state, detail: dcapDetail) }
        if let state = amdState { rows[.amd] = .init(state: state, detail: amdDetail) }
        if showGPURow { rows[.gpu] = .init(state: nrasState ?? .pending, detail: gpuRowDetail) }
        if let row = tlsRow { rows[.tls] = .init(state: row.state, detail: row.detail) }
        return rows
    }
}

@MainActor
extension ConfidentialSession {
    /// The errors behind the record in hand. Read when the page is drawn: a check notes its error before its verdict lands.
    var trustPageErrors: TrustPageErrors {
        TrustPageErrors(.init(record: attestation, dcap: dcapVerification, gpu: gpuAttestation, tls: tlsAttestation,
                              managerUnchecked: trustScope.map { $0.binding != .bound && $0.binding != .notBound } ?? false,
                              fetchFailed: attestationFetchFailed, base: activeProvider?.openAIBaseURL, model: activeProvider?.model ?? "",
                              log: NearAI.services.failures))
    }

    /// Every error where the expert view shows it. `groupDrawn`: the model enclave has its group under "known code".
    func expertErrors(_ summary: AttestationSummary, groupDrawn: Bool) -> ExpertErrors {
        let scopeBreaks = trustScope.map { $0.hardBreak || $0.binding == .unchecked } ?? false
        let scope: StepState? = trustScope.flatMap { $0.hardBreak ? .stuck : $0.binding == .unchecked ? .unchecked : nil }
        return ExpertErrors(.init(errors: trustPageErrors, record: attestation, failure: shownFailure, evidence: summary.degradeIsHardFailure, rows: summary.ownRows,
                                  scopeSays: groupDrawn && (scopeBreaks || modelComposeIntegrityFailed || !knownMismatches.isEmpty),
                                  dcap: dcapVerification, scope: scope, isRunning: attestationState == .verifying || reverifyInFlight))
    }

    /// `verifyFailure` with the everyday sentence its error has. For the trust page only: the gate reads `verifyFailure` and its line.
    var shownFailure: VerifyFailure? {
        guard var failure = verifyFailure else { return nil }
        failure.said = trustPageErrors.said(failure)
        return failure
    }

    var reverifyStatusLine: String? {
        ReverifyStatus.line(checking: reverifyInFlight, attempt: lastReverify, current: shownFailure)
    }
}
