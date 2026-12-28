//
//  ExpertPage.swift
//  teemoon
//
//  What the trust page's two chains, its enclave cards and its hardware card say, decided apart from the views that draw them:
//  the views only read these values (`TrustPageErrorsTests.theViewsDecideNothing`). Display only: the send gate reads none of it.
//

import Foundation
import NearAITrust

struct ChainNode: Identifiable {
    typealias Status = TrustClaim.Status
    let id: String
    var status: Status
    var title: String
    /// Plain sentence; backtick-marked spans are literal attested tokens and
    /// render monospaced (see `proofText`).
    var detail: String
    /// In place of the general text when the step's own check failed or didn't finish: the check's own line, and each error.
    var line: String? = nil
    var errors: [NearFailureEntry] = []
    /// A copyable attested value shown at expert (e.g. "ed25519:9f8e…").
    var value: String? = nil
    /// The FULL value the copy button yields (display stays truncated).
    var copyValue: String? = nil
    /// Re-verify destinations shown at expert (source, sigstore, egress…).
    var links: [RunLink] = []
    /// An in-view jump (e.g. "provenance ↓") to another section; expert only
    /// unless `jumpAtEveryday` opts the node in.
    var jumpTitle: String? = nil
    /// Scroll target for the jump when it differs from the button label
    /// (`jumpTitle` doubles as both by default).
    var jumpTarget: String? = nil
    /// The jump goes up the page.
    var jumpUp = false
    /// Everyday hides links and jumps by contract — EXCEPT a jump that goes UP
    /// the ladder (the handler flips the rung to expert, then scrolls): that's
    /// proof-one-tap-away, not an external link. Only the audit node opts in.
    var jumpAtEveryday: Bool = false
    /// The rail below this node, into the next one, is grey (`TrustVerdict.greyRails`).
    var railGrey = false
    /// True for nodes downstream of a broken link — rendered dimmed.
    var dimmed: Bool = false
    /// Plain-language rewrites for the `everyday` rung — no jargon, no acronyms.
    /// Fall back to `title`/`detail` when nil. This is what makes the ladder
    /// lower the *reading level*, not just hide the values.
    var everydayTitle: String? = nil
    var everydayDetail: String? = nil
    /// A second short part inside this step: a small title and its text, under the same mark.
    var part: TrustPart? = nil
}

/// Both views' chains, as plain functions of the session's values.
enum ExpertChain {
    struct Input {
        let attestation: AttestationRecord?
        let isVerifying: Bool
        let summary: AttestationSummary
        /// The sections below the chain: their errors, and what each check raised.
        let errors: ExpertErrors
        let modelName: String
        var sealedVersion: String? = nil
        var artifact: ModelArtifact? = nil
        /// `TrustVerdict.chainHalted`.
        var halted = false
        /// `TrustVerdict.heldCause`.
        var heldCause: String? = nil
        /// Sending is blocked or paused.
        var isHeld = false
        /// The question over the hold still offers a send.
        var offersSend = false
    }

    static func node(_ claim: TrustClaim) -> ChainNode {
        ChainNode(id: claim.id, status: claim.status, title: claim.title, detail: claim.detail,
                  jumpTitle: claim.jumpTitle, jumpTarget: claim.jumpTarget, jumpAtEveryday: claim.jumpAtEveryday, part: claim.part)
    }

    /// `TrustVerdict.everydayLadder`, mapped onto `ChainNode`.
    static func everyday(_ verdict: TrustVerdict) -> [ChainNode] {
        var nodes = verdict.everydayLadder.map(node)
        dim(&nodes, halted: verdict.chainHalted)
        return nodes
    }

    /// Dim every node downstream of the first broken link: the chain visibly stops where the proof stops.
    private static func dim(_ nodes: inout [ChainNode], halted: Bool) {
        if let breakIdx = nodes.firstIndex(where: { $0.status == .fail }) {
            for i in nodes.indices where i > breakIdx { nodes[i].dimmed = true }
        }
        for i in nodes.indices where nodes[i].status == .notChecked { nodes[i].dimmed = true }
        for (i, grey) in TrustVerdict.greyRails(nodes.map(\.status), halted: halted).enumerated() { nodes[i].railGrey = grey }
    }

    /// The full technical spine. Only nodes that bind to a real check are included; once a node fails, everything below is dimmed.
    static func expert(_ input: Input) -> [ChainNode] {
        let att = input.attestation, summary = input.summary, errors = input.errors, modelName = input.modelName, verifying = input.isVerifying
        var nodes: [ChainNode] = []
        func text(_ s: String) -> String { AttestationSummary.served(s) }
        /// In place of a step's general text: its check's own error, or the check it depends on with the way there.
        func say(_ i: Int, title: String?, error: SectionError?, dependsOn home: NearHome?, _ state: StepState, named: NearHome? = nil) {
            // a step that only depends on another check is never red
            nodes[i].status = state == .stuck && home == nil ? .fail : .alert
            if let title { nodes[i].title = title }
            nodes[i].value = nil
            nodes[i].part = nil
            if let error { nodes[i].detail = text(error.sentence); nodes[i].line = error.line; nodes[i].errors = error.entries }
            guard let home else { if error == nil { nodes[i].detail = KeyCustodyCopy.listedSentence(summary.listedEnclaves) }; return }
            let link = NearFailureCopy.link(home)
            nodes[i].detail = NearFailureCopy.depends(on: named ?? home, resolves: errors.resolving.contains(home), isRefused: errors.raised[home] == .stuck)
            nodes[i].jumpTitle = link.title; nodes[i].jumpTarget = link.target; nodes[i].jumpUp = home == .target || home == .key
        }

        nodes.append(ChainNode(id: "msg", status: .origin,
            title: "your message", detail: "plaintext, on your device",
            everydayTitle: "your message",
            everydayDetail: "starts on \(DeviceNoun.boundary)."))

        // Encryption target — the model's Ed25519 public key.
        if let key = att?.modelEd25519PubKey {
            nodes.append(ChainNode(id: "target", status: summary.hardwareChecksPending ? .pending : .ok,
                title: "\(modelName)'s public key · Ed25519",
                detail: "\(DeviceNoun.subject) encrypts this chat to \(modelName)'s public key before sending."
                    + (E2EEVersionCopy.expertLine(version: input.sealedVersion).map { "\n" + $0 } ?? ""),
                value: "ed25519:\(key.hexString.prefix(12))…",
                copyValue: key.hexString,
                everydayTitle: "\(DeviceNoun.subject) locks this chat to \(modelName)",
                everydayDetail: "before anything leaves your device, it's sealed to \(modelName)'s enclave key."))
        } else {
            // No key is what a check nobody could make leaves: red only where something was found (2026-12-25).
            nodes.append(ChainNode(id: "target", status: verifying ? .pending : summary.degradeIsHardFailure ? .fail : .alert,
                title: "\(modelName)'s public key · Ed25519",
                detail: verifying ? "fetching the model's public key…"
                                  : "no Ed25519 key — the model's public key is unavailable, so this chat can't be sealed to it.",
                everydayTitle: verifying ? "locking this chat…" : "couldn't lock this chat",
                everydayDetail: verifying ? "getting \(modelName)'s key…"
                                          : "\(modelName)'s key wasn't available, so nothing was sealed to it."))
        }

        if let error = errors.sections[.target] { say(nodes.count - 1, title: nil, error: error, dependsOn: nil, error.state) }

        // Key binding — the load-bearing proof: that key sits in the model
        // quote's report_data.
        switch summary.e2eeKeyBound {
        case .some(true):
            let mark = TrustVerdict.sealedStatus(hardwareChecksPending: summary.hardwareChecksPending, listed: summary.listedEnclaves)
            // "A genuine chip" is said only once the quote stands: until its maker answers, the step says what is being checked.
            let stands = summary.keyProven || mark == .ok
            nodes.append(ChainNode(id: "bound",
                status: mark,
                title: summary.keyBoundTitle,
                detail: stands ? KeyCustodyCopy.keyInQuoteExpert(model: modelName, amd: summary.modelLegIsAMD) : summary.keyBoundPendingDetail,
                everydayTitle: KeyCustodyCopy.keyHeldEverydayTitle,
                everydayDetail: KeyCustodyCopy.keyHeldEveryday(listed: summary.listedEnclaves, isHeld: input.isHeld),
                part: stands ? KeyCustodyCopy.whoGetsTheKeyExpert(listed: summary.listedEnclaves, isHeld: input.isHeld) : nil))
            if let limit = summary.amdKeyServiceLimit {
                nodes.append(ChainNode(id: "keyservice", status: .info, title: "key service", detail: limit))
            }
        case .some(false) where summary.keyInUnverifiedQuote:
            nodes.append(ChainNode(id: "bound", status: .fail,
                title: summary.modelLegIsAMD ? "key matched, hardware report failed" : "key matched, quote failed",
                detail: "this key isn't proven to belong to an enclave. `report_data` matched, but the \(summary.modelLegIsAMD ? "hardware report" : "quote")'s signature or certificate chain failed.",
                everydayTitle: "couldn't lock this chat",
                everydayDetail: KeyCustodyCopy.lockRefused(device: DeviceNoun.subject, model: modelName)))
        case .some(false):
            nodes.append(ChainNode(id: "bound", status: .fail,
                title: KeyCustodyCopy.keyNotFoundTitle(amd: summary.modelLegIsAMD),
                detail: "this chat isn't end-to-end encrypted. the encryption key wasn't in \(modelName)'s `report_data`.",
                everydayTitle: "couldn't lock this chat",
                everydayDetail: KeyCustodyCopy.lockRefused(device: DeviceNoun.subject, model: modelName)))
        case .none where summary.amdKeyLine != nil:
            // AMD not asked, or not checked on this phone, is no evidence against the key.
            nodes.append(ChainNode(id: "bound", status: summary.amdState == .unchecked ? .alert : .fail,
                title: NearFailureCopy.keyUnproven,
                detail: summary.amdKeyLine ?? "",
                everydayTitle: "couldn't lock this chat",
                everydayDetail: SNPReason.step(summary.amdKeyLine ?? "")))
        case .none where summary.modelKeyHasNoQuote:
            nodes.append(ChainNode(id: "bound", status: .fail,
                title: NearFailureCopy.keyUnproven,
                detail: "\(modelName)'s key isn't tied to hardware. near.ai sent no Intel TDX quote.",
                everydayTitle: "couldn't lock this chat",
                everydayDetail: KeyCustodyCopy.lockRefused(device: DeviceNoun.subject, model: modelName)))
        case .none:
            nodes.append(ChainNode(id: "bound", status: .pending,
                title: summary.keyBoundTitle,
                detail: summary.keyBoundPendingDetail,
                everydayTitle: "checking the lock…",
                everydayDetail: "confirming \(modelName) holds the key…"))
        }

        // The key's step says its own error, or which check it waits for; "key bound in …" only of a key that is.
        let own = summary.e2eeKeyBound == false || summary.modelKeyHasNoQuote
        if let bound = nodes.lastIndex(where: { $0.id == "bound" }),
           let said = errors.keyStep(nodes[bound].status, hasKey: att?.modelEd25519PubKey != nil, hasOwnWords: own, isVerifying: verifying, isHeld: input.isHeld,
                                       proven: summary.keyProven, refused: summary.keyQuoteRefused, unfinished: summary.keyUnfinished, offersSend: input.offersSend) {
            say(bound, title: said.keepsTitle ? nil : said.title ?? NearFailureCopy.keyUnproven, error: said.error, dependsOn: said.dependsOn, said.state, named: said.named)
            if let detail = said.detail { nodes[bound].detail = detail }
            if said.isRed { nodes[bound].status = .fail }
            // A proven key, and no check to name: the header's reason.
            if said.keepsTitle, said.dependsOn == nil, let cause = input.heldCause { nodes[bound].detail = text(cause) }
        }

        // yaml, drift and source show the running-code comparison's own result, 1.1.1's marks (android PLAN.md §3); since
        // 1.1.2 (the maintainer 2026-11-24) it never reaches the gate, hero or chip: do not feed these statuses back there.
        if let art = input.artifact {
            let rev = art.revision.map { " @ \($0.prefix(7))" } ?? ""
            nodes.append(ChainNode(id: "yaml", status: .ok,
                title: "model-layer YAML pins the image",
                detail: "the inner compose pins the weights to an immutable revision — the quant tag (\(art.quant ?? "unspecified")) is read from the model path, never the served alias.",
                value: "\(art.modelPath)\(rev)",
                copyValue: art.revision.map { "\(art.modelPath)@\($0)" } ?? art.modelPath,
                everydayTitle: RunningCodeDraftCopy.recipeTitle(model: modelName),
                everydayDetail: RunningCodeDraftCopy.recipeDetail))
            if let note = art.driftNote {
                nodes.append(ChainNode(id: "drift", status: .info,
                    title: "the served name differs from the pinned build",
                    detail: note,
                    everydayTitle: "it's more compressed than the name says",
                    everydayDetail: "answers may be slightly lower quality than the full-size model — your privacy isn't affected."))
            }
        }

        switch summary.provenanceState {
        case .some(.done):
            let step = summary.tracedSourceStep
            nodes.append(ChainNode(id: "source", status: .ok,
                title: step.title,
                detail: step.detail,
                jumpTitle: "known code",
                everydayTitle: step.everydayTitle,
                everydayDetail: step.everydayDetail))
        case .some(.stuck):
            nodes.append(ChainNode(id: "source", status: .fail,
                title: "image provenance · unverified",
                detail: summary.provenanceDetail,
                everydayTitle: "couldn't confirm the code",
                everydayDetail: "teemoon couldn't confirm the running software matches the published code."))
        case .some(.unchecked):
            nodes.append(ChainNode(id: "source", status: .alert,
                title: summary.provenanceUncheckedLine, detail: "",
                everydayTitle: summary.provenanceUncheckedLine, everydayDetail: ""))
        case .some, .none:
            // Async check still in flight — PENDING, never a default green
            // (same temporal-honesty rule as the everyday identity node).
            nodes.append(ChainNode(id: "source", status: .pending,
                title: "checking the running code against public source",
                detail: "checking Sigstore / public attestations…",
                everydayTitle: "checking the code against its published source",
                everydayDetail: "checking the software against its published source…"))
        }

        // No machine to read the code of, and nothing in flight.
        if att == nil, !verifying, let source = nodes.lastIndex(where: { $0.id == "source" }) {
            say(source, title: NearFailureCopy.sourceWaits, error: nil, dependsOn: .target, errors.sections[.target]?.state ?? .unchecked)
        }

        // No standalone "who can decrypt" node: the key-binding node above states custody once, at its evidence.

        // The return trip — every reply comes back signed. Chain terminus,
        // carrying the enclave signing address you can recover any reply against.
        if let addr = att?.signingAddress {
            switch summary.signedStep {
            case .some(.stuck):
                nodes.append(ChainNode(id: "signed", status: .fail,
                    title: "a reply's signature didn't match",
                    detail: summary.responseSigDetail,
                    value: "\(addr.prefix(6))…\(addr.suffix(4))",
                    copyValue: addr))
            case let state:
                // Passed only once the open chat's replies were all verified, as in the everyday view.
                let verified = state == .done
                nodes.append(ChainNode(id: "signed", status: verifying ? .pending : verified ? .ok : .notChecked,
                    title: verifying ? "checking each reply's signature" : KeyCustodyCopy.signedReplies,
                    detail: verifying ? "recovering each reply to the enclave signing key…"
                                      : verified ? KeyCustodyCopy.replySignedExpert
                                      : state == nil ? KeyCustodyCopy.noSignedReplies : KeyCustodyCopy.waitingForSignedReply,
                    value: "\(addr.prefix(6))…\(addr.suffix(4))",
                    copyValue: addr))
            }
        } else if verifying {
            nodes.append(ChainNode(id: "signed", status: .pending,
                title: "checking each reply's signature",
                detail: "recovering each reply to the enclave signing key…"))
        }

        // With no key the steps after it prove nothing, and none of them is in flight.
        let halted = input.halted || (att?.modelEd25519PubKey == nil && !verifying)
        for (i, status) in TrustVerdict.settleChain(nodes.map(\.status), halted: halted).enumerated() {
            // a step that failed or couldn't finish keeps its own mark
            if nodes[i].status != .fail, nodes[i].status != .alert { nodes[i].status = status }
        }
        dim(&nodes, halted: input.halted)
        for i in nodes.indices where nodes[i].status == .fail || nodes[i].status == .alert { nodes[i].dimmed = false }
        return nodes
    }
}

/// The mark at the top of an enclave's card.
enum CardMark: Equatable {
    case passed
    /// Its own quote was refused: the red mark with the words for it.
    case quoteFailed
    /// Something else of its own report was refused: its error says what.
    case failed
    case unchecked
    /// Nothing decided yet, or no quote to speak of.
    case unmarked

    /// Nothing may call this enclave's code the published one.
    var isDoubted: Bool { self == .quoteFailed || self == .failed || self == .unchecked }

    /// The worst of everything that was said about the enclave's own report, wherever its words are shown: red for evidence, else orange, and
    /// green only when nothing was. `quote`: `EnclaveGroup.quoteVerified`; `slots`: the hardware's verdicts on it; `own`: the errors about the
    /// report (`TrustPageErrors.about`); `error`: what the card itself shows; `scope`: what its boot and action logs say.
    static func of(quote: Bool?, slots: [DCAPVerification], own: [NearFailureEntry], error: SectionError?, scope: StepState? = nil) -> CardMark {
        let refused = own.filter { !$0.failure.isUnfinished }
        if refused.contains(where: { $0.home == .intel || $0.home == .amd }) { return .quoteFailed }
        // The certificate, the key or the code was refused, and the quote stood: its error names it.
        if !refused.isEmpty || error?.state == .stuck || scope == .stuck { return .failed }
        if quote == false || slots.contains(where: \.isHardFailure) { return .quoteFailed }
        if !own.isEmpty || error != nil || scope == .unchecked || slots.contains(where: { !$0.isVerified }) { return .unchecked }
        return quote == true ? .passed : .unmarked
    }
}

/// What an enclave's card may still call proven. `quote`: nothing was said against the enclave's own quote, and its check ended; `actionLog`: nor of
/// the compose manager's quote, which signs the log inside that same enclave. What rests on a quote without it is told in the same words, grey and
/// with no tick.
struct CardProof: Equatable {
    var quote = true
    var actionLog = true
    /// teemoon's own replay of the boot log stands alone: the quote does, and no error in the card says a boot log doesn't match.
    var bootLog = true

    /// `quote`, `slots` and `own` as `CardMark.of` takes them. A quote whose verdict is still out is neither refused nor unchecked. `error`: what
    /// the card shows.
    static func of(quote: Bool?, slots: [DCAPVerification], own: [NearFailureEntry], error: SectionError? = nil) -> CardProof {
        let enclaves = own.filter { $0.at != .nodeManager }
        let stands = quote != false && enclaves.isEmpty && slots.allSatisfy { $0.isVerified && !$0.isHardFailure }
        let disputed = (error?.entries ?? []).contains { ["measurement.event_log_invalid", "measurement.rtmr3_mismatch"].contains($0.failure.code) }
        return CardProof(quote: stands, actionLog: stands && enclaves.count == own.count, bootLog: stands && !disputed)
    }
}

/// A row of the hardware card or the transport card, as `EvidenceRow` draws it.
struct ExpertLine: Equatable {
    let label: String
    let row: ExpertErrors.Row
    var notices: [IntelNotice] = []
}

extension ExpertErrors {
    static func enclave(primary: Bool) -> NearHome { primary ? .modelEnclave : .gatewayEnclave }

    /// The mark of an enclave's card, the model's (`primary`) or the gateway's. `quote`: `EnclaveGroup.quoteVerified`.
    func card(primary: Bool, quote: Bool?) -> CardMark {
        let home = Self.enclave(primary: primary)
        return CardMark.of(quote: quote, slots: slots(primary: primary), own: input.errors.about(home, record: input.record), error: sections[home], scope: primary ? input.scope : nil)
    }

    /// What that card, and the copied report's lines about its enclave, may still call proven.
    func proof(primary: Bool, quote: Bool? = nil) -> CardProof {
        let home = Self.enclave(primary: primary)
        // A report near.ai didn't give proves nothing either.
        let ungiven: [NearFailureEntry] = primary ? [] : sections[home]?.entries ?? []
        return CardProof.of(quote: quote, slots: slots(primary: primary), own: input.errors.about(home, record: input.record) + ungiven,
                            error: sections[home])
    }

    private func slots(primary: Bool) -> [DCAPVerification] {
        let all: [DCAPVerification?] = primary ? [input.dcap?.model, input.dcap?.gpu] : [input.dcap?.gateway]
        return all.compactMap { $0 }
    }

    /// The errors of an enclave the "known code" section has no group for.
    func withoutGroup(_ groups: [EnclaveGroup]) -> [SectionError] {
        [true, false].filter { primary in !groups.contains { $0.primary == primary } }.compactMap { sections[Self.enclave(primary: $0)] }
    }

    /// The caption that calls the model enclave's code the published build; nil where nothing may say so.
    func knownCodeCaption(_ mark: CardMark?, model: String, startScript: Bool, provenance: StepState?, auditState: EverydayAuditState?) -> String? {
        // An enclave whose check failed or didn't finish isn't called the published build.
        guard sections[.modelEnclave] == nil, mark?.isDoubted != true, TrustVerdict.knownCodeCaptionShows(provenance: provenance, auditState: auditState) else { return nil }
        return TrustVerdict.knownCodeCaption(model: model, startScript: startScript)
    }

    /// The hardware card's rows; empty where there is no record.
    func hardwareLines(_ record: AttestationRecord?, notices: [IntelNotice]) -> [ExpertLine] {
        guard let record else { return [] }
        return [rows[.intel].map { ExpertLine(label: "intel tdx quote", row: $0, notices: notices) },
                rows[.amd].map { ExpertLine(label: SNPReason.reportTitle, row: $0) },
                rows[.gpu].map { ExpertLine(label: (record.gpuModelName ?? "nvidia gpu").lowercased(), row: $0) }].compactMap { $0 }
    }

    /// "real, tamper-resistant chips" is said of chips that passed.
    func hardwareSubtitle(vouchers: String, provider: String) -> String {
        hardwarePassed ? "real, tamper-resistant chips — vouched for by \(vouchers) themselves, not by \(provider)." : ""
    }
}

@MainActor
extension ConfidentialSession {
    /// The expert view's chain over the record in hand.
    func expertChain(_ summary: AttestationSummary, verdict: TrustVerdict, errors: ExpertErrors) -> [ChainNode] {
        ExpertChain.expert(.init(attestation: attestation, isVerifying: attestationState == .verifying, summary: summary, errors: errors, modelName: trustModelName,
                                 sealedVersion: lastSealedE2EEVersion, artifact: modelArtifact, halted: verdict.chainHalted, heldCause: verdict.heldCause,
                                 isHeld: verdict.sendPolicy != .allow, offersSend: verdict.sendPolicy == .confirm && !heldAskOffersNoSend))
    }
}
