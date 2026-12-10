//
//  GroundingSourcesView.swift
//  teemoon

import SwiftUI

// MARK: - FaviconView

private struct FaviconView: View {
    let domain: String
    let size: CGFloat = 16

    private var glyph: String {
        let stripped = domain
            .replacingOccurrences(of: "www.", with: "")
            .replacingOccurrences(of: "en.", with: "")
            .replacingOccurrences(of: "m.", with: "")
        return stripped.prefix(1).uppercased()
    }

    private var backgroundColor: Color {
        var hash: UInt = 5381
        for c in domain.utf8 { hash = ((hash &<< 5) &+ hash) &+ UInt(c) }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.45, brightness: 0.55)
    }

    var body: some View {
        Text(glyph)
            .font(.system(size: size * 0.62, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(backgroundColor)
            )
            // A tile, not text: the domain beside it is what VoiceOver reads ("W, wikipedia.org" before).
            .accessibilityHidden(true)
    }
}

// MARK: - SourceRowView

private struct SourceRowView: View {
    let source: GroundingSource

    private var pathCrumb: String? {
        guard let url = URL(string: source.url) else { return nil }
        let path = url.path
        guard path.count > 1 else { return nil }
        let trimmed = String(path.prefix(40))
        return trimmed.count < path.count ? trimmed + "…" : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                FaviconView(domain: source.domain)
                Text(source.domain)
                    .scaledFont(size: 12, weight: .semibold)
                    .foregroundStyle(.primary.opacity(0.9))
                    .layoutPriority(1)
                if let path = pathCrumb {
                    Text("›")
                        .scaledFont(size: 12)
                        .foregroundStyle(.secondary.opacity(0.6))
                        .accessibilityHidden(true)
                    Text(path)
                        .scaledFont(size: 12, weight: .medium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Text(source.title.isEmpty ? source.domain : source.title)
                .scaledFont(size: 15.5, weight: .semibold)
                .foregroundStyle(.primary)
                .lineLimitGrowing(2)

            if !source.displaySnippet.isEmpty {
                Text(source.displaySnippet)
                    .scaledFont(size: 13.5)
                    .foregroundStyle(.secondary)
                    .lineLimitGrowing(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .padding(.horizontal, 18)
    }
}

// MARK: - GroundingSourcesView

struct GroundingSourcesView: View {
    let sources: [GroundingSource]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(sources) { source in
                    if let url = source.openableURL {
                        Link(destination: url) {
                            SourceRowView(source: source)
                        }
                        .buttonStyle(.plain)
                    } else {
                        SourceRowView(source: source)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparatorTint(.gray.opacity(0.3))
            }
            #if os(iOS) || os(visionOS)
            .listStyle(.insetGrouped)
            .themeGroupedGround()
            #endif
            .navigationTitle("sources")
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS) || os(visionOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                    }
                    .sheetControl()
                }
                #elseif os(macOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: { dismiss() }) {
                        Text("close")
                    }
                }
                #endif
            }
        }
    }
}

private let previewSources = [
    GroundingSource(
        url: "https://www.reddit.com/r/twitter/comments/example",
        domain: "reddit.com",
        title: "How I bulk-deleted 14,000 tweets without paying for the API",
        snippet: "I wrote a small script that walks the timeline and hits the delete endpoint with a 200ms throttle … no rate-limit issues over 12 hours."
    ),
    GroundingSource(
        url: "https://github.com/teisseire117/DeleteTweets",
        domain: "github.com",
        title: "teisseire117/DeleteTweets",
        snippet: "Python script that reads your Twitter archive and deletes tweets matching a date range or keyword. No API key required."
    ),
    GroundingSource(
        url: "https://redact.dev",
        domain: "redact.dev",
        title: "Redact — mass delete posts and messages",
        snippet: ""
    ),
]

#Preview("Light") {
    GroundingSourcesView(sources: previewSources)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    GroundingSourcesView(sources: previewSources)
        .preferredColorScheme(.dark)
}

// MARK: - SourceStackChipView

/// The sources chip is the QUIET chip (1.2.0, pm 2026-11-29; android d2e45b7f): the fill, the secondary ink for the
/// words, the ink for the globe, one capsule. A count of sources is information, not an action: never blue, no stack.
enum SourcesChipColors {
    static func fill(_ t: ColorTokens) -> LiftRGB { t.fill }
    static func text(_ t: ColorTokens) -> LiftRGB { t.ink2 }
    static func glyph(_ t: ColorTokens) -> LiftRGB { t.ink }
}

struct SourceStackChipView: View {
    let sources: [GroundingSource]
    @State private var showSources: Bool

    /// `presented`: open with the sheet up (OffPanelTests).
    init(sources: [GroundingSource], presented: Bool = false) {
        self.sources = sources
        _showSources = State(initialValue: presented)
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    private static let headerHeight: CGFloat = 73
    private static let rowHeight: CGFloat = 100

    #if os(iOS) || os(visionOS)
    private static func detents(for count: Int) -> Set<PresentationDetent> {
        if count <= 2 {
            let contentHeight = headerHeight + rowHeight * CGFloat(count)
            return [.height(contentHeight), .medium, .large]
        } else if count >= 7 {
            return [.large]
        } else {
            return [.medium, .large]
        }
    }
    #endif

    var body: some View {
        let t = theme.tokens(for: colorScheme)
        Button { showSources = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe")
                    .font(.caption2)
                    .foregroundStyle(SourcesChipColors.glyph(t).color)
                Text("\(sources.count) source\(sources.count == 1 ? "" : "s")")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(SourcesChipColors.text(t).color)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(SourcesChipColors.fill(t).color))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.sourcesChip")
        .accessibilityLabel("\(sources.count) source\(sources.count == 1 ? "" : "s")")
        .sheet(isPresented: $showSources) {
            GroundingSourcesView(sources: sources)
                .offPanel()
            #if os(iOS) || os(visionOS)
                .presentationDetents(Self.detents(for: sources.count))
                .presentationDragIndicator(.visible)
            #elseif os(macOS)
                .frame(minWidth: 400, minHeight: 450)
            #endif
        }
    }
}
