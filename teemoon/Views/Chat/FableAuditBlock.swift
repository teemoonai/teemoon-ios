//
//  FableAuditBlock.swift
//  teemoon
//

import SwiftUI

/// What the block says with no recorded verdict: never the "source reviewed … · this exact build" subtitle,
/// which reads as an all-clear (trust-audit-links-gated d, the maintainer 2026-11-06).
enum FableAuditCopy {
    static let unrecorded = "verdict not recorded — open the fable miniaudit"
    static func unrecordedLine(verdict: String?) -> String? { verdict == nil ? unrecorded : nil }
}

/// The per-image "fable miniaudit" affordance — a point-in-time source review
/// of this exact build, in a distinct orange register (not a green attestation
/// check: it's a reproducible human privacy review, not a
/// per-session hardware proof). Rendered only when `AuditIndex` has a published
/// assessment for the running digest/manifest, so the link is never fabricated.
struct FableAuditBlock: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let url: URL
    var title: String = "fable miniaudit"

    /// What the review actually CONCLUDED, in the reviewer's own words, from
    /// `index.json`'s `verdicts` map. Without it the block said the same thing
    /// ("source reviewed for plaintext egress · this exact build") whether the
    /// page behind it read "PRIVATE at deployed flags" or "COMPROMISABLE by
    /// credentialed operator" or "one unauthenticated runtime logging switch
    /// remains live" — so the mere existence of an audit read as an all-clear.
    /// nil ⇒ fail closed to neutral copy, never to reassurance.
    var verdict: String? = nil

    /// Machine-readable class of that verdict (`verdictClass` in the index) —
    /// badges the block so a LEAKS review stops rendering identically to a
    /// PRIVATE one. nil (unrecorded, or a future class this build doesn't
    /// know) ⇒ no badge, neutral treatment — never a guessed one.
    var verdictClass: AuditIndex.VerdictClass? = nil

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    private var t: ColorTokens { theme.tokens(for: colorScheme) }

    /// The verdict with its inline markdown resolved — live verdict lines
    /// carry `**bold**` and backticks, and a plain `Text(String)` renders the
    /// asterisks literally.
    private var verdictAttr: AttributedString? {
        verdict.map {
            (try? AttributedString(
                markdown: $0,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString($0)
        }
    }

    private var glyph: some View {
        Image(systemName: "doc.text.magnifyingglass").font(.callout).foregroundStyle(ExpertColors.auditGlyph(t).color)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(ExpertColors.auditTrailing(t).color)
    }

    var body: some View {
        Link(destination: url) {
            // At the accessibility sizes the glyphs join the header, so the verdict gets the block's whole width.
            let inline = typeSize.isAccessibilitySize
            HStack(spacing: 9) {
                if !inline { glyph }
                VStack(alignment: .leading, spacing: 1) {
                    // Wraps whole pieces: an HStack hyphenated "au-dit" and the verdict at accessibility sizes.
                    FlowLayout(spacing: 6) {
                        if inline { glyph }
                        Text(title).font(.caption).fontWeight(.semibold)
                            .foregroundStyle(.primary)
                        if let cls = verdictClass {
                            // An ink word after a dot in its trust hue (q14 "B"): no filled badge, no hue as text.
                            HStack(spacing: 5) {
                                Circle().fill(ExpertColors.verdictDot(t, cls).color).frame(width: 7, height: 7)
                                Text(cls.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ExpertColors.verdictText(t, cls).color)
                            }
                        }
                        if inline { chevron }
                    }
                    if let attr = verdictAttr {
                        // The reviewer's conclusion replaces the fixed subtitle — boilerplate must never outrank the
                        // verdict. Clipped to three lines; the full wording is the tap away this block already is.
                        Text(attr)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                            .lineLimitGrowing(3).truncationMode(.tail)
                            .padding(.top, 2)
                    } else if let line = FableAuditCopy.unrecordedLine(verdict: verdict) {
                        Text(line)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                if !inline { chevron }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A borderless row under a hairline (q14 "B"), not a peach card with an orange arrow.
            .overlay(alignment: .top) { Rectangle().fill(t.separator.color).frame(height: 1 / 3) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 3)
    }
}

/// Every colour the expert rows draw (the audit block, the exposure caption), so ExpertColorsContrastTests reads what
/// the screen draws: text 4.5:1, glyphs 3:1 on the evidence card. the maintainer's pick "B" (q14, 2026-11-29; android
/// e24d64ea): the verdict is an ink word after a dot in its trust hue (private = ok, qualified pass = warning, leaks and
/// compromisable = red, inconclusive and unknown = ink2); the exposure a plain ink2 caption; the audit a borderless row.
enum ExpertColors {
    static func role(_ t: ColorTokens, _ c: AuditIndex.VerdictClass?) -> LiftRGB {
        switch c {
        case .privateReview: t.ok
        case .qualifiedPass: t.warning
        case .leaks, .compromisable: t.red
        case .inconclusive, nil: t.ink2
        }
    }
    static func verdictText(_ t: ColorTokens, _ c: AuditIndex.VerdictClass?) -> LiftRGB { t.ink }
    static func verdictDot(_ t: ColorTokens, _ c: AuditIndex.VerdictClass?) -> LiftRGB { role(t, c) }
    static func exposureText(_ t: ColorTokens) -> LiftRGB { t.ink2 }
    static func exposureGlyph(_ t: ColorTokens) -> LiftRGB { t.ink2 }
    static func auditGlyph(_ t: ColorTokens) -> LiftRGB { t.ink2 }
    static func auditTrailing(_ t: ColorTokens) -> LiftRGB { t.ink3 }
    /// The evidence card these sit on: white in light, the sheet's #2C2C2E in dark.
    static func card(_ t: ColorTokens) -> LiftRGB { t.raised }
}
