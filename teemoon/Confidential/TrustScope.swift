//
//  TrustScope.swift
//  teemoon
//
//  Trust scope (a)(b)(2)(c) for one record, from the GPU node's report as served. A plain value the session
//  keeps and the screens read; the checks themselves live in ActionLogBinding, ActionLogReading and
//  RunningPairCheck.
//

import Foundation
import NearAITrust

struct TrustScope: Equatable, Sendable {
    struct RunningRow: Equatable, Sendable {
        let service: ActionLogReading.RunningService
        let outcome: RunningPairCheck.Outcome
        /// The log can't say whether it's still up (`ActionLogReading.undecidableServices`).
        var undecidable = false
        /// The log that pins this row is bound to hardware: the row's words, and how strong a known mismatch's finding was
        /// (`KnownMismatches`). The gate's own block reads `binding`, never this.
        var logConfirmed = true
    }

    var binding: ActionLogBinding.Result
    var boot: BootLogReplay.Result
    var composeManager: ActionLogReading.ComposeManagerSeat?
    var running: [RunningRow] = []
    /// Which running services this chat's requests pass through, from the host the app connected to.
    var chatPath: ChatPath.Result? = nil
    /// The image every running service runs, from the same files; nil when any is unread (`IncidentWarning`).
    var runningImages: [ProvenanceService.ImageRef]? = nil
    /// Intel's answer on the compose manager's quote when this phone couldn't run it (`DCAPVerification.notCheckedHere`),
    /// nil otherwise. `binding` reads only `.unchecked`: the send gate must read this, or the ask offers "send anyway".
    var composeManagerNotCheckedHere: DCAPVerification? = nil
    /// Services the newest running revision of a file names that no retained log entry attributes
    /// (`ActionLogReading.unattributedServices`). Only the audit rollup reads it, and only as a gap: never the gate, a
    /// break, a reason line or a sheet row.
    var unattributedServices: [String] = []

    /// The sheet's "running now" list: what the log vouches for plus this chat's path; with no path, every row.
    /// Display only: hash checks and the hard break read `running`.
    var activeRunning: [RunningRow] {
        guard case .path(let hops) = chatPath else { return running }
        return running.filter { row in !row.undecidable || hops.contains { $0.service == row.service.service && $0.source == row.service.source } }
    }

    /// (c) from what the fetches returned: every running row with its outcome and liveness, and this chat's path.
    static func runningSection(actions: [[String: Any]], services: [ActionLogReading.RunningService],
                               names: [ActionLogReading.Source: [String]], texts: [ActionLogReading.Source: String],
                               outcomes: [(ActionLogReading.Source, RunningPairCheck.Outcome)],
                               model: String?, host: String?, bound: Bool = true) -> ([RunningRow], ChatPath.Result?) {
        let alive = services.filter { s in
            model != nil && texts[s.source].flatMap(ComposeText.file)?.service(s.service)?.modelName == model
        }
        let undecidable = ActionLogReading.undecidableServices(actions: actions, running: services,
                                                                servicesIn: { names[$0] }, alive: alive)
        let rows = services.map { s in
            RunningRow(service: s, outcome: outcomes.first { $0.0 == s.source }?.1 ?? .notFetched,
                       undecidable: undecidable[s.service] != nil, logConfirmed: bound)
        }
        return (rows, host.map { h in ChatPath.resolve(host: h, running: services) { texts[$0] } })
    }

    /// (c) walks only a bound log from a host (`running`): anything else can never be traced, so never read it as pending.
    func pathTrace(host: String?) -> PathTrace {
        if let chatPath { return .traced(chatPath) }
        return binding == .bound && host != nil ? .pending : .untraceable
    }

    /// A running file that doesn't match its pinned hash.
    var runningMismatch: Bool { running.contains { $0.outcome == .mismatch } }

    /// No compose-manager quote or no boot log: the audit rollup's coverage only. The gate reads `boot` itself.
    var listedEvidenceAbsent: Bool { binding == .notBound || boot == .absent }

    /// Evidence the hardware vouches for: (a) or (b) broken, no boot log, or a running mismatch against a bound log.
    var confirmedBreak: Bool {
        if case .mismatch = binding { return true }
        if case .mismatch = boot { return true }
        if boot == .absent { return true }
        return runningMismatch && binding == .bound
    }

    /// A running mismatch against a log no hardware confirms (not bound, or Intel couldn't check it). It blocks like
    /// any other break; only its words differ (docs/UNBOUND_RUNNING.md). Never drop it from `hardBreak`.
    var unconfirmedBreak: Bool { runningMismatch && binding != .bound }

    /// Fail closed, like a replayed quote: the send is blocked. No boot log is evidence too, read or listed (the SDK's
    /// rule). A running mismatch is evidence; every other running outcome is information only and must never reach the gate.
    var hardBreak: Bool { confirmedBreak || unconfirmedBreak }

    /// The compose manager's row when another one runs: the declared image stays shown but unlinked — its
    /// provenance, project and audit are about an image that isn't running (audit, 2026-11-06).
    /// A different running manager never wears the declared image's links or review; it wears its own review
    /// when the audits have one for its digest.
    static func managerRow(_ image: ImageEntry, seat: ActionLogReading.ComposeManagerSeat?,
                           pageFor: (String) -> URL?) -> ImageEntry {
        guard let seat, seat.differs, let running = seat.running else { return image }
        var declared = image
        // The pill shows the image the review is about; the declared one is named in the scope line only.
        declared.digest = "sha256:\(running.prefix(12))…"
        declared.digestFull = "sha256:\(running)"
        declared.links = []
        declared.projectPointer = nil
        if case .reviewed(let url) = seat.review(pageFor: pageFor) { declared.auditURL = url } else { declared.auditURL = nil }
        return declared
    }

    /// The action log names a running manager and the audits have no page for that build. Never the declared one's.
    static func runningManagerUnreviewed(_ seat: ActionLogReading.ComposeManagerSeat?,
                                         pageFor: (String) -> URL?) -> Bool {
        guard let seat, seat.running != nil else { return false }
        return seat.review(pageFor: pageFor) == .unreviewed
    }

    /// The compose manager's default in the measured compose: `${COMPOSE_MANAGER_IMAGE:-…@sha256:<64>}`.
    static func declaredComposeManager(in appCompose: String) -> String? {
        guard let r = appCompose.range(of: #"nearaidev/compose-manager@sha256:[0-9a-fA-F]{64}"#, options: .regularExpression)
        else { return nil }
        return ActionLogReading.digest(of: String(appCompose[r]))
    }

    static func hardware(_ v: DCAPVerification?) -> ActionLogBinding.Hardware {
        switch v {
        case .verified(let tcb, _, _): tcb.isAccepted ? .verified : .failed
        case .verifiedByAMD: .verified
        case .unchecked, .notCheckedHere, .held, nil: .unchecked
        case .failed: .failed
        }
    }

    /// Some compose-manager quote this phone couldn't check, read or listed: no send and no "send anyway"
    /// (`ConfidentialSession.hardwareUncheckedAsks`). Decided by the stored verdict's case, never by a line.
    static func notCheckedHere(read: TrustScope?, listed: [TrustScope]?) -> Bool {
        ([read].compactMap { $0 } + (listed ?? [])).contains { $0.composeManagerNotCheckedHere != nil }
    }

    /// The held send's line for `notCheckedHere`: modules that did not load (only a restart clears them) first, then the
    /// read enclave's, then a listed one's. nil when none.
    static func notCheckedHereLine(read: TrustScope?, listed: [TrustScope]?) -> String? {
        let all = ([read].compactMap { $0 } + (listed ?? [])).compactMap(\.composeManagerNotCheckedHere)
        if all.contains(where: { if case .notCheckedHere(_, true) = $0 { true } else { false } }) { return NearAIVerifierDraftCopy.restart }
        // Held for Intel's own reason, not this phone's: that line, whoever's compose manager it is.
        if let line = all.lazy.compactMap({ if case .held(_, let line) = $0 { line } else { nil } }).first { return line }
        if read?.composeManagerNotCheckedHere != nil { return DCAPDraftCopy.composeManagerNotCheckedHere }
        return all.isEmpty ? nil : DCAPDraftCopy.listedComposeManagerNotCheckedHere
    }

    /// Either side not checked is not a disagreement.
    static func tcb(_ a: DCAPVerification?, _ b: DCAPVerification?) -> ActionLogBinding.TCB {
        guard case .verified(let x, _, _) = a, case .verified(let y, _, _) = b else { return .unchecked }
        return x == y ? .agree : .differ
    }

    /// (a)(b)(2) and then (c), in one call. The session never awaits this: it runs `checkBound`, then `withRunning`.
    static func run(reportJSON: Data, nodeQuoteHex: String?, nonceHex: String?,
                    dcap: (String) async -> DCAPVerification?,
                    nodeDCAP: DCAPVerification?,
                    pairs: RunningPairCheck, host: String? = nil) async -> TrustScope? {
        guard let scope = await checkBound(reportJSON: reportJSON, nodeQuoteHex: nodeQuoteHex, nonceHex: nonceHex,
                                           dcap: dcap, nodeDCAP: nodeDCAP) else { return nil }
        return await withRunning(scope, reportJSON: reportJSON, pairs: pairs, host: host)
    }

    /// Whether a report carries an action log the comparison can read. One that doesn't was not seen: never count
    /// its enclave towards "every log seen" (`KnownMismatches.settle`).
    static func hasActionLog(reportJSON: Data) -> Bool {
        guard let report = try? JSONSerialization.jsonObject(with: reportJSON) as? [String: Any] else { return false }
        return (report["compose_manager_attestation"] as? [String: Any])?["actions"] is [[String: Any]]
    }

    /// (c) added to an answered scope: GitHub fetches only, so nothing that holds a send may wait on it.
    static func withRunning(_ scope: TrustScope, reportJSON: Data, pairs: RunningPairCheck, host: String? = nil) async -> TrustScope {
        guard let report = try? JSONSerialization.jsonObject(with: reportJSON) as? [String: Any],
              let actions = (report["compose_manager_attestation"] as? [String: Any])?["actions"] as? [[String: Any]] else { return scope }
        var scope = scope
        (scope.running, scope.chatPath, scope.runningImages, scope.unattributedServices) = await running(
            actions: actions, bound: scope.binding == .bound, model: report["model_name"] as? String, host: host, pairs: pairs)
        return scope
    }

    /// (a)(b)(2): every check that needs no network except DCAP, passed in. No GitHub.
    /// `sdk`: near.ai's SDK's check of this report, whose reading of the boot log counts when it verified it. The direct
    /// node's report it never sees.
    static func checkBound(reportJSON: Data, nodeQuoteHex: String?, nonceHex: String?, sdk: NearReportCheck? = nil,
                           dcap: (String) async -> DCAPVerification?,
                           nodeDCAP: DCAPVerification?) async -> TrustScope? {
        guard let report = try? JSONSerialization.jsonObject(with: reportJSON) as? [String: Any] else { return nil }
        let cma = report["compose_manager_attestation"] as? [String: Any]
        let actions = cma?["actions"] as? [[String: Any]]
        let cmQuoteHex = cma?["quote"] as? String
        let nodeQuote = nodeQuoteHex.flatMap { try? Data(hexString: $0) }
        let nonce = nonceHex.flatMap { try? Data(hexString: $0) } ?? Data()
        let info = report["info"] as? [String: Any]
        var tcb = info?["tcb_info"] as? [String: Any]
        if tcb == nil, let s = info?["tcb_info"] as? String, let d = s.data(using: .utf8) {
            tcb = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }

        // (a): DCAP on the compose manager's quote exactly as on the node's; their TCB verdicts must agree.
        var binding = ActionLogBinding.Result.notBound
        var cmDCAP: DCAPVerification?
        if let cmQuoteHex, let actions {
            cmDCAP = await dcap(cmQuoteHex)
            binding = ActionLogBinding.check(actions: actions, cmQuote: try? Data(hexString: cmQuoteHex), nodeQuote: nodeQuote,
                                             nonce: nonce, hardware: Self.hardware(cmDCAP),
                                             tcb: Self.tcb(cmDCAP, nodeDCAP))
        }

        // (b)
        let entries = BootLogReplay.entries(from: tcb?["event_log"])
        let osImage = (info?["os_image_hash"] as? String).flatMap { try? Data(hexString: $0) }
        let boot: BootLogReplay.Result = BootLogReplay.result(sdk, list: tcb?["event_log"], nodeRTMR3: nodeQuote.flatMap(TDReport.init(quote:))?.rtmr3 ?? Data(),
                                                               osImageHash: osImage) ?? {
            guard let nodeQuote, let node = TDReport(quote: nodeQuote) else { return .absent }
            return BootLogReplay.check(entries: entries, nodeRTMR3: node.rtmr3,
                                       appCompose: tcb?["app_compose"] as? String, osImageHash: osImage)
        }()

        var scope = TrustScope(binding: binding, boot: boot)
        if binding == .unchecked, cmDCAP?.neverSends == true { scope.composeManagerNotCheckedHere = cmDCAP }
        // (2) only once the log is bound.
        if binding == .bound, let actions, let declared = (tcb?["app_compose"] as? String).flatMap(declaredComposeManager(in:)) {
            scope.composeManager = ActionLogReading.composeManager(actions: actions, declared: declared)
        }
        return scope
    }

    /// (c): the compose files one action log names, every fetch out of one budget for that log.
    static func running(actions: [[String: Any]], bound: Bool, model: String?, host: String?, pairs: RunningPairCheck,
                        budget: RunningPairCheck.Budget = .init()) async
        -> ([RunningRow], ChatPath.Result?, [ProvenanceService.ImageRef]?, [String]) {
        let sources = Set(ActionLogReading.wholeFileSources(actions: actions) + ActionLogReading.upRevisionSources(actions: actions))
        let names = await pairs.serviceNames(for: Array(sources), budget: budget)
        let services = ActionLogReading.runningServices(actions: actions) { names[$0] }
        let outcomes = await pairs.check(pairs: ActionLogReading.pairsToCheck(services), budget: budget)
        let texts = bound ? await pairs.bodies(for: services.map(\.source), budget: budget) : [:]
        let (rows, path) = runningSection(actions: actions, services: services, names: names, texts: texts,
                                          outcomes: outcomes, model: model, host: bound ? host : nil, bound: bound)
        return (rows, path, runningImages(services, texts: texts), unattributed(actions: actions, names: names, rows: rows))
    }

    /// What `rows`' log leaves unattributed, over the rows as the scope shows them (bound or not).
    static func unattributed(actions: [[String: Any]], names: [ActionLogReading.Source: [String]], rows: [RunningRow]) -> [String] {
        ActionLogReading.unattributedServices(actions: actions, servicesIn: { names[$0] },
                                              vouched: rows.filter { !$0.undecidable }.map(\.service))
    }

    /// Every running service's image from its revision's file; nil when there are none or any is unread.
    static func runningImages(_ services: [ActionLogReading.RunningService],
                              texts: [ActionLogReading.Source: String]) -> [ProvenanceService.ImageRef]? {
        guard !services.isEmpty else { return nil }
        var images: [ProvenanceService.ImageRef] = []
        for s in services {
            guard let image = texts[s.source].flatMap(ComposeText.file)?.service(s.service)?.runs else { return nil }
            images.append(image)
        }
        return images
    }
}
