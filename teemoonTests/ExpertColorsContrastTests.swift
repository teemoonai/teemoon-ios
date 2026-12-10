//
//  ExpertColorsContrastTests.swift
//  teemoonTests
//
//  The expert screen's token pairs (q14, the maintainer's pick "B", pm 2026-11-29; android ExpertColoursContrastTest at
//  e24d64ea): every text the audit block and the exposure caption draw at 4.5:1 and every glyph at 3:1, on the evidence
//  card, light and dark (the sheet's #2C2C2E). The lowest pair is 4.86.
//

import Foundation
import Testing
@testable import teemoon

struct ExpertColorsContrastTests {
    private func c(_ a: LiftRGB, _ b: LiftRGB) -> Double { LiftRGB.contrast(a, b) }

    private func pairs(_ t: ColorTokens, _ m: String) -> [(String, Double, Double)] {
        let card = ExpertColors.card(t)
        var p: [(String, Double, Double)] = []
        let classes: [AuditIndex.VerdictClass?] = [.privateReview, .leaks, .compromisable, .qualifiedPass, .inconclusive, nil]
        for cls in classes {
            let n = cls.map { "\($0)" } ?? "unknown"
            p.append(("\(m) verdict \(n) word", c(ExpertColors.verdictText(t, cls), card), 4.5))
            p.append(("\(m) verdict \(n) dot", c(ExpertColors.verdictDot(t, cls), card), 3))
        }
        p.append(("\(m) exposure text", c(ExpertColors.exposureText(t), card), 4.5))
        p.append(("\(m) exposure glyph", c(ExpertColors.exposureGlyph(t), card), 3))
        p.append(("\(m) audit title", c(t.ink, card), 4.5))
        p.append(("\(m) audit note", c(t.ink2, card), 4.5))
        p.append(("\(m) audit glyph", c(ExpertColors.auditGlyph(t), card), 3))
        p.append(("\(m) audit chevron", c(ExpertColors.auditTrailing(t), card), 3))
        p.append(("\(m) warning text", c(t.warning, card), 4.5))
        p.append(("\(m) metadata (ink2)", c(t.ink2, card), 4.5))
        return p
    }

    @Test func everyExpertPairReadsAtItsFloorInBothModes() {
        let all = pairs(ThemeTokens.default.light, "light") + pairs(ThemeTokens.default.dark, "dark")
        let failing = all.filter { $0.1 < $0.2 }.map { "\($0.0) \(String(format: "%.2f", $0.1))" }
        #expect(failing.isEmpty, "under the floor → \(failing)")
        let lowestText = all.filter { $0.2 == 4.5 }.map(\.1).min()!
        #expect(String(format: "%.2f", lowestText) == "4.86", "lowest text pair \(lowestText)")
    }

    /// No filled badge and no off-palette teal: the verdict word is the ink, its hue only on the dot.
    @Test func theVerdictIsAnInkWordAfterADot() {
        for t in [ThemeTokens.default.light, ThemeTokens.default.dark] {
            #expect(ExpertColors.verdictText(t, .qualifiedPass) == t.ink)
            #expect(ExpertColors.verdictDot(t, .privateReview) == t.ok && ExpertColors.verdictDot(t, .qualifiedPass) == t.warning)
            #expect(ExpertColors.verdictDot(t, .leaks) == t.red && ExpertColors.verdictDot(t, nil) == t.ink2)
        }
    }
}
