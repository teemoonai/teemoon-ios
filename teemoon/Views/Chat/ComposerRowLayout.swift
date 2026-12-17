//
//  ComposerRowLayout.swift
//  teemoon
//
//  The composer panel's bottom row (docs/COMPOSER_PANEL.md): + and the chips packed left, send at the trailing edge.
//

import SwiftUI

/// Each item at its own width, never handed the row's slack: a flexible chip (the Menu around the where chip) offered
/// the slack centred its capsule in it. Only the chips (index 1 of three) give up width, and only on a short row.
struct ComposerRowLayout: Layout {
    /// 44 hit areas reaching 5 past 34 capsules, so -2 draws the table's 8 between them.
    var spacing: CGFloat = -2

    /// Leading x and width of each item. `available` nil or infinite: the row's own ideal width.
    static func frames(ideal: [CGFloat], available: CGFloat?, spacing: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        guard !ideal.isEmpty else { return [] }
        var widths = ideal
        let need = ideal.reduce(0, +) + spacing * CGFloat(ideal.count - 1)
        let row = available.flatMap { $0.isFinite ? $0 : nil } ?? need
        if ideal.count > 2, row < need { widths[1] = max(0, ideal[1] - (need - row)) }
        var out: [(x: CGFloat, width: CGFloat)] = []
        var x: CGFloat = 0
        for w in widths.dropLast() { out.append((x: x, width: w)); x += w + spacing }
        let last = widths[widths.count - 1]
        out.append(ideal.count > 1 ? (x: max(x, row - last), width: last) : (x: 0, width: last))
        return out
    }

    private func layout(_ width: CGFloat?, _ subviews: Subviews) -> [(x: CGFloat, width: CGFloat)] {
        Self.frames(ideal: subviews.map { $0.sizeThatFits(.unspecified).width }, available: width, spacing: spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let f = layout(proposal.width, subviews)
        let h = zip(subviews, f).map { $0.sizeThatFits(ProposedViewSize(width: $1.width, height: proposal.height)).height }
            .max() ?? 0
        return CGSize(width: f.last.map { $0.x + $0.width } ?? 0, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, f) in zip(subviews, layout(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + f.x, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: f.width, height: bounds.height))
        }
    }
}
