//
//  OffPanelTests.swift
//  teemoonTests
//
//  the maintainer's iPhone (coconut can, dark, pm 2026-11-30 18:20: "Sources look blank"). The sources sheet opens from a chip
//  inside a reply panel and inherited the panel's environment: its near-black ink and its light scheme, over the app's
//  dark sheet. Only the favicon letters showed. Presented content takes the app's surface back (OffPanel).
//

#if os(iOS)

import XCTest
import SwiftUI
@testable import teemoon

@MainActor
final class OffPanelTests: XCTestCase {
    private let sources = [
        GroundingSource(url: "https://github.com/a/plinth", domain: "github.com", title: "Plinth",
                        snippet: "A Plinth fund is a NEAR contract on an account with a long description line"),
        GroundingSource(url: "https://github.com/b/credster", domain: "github.com", title: "Credster",
                        snippet: "Credster is a market on NEAR for spare AI inference with more words here"),
    ]

    /// Bright pixels (light text) in the presented sheet, presented from `onPanel` or from a plain row, in dark.
    private func lightInk(onPanel: Bool) throws -> Int {
        let poster = try XCTUnwrap(PosterStyle.can as PosterStyle?)
        let white = (0..<4).first { poster.panel($0).fill.luminance > 0.5 } ?? 1
        let chip = SourceStackChipView(sources: sources, presented: true)
        let root: AnyView = onPanel
            ? AnyView(CanReplyPanel(poster: poster, index: white, finePrint: nil) { chip })
            : AnyView(chip)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: root.environment(\.theme, Themes.coconutCan))
        window.makeKeyAndVisible()
        defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true }
        var sheet: UIView?
        for _ in 0..<30 where sheet == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            sheet = window.rootViewController?.presentedViewController?.view
        }
        let view = try XCTUnwrap(sheet, "the sources sheet never presented")
        for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        let img = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
        let cg = try XCTUnwrap(img.cgImage)
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var n = 0
        for i in stride(from: 0, to: px.count, by: 4) where Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2]) > 3 * 170 { n += 1 }
        return n
    }

    /// From a panel the sheet reads as it does from a plain row: its text the app's light ink in dark.
    func testTheSourcesSheetFromAPanelReadsAsFromAPlainRow() throws {
        let plain = try lightInk(onPanel: false)
        let panel = try lightInk(onPanel: true)
        XCTAssertGreaterThan(plain, 2_000, "the control sheet shows light text")
        XCTAssertGreaterThan(Double(panel), Double(plain) * 0.7, "from the panel: \(panel) light pixels vs \(plain)")
    }
}

#endif
