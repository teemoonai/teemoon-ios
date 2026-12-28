//
//  TrustUi112Views.swift
//  teemoon
//
//  The 1.1.2 trust UI's pieces, ported from android ExpertViews.kt (merge 1f41c881; picks 3A / 4A / D1 / Q1). The
//  expert rung is not here: it keeps 1.1.1's layout (TrustLadderView+Sections.swift).
//  Every sentence is a value from the confidential types or a copy enum; these views only lay them out.
//

import SwiftUI

/// The picked mocks' gaps and sizes, android TrustUi112Layout's values; TrustUi112LayoutTests pins them.
enum TrustUi112Layout {
    static let cardRadius: CGFloat = 12
    static let cardPad: CGFloat = 12
    static let cardGlyph: CGFloat = 16
    static let footGap: CGFloat = 14
    /// The filter qualifier's side inset at the top of the chats list.
    static let chipsSide: CGFloat = 16
    static let rule: CGFloat = 1
    static let dashOn: CGFloat = 4
    static let dashOff: CGFloat = 3
    static let ruleGap: CGFloat = 4
}

// MARK: - shared pieces

/// A soft-filled capsule tag (caption2, 6×2), the ladder's capsule register. Its text is CapsuleInk's, never the tone.
struct CapsuleTag: View {
    let text: String
    let tone: CapsuleInk.Tone
    var weight: Font.Weight = .medium
    @Environment(\.theme) private var picked
    @Environment(\.onTrustSurface) private var onTrustSurface
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let theme = CapsuleInk.palette(picked, onTrustSurface: onTrustSurface)
        Text(text).font(.caption2.weight(weight)).foregroundStyle(CapsuleInk.ink(tone, theme: theme, dark: dark).color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(theme.tokens(dark: dark)[keyPath: tone.token].opacity(CapsuleInk.drawnAlpha).color, in: Capsule())
    }
}

/// A chip that states a fact and claims nothing: grey on the fill.
struct QuietTag: View {
    let text: String
    var weight: Font.Weight = .regular

    var body: some View {
        Text(text).font(.caption2.weight(weight)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}

/// "what happened" (or any title) and arrow.up.right, opening `url` outside the app.
struct IncidentLinkLine: View {
    let text: String
    let url: URL
    var body: some View {
        Link(destination: url) {
            // Wraps at accessibility sizes; truncating hides where the link goes.
            // A link is the accent, underlined (2026-11-29, android 3f2020d6).
            Text("\(text) \(Image(systemName: "arrow.up.right"))")
                .underline()
                .fixedSize(horizontal: false, vertical: true)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.leading)
        }
    }
}

// MARK: - 3A: the incident card and the chat's one-time sheet

/// The orange card above the proof: the title, the index's summary verbatim, "what happened", and the X.
struct IncidentCard: View {
    let notice: IncidentNotice.Notice
    /// nil draws no X. The X hides this card only; the incidents list and sheets still show the incident.
    var dismissal: IncidentCardDismissal? = .shared
    @State private var hiddenKey: String?
    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .subheadline) private var glyph = TrustUi112Layout.cardGlyph

    var body: some View {
        if hiddenKey != IncidentCardDismissal.key(notice) { card }
    }

    @ViewBuilder private var card: some View {
        let l = TrustUi112Layout.self
        // Text and edge: the theme's warning, android's warningText (the mark's orange reads 2.0:1 as text in light).
        let warning = theme.dynamic(\.warning)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .resizable().scaledToFit().frame(width: glyph, height: glyph)
                .foregroundStyle(Color.warningMark).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(IncidentNoticeCopy.title(notice)).font(.subheadline.weight(.semibold)).foregroundStyle(warning)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = notice.summary {
                    Text(summary).font(.footnote).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                }
                IncidentLinkLine(text: IncidentExposureCopy.dividerLink, url: notice.url)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Keeps the text out from under the X's target.
            .padding(.trailing, dismissal == nil ? 0 : IncidentCardDismissal.target - l.cardPad)
        }
        .padding(l.cardPad)
        // The edge only, no fill: on a tint the title and the link read under 4.5:1 (android 29523e0b).
        .overlay(RoundedRectangle(cornerRadius: l.cardRadius).stroke(warning.opacity(0.40), lineWidth: 1))
        // The target sits in the corner, so the glyph centres 22 pt in, level with the title's first line.
        .overlay(alignment: .topTrailing) {
            if let dismissal {
                Button {
                    dismissal.dismiss(notice)
                    withAnimation { hiddenKey = IncidentCardDismissal.key(notice) }
                } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: IncidentCardDismissal.target, height: IncidentCardDismissal.target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(IncidentNoticeCopy.dismiss)
                .accessibilityIdentifier("trust.incidentCard.dismiss")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trust.incidentCard")
    }
}

/// The one-time sheet over a near.ai chat (pick B): the title, the summary verbatim, "what happened", "show chats
/// that may have been exposed" from one marked chat, and "got it". System-drawn: a native half sheet, not android's motion.
/// The sheet's colours, "1 · neutral" (the maintainer, 2026-11-28; android 5c4e1cc8): ink "got it", "show chats…" outlined in
/// the secondary ink with ink text, warningMark only on the triangle. "what happened" is the theme's link, underlined.
/// Plain values so IncidentSheetColorsTests pins them.
enum IncidentSheetColors {
    static let outlineWidth: CGFloat = 1

    /// Light: the warm ink under the ground's colour (1.2.0); dark: white under black.
    static func gotItFill(_ theme: ThemeTokens = .default, dark: Bool) -> LiftRGB {
        dark ? LiftRGB(hex: 0xFFFFFF) : theme.light.ink
    }
    static func gotItText(_ theme: ThemeTokens = .default, dark: Bool) -> LiftRGB {
        dark ? LiftRGB(hex: 0x000000) : theme.light.ground
    }
    static func link(_ theme: ThemeTokens = .default, dark: Bool) -> LiftRGB {
        theme.tokens(dark: dark).link
    }
}

struct IncidentSheetView: View {
    let notice: IncidentNotice.Notice
    let exposedCount: Int
    let onShowExposed: () -> Void
    let onGotIt: () -> Void
    @ScaledMetric(relativeTo: .title2) private var glyph: CGFloat = 28
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    private var dark: Bool { scheme == .dark }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .resizable().scaledToFit().frame(width: glyph, height: glyph)
                    .foregroundStyle(Color.warningMark).accessibilityHidden(true)
                Text(IncidentSheetCopy.drawn(IncidentSheetCopy.title(notice))).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("incidentSheet.title")
                if let summary = notice.summary {
                    Text(summary).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                IncidentLinkLine(text: IncidentExposureCopy.dividerLink, url: notice.url)
                    .tint(LiftTone.of(IncidentSheetColors.link(theme, dark: dark)))
                VStack(spacing: 10) {
                    if exposedCount >= 1 {
                        Button(action: onShowExposed) {
                            Text(IncidentNoticeCopy.showAffected).foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .contentShape(Capsule())
                                .overlay(Capsule().strokeBorder(.secondary, lineWidth: IncidentSheetColors.outlineWidth))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("incidentSheet.showExposed")
                    }
                    Button(action: onGotIt) {
                        Text(IncidentSheetCopy.gotIt).fontWeight(.semibold)
                            .foregroundStyle(LiftTone.of(IncidentSheetColors.gotItText(theme, dark: dark)))
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(Capsule().fill(LiftTone.of(IncidentSheetColors.gotItFill(theme, dark: dark))))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("incidentSheet.gotIt")
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("incidentSheet")
    }
}

// MARK: - 4A / D1: the exposure filter's pieces

/// The orange "may have been exposed" capsule under a marked chat's preview.
struct ExposureCapsule: View {
    var body: some View {
        CapsuleTag(text: IncidentExposureCopy.badge, tone: .warning)
            .padding(.top, 3)
            .accessibilityIdentifier("threads.exposedBadge")
    }
}

/// D1: an orange dashed rule after the last exposed message, the sentence centred under it, "what happened" below.
struct ExposureDividerView: View {
    let divider: ExposureFilter.Divider

    var body: some View {
        let l = TrustUi112Layout.self
        VStack(spacing: l.ruleGap) {
            DashRule().stroke(Color.orange, style: StrokeStyle(lineWidth: l.rule, dash: [l.dashOn, l.dashOff]))
                .frame(height: l.rule)
            Text(divider.named.divider).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Link(IncidentExposureCopy.dividerLink, destination: divider.url).font(.footnote.weight(.medium))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal).padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.exposureDivider")
    }

    private struct DashRule: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

// MARK: - Previews

#Preview("B incident sheet") {
    @Previewable @State var shown = true
    let n = IncidentNotice.all(previewIncidentAudit(), now: Date()).first!
    Color.clear.sheet(isPresented: $shown) {
        IncidentSheetView(notice: n, exposedCount: 2, onShowExposed: {}, onGotIt: { shown = false })
    }
}

#Preview("3A card · D1 divider") {
    let notices = IncidentNotice.all(previewIncidentAudit(), now: Date())
    let open = IncidentNotice.all(previewIncidentAudit(open: true), now: Date())
    return ScrollView {
        VStack(alignment: .leading, spacing: 20) {
            if let n = notices.first {
                IncidentCard(notice: n).padding(.horizontal, 20)
                ExposureDividerView(divider: .init(afterID: UUID(), named: .init(
                    dates: n.dates, url: n.url, open: false, incident: n.incident)))
            }
            if let o = open.first {
                ExposureDividerView(divider: .init(afterID: UUID(), named: .init(
                    dates: o.dates, url: o.url, open: true, incident: o.incident)))
            }
        }
        .padding(.vertical)
    }
}

#Preview("exposure capsule") {
    ExposureCapsule().padding(TrustUi112Layout.chipsSide)
}
