//
//  TrustLadderView+Sections.swift
//  teemoon
//

import NearAITrust
import SwiftUI

extension TrustLadderView {
    // MARK: known code

    /// Freshness of the audit index. Stale after a day; nil when there is no index.
    /// See AuditIndexStampTests.
    var auditIndexStamp: (text: String, stale: Bool)? {
        AuditIndexStamp.make(
            hasIndex: AuditIndex.shared.index != nil,
            updated: AuditIndex.shared.index?.updated,
            loadedAt: AuditIndex.shared.loadedAt,
            now: Date()
        )
    }

    var grouping: EnclaveGrouping { TrustHero.grouping(session, audit: audit) }


    /// The running images, grouped by the enclave whose quote measures them.
    /// "Is all the running code the published code" is a *per-quote* claim —
    /// each enclave's mr_config commits only to its own compose — so the two
    /// enclaves are shown as separate groups, each with its own binding.
    @ViewBuilder var knownCodeSection: some View {
        // Everyday omits the per-image code list entirely — the "the code is
        // public and checked" chain node already carries that reassurance in
        // plain language, so the full list would just be duplicate machinery.
        if rung != .everyday {
            let groups = enclaveGroups, errors = expertErrors
            let model = groups.first(where: \.primary).map { errors.card(primary: true, quote: $0.quoteVerified) }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("known code").font(.subheadline).fontWeight(.semibold)
                    if let caption = errors.knownCodeCaption(model, model: modelName, startScript: session.attestation?.modelStartScript == true,
                                                             provenance: summary.provenanceState, auditState: modelNodeAuditState) {
                        Text(caption)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(Array(errors.withoutGroup(groups).enumerated()), id: \.offset) { _, error in SectionErrorView(error: error) }
                ForEach(groups) { group in
                    EnclaveGroupView(group: group, rung: rung, scope: group.primary ? session.trustScope : nil,
                                     error: errors.sections[ExpertErrors.enclave(primary: group.primary)],
                                     mark: errors.card(primary: group.primary, quote: group.quoteVerified),
                                     proof: errors.proof(primary: group.primary, quote: group.quoteVerified))
                }
                if groups.isEmpty {
                    Text(session.attestationState == .verifying
                         ? "resolving image provenance…"
                         : "no verified image set available.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                // Freshness of the audit index behind every verdict above. The
                // 1h TTL + persisted snapshot otherwise let a user render
                // verdicts from an arbitrarily old cache with no indication.
                if let stamp = auditIndexStamp {
                    Text(stamp.text)
                        .font(.caption2)
                        .foregroundStyle(stamp.stale ? AnyShapeStyle(Color.orange)
                                                     : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .id("known code")
        }
    }

    /// One section of the proof under the picker; each gates itself by rung.
    @ViewBuilder func section(_ s: TrustLadderSection, _ proxy: ScrollViewProxy, _ incidents: [IncidentNotice.Notice]) -> some View {
        switch s {
        case .chain:
            chainSection(proxy)
        case .knownCode: knownCodeSection
        case .hardware: hardwareSection { target in withAnimation(Motion.scroll(reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: .top) } }
        case .transport: transportSection
        case .incidents: incidentsSection(incidents)
        case .limits: disclosedLimitsSection
        case .trust: residualTrustSection
        case .reverify: reverifySection
        }
    }

    var incidents: [IncidentNotice.Notice] { session.incidentNotices(audit: audit) }

    /// Q1: dismiss and open the chats list filtered, while any published incident can mark a chat.
    var showExposed: (() -> Void)? {
        guard let exposureWatch, exposureWatch.state.reachableFromExpert else { return nil }
        return {
            exposureWatch.openFilteredRequested = true
            if let onClose { onClose() } else { dismiss() }
        }
    }

    /// The near.ai incidents on this chat (the maintainer, "Yes to all three", 2026-11-25), in 1.1.1's card and row
    /// style. Orange while it warns everyday, then information (Q1). Do not turn it into a check or a verdict.
    @ViewBuilder func incidentsSection(_ incidents: [IncidentNotice.Notice]) -> some View {
        if rung == .expert, !incidents.isEmpty {
            EvidenceCard(title: IncidentNoticeCopy.expertSection) {
                ForEach(incidents, id: \.page) { incidentRow($0) }
            }
            .accessibilityIdentifier("expert.incidents")
            .id("incidents")
        }
    }

    func incidentRow(_ n: IncidentNotice.Notice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: n.everyday ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.body).foregroundStyle(n.everyday ? AnyShapeStyle(Color.warningMark) : AnyShapeStyle(.secondary))
                .glyphColumn(18, relativeTo: .body)
            VStack(alignment: .leading, spacing: 4) {
                Text(IncidentNoticeCopy.title(n)).font(.callout).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = n.summary {
                    Text(summary).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                IncidentLinkLine(text: IncidentExposureCopy.dividerLink, url: n.url)
                if let showExposed {
                    Button(action: showExposed) {
                        HStack(spacing: 2) {
                            Text(IncidentNoticeCopy.showAffected)
                            Image(systemName: "chevron.right")
                        }
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("incident.showExposed")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Every error of the page, in the section whose check raised it.
    var expertErrors: ExpertErrors { session.expertErrors(summary, groupDrawn: enclaveGroups.contains(where: \.primary)) }

    /// Model enclave first, then gateway. See EnclaveGroupingTests.
    var enclaveGroups: [EnclaveGroup] { grouping.groups() }


    var providerDisplayName: String {
        providerStore.activeProvider?.name ?? "the provider"
    }


    // MARK: hardware / transport / signatures

    /// The root the whole chain sits on: genuine silicon, vouched for by Intel
    /// and NVIDIA — not by the provider. Full card at expert; one-line
    /// reassurance at everyday.
    @ViewBuilder func hardwareSection(_ jump: @escaping (String) -> Void) -> some View {
        // Expert-only. Everyday drops the standalone hardware statement: the
        // hero already says "sealed hardware", and the "what you still trust"
        // line names the Intel/NVIDIA root of trust — a separate "runs on real
        // chips" reassurance was redundant and read as if genuineness were
        // unverified (it isn't).
        let errors = expertErrors, lines = errors.hardwareLines(session.attestation, notices: session.trustPageErrors.notices)
        if rung == .expert, !lines.isEmpty {
            EvidenceCard(
                title: "genuine hardware",
                subtitle: errors.hardwareSubtitle(vouchers: summary.hardwareVouchers, provider: providerDisplayName)) {
                ForEach(lines, id: \.label) { line in
                    EvidenceRow(label: line.label, state: line.row.state, detail: line.row.detail, errors: line.row.errors, notices: line.notices,
                                line: line.row.line, jump: line.row.jump, onJump: jump)
                }
                // The guest OS moved OUT of this card: it's reviewable measured
                // software, not silicon, so it now rides as the first row of the
                // model enclave (see `guestOSEntry`), showing the MODEL node's
                // os_image_hash rather than the gateway's.
            }
            .id("hardware")
        }
    }

    /// The model node's TLS probe; hidden when there's no direct host (`.notPerformed`).
    @ViewBuilder var transportSection: some View {
        if rung == .expert, let row = expertErrors.rows[.tls] {
            EvidenceCard(
                title: AttestationSummary.transportTitle,
                subtitle: AttestationSummary.transportSubtitle) {
                EvidenceRow(label: AttestationSummary.transportLabel, state: row.state, detail: row.detail, errors: row.errors, line: row.line)
            }
            .id("tls")
        }
    }

    /// Disclosed limits — what this build does NOT do, named rather than hidden:
    /// the honest counterweight to the chain. (Response signatures are now folded
    /// into the chain's terminus node, so they're no longer a separate card.)
    /// Expert-only.
    @ViewBuilder var disclosedLimitsSection: some View {
        if rung == .expert {
            EvidenceCard(
                title: "disclosed limits") {
                limitRow(LimitsCopy.pinTitle, LimitsCopy.pin)
                limitRow(LimitsCopy.relayTitle, LimitsCopy.relay(provider: providerDisplayName))
                limitRow(LimitsCopy.metadataTitle, LimitsCopy.metadata(provider: providerDisplayName))
                // Derived live from the hash-verified inner compose's networks
                // section: the *absence* of confinement is shown only when the
                // document is present to establish it. If near.ai ever adds an
                // internal-only network / egress allowlist to the measured
                // compose, this row disappears (and should become a check).
                if let inner = session.modelLayerManifest,
                   MeasuredConfig.lacksEgressConfinement(composeYAML: inner) {
                    limitRow(LimitsCopy.egressTitle, LimitsCopy.egress)
                }
            }
        }
    }


    // MARK: residual trust + re-verify

    /// The honest boundary — what verification can't remove. Shown at every
    /// rung; this is the one place the word "trust" is correct.
    @ViewBuilder var residualTrustSection: some View {
        if rung == .everyday {
            // One plain sentence — the boundary is never dropped (that's the
            // anti-overpromise guardrail), but the three technical items fold
            // into a single idea for a lay reader. Full breakdown at expert.
            EvidenceCard(
                title: "what you still trust") {
                // Not "that the chips are genuine" — attestation already proves
                // that (the quotes chain to Intel's and NVIDIA's own CAs). What
                // no proof removes is trusting Intel and NVIDIA *themselves*:
                // that their sealed hardware really protects the way they claim.
                trustRow("shield.lefthalf.filled", ResidualTrustCopy.everyday(makers: summary.hardwareVouchers))
            }
        } else {
            EvidenceCard(
                title: "what you still trust",
                subtitle: "checks reduce what you have to trust. they can't remove it.") {
                trustRow("eye", ResidualTrustCopy.plaintext)
                trustRow("chevron.left.forwardslash.chevron.right", ResidualTrustCopy.code(provider: providerDisplayName))
                trustRow("cpu", ResidualTrustCopy.roots(summary.hardwareRootOwners))
            }
        }
    }

    func trustRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.footnote).foregroundStyle(.tertiary).glyphColumn(18, relativeTo: .footnote)
            Text(.init(text)).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Re-run the published checks yourself: the generated self-verify script
    /// (embedding this session's attested values), a portable report, and the
    /// provider's own open-source verifier. Expert-only — everyday stays calm
    /// reassurance, and the "show me the proof as… expert" control is the path
    /// here, so verifiability is offered, not hidden.
    @ViewBuilder var reverifySection: some View {
        if rung == .expert {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("re-check the live service yourself").font(.subheadline).fontWeight(.semibold)
                Text("copy this into your terminal to re-verify on your own machine, with your own fresh nonces.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let script = summary.selfVerifyScript { SelfVerifyScriptCard(script: script) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id("reverify")
        }
    }

}
