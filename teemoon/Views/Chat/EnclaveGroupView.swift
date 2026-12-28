//
//  EnclaveGroupView.swift
//  teemoon
//

import SwiftUI

struct EnclaveGroupView: View {
    let group: EnclaveGroup
    let rung: TrustRung
    /// Trust scope for the model enclave's record; the gateway has none.
    var scope: TrustScope? = nil
    /// Its check's own error, in place of what the group is when it passed.
    var error: SectionError? = nil
    /// `ExpertErrors.card`.
    let mark: CardMark
    /// `ExpertErrors.proof`: what rests on a quote that doesn't stand is grey, with no tick.
    var proof = CardProof()
    @Environment(\.dynamicTypeSize) private var typeSize

    private func row(_ image: ImageEntry) -> ImageRowView {
        let isManager = image.name.hasSuffix("compose-manager")
        let page: (String) -> URL? = { AuditIndex.shared.imageAuditURL(image: "nearaidev/compose-manager", digest: "sha256:\($0)") }
        let shown = !isManager ? image : TrustScope.managerRow(image, seat: scope?.composeManager, pageFor: page)
        return ImageRowView(image: shown, rung: rung,
                            valueSuffix: image.kind == .guestOS ? TrustScopeText.osImageSuffix(scope?.boot) : "",
                            scopeLines: isManager ? TrustScopeText.composeManagerLines(scope?.composeManager, proof: proof, pageFor: page) : [], proof: proof)
    }

    /// near.ai's start script on this machine: a plain fact, no glyph and no colour. Nothing when its manifest has none.
    @ViewBuilder private var startScriptRow: some View {
        if let line = group.startScript {
            Text(line)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var quoteFailedMark: some View {
        HStack(spacing: 3) {
            Image(systemName: "xmark.seal.fill")
            Text("quote failed").font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.red)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // At the accessibility sizes the mark's words go under the role: beside it they broke inside themselves ("quot/e").
            let wordsBelow = typeSize.isAccessibilitySize && mark == .quoteFailed
            HStack(alignment: .top, spacing: 6) {
                // Wraps whole pieces: an HStack hyphenated "en-clave" and "prima-ry" at accessibility sizes.
                FlowLayout(spacing: 6) {
                    Text(group.role).font(.footnote).fontWeight(.semibold)
                    if group.primary {
                        if proof.quote { CapsuleTag(text: "primary · own quote", tone: .ok) } else { QuietTag(text: "primary · own quote", weight: .medium) }
                    }
                }
                Spacer(minLength: 0)
                // A failed quote must show a red counter-signal, not silently drop the seal: that read as "still pending".
                switch mark {
                case .passed: Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(teeVerified)
                case .failed: Image(systemName: "xmark.seal.fill").font(.caption).foregroundStyle(.red)
                case .unchecked: Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.warningMark)
                case .quoteFailed: if !wordsBelow { quoteFailedMark }
                case .unmarked: EmptyView()
                }
            }
            if wordsBelow { quoteFailedMark }
            if let error { SectionErrorView(error: error) } else { proofText(group.binding, tokenFont: .caption.monospaced()).font(.caption) }
            if group.primary, let line = TrustScopeText.bootLogLine(scope?.boot, proof: proof) {
                TrustScopeLineView(line: line)
            }
            if let deployment = group.deployment {
                Text(deployment + TrustScopeText.deploymentSuffix(scope?.binding))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if rung.showsValues, let mr = group.mrConfig {
                ValuePill(value: "mr_config \(mr.prefix(12))…", fullValue: mr)
            }
            // Recipe IA (model enclave only): the images split at a dashed trust
            // seam. Measured items (guest OS + hardware-measured harness
            // sidecars) render as a flat list above the seam; the action-log-
            // pinned recipe (engine + proxy) is wrapped in a bordered card whose
            // header carries the pinned file_sha256, the yaml source link, and
            // the on-device verify verdict (F1's red render lives there). The
            // gateway has no action log → `recipe == nil` → the shipped flat
            // list, unchanged. Each row keeps its per-row capsule either way.
            if let recipe = group.recipe {
                let measured = group.images.filter { !$0.isRecipe }
                let recipeImages = group.images.filter { $0.isRecipe }
                ForEach(measured) { image in
                    row(image)
                }
                startScriptRow   // the measured manifest's own script: beside the images it names, above the seam
                // The seam + recipe are load-bearing — NEVER silently drop them
                // (that's this screen's "silence reads as safe" anti-pattern). The
                // card renders whenever there's an action-log pin, a verdict, or
                // recipe images — even empty (a hash mismatch drops the contents
                // but the red header must still show). Only a genuine ABSENCE of
                // any action-log pin gets the explicit "not verifiable" notice.
                let hasPinOrVerdict = !recipeImages.isEmpty || recipe.fileSHA != nil || recipe.verification != nil
                if !measured.isEmpty { TrustSeamDivider(binding: scope?.binding) }
                if hasPinOrVerdict {
                    RecipeCardView(recipe: recipe, images: recipeImages, rung: rung, scope: scope, proof: proof)
                } else {
                    NoActionLogNotice()
                }
            } else {
                ForEach(group.images) { image in
                    row(image)
                }
                startScriptRow
            }
            // The one caption stating the counterpart of the role tags. It
            // must render even (especially) when no image is tagged — an
            // untagged list with no caption would read as "nothing here sees
            // your message", which the analysis may simply not know.
            if let caption = group.plaintextCaption {
                Text(caption)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            // How the measured-config panels above are bound — deliberately
            // NOT "hardware-measured" (that covers the outer harness only).
            if group.images.contains(where: { !$0.configLines.isEmpty }) {
                Text(TrustScopeText.measuredBindingNote(scope?.binding))
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // allowed_envs invariant (outer measured compose) — only when the
            // manifest actually exposed the list.
            if let caption = group.measurementCaption {
                proofText(caption, tokenFont: .caption2.monospaced())
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The per-node plaintext-egress rollup — every machine-read finding
            // from the reviews this attestation keys into, live-at-deployed-
            // flags first. Empty ⇒ nothing rendered (the fable blocks above
            // still carry each page's verdict; an empty rollup means "no
            // machine-readable findings indexed", never "all clear").
            if rung.showsLinks, !group.egressFindings.isEmpty {
                NodeEgressSection(findings: group.egressFindings)
            }
            // Deployment-config audit — the counterpart, at the compose level,
            // of the per-image fable blocks: it reviews the allowed_envs /
            // egress / telemetry governance this measurement pins.
            if rung.showsLinks, let url = group.configAuditURL {
                FableAuditBlock(url: url,
                                title: "fable miniaudit · deployment config",
                                verdict: AuditIndex.shared.verdict(for: url),
                                verdictClass: AuditIndex.shared.verdictClass(for: url))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PaneCardFill(), in: RoundedRectangle(cornerRadius: 12))
    }
}
