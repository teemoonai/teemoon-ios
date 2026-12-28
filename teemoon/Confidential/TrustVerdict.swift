//
//  TrustVerdict.swift
//  teemoon
//
//  The everyday security sentences — hero, title-block caption, send policy,
//  and the five-node chain — as a plain value. TrustLadderView, E2EETitleBlock,
//  and ChatViewModel read this. They do not author the claims.
//
//  Inputs are plain values (never ConfidentialSession) so the quotes a
//  reviewer will copy can be unit-tested.
//

import Foundation
import NearAITrust

/// Worst-verdict rollup for the model node (trust-audit-claim, the maintainer 2026-11-06). Any `leaks` wins. Green
/// only when every relevant page is covered, its class is known, and it is private or a qualified pass; a
/// compromisable page gives the caveat; a missing or unknown class (nil) is a gap, never dropped.
enum EverydayAuditState: Equatable { case leaks, reviewed, reviewedWithCaveat, incomplete }

func everydayAuditState(classes: [AuditIndex.VerdictClass?],
                        allTouchersCovered: Bool) -> EverydayAuditState {
    if classes.contains(.leaks) { return .leaks }
    guard allTouchersCovered, !classes.isEmpty,
          classes.allSatisfy({ $0 != nil && $0 != .inconclusive }) else { return .incomplete }
    return classes.contains(.compromisable) ? .reviewedWithCaveat : .reviewed
}

/// trust-provenance-unchecked (the maintainer 2026-11-06): GitHub didn't answer, so the running code wasn't checked.
enum ProvenanceUncheckedText {
    static let step = "couldn't check the running code right now \u{2014} github didn't answer. teemoon will try again."
    /// DRAFT (2026-12-24; the final wording is the maintainer's). Nothing GitHub or a retry changes, and nothing against near.ai.
    static let unreadFile = "couldn't check the running code \u{2014} one of its launch files is written in a form teemoon doesn't read."
}

/// trust-leaks-wording (the maintainer 2026-11-06): "only you … can read" is claimed only over a reviewed build.
enum AuditedSealText {
    static let notReviewed = "sealed to the model's hardware on the way in. not everything that handles it inside has been audited \u{2014} see below."
    /// A COMPROMISABLE review: it was reviewed, so never reuse `notReviewed` for it.
    static let compromisable = "sealed to the model's hardware on the way in. teemoon's AI-assisted fable miniaudit found code inside that could expose it \u{2014} see below."
    static let leaksLead = "sealed to the model's hardware on the way in. teemoon's AI-assisted fable miniaudit of this exact build found:"
    static let sealedOnTheWayIn = "sealed to the model's hardware on the way in."
}

/// The audit row and hero on a path that isn't resolved, in place of a path-scoped finding's sentence (2026-12-11,
/// option b). Final wording (the maintainer 2026-12-16): change it only here, with his go; kit exposurescope pins it.
enum AmbiguousPathCopy {
    static let finding = "couldn't trace which services handle this chat on this node; a finding elsewhere on it may apply"
}

/// The model enclave's everyday audit state, from the rows whose code can read the unlocked message, and
/// the exposure summary of the first leaking page; with a list, the worst across every listed key holder too (A5).
/// Never read by the send gate.
@MainActor
enum ModelNodeAudit {
    typealias Rollup = (state: EverydayAuditState, leaksExposure: String?)

    /// `host`: the record's GPU-node host, which every listed scope's walk starts from too.
    /// `unattributed`: the read enclave's log attributes no revision to some running service
    /// (`TrustScope.unattributedServices`), so its rows are not all covered.
    static func state(groups: [EnclaveGroup], hasAttestation: Bool,
                      trace: PathTrace, runningSources: [ActionLogReading.Source] = [],
                      composeManager: ActionLogReading.ComposeManagerSeat? = nil,
                      listed: ModelCandidates.Listed? = nil, listFailed: Bool = false, listedScopes: [TrustScope]? = nil,
                      host: String?, audit: AuditIndex = .shared,
                      unattributed: Bool = false) -> (state: EverydayAuditState?, leaksExposure: String?) {
        guard hasAttestation, let group = groups.first(where: { $0.primary }) else { return (nil, nil) }
        let relevant = group.images.filter { $0.plaintextRole != nil || $0.kind == .local || $0.kind == .guestOS }
        guard !relevant.isEmpty else { return (nil, nil) }
        var urls = relevant.compactMap(\.auditURL)
        if let u = group.configAuditURL { urls.append(u) }
        if let u = group.recipe?.auditURL { urls.append(u) }
        var all = [rollup(urls, covered: relevant.allSatisfy { $0.auditURL != nil } && !unattributed && group.seesAll, trace: trace,
                          runningSources: runningSources, wholeHost: false, composeManager: composeManager, audit: audit)]
        // A list that failed names no holder; a scope not in yet is not a review.
        if listFailed { all.append((.incomplete, nil)) }
        if let enclaves = listed?.enclaves, !enclaves.isEmpty {
            let scopes = listedScopes?.count == enclaves.count ? listedScopes : nil
            for (i, enclave) in enclaves.enumerated() {
                all.append(listedState(enclave, scope: scopes?[i], host: host, audit: audit))
            }
        }
        let worst = worst(all)
        return (worst.state, worst.leaksExposure)
    }

    /// One listed enclave, scoped by everything its host runs: its measured compose, its guest OS and every running
    /// revision must have a review. An off-path page still drops out (`onPath`). nil scope: (a)(b) not back yet, pending.
    static func listedState(_ enclave: ModelCandidates.Enclave, scope: TrustScope?, host: String?, audit: AuditIndex) -> Rollup {
        guard let scope else { return (.incomplete, nil) }
        let measured = enclave.result == .clean ? audit.measuredAuditURL(composeHash: enclave.composeHash) : nil
        let os = enclave.osImageHash.flatMap { audit.osAuditURL(osImageHash: $0) }
        let sources = scope.running.map(\.service.source)
        // A service no retained log entry attributes has no revision a page could review.
        let covered = measured != nil && os != nil && !scope.listedEvidenceAbsent && scope.unattributedServices.isEmpty
            && sources.allSatisfy { audit.manifestAuditURL(path: $0.file, fileSHA256: $0.fileSHA256) != nil }
        return rollup([measured, os].compactMap { $0 }, covered: covered, trace: scope.pathTrace(host: host), runningSources: sources,
                      wholeHost: true, composeManager: scope.composeManager, audit: audit)
    }

    /// The read enclave's computation, on one enclave's pages.
    static func rollup(_ base: [URL], covered: Bool, trace: PathTrace, runningSources: [ActionLogReading.Source],
                       wholeHost: Bool, composeManager: ActionLogReading.ComposeManagerSeat?, audit: AuditIndex) -> Rollup {
        let chatPath = trace.path
        let urls = onPath(base, trace: trace, runningSources: runningSources, wholeHost: wholeHost, audit: audit)
        // A week-old index is no index for the everyday claim; the expert stamp still shows its age.
        guard audit.isFreshForEveryday else { return (.incomplete, nil) }
        // Only `.pending` makes a path-scoped finding a gap; `.untraceable` counts it like `.ambiguous`, never green.
        let classes = urls.map { url -> AuditIndex.VerdictClass? in
            let c = audit.verdictClass(for: url)
            return trace == .pending && (c == .leaks || c == .compromisable) && pathScoped(audit.exposure(for: url)) ? nil : c
        }
        let managerUnreviewed = TrustScope.runningManagerUnreviewed(composeManager) {
            audit.imageAuditURL(image: "nearaidev/compose-manager", digest: "sha256:\($0)")
        }
        let state = everydayAuditState(classes: classes, allTouchersCovered: covered && !managerUnreviewed)
        return (state, state == .leaks ? leaksQuote(urls, chatPath: chatPath, audit: audit) : nil)
    }

    /// The first leaking page's sentence. Off a resolved path, never a page whose reach depends on the path (it counts,
    /// but may be about a sibling service): the first that doesn't, else `AmbiguousPathCopy` (kit exposurescope quoteRule).
    static func leaksQuote(_ urls: [URL], chatPath: ChatPath.Result?, audit: AuditIndex) -> String? {
        let leaking = urls.filter { audit.verdictClass(for: $0) == .leaks }
        if case .path? = chatPath { return leaking.first.flatMap(audit.exposureSummary(for:)) }
        guard let firm = leaking.first(where: { !pathScoped(audit.exposure(for: $0)) }) else { return AmbiguousPathCopy.finding }
        return audit.exposureSummary(for: firm)
    }

    /// A page an unresolved path never quotes (kit exposurescope quoteRule): a recipe page with services, or a
    /// recipe-scoped image page.
    static func pathScoped(_ e: AuditIndex.Exposure?) -> Bool {
        guard let e else { return false }
        return (e.scope_kind == "recipe" && e.services != nil) || (e.scope_kind == "image" && e.scoped_by == "recipe")
    }

    /// leaks > incomplete > reviewedWithCaveat > reviewed; the first leaking enclave's sentence.
    static func worst(_ all: [Rollup]) -> Rollup {
        let order: [EverydayAuditState] = [.leaks, .incomplete, .reviewedWithCaveat, .reviewed]
        let state = order.first { s in all.contains { $0.state == s } } ?? .incomplete
        return (state, state == .leaks ? all.lazy.compactMap { $0.state == .leaks ? $0.leaksExposure : nil }.first : nil)
    }
}

extension ModelNodeAudit {
    /// The pages that judge this chat. On a resolved path, any class of page scoped off the path drops (a recipe page
    /// naming no hop, an image page no hop runs); never drop off one. A page without exposure counts.
    /// `.untraceable` is walked as `.ambiguous`: every running revision's page counts. Only `.pending` adds none.
    /// `wholeHost` (a listed enclave, A5): every running revision's page counts too, before the off-path filter.
    static func onPath(_ urls: [URL], trace: PathTrace, runningSources: [ActionLogReading.Source],
                       wholeHost: Bool = false, audit: AuditIndex) -> [URL] {
        var out = urls
        if wholeHost {
            for source in runningSources {
                if let u = audit.manifestAuditURL(path: source.file, fileSHA256: source.fileSHA256) { out.append(u) }
            }
        }
        switch trace {
        case .traced(.path(let hops)):
            for source in Set(hops.map(\.source)) {
                if let u = audit.manifestAuditURL(path: source.file, fileSHA256: source.fileSHA256) { out.append(u) }
            }
            for image in hops.compactMap(\.image) {
                if let u = audit.imageAuditURL(image: image.image, digest: "sha256:\(image.digest)") { out.append(u) }
            }
            let path = Set(hops.map(\.service))
            out = out.filter { url in
                guard let e = audit.exposure(for: url) else { return true }
                if e.scope_kind == "recipe", let services = e.services { return !path.isDisjoint(with: services) }
                guard e.scope_kind == "image" else { return true }
                if e.scoped_by == "recipe", audit.verdictClass(for: url) == .leaks { return recipeCarries(url, hops: hops, audit: audit) }
                return pathRuns(url, hops: hops, audit: audit)
            }
        case .traced(.ambiguous), .untraceable:
            for source in Set(runningSources) {
                if let u = audit.manifestAuditURL(path: source.file, fileSHA256: source.fileSHA256) { out.append(u) }
            }
        case .pending:
            break
        }
        var seen = Set<URL>()
        return out.filter { seen.insert($0).inserted }
    }

    /// A recipe-scoped image page judges the path through a hop on that image whose creating revision (the hop's
    /// attributing up entry) has a gated LEAKS page naming the hop, or no gated page at all. A resolved path none of
    /// whose hops runs the image, and none of whose hops names a service that runs it, is off it (the maintainer
    /// 2026-12-09, kit exposurescope 0.2.0 cases 5 and 6); only reached for `.path`, so an ambiguous or unknown path
    /// still counts the page.
    static func recipeCarries(_ image: URL, hops: [ChatPath.Hop], audit: AuditIndex) -> Bool {
        let runners = hops.filter { runs($0, image, audit: audit) }
        guard !runners.isEmpty else { return pathRuns(image, hops: hops, audit: audit) }
        return runners.contains { hop in
            guard let page = audit.manifestAuditURL(path: hop.source.file, fileSHA256: hop.source.fileSHA256) else { return true }
            return audit.verdictClass(for: page) == .leaks && audit.exposure(for: page)?.services?.contains(hop.service) == true
        }
    }

    /// An image page is on a resolved path when a hop runs the image, or a service a hop names off its command line
    /// runs it or might (an unreadable named image keeps the page). Never widen this to "the node runs it".
    static func pathRuns(_ image: URL, hops: [ChatPath.Hop], audit: AuditIndex) -> Bool {
        hops.contains { runs($0, image, audit: audit) } || hops.flatMap(\.named).contains { ref in
            guard let ref else { return true }
            return audit.imageAuditURL(image: ref.image, digest: "sha256:\(ref.digest)") == image
        }
    }

    private static func runs(_ hop: ChatPath.Hop, _ image: URL, audit: AuditIndex) -> Bool {
        hop.image.flatMap { audit.imageAuditURL(image: $0.image, digest: "sha256:\($0.digest)") } == image
    }
}

/// 1B's neutral pointer. Approved: the maintainer 2026-12-26 ("Use this text").
enum EverydayPointerCopy {
    static let title = "code inside the enclave"
    static let detail = "see the code and teemoon's fable miniaudits in expert view. they don't change who holds the key."
}

/// One everyday chain claim. The view maps this onto `ChainNode`.
struct TrustClaim: Equatable {
    /// `notChecked`: grey, after a halt (trust-blocked-chain-and-gateway-row), and the signed step before a reply's was verified.
    enum Status: Equatable { case origin, ok, alert, info, fail, pending, notChecked }
    let id: String
    var status: Status
    let title: String
    let detail: String
    var jumpTitle: String? = nil
    var jumpTarget: String? = nil
    var jumpAtEveryday: Bool = false
    /// A second short part of the same step.
    var part: TrustPart? = nil
}

/// Send policy for an attested provider. Soft degrade asks; hard break refuses.
enum TrustSendPolicy: Equatable {
    case allow
    case confirm
    case block
}

/// Title-block / chip display mode. Richer than `AttestationState` so a red
/// integrity break never collapses into the same orange as a benign degrade.
enum TrustChipMode: Equatable, CaseIterable {
    case verified, verifying, softDegrade, hardBlock, mismatch
    case onDevice, selfHosted, none
}

/// The chat title's verdict from the title block's own inputs; ChatView and E2EETitleBlock must read the same one.
enum TitleTrust {
    static func chipMode(state: AttestationState, provider: Provider?, isHardFailure: Bool,
                         hardwareUnconfirmedButSealed: Bool, mismatchCount: Int) -> TrustChipMode {
        TrustVerdict.chipMode(.init(
            attestationState: state, requiresConfirmation: false, degradeIsHardFailure: isHardFailure,
            mismatchedResponseCount: mismatchCount, modelName: "", isLocal: provider?.isLocal == true,
            isSelfHosted: provider?.isSelfHosted == true, provenanceDetail: "", hasSigningAddress: false,
            quantDrift: false, deviceBoundary: "", deviceSubject: "",
            hardwareUnconfirmedButSealed: hardwareUnconfirmedButSealed))
    }
}

/// Everyday verdict: hero, chip, send policy, chain claims.
struct TrustVerdict: Equatable {
    var sendPolicy: TrustSendPolicy
    var heroTitle: String
    var heroSubtitle: String
    var chipMode: TrustChipMode
    var chipCaption: String
    var everydayClaims: [TrustClaim]
    var chainHalted = false
    /// 1.1.2 everyday rung (1B): the chain without the running-code comparison; a FAILED code check stays (fail loud).
    var everydayLadder: [TrustClaim] = []
    /// The one slot under the chain (1B): a LEAKS or COMPROMISABLE review, else the pointer. Never the incident (that's the card, 3A).
    var everydayFoot: TrustClaim? = nil

    struct Input: Equatable {
        var attestationState: AttestationState
        var requiresConfirmation: Bool = false
        var degradeIsHardFailure: Bool = false
        var mismatchedResponseCount: Int = 0
        var modelName: String = ""
        var quant: String? = nil
        var providerDisplayName: String = ""
        var isLocal: Bool = false
        var isSelfHosted: Bool = false
        var e2eeKeyBound: Bool? = nil
        /// The record holds a model key with no quote teemoon can read (`AttestationSummary.modelKeyHasNoQuote`).
        var modelKeyHasNoQuote = false
        /// `AttestationSummary.amdKeyLine`: the header's AMD line, repeated by the key step.
        var amdKeyLine: String? = nil
        /// DCAP or NVIDIA still checking: the seal step reads checking, not proven.
        var hardwareChecksPending = false
        var listedEnclaves: KeyCustodyCopy.Listed = .checking
        var provenanceState: StepState? = nil
        var provenanceDetail: String = ""
        /// `AttestationSummary.provenanceUncheckedLine`, for `.unchecked`.
        var provenanceUncheckedLine = ProvenanceUncheckedText.step
        var responseSigState: StepState? = nil
        var hasSigningAddress: Bool = false
        var quantDrift: Bool = false
        var auditState: EverydayAuditState? = nil
        var deviceBoundary: String = ""
        var deviceSubject: String = ""
        var e2eeDegradedReason: String? = nil
        /// `ConfidentialSession.verifyFailure`: the check a held send names. The header and the sealed step both say its `plain`.
        var failure: VerifyFailure? = nil
        /// `ConfidentialSession.heldAskOffersNoSend`: the ask over this hold has no button that sends, so there is no confirmation to give.
        var heldUntilChecked = false
        /// `ConfidentialSession.softButSealed`: a hardware check couldn't run, the send is still sealed.
        var hardwareUnconfirmedButSealed: Bool = false
        /// `ConfidentialSession.blockFraming`: how a hard block is worded. Words only, never the mode or the colour.
        var blockFraming: BlockFraming? = nil
        /// A LEAKS review's own exposure summary (`ModelNodeAudit`); nil when the index has none.
        var leaksExposure: String? = nil
        /// `ConfidentialSession.recordIsStaleAndUnrefreshable`: halts the chain like a block.
        var recordStale = false
        /// `AttestationSummary.allChecksPassed` and a passed run. Defaults false: an input that never said so is not ok.
        var everyCheckPassed = false
        /// `ConfidentialSession.lastSealedE2EEVersion`: the E2EE version the chat's last sealed send used.
        var sealedE2EEVersion: String? = nil
        /// `AttestationSummary.hasStartScript`: the everyday lines about the build and its review speak of the listed programs only.
        var startScript = false
        /// `AttestationSummary.keyProven`: only another check holds the send, and the sealed step keeps its own title.
        var keyProven = false
        /// `AttestationSummary.keyUnfinished`: under a hold the step says the key isn't confirmed.
        var keyUnfinished: NearHome? = nil
    }

    /// The header's cause while a send is held (`heldCause`): the expert key step says it too when only another check holds the send.
    var heldCause: String? = nil

    /// Every check passed: the only verdict under which any "verified" claim may show (formal/ NoVerifiedClaimUnlessOk).
    var isOk = false

    /// Under a held send or a stale record nothing reads green, and every step after the first failure is not checked.
    static func settleChain(_ statuses: [TrustClaim.Status], halted: Bool) -> [TrustClaim.Status] {
        if let failAt = statuses.firstIndex(of: .fail) {
            return statuses.enumerated().map { i, status in i > failAt ? .notChecked : status }
        }
        guard halted else { return statuses }
        return statuses.map { $0 == .ok || $0 == .pending ? .notChecked : $0 }
    }

    /// Per step: whether the rail below it, into the next step, is grey.
    static func greyRails(_ statuses: [TrustClaim.Status], halted: Bool) -> [Bool] {
        statuses.indices.map { i in
            guard i + 1 < statuses.count, statuses[i] != .fail else { return false }
            return halted || [.fail, .notChecked].contains(statuses[i + 1])
        }
    }

    /// The sealed step's mark, everyday row and expert "bound" node alike.
    /// Never green beside a listed-enclaves sentence that says otherwise; .alert is the ladder's soft couldn't-check.
    static func sealedStatus(hardwareChecksPending: Bool, listed: KeyCustodyCopy.Listed) -> TrustClaim.Status {
        switch listed {
        case .checked: hardwareChecksPending ? .pending : .ok
        case .checking: .pending
        case .listFailed, .unfinished: .alert
        case .failed: .fail
        }
    }

    /// Whether the chain stops proving anything: a held send, blocked or paused alike (2026-12-25), or a stale record.
    static func chainHalted(_ input: Input) -> Bool {
        sendPolicy(requiresConfirmation: input.requiresConfirmation, hardFailure: input.degradeIsHardFailure) != .allow
            || input.recordStale
    }

    static func sendPolicy(requiresConfirmation: Bool, hardFailure: Bool) -> TrustSendPolicy {
        guard requiresConfirmation else { return .allow }
        return hardFailure ? .block : .confirm
    }

    static func chipMode(_ input: Input) -> TrustChipMode {
        if input.degradeIsHardFailure { return .hardBlock }
        // A sealed session that is re-sweeping provenance reads .verifying;
        // a reply that failed its check must not vanish for the sweep.
        if input.mismatchedResponseCount > 0,
           input.attestationState == .ok || input.attestationState == .verifying { return .mismatch }
        switch input.attestationState {
        case .ok:        return .verified
        case .verifying: return .verifying
        case .degraded:  return .softDegrade
        case .none:
            if input.isLocal { return .onDevice }
            return input.isSelfHosted ? .selfHosted : .none
        }
    }

    /// The caption as drawn: "end-to-end" never breaks across the pill's two lines (U+2011, 2026-12-05).
    /// VoiceOver and UI tests read the plain caption; don't pass the drawn one to an accessibility label.
    static func drawn(_ caption: String) -> String {
        caption.replacingOccurrences(of: "end-to-end", with: "end\u{2011}to\u{2011}end")
    }

    static func chipCaption(mode: TrustChipMode, state: AttestationState,
                            hardwareUnconfirmedButSealed: Bool = false, blockFraming: BlockFraming? = nil) -> String {
        switch mode {
        case .hardBlock:  return E2EESendChoice.blockedCaption(blockFraming)
        case .mismatch:   return "a reply didn\u{2019}t check out"
        case .onDevice:   return "on this device"
        case .selfHosted: return "on your own machine"
        case .verified:   return state.caption
        case .verifying:  return state.caption
        case .softDegrade:
            if blockFraming == .couldntCheck { return E2EESendChoice.blockedCaption(blockFraming) }
            if hardwareUnconfirmedButSealed { return "encrypted \u{00B7} hardware not confirmed" }
            return state.caption
        case .none:       return state.caption
        }
    }

    static func make(_ input: Input) -> TrustVerdict {
        let policy = sendPolicy(
            requiresConfirmation: input.requiresConfirmation,
            hardFailure: input.degradeIsHardFailure
        )
        let mode = chipMode(input)
        let claims = settled(everydayClaims(input), halted: chainHalted(input))
        return TrustVerdict(
            sendPolicy: policy,
            heroTitle: heroTitle(input, paused: input.requiresConfirmation),
            heroSubtitle: heroSubtitle(input, paused: input.requiresConfirmation),
            chipMode: mode,
            chipCaption: chipCaption(mode: mode, state: input.attestationState,
                                     hardwareUnconfirmedButSealed: input.hardwareUnconfirmedButSealed,
                                     blockFraming: input.blockFraming),
            everydayClaims: claims,
            chainHalted: chainHalted(input),
            everydayLadder: claims.filter { $0.id == "identity" ? $0.status == .fail : $0.id != "audit" },
            everydayFoot: everydayFoot(input),
            heldCause: heldCause(input),
            isOk: isOk(input, mode: mode, policy: policy, claims: claims)
        )
    }

    /// Green chip, nothing asked or halted, every check passed and no chain step short of ok (info is a note, not a check).
    static func isOk(_ input: Input, mode: TrustChipMode, policy: TrustSendPolicy, claims: [TrustClaim]) -> Bool {
        mode == .verified && policy == .allow && !chainHalted(input) && input.everyCheckPassed
            // A chat with no reply yet has no signature to check: not short of ok, and the lock stays as it is.
            && claims.allSatisfy { [.origin, .ok, .info].contains($0.status) || ($0.id == "signed" && $0.status == .notChecked) }
    }

    /// 1B's slot: the review warning (alone in the slot, COMPROMISABLE warns too), else the pointer.
    private static func everydayFoot(_ input: Input) -> TrustClaim? {
        if input.attestationState == .none || input.isLocal || input.isSelfHosted { return nil }
        if reviewWarns(input.auditState), var claim = auditClaim(input.auditState, leaksExposure: input.leaksExposure, startScript: input.startScript) {
            claim.status = .alert
            return claim
        }
        return TrustClaim(id: "pointer", status: .info, title: EverydayPointerCopy.title, detail: EverydayPointerCopy.detail,
                          jumpTitle: "see the proof", jumpTarget: "expert", jumpAtEveryday: true)
    }

    /// The hero shield's tint: a warning review or unchecked code demotes green to orange, never red. A near.ai incident
    /// is not an input: it is informational. The view maps the result to a colour.
    static func heroSeverity(_ severity: AttestationSummary.HeaderSeverity, auditState: EverydayAuditState?,
                             provenanceUnchecked: Bool = false) -> AttestationSummary.HeaderSeverity {
        severity == .ok && (reviewWarns(auditState) || provenanceUnchecked) ? .advisory : severity
    }

    private static func settled(_ claims: [TrustClaim], halted: Bool) -> [TrustClaim] {
        var out = claims
        for (i, status) in settleChain(claims.map(\.status), halted: halted).enumerated() { out[i].status = status }
        return out
    }

    /// The one review result the everyday headline still reads (owner, 2026-11-24): never provenance, running files or "reviewed".
    static func reviewWarns(_ state: EverydayAuditState?) -> Bool { state == .leaks || state == .reviewedWithCaveat }

    /// The known-code caption names the enclave's code as the published build; never show it before that is shown.
    static func knownCodeCaptionShows(provenance: StepState?, auditState: EverydayAuditState?) -> Bool {
        provenance == .done && !reviewWarns(auditState)
    }

    /// Beside a start script teemoon doesn't check, only the listed images are claimed (DRAFT, 2026-12-23).
    static func knownCodeCaption(model: String, startScript: Bool) -> String {
        startScript ? "the listed images are \(model)'s pinned, published build."
            : RunningCodeDraftCopy.caption(model: model)
    }

    private static func heroTitle(_ input: Input, paused: Bool) -> String {
        if input.attestationState == .verifying { return "verifying…" }
        if paused { return input.degradeIsHardFailure || input.heldUntilChecked ? "sending blocked" : "sending paused" }   // "paused" only where the question offers a send
        if input.mismatchedResponseCount > 0 {
            return input.mismatchedResponseCount == 1
                ? "one reply didn't check out"
                : "\(input.mismatchedResponseCount) replies didn't check out"
        }
        let label = input.quant.map { "\(input.modelName) · \($0)" } ?? input.modelName
        // 1.1.2: the headline speaks for hardware and key only. A LEAKS or COMPROMISABLE review keeps its warning.
        if Self.reviewWarns(input.auditState) { return "encrypted to \(label)" }
        // The possessive goes on the model, never the quant ("GLM-5.1 · AWQ's enclave key").
        return "encrypted to \(input.modelName)'s enclave key" + (input.quant.map { " · \($0)" } ?? "")
    }

    private static func heroSubtitle(_ input: Input, paused: Bool) -> String {
        if input.attestationState == .verifying {
            return "confirming this conversation runs inside \(input.modelName)'s sealed hardware."
        }
        if paused {
            // What happens to a send first, then the cause the sealed step also shows (the maintainer 2026-12-26).
            let cause = heldCause(input) ?? "end-to-end encryption isn't established."
            // Promise a confirmation only where the gate offers one.
            let lead = !input.degradeIsHardFailure ? (input.heldUntilChecked ? unfinishedLead : pausedLead)
                : input.blockFraming == .couldntCheck ? unfinishedLead : blockedLead
            let tail = !input.degradeIsHardFailure ? ""
                : input.blockFraming == .unconfirmed ? "retry to check again."
                : input.blockFraming == .checking ? "try again in a moment." : ""
            return tail.isEmpty ? "\(lead) \(cause)" : "\(lead) \(cause) \(tail)"
        }
        if input.mismatchedResponseCount > 0 {
            let phrase = input.mismatchedResponseCount == 1 ? "one reply failed its" : "\(input.mismatchedResponseCount) replies failed their"
            return "\(phrase) signature check. your chat is still locked to \(input.modelName)."
        }
        if input.auditState == .leaks {
            // AmbiguousPathCopy is no reviewer's finding: never after `leaksLead`.
            if input.leaksExposure == AmbiguousPathCopy.finding {
                return "\(AuditedSealText.sealedOnTheWayIn) \(AmbiguousPathCopy.finding)."
            }
            return input.leaksExposure.map { "\(AuditedSealText.leaksLead) \($0)" } ?? AuditedSealText.notReviewed
        }
        if input.auditState == .reviewedWithCaveat { return AuditedSealText.compromisable }
        return "locked to \(input.modelName)'s key. near.ai's key service picks which secure enclaves get it."
    }

    /// The paused header's cause, and the sealed step's under it.
    private static func headerCause(_ input: Input) -> String? { input.failure?.plain ?? input.e2eeDegradedReason }

    /// What a held send waits for or was refused for, for the key's step of both views.
    static func heldCause(_ input: Input) -> String? {
        guard input.requiresConfirmation, let cause = headerCause(input) else { return nil }
        return ofTheSend.reduce(cause) { $0.replacingOccurrences(of: $1, with: "") }
    }

    /// The header's first sentence under a block, under a hold that waits for a check, and under one whose question offers a send.
    static let blockedLead = "sending is blocked."
    static let unfinishedLead = "nothing is sent yet."
    static let pausedLead = "nothing is sent without your confirmation."
    /// What a reason line says of the send by itself: the header says it first, once.
    private static let ofTheSend = [" \(blockedLead)", " nothing is sent until the check finishes.", " nothing is sent."]

    /// A held key that nothing proves, or not yet: red for evidence; orange for a check that is out, and then a send may still be offered.
    private static func unproven(_ input: Input) -> TrustClaim {
        if !input.heldUntilChecked, !input.degradeIsHardFailure {
            return TrustClaim(id: "sealed", status: .alert, title: KeyCustodyCopy.unconfirmedTitle(model: input.modelName),
                              detail: input.keyUnfinished.map(NearFailureCopy.waits) ?? KeyCustodyCopy.listedSentence(input.listedEnclaves))
        }
        return TrustClaim(id: "sealed", status: input.degradeIsHardFailure && input.keyUnfinished == nil ? .fail : .alert,
                          title: KeyCustodyCopy.lockFailed, detail: KeyCustodyCopy.lockRefused(device: input.deviceSubject, model: input.modelName))
    }

    private static func everydayClaims(_ input: Input) -> [TrustClaim] {
        let verifying = input.attestationState == .verifying
        var nodes: [TrustClaim] = []

        nodes.append(TrustClaim(id: "msg", status: .origin,
            title: "your message", detail: "starts on \(input.deviceBoundary)."))

        // A held send with a named check: the step says the header's sentence, never a second cause of its own.
        let held = heldCause(input)
        let sealed = sealedStatus(hardwareChecksPending: input.hardwareChecksPending, listed: input.listedEnclaves)
        switch input.e2eeKeyBound {
        // Under a hold, never grey: a held page says at its first step what holds it. Red only where a quote that proves the key is refused, or the key
        // is; a proven key that another check holds the send on is orange, whatever that check found.
        case .some(true) where held != nil && input.keyProven:
            nodes.append(TrustClaim(id: "sealed", status: .alert, title: KeyCustodyCopy.sealedTitle(model: input.modelName), detail: held ?? ""))
        case .some where held != nil, .none where held != nil && input.keyUnfinished != nil:
            nodes.append(unproven(input))
        case .some(true):
            nodes.append(TrustClaim(id: "sealed",
                status: sealed,
                title: KeyCustodyCopy.sealedTitle(model: input.modelName),
                detail: KeyCustodyCopy.sealedDetail(device: input.deviceSubject, model: input.modelName, e2eeVersion: input.sealedE2EEVersion),
                part: KeyCustodyCopy.whoGetsTheKey(listed: input.listedEnclaves, isHeld: input.requiresConfirmation)))
        case .some(false):
            nodes.append(TrustClaim(id: "sealed", status: .fail,
                title: KeyCustodyCopy.lockFailed,
                detail: KeyCustodyCopy.lockRefused(device: input.deviceSubject, model: input.modelName)))
        case .none where input.attestationState == .degraded:
            // Nothing in flight: never a spinner beside "could not verify". Red only for evidence (2026-12-25).
            nodes.append(TrustClaim(id: "sealed", status: input.degradeIsHardFailure ? .fail : .alert,
                title: KeyCustodyCopy.lockFailed,
                detail: held ?? input.amdKeyLine.map(SNPReason.step)
                    ?? (input.modelKeyHasNoQuote ? KeyCustodyCopy.keyUnproven(model: input.modelName)
                                                 : KeyCustodyCopy.keyUnavailable(model: input.modelName))))
        case .none:
            nodes.append(TrustClaim(id: "sealed", status: .pending,
                title: "locking this chat to \(input.modelName)",
                detail: KeyCustodyCopy.sealingPending(model: input.modelName)))
        }

        switch input.provenanceState {
        case .some(.stuck):
            nodes.append(TrustClaim(id: "identity", status: .fail,
                title: "couldn't confirm it's the published \(input.modelName)",
                detail: VerifyFailure.codeNotTraced))
        case .some(.unchecked):
            nodes.append(TrustClaim(id: "identity", status: .alert, title: input.provenanceUncheckedLine, detail: ""))
        case .some(.done):
            nodes.append(TrustClaim(id: "identity", status: .ok,
                title: RunningCodeDraftCopy.claimTitle(model: input.modelName),
                // DRAFT words beside a start script (2026-12-23), here and in `auditClaim`: the listed programs only.
                detail: input.startScript ? RunningCodeDraftCopy.claimWithScript : RunningCodeDraftCopy.claim))
        case .some, .none:
            nodes.append(TrustClaim(id: "identity", status: .pending,
                title: RunningCodeDraftCopy.checking(model: input.modelName),
                detail: "the model checks out — one code check is still finishing."))
        }

        if let audit = auditClaim(input.auditState, leaksExposure: input.leaksExposure, startScript: input.startScript) {
            nodes.append(audit)
        }

        if input.quantDrift {
            nodes.append(TrustClaim(id: "drift", status: .info,
                title: "it's more compressed than the name says",
                detail: "answers may be slightly lower quality than the full-size model — your privacy isn't affected."))
        }

        if input.hasSigningAddress || verifying {
            switch input.responseSigState {
            case .some(.stuck):
                nodes.append(TrustClaim(id: "signed", status: .fail,
                    title: "a reply didn't come back signed",
                    detail: KeyCustodyCopy.replySignatureFailed(model: input.modelName)))
            case .some(.done):
                nodes.append(TrustClaim(id: "signed", status: .ok,
                    title: KeyCustodyCopy.replySignedTitle(model: input.modelName),
                    detail: KeyCustodyCopy.replySigned(model: input.modelName)))
            case .some(.live), .some(.pending), .some(.unchecked), .none:
                // Never a pass before the open chat's replies were all verified (2026-12-27): grey, with no claim. A signature
                // that couldn't be fetched, or only the gateway's, is none.
                nodes.append(TrustClaim(id: "signed", status: verifying ? .pending : .notChecked,
                    title: verifying ? "checking each reply's signature" : KeyCustodyCopy.signedReplies,
                    detail: verifying ? "still confirming — not yet green."
                        : input.responseSigState == nil ? KeyCustodyCopy.noSignedReplies : KeyCustodyCopy.waitingForSignedReply))
            }
        }

        return nodes
    }

    /// Approved: the maintainer 2026-12-26.
    private static let auditIncomplete = "fable miniaudit incomplete"

    private static func auditClaim(_ state: EverydayAuditState?, leaksExposure: String?, startScript: Bool) -> TrustClaim? {
        guard let state else { return nil }
        switch state {
        case .leaks:
            // The reviewer's own sentence; with none recorded, the not-reviewed words (trust-leaks-wording).
            return TrustClaim(id: "audit", status: .alert,
                title: leaksExposure ?? auditIncomplete,
                detail: "The seal still protects your message on the way in; this is about what happens after it's unlocked.",
                jumpTitle: "see the proof", jumpTarget: "known code", jumpAtEveryday: true)
        case .reviewed:
            return TrustClaim(id: "audit", status: .ok,
                // As the ones with a catch, below (2026-12-26).
                title: startScript ? "fable miniaudit of the listed programs done" : "fable miniaudit done",
                detail: startScript ? "teemoon's AI-assisted fable miniaudit found none of the listed programs copying messages. this doesn't cover the start script."
                    : "teemoon's AI-assisted fable miniaudit found nothing copying messages here.",
                jumpTitle: "see the proof", jumpTarget: "known code", jumpAtEveryday: true)
        case .reviewedWithCaveat:
            return TrustClaim(id: "audit", status: .info,
                title: startScript ? "fable miniaudit of the listed programs done, with a catch"
                    : "fable miniaudit done, with a catch",
                detail: startScript ? "teemoon's AI-assisted fable miniaudit found none of the listed programs copying messages. near.ai operators could still change the setup. this doesn't cover the start script."
                    : "teemoon's AI-assisted fable miniaudit found nothing copying messages here. near.ai operators could still change the setup.",
                jumpTitle: "see the proof", jumpTarget: "known code", jumpAtEveryday: true)
        case .incomplete:
            return TrustClaim(id: "audit", status: .info,
                title: auditIncomplete,
                detail: "some code that can read your message has no fable miniaudit yet. that's a gap, not an all-clear.")
        }
    }
}

/// The screens' verdict builder. Kept out of ConfidentialSession+Verdict.swift: the send gate never names the audits
/// (SendGateRuleTests.theGateNeverReadsTheAuditsIndex).
@MainActor
extension ConfidentialSession {
    /// The everyday verdict every trust screen reads (the ladder and the re-check run); the views pass only what
    /// they own. Never build a second `TrustVerdict.Input` in a view.
    func trustVerdict(summary: AttestationSummary, audit: (state: EverydayAuditState?, leaksExposure: String?),
                      providerDisplayName: String, isLocal: Bool, isSelfHosted: Bool) -> TrustVerdict {
        TrustVerdict.make(trustVerdictInput(summary: summary, audit: audit, providerDisplayName: providerDisplayName,
                                            isLocal: isLocal, isSelfHosted: isSelfHosted))
    }

    func trustVerdictInput(summary: AttestationSummary, audit: (state: EverydayAuditState?, leaksExposure: String?),
                           providerDisplayName: String, isLocal: Bool, isSelfHosted: Bool) -> TrustVerdict.Input {
        .init(
            attestationState: attestationState,
            requiresConfirmation: requiresE2EEConfirmation || standingBlock,
            degradeIsHardFailure: degradeIsHardFailure || standingBlock,
            mismatchedResponseCount: effectiveMismatchCount,
            modelName: trustModelName,
            quant: modelArtifact?.quant,
            providerDisplayName: providerDisplayName,
            isLocal: isLocal,
            isSelfHosted: isSelfHosted,
            e2eeKeyBound: summary.e2eeKeyBound,
            modelKeyHasNoQuote: summary.modelKeyHasNoQuote,
            amdKeyLine: summary.amdKeyLine,
            hardwareChecksPending: summary.hardwareChecksPending,
            listedEnclaves: summary.listedEnclaves,
            provenanceState: summary.provenanceState,
            provenanceDetail: summary.provenanceDetail,
            provenanceUncheckedLine: summary.provenanceUncheckedLine,
            responseSigState: summary.signedStep,
            hasSigningAddress: attestation?.signingAddress != nil,
            quantDrift: modelArtifact?.quantDrift == true,
            auditState: audit.state,
            deviceBoundary: DeviceNoun.boundary,
            deviceSubject: DeviceNoun.subject,
            e2eeDegradedReason: e2eeDegradedReason,
            failure: shownFailure,
            heldUntilChecked: heldAskOffersNoSend,
            blockFraming: blockFraming,
            leaksExposure: audit.leaksExposure,
            recordStale: attestation.map(recordIsStaleAndUnrefreshable) ?? false,
            everyCheckPassed: summary.allChecksPassed && summary.runResult == .passed,
            sealedE2EEVersion: lastSealedE2EEVersion,
            startScript: summary.hasStartScript,
            keyProven: summary.keyProven, keyUnfinished: summary.keyUnfinished
        )
    }

    /// Short display name for the model: the pinned artifact's clean name ("GLM-5.1") over the served alias, which
    /// can misstate the model; a downloaded model's catalog name, never its repo id.
    var trustModelName: String {
        // The artifact names the model only while its record passes the session's read gate.
        if attestation != nil, let base = modelArtifact?.baseModelName, !base.isEmpty { return base }
        if let provider = activeProvider, let localID = provider.localModelID,
           let model = LocalModelCatalog.model(id: localID) {
            return model.displayName
        }
        let raw = activeProvider?.model ?? "the model"
        return raw.split(separator: "/").last.map(String.init) ?? raw
    }
}
