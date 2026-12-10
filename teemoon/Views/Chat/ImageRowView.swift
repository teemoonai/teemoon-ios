//
//  ImageRowView.swift
//  teemoon
//

import SwiftUI

struct ImageRowView: View {
    let image: ImageEntry
    let rung: TrustRung
    /// Trust scope's word on this image's value, e.g. " · in the quote ✓" for the guest OS.
    var valueSuffix: String = ""
    /// Trust scope's lines for this image, e.g. the compose manager's running digest.
    var scopeLines: [TrustScopeLine] = []

    /// Tier, capsule and note are ImageRowPresentation's; "who can read your message" reads the same three.
    private var tier: Int? { ImageRowPresentation.tier(image) }
    private var capsuleLabel: String? { ImageRowPresentation.capsuleLabel(image) }
    private var capsuleGlyph: String {
        switch tier {
        case 2:  return "cpu"
        case 3:  return "memorychip"
        case 4:  return "doc.text"
        default: return "eye"
        }
    }
    private var capNote: String? { ImageRowPresentation.capNote(image) }
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: ColorTokens { theme.tokens(for: colorScheme) }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FlowLayout(spacing: 6) {
                Text(image.wrappingName)
                    .font(.system(.footnote, design: .monospaced)).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                // The provenance-tier chip rides inline beside the name for
                // every non-local row (the local engine says "built in-enclave"
                // in its note instead). A red `unverified` chip always shows;
                // a tag-pinned row's chip is ORANGE (cannot-check — a tag pins
                // no bytes), never red (red = positive evidence of tamper, and
                // a tag-pinned image gave none).
                let unverified = image.kind == .unverified
                let tagPinned = image.kind == .tagPinned
                if unverified || tagPinned {
                    CapsuleTag(text: image.kind.label, tone: unverified ? .danger : .warning, weight: .regular)
                } else if image.kind != .local {
                    Text(image.kind.label)
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            // The exposure, a plain ink2 caption with its glyph (q14 "B", pm 2026-11-29): what the image can see is a
            // fact, not a good sign, so not a green capsule.
            if let capsuleLabel {
                HStack(spacing: 5) {
                    Image(systemName: capsuleGlyph).font(.caption2).foregroundStyle(ExpertColors.exposureGlyph(tokens).color)
                    Text(capsuleLabel).font(.caption2).foregroundStyle(ExpertColors.exposureText(tokens).color)
                }
            }
            if let capNote {
                Text(capNote).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // fable miniaudit — a per-build source review, shown ONLY when a
            // published assessment covers this exact digest/manifest (an empty
            // teemoonai/audits index ⇒ no block; never a fabricated URL). The
            // guest OS gets its own framing (kernel/rootfs + disk-encryption
            // posture, keyed on the os_image measurement — not a container's
            // egress path).
            if rung.showsLinks, tier != nil, let url = image.auditURL {
                if image.kind == .guestOS {
                    FableAuditBlock(url: url,
                                    title: "fable miniaudit · guest OS",
                                    verdict: AuditIndex.shared.verdict(for: url),
                                    verdictClass: AuditIndex.shared.verdictClass(for: url))
                } else {
                    FableAuditBlock(url: url,
                                    verdict: AuditIndex.shared.verdict(for: url),
                                    verdictClass: AuditIndex.shared.verdictClass(for: url))
                }
            }
            // The tag of a tag-pinned image — PLAIN secondary text, never a
            // ValuePill: the pill register means "externally verifiable
            // artifact", and a tag is a name, not a content hash.
            if image.kind == .tagPinned, let tag = image.tag {
                Text("tag \(tag) — a name, not a content hash")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = image.note {
                // Register matches the claim: red = tamper evidence
                // (unverified), ORANGE = structurally uncheckable (tag-pinned
                // drift), secondary = plain fact.
                Text(note).font(.caption)
                    .foregroundStyle(image.kind == .unverified ? AnyShapeStyle(Color.red)
                                     : image.kind == .tagPinned ? AnyShapeStyle(Color.orange)
                                                                : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if rung.showsValues, let digest = image.digest {
                // The digest is THE externally verifiable artifact for an
                // image — the copy affordance yields the full sha256 (what a
                // reader pastes into sigstore / the GitHub API), while the
                // display stays truncated. Prose stays plain text.
                ValuePill(value: digest + valueSuffix, fullValue: image.digestFull)
            }
            ForEach(Array(scopeLines.enumerated()), id: \.offset) { _, line in
                TrustScopeLineView(line: line)
            }
            // Guest-OS verification register — DISTINCT from the per-image
            // provenance links (those resolve digest→commit LIVE each session;
            // this is a recorded, out-of-band digest match). Two states:
            //   • recorded match → a muted source link + "reproduce it yourself"
            //     caption. Never styled as a peer of the orange provenance links.
            //   • NOT recorded → an amber caution. Fail-closed here is NOT
            //     silence (silence-reads-as-safe is the anti-pattern this whole
            //     screen fights). We state what's true — no recorded match — and
            //     deliberately do NOT claim "doesn't match latest": the app has
            //     no live notion of "latest", so an unrecorded hash may simply be
            //     a release newer than its records.
            if image.kind == .guestOS {
                if let src = GuestOSProvenance.source(forOSImageHash: image.digestFull ?? ""),
                   let url = URL(string: src.releaseURL) {
                    VStack(alignment: .leading, spacing: 3) {
                        if rung.showsLinks {
                            Link(destination: url) {
                                HStack(spacing: 4) {
                                    Image(systemName: "shippingbox")
                                    Text("\(src.tag) · \(src.commit.prefix(7))").underline()
                                    Image(systemName: "arrow.up.right")
                                }
                                .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(.secondary)
                        }
                        Text("recorded match, not a live check: this measured hash equals the image digest that release publishes — reproducible by anyone (download it, compare digest.txt), unlike the per-image provenance links which the app re-derives each session.")
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 1)
                } else {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption2)
                        Text("teemoon hasn\u{2019}t matched this guest-OS build to a published near.ai release — it may be newer than this app\u{2019}s records, or a build outside the public releases. it can\u{2019}t confirm this is a known-good image.")
                            .font(.caption2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                }
            }
            // What the attested launch config forbids, live-parsed from the
            // hash-verified inner compose. Header names the evidence source
            // (design review: "measured configuration" read as a certification
            // stamp; "in the attested compose" says where the facts come from).
            // Soft verified register: working-as-intended facts, not checks
            // being re-run.
            if rung.showsValues && !image.configLines.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("in the attested compose")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    ForEach(image.configLines) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: line.state == .holds ? "checkmark.circle" : "exclamationmark.circle")
                                .font(.caption)
                                .foregroundStyle(line.state == .holds ? teeVerified : .orange)
                                .glyphColumn(16, relativeTo: .caption)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.title).font(.caption).fontWeight(.medium)
                                proofText(line.detail, tokenFont: .caption2.monospaced())
                                    .font(.caption2)
                                    .fixedSize(horizontal: false, vertical: true)
                                if rung.showsLinks && !line.links.isEmpty {
                                    FlowLayout(spacing: 14) {
                                        ForEach(line.links) { link in
                                            if let url = URL(string: link.url) {
                                                Link(destination: url) {
                                                    HStack(spacing: 3) {
                                                        Text(link.title).underline()
                                                        Image(systemName: "arrow.up.right")
                                                    }
                                                    .font(.caption2.weight(.medium))
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 1)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(teeVerified.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .padding(.top, 2)
            }
            // Caveated upstream-project pointer (third-party sidecar). A MUTED
            // affordance in its own register — deliberately NOT one of the blue
            // provenance chips below: those are verified digest→commit links; a
            // third-party image has no such binding. The `status` line states
            // the limitation plainly (silence-reads-as-safe is the anti-pattern
            // this screen fights) — open-source-but-unreviewed, proprietary, or
            // tag-pinned — so the pointer can never be mistaken for a proof.
            if rung.showsLinks, let pp = image.projectPointer {
                VStack(alignment: .leading, spacing: 2) {
                    Link(destination: pp.url) {
                        HStack(spacing: 4) {
                            Image(systemName: "shippingbox")
                            Text("upstream · \(pp.name)").underline()
                            Image(systemName: "arrow.up.right")
                        }
                        .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    Text(pp.status)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 1)
            }
            if rung.showsLinks && !image.links.isEmpty {
                // Wraps whole links: an HStack gave "audit · private" a column a letter wide.
                FlowLayout(spacing: 14) {
                    ForEach(image.links) { link in
                        if let url = URL(string: link.url) {
                            Link(destination: url) {
                                HStack(spacing: 3) {
                                    Text(link.title).underline()
                                    Image(systemName: "arrow.up.right")
                                }
                                .font(.caption2.weight(.medium))
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }
}
