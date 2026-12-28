//
//  ComposerPlaceholderTests.swift
//  teemoonTests
//
//  The composer's placeholder is a hint, not content (the maintainer, 2026-11-30: "is the message placeholder in composer too
//  visible? Shouldnt it be more dim?"). The maintainer's rule: about 3.1:1 over the composer's BARE fill, never under 3.0, never over
//  3.3, and always dimmer than ink2 (android 1ed70059 / 2794f62c, thePlaceholderIsAHint; values
//  the maintainer's evidence captures). It drew ink2 at 4.5:1 and up before. The words are
//  "ask anything" (WORDING GO 2026-11-30, review features/design-system.md ~174).
//  The shipping ChatComposer is hosted on the theme's plain ground at every theme × light/dark, drawn at 2×, and the
//  placeholder's stem pixels are measured against what the composer draws (light: the bare surface; dark: the glass).
//

#if os(iOS)

import SwiftUI
import UIKit
import XCTest
@testable import teemoon

final class ComposerPlaceholderPinnedTests: SheetContrastCase {
    private struct Host: View {
        let viewModel = ChatViewModel()
        let llm = ChatGeneration()
        @FocusState private var focused: Bool
        var body: some View {
            ChatComposer(viewModel: viewModel, isPromptFocused: $focused, onSend: {}).padding(16).environment(llm)
        }
    }

    private static func hex(_ c: LiftRGB) -> UInt32 {
        UInt32((c.r * 255).rounded()) << 16 | UInt32((c.g * 255).rounded()) << 8 | UInt32((c.b * 255).rounded())
    }

    private static func resolved(_ c: UIColor?, dark: Bool) -> UInt32? {
        guard let c else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return UInt32((r * 255).rounded()) << 16 | UInt32((g * 255).rounded()) << 8 | UInt32((b * 255).rounded())
    }

    /// The placeholder's stem colour (the commonest ink pixel: the antialiased edges spread, the stems repeat) is judged
    /// against what the composer draws under it: light's bare surface (android 2794f62c), dark's Liquid Glass (review
    /// 2026-12-01 keeps the glass; android's dark is its panel). The extreme-pixel measure is printed too; it reads ~8%
    /// over the stem in light.
    func testThePlaceholderIsAHint() throws {
        var failed: [String] = []
        for t in Themes.all { for dark in [false, true] {
            let c = t.tokens(dark: dark)
            let h = ContrastHost(theme: t, dark: dark, size: .large)
            let view = Host().frame(maxHeight: .infinity, alignment: .bottom).background(t.groundColor.ignoresSafeArea())
            let frame = h.host(h.env(view, h.container()), height: 300, sheet: false)
            let name = "\(t.id.rawValue) \(dark ? "dark" : "light")"
            let field = try XCTUnwrap(ContrastWalk.views(ComposerTextView.Field.self, in: frame.window).first, "\(name): no field")
            let label = try XCTUnwrap(field.subviews.compactMap { $0 as? UILabel }.first, "\(name): no placeholder label")
            if label.text != "ask anything" { failed.append("\(name): the placeholder reads \"\(label.text ?? "")\"") }
            XCTAssertFalse(label.isHidden, "\(name): the placeholder is hidden on an empty field")
            if Self.resolved(label.textColor, dark: dark) != Self.hex(c.placeholder) {
                failed.append("\(name): the placeholder is not drawn in the placeholder role")
            }

            let px = ContrastPixels(frame.image)
            let s = ContrastHost.scale
            let r = label.convert(CGRect(origin: .zero, size: label.intrinsicContentSize), to: frame.window)
            let box = PixelBox(x0: Int((r.minX * s).rounded(.down)) - 1, y0: Int((r.minY * s).rounded(.down)) - 1,
                               x1: Int((r.maxX * s).rounded(.up)) + 1, y1: Int((r.maxY * s).rounded(.up)) + 1)
            let m = try XCTUnwrap(RenderedContrast.measure(px, box, ring: 4), "\(name): nothing measured")
            XCTAssertGreaterThan(m.inkPixels, 50, "\(name): the placeholder drew no ink")
            var counts: [UInt32: Int] = [:]
            for y in box.y0..<box.y1 { for x in box.x0..<box.x1 where RenderedContrast.channelDelta(px[x, y], m.ground) > 12 {
                counts[px[x, y], default: 0] += 1
            } }
            let stem = try XCTUnwrap(counts.max { $0.value < $1.value }?.key, "\(name): no stem")
            // Dark is judged on the glass the values were solved on: a hosted drawHierarchy gets the plate under the
            // glass (about #202020 on 26.5) but not the glass as the screen composites it, so that ground is no measure.
            let solved = try XCTUnwrap(ThemeContrastTests.iosDarkGlass[t.id], "\(name): no solved glass")
            let fill = dark ? LiftRGB(hex: solved) : c.surface
            let ratio = LiftRGB.contrast(LiftRGB(hex: stem), fill), ink2 = LiftRGB.contrast(c.ink2, fill)
            print(String(format: "[placeholder] %@: %.2f:1 (stem %@ on %@), ink2 %.2f:1; extreme: %.2f:1 (%@ on %@)",
                         name, ratio, RenderedContrast.hex(stem), RenderedContrast.hex(Self.hex(fill)), ink2, m.ratio,
                         RenderedContrast.hex(m.glyph), RenderedContrast.hex(m.ground)))
            if ratio < 3.0 - 0.005 || ratio > 3.3 + 0.005 { failed.append(String(format: "%@: %.2f:1, outside 3.0-3.3", name, ratio)) }
            if ratio >= ink2 { failed.append(String(format: "%@: %.2f:1 is not dimmer than ink2's %.2f:1", name, ratio, ink2)) }
            // Light's composer is the bare surface (no glass), so the drawn ground must be it.
            if !dark, RenderedContrast.channelDelta(m.ground, Self.hex(fill)) > 2 {
                failed.append("\(name): the composer drew \(RenderedContrast.hex(m.ground)), not its surface")
            }
            // What the capture can pin: the stem is the placeholder role, opaque, so its ratio on the solved glass holds.
            // The system draws glyphs 3 to 5 steps off their colour, away from the ground: a plain UILabel in the same
            // capture does too, a solid patch is exact (iOS 26.5, 2026-12-27). So 6, not 4; the role itself is pinned above.
            if RenderedContrast.channelDelta(stem, Self.hex(c.placeholder)) > 6 {
                failed.append("\(name): the stem drew \(RenderedContrast.hex(stem)), not the placeholder role \(RenderedContrast.hex(Self.hex(c.placeholder)))")
            }
            // The plate under the glass occludes: never the bare theme ground showing through.
            if dark, RenderedContrast.channelDelta(m.ground, Self.hex(c.ground)) <= 2 {
                failed.append("\(name): the dark composer drew its bare ground \(RenderedContrast.hex(m.ground)), no plate")
            }
        } }
        ContrastHost.retire()
        XCTAssertTrue(failed.isEmpty, "\(failed.count) misses:\n" + failed.joined(separator: "\n"))
    }
}

#endif
