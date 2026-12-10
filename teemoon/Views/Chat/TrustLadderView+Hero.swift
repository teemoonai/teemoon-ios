//
//  TrustLadderView+Hero.swift
//  teemoon
//

import SwiftUI

extension TrustLadderView {
    // MARK: hero

    func hero(incidentEveryday: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: summary.headerIcon)
                .scaledFont(size: 40, weight: .semibold, relativeTo: .title)
                .foregroundStyle(heroColor(incidentEveryday: incidentEveryday))
            Text(heroTitle)
                .font(.title.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(heroSubtitle)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Flows, so "re-verify" moves under the meta line rather than breaking at its hyphen.
            FlowLayout(spacing: 8) {
                if !metaLine.isEmpty {
                    Text(metaLine).font(.caption).foregroundStyle(.secondary)
                }
                Button(action: rerun) {
                    Label("re-verify", systemImage: "arrow.clockwise").font(.caption.weight(.medium))
                        .fixedSize()
                }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// TrustVerdict.heroSeverity decides; a warning review, unchecked code or an everyday incident is orange, never red.
    func heroColor(incidentEveryday: Bool) -> Color {
        switch TrustVerdict.heroSeverity(summary.headerSeverity, auditState: modelNodeAuditState,
                                         provenanceUnchecked: summary.provenanceState == .unchecked,
                                         incidentEveryday: incidentEveryday) {
        case .ok:       return teeVerified
        case .advisory: return .orange
        case .failed:   return .red
        case .neutral:  return .secondary
        }
    }

    var heroTitle: String { verdict.heroTitle }
    var heroSubtitle: String { verdict.heroSubtitle }

    var metaLine: String { summary.metaLine(verdict: verdict) }

    func rerun() {
        timedOut = false
        session.refreshAttestation()
    }


    // MARK: chain

    /// Everyday (1B): the ladder, then the one slot under a hairline. Expert: 1.1.1's full spine (the maintainer, pm
    /// 2026-11-28: the expert view keeps 1.1.1's structure); do not regroup it into near.ai's SDK steps.
    func chainSection(_ proxy: ScrollViewProxy) -> some View {
        let everydayJump: (ChainNode) -> Void = { _ in
            // Up the ladder, not out: flip to expert first, then scroll once its sections exist.
            rung = .expert
            DispatchQueue.main.async { withAnimation { proxy.scrollTo("chain", anchor: .top) } }
        }
        let expertJump: (ChainNode) -> Void = { node in
            guard let target = node.jumpTarget ?? node.jumpTitle else { return }
            withAnimation { proxy.scrollTo(target, anchor: .top) }
        }
        return VStack(alignment: .leading, spacing: TrustUi112Layout.footGap) {
            Text("how your words reach \(modelName), sealed to its enclave key")
                .font(.subheadline).fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
            if rung == .everyday {
                ChainRailView(nodes: everydayChain, rung: rung, onJump: everydayJump)
                if let foot = verdict.everydayFoot {
                    Divider()
                    ChainRailView(nodes: [chainNode(foot)], rung: rung, onJump: everydayJump)
                        .accessibilityIdentifier("trust.foot.\(foot.id)")
                }
            } else {
                ChainRailView(nodes: expertChain, rung: rung, onJump: expertJump)
            }
        }
        .id("chain")
    }

    /// `TrustVerdict.everydayLadder`, mapped onto `ChainNode`.
    var everydayChain: [ChainNode] {
        var nodes = verdict.everydayLadder.map(chainNode)
        dimDownstream(&nodes)
        return nodes
    }

    func chainNode(_ claim: TrustClaim) -> ChainNode {
        ChainNode(id: claim.id, status: claim.status, title: claim.title, detail: claim.detail,
                  jumpTitle: claim.jumpTitle, jumpTarget: claim.jumpTarget, jumpAtEveryday: claim.jumpAtEveryday)
    }

    /// Worst-verdict rollup for the model node (the slot and the hero read it); nil = no basis to speak.
    var modelNodeAudit: (state: EverydayAuditState?, leaksExposure: String?) { TrustHero.modelNodeAudit(session, audit: audit) }
    var modelNodeAuditState: EverydayAuditState? { modelNodeAudit.state }

    /// Expert: the full technical spine, built from live session data. Only
    /// nodes that bind to a real check are included; once a node fails,
    /// everything below is dimmed (the chain visibly stops where proof stops).
    var expertChain: [ChainNode] {
        let att = session.attestation
        let verifying = session.attestationState == .verifying
        var nodes: [ChainNode] = []

        nodes.append(ChainNode(id: "msg", status: .origin,
            title: "your message", detail: "plaintext, on your device",
            everydayTitle: "your message",
            everydayDetail: "readable only here."))

        // Encryption target — the model's Ed25519 public key.
        if let key = att?.modelEd25519PubKey {
            nodes.append(ChainNode(id: "target", status: summary.hardwareChecksPending ? .pending : .ok,
                title: "encryption target · Ed25519 public key",
                detail: "your device seals this chat to \(modelName)'s public key before it ever leaves \(DeviceNoun.boundary)."
                    + (E2EEVersionCopy.expertLine(version: session.lastSealedE2EEVersion).map { "\n" + $0 } ?? ""),
                value: "ed25519:\(key.hexString.prefix(12))…",
                copyValue: key.hexString,
                everydayTitle: "\(DeviceNoun.subject) locks this chat to \(modelName)",
                everydayDetail: "before anything leaves your device, it's sealed to \(modelName)'s enclave key."))
        } else {
            nodes.append(ChainNode(id: "target", status: verifying ? .pending : .fail,
                title: "encryption target · Ed25519 public key",
                detail: verifying ? "fetching the model's public key…"
                                  : "no Ed25519 key — the model's public key is unavailable, so this chat can't be sealed to it.",
                everydayTitle: verifying ? "locking this chat…" : "couldn't lock this chat",
                everydayDetail: verifying ? "getting \(modelName)'s key…"
                                          : "\(modelName)'s key wasn't available, so nothing was sealed to it."))
        }

        // Key binding — the load-bearing proof: that key sits in the model
        // quote's report_data.
        switch summary.e2eeKeyBound {
        case .some(true):
            nodes.append(ChainNode(id: "bound",
                status: TrustVerdict.sealedStatus(hardwareChecksPending: summary.hardwareChecksPending, listed: summary.listedEnclaves),
                title: "key bound in the model's TDX quote",
                detail: KeyCustodyCopy.keyInQuoteExpert(model: modelName, listed: summary.listedEnclaves),
                everydayTitle: KeyCustodyCopy.keyHeldEverydayTitle,
                everydayDetail: KeyCustodyCopy.keyHeldEveryday(listed: summary.listedEnclaves)))
        case .some(false) where summary.keyInUnverifiedQuote:
            nodes.append(ChainNode(id: "bound", status: .fail,
                title: "key in report_data, but the quote didn't verify",
                detail: "the public key matches report_data, but the quote's signature or certificate chain failed, so nothing proves this key lives inside the enclave.",
                everydayTitle: "couldn't lock this chat",
                everydayDetail: "\(DeviceNoun.subject) couldn't confirm \(modelName) holds the key — so nothing has been sent."))
        case .some(false):
            nodes.append(ChainNode(id: "bound", status: .fail,
                title: "key binding · could not be established",
                detail: "the encryption key was NOT found in \(modelName)'s `report_data` — end-to-end encryption isn't established.",
                everydayTitle: "couldn't lock this chat",
                everydayDetail: "\(DeviceNoun.subject) couldn't confirm \(modelName) holds the key — so nothing has been sent."))
        case .none:
            nodes.append(ChainNode(id: "bound", status: .pending,
                title: "key bound in the model's TDX quote",
                detail: "checking the model quote…",
                everydayTitle: "checking the lock…",
                everydayDetail: "confirming \(modelName) holds the key…"))
        }

        // yaml, drift and source show the running-code comparison's own result, 1.1.1's marks (android PLAN.md §3); since
        // 1.1.2 (the maintainer 2026-11-24) it never reaches the gate, hero or chip: do not feed these statuses back there.
        if let art = session.modelArtifact {
            let rev = art.revision.map { " @ \($0.prefix(7))" } ?? ""
            nodes.append(ChainNode(id: "yaml", status: .ok,
                title: "model-layer YAML pins the image",
                detail: "the inner compose pins the weights to an immutable revision — the quant tag (\(art.quant ?? "unspecified")) is read from the model path, never the served alias.",
                value: "\(art.modelPath)\(rev)",
                copyValue: art.revision.map { "\(art.modelPath)@\($0)" } ?? art.modelPath,
                everydayTitle: "it's the pinned, published \(modelName) build",
                everydayDetail: "the version is pinned to an immutable release and checked — a swap would show up as a provenance mismatch."))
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
            nodes.append(ChainNode(id: "source", status: .ok,
                title: "the running code traces to public source",
                detail: summary.provenanceEvidence ?? "every near.ai image running the model verified against its published build.",
                jumpTitle: "known code",
                everydayTitle: "the code is public and checked",
                everydayDetail: "every piece of software running the model is open source, and teemoon checked it matches."))
        case .some(.stuck):
            nodes.append(ChainNode(id: "source", status: .fail,
                title: "image provenance · unverified",
                detail: summary.provenanceDetail,
                everydayTitle: "couldn't confirm the code",
                everydayDetail: "teemoon couldn't confirm the running software matches the published code."))
        case .some(.unchecked):
            nodes.append(ChainNode(id: "source", status: .alert,
                title: ProvenanceUncheckedText.step, detail: "",
                everydayTitle: ProvenanceUncheckedText.step, everydayDetail: ""))
        case .some, .none:
            // Async check still in flight — PENDING, never a default green
            // (same temporal-honesty rule as the everyday identity node).
            nodes.append(ChainNode(id: "source", status: .pending,
                title: "checking the running code against public source",
                detail: "checking Sigstore / public attestations…",
                everydayTitle: "checking the code against its published source",
                everydayDetail: "checking the software against its published source…"))
        }

        // No standalone "who can decrypt" node: the key-binding node above states custody once, at its evidence.

        // The return trip — every reply comes back signed. Chain terminus,
        // carrying the enclave signing address you can recover any reply against.
        if let addr = att?.signingAddress {
            switch summary.responseSigState {
            case .some(.stuck):
                nodes.append(ChainNode(id: "signed", status: .fail,
                    title: "a reply's signature didn't match",
                    detail: summary.responseSigDetail,
                    value: "\(addr.prefix(6))…\(addr.suffix(4))",
                    copyValue: addr))
            default:
                nodes.append(ChainNode(id: "signed", status: verifying ? .pending : .ok,
                    title: verifying ? "checking each reply's signature" : "every reply comes back signed",
                    detail: verifying ? "recovering each reply to the enclave signing key…"
                                      : KeyCustodyCopy.replySignedExpert,
                    value: "\(addr.prefix(6))…\(addr.suffix(4))",
                    copyValue: addr))
            }
        } else if verifying {
            nodes.append(ChainNode(id: "signed", status: .pending,
                title: "checking each reply's signature",
                detail: "recovering each reply to the enclave signing key…"))
        }

        for (i, status) in TrustVerdict.settleChain(nodes.map(\.status), halted: verdict.chainHalted).enumerated() {
            nodes[i].status = status
        }
        dimDownstream(&nodes)
        return nodes
    }

    /// Dim every node downstream of the first broken link — the chain visibly
    /// stops where the proof stops.
    func dimDownstream(_ nodes: inout [ChainNode]) {
        if let breakIdx = nodes.firstIndex(where: { $0.status == .fail }) {
            for i in nodes.indices where i > breakIdx { nodes[i].dimmed = true }
        }
        for i in nodes.indices where nodes[i].status == .notChecked { nodes[i].dimmed = true }
        for (i, grey) in TrustVerdict.greyRails(nodes.map(\.status), halted: verdict.chainHalted).enumerated() { nodes[i].railGrey = grey }
    }


}
