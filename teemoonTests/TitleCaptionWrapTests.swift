//
//  TitleCaptionWrapTests.swift
//  teemoonTests
//
//  The title pill's trust caption is never cut short on the narrowest phone (375 pt, the SE). Android read
//  "encrypted · hardware not co…" at its largest text. The pill caps its text at TitlePill.largestTextSize (.large,
//  measured in the SE's bar, pm 2026-12-05), so every larger setting draws the cap. A caption that does not fit one line
//  wraps to a second inside the pill, which grows.
//
//  Measured in pixels: the lines the pill draws (rows the lettering changes against the same block with the lettering
//  hidden) against the lines the caption needs alone at the same font and the pill's text width.
//

#if os(iOS)

import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class TitleCaptionWrapTests: XCTestCase {
    static let phone: CGFloat = 375
    static let scale: CGFloat = 2
    /// Evidence stills (not asserted); TITLE_CAPTION_OUT overrides.
    static var out: String {
        ProcessInfo.processInfo.environment["TITLE_CAPTION_OUT"] ?? NSTemporaryDirectory() + "title-caption-wrap"
    }

    struct Case {
        let name: String
        let state: AttestationState
        var hardFailure = false
        var hardwareUnconfirmed = false
        var mismatch = 0
    }

    /// Every caption the pill can show, the longest first.
    static let cases: [Case] = [
        Case(name: "hard-block", state: .degraded, hardFailure: true),
        Case(name: "hardware-not-confirmed", state: .degraded, hardwareUnconfirmed: true),
        Case(name: "not-e2ee", state: .degraded),
        Case(name: "mismatch", state: .ok, mismatch: 1),
        Case(name: "verified", state: .ok),
        Case(name: "verifying", state: .verifying),
    ]

    private func block(_ c: Case, hidden: Bool) -> some View {
        E2EETitleBlock(title: "two days in lisbon", state: c.state, isHardFailure: c.hardFailure,
                       hardwareUnconfirmedButSealed: c.hardwareUnconfirmed, mismatchCount: c.mismatch,
                       showsModel: false, slotWidth: ChatTitleSlot.width(bar: Self.phone))
            .environment(\.chatTitleLetteringHidden, hidden)
    }

    private func render(_ view: some View, size: DynamicTypeSize) throws -> (px: [UInt8], w: Int, h: Int, image: UIImage) {
        let r = ImageRenderer(content: view.environment(\.dynamicTypeSize, size).environment(\.colorScheme, .light)
            .frame(width: Self.phone).padding(.vertical, 8).background(Color.white))
        r.scale = Self.scale
        let cg = try XCTUnwrap(r.cgImage)
        let (w, h) = (cg.width, cg.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, w, h, UIImage(cgImage: cg))
    }

    /// The first and last rows where the lettering changes the block (its lock, title and caption), in points.
    private func letteringExtent(_ c: Case, size: DynamicTypeSize, save: String? = nil) throws -> CGFloat {
        let a = try render(block(c, hidden: false), size: size), b = try render(block(c, hidden: true), size: size)
        if let save { try a.image.pngData()?.write(to: URL(fileURLWithPath: save)) }
        var lo = Int.max, hi = Int.min
        for y in 0..<a.h {
            rows: for x in 0..<a.w {
                let i = (y * a.w + x) * 4
                for ch in 0..<3 where abs(Int(a.px[i + ch]) - Int(b.px[i + ch])) > 60 { lo = min(lo, y); hi = max(hi, y); break rows }
            }
        }
        XCTAssertLessThanOrEqual(lo, hi, "\(c.name): no lettering drawn")
        return CGFloat(hi - lo + 1) / Self.scale
    }

    private func captionHeight(_ text: String, weight: Font.Weight, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
        UIHostingController(rootView: Text(text).scaledFont(size: 11, weight: weight).lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true).environment(\.dynamicTypeSize, size))
            .sizeThatFits(in: CGSize(width: width, height: .infinity)).height
    }

    private func check(_ setting: DynamicTypeSize, label: String) throws {
        // the block is rendered at the phone's setting; it draws, and so is measured against, the capped size
        let size = min(setting, TitlePill.largestTextSize)
        let dir = "\(Self.out)/\(label)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let slot = try XCTUnwrap(ChatTitleSlot.width(bar: Self.phone))
        let textWidth = slot - 2 * TitlePill.sidePadding
        // one caption line, and the block drawing a one-line caption ("verifying…")
        let line = captionHeight("verifying\u{2026}", weight: .regular, width: .infinity, size: size)
        let reference = try letteringExtent(Self.cases.last!, size: setting)
        var failures: [String] = []
        for c in Self.cases {
            let mode = PosterTrust.chipMode(state: c.state, provider: nil, isHardFailure: c.hardFailure,
                                            hardwareUnconfirmedButSealed: c.hardwareUnconfirmed, mismatchCount: c.mismatch)
            let caption = TrustVerdict.chipCaption(mode: mode, state: c.state, hardwareUnconfirmedButSealed: c.hardwareUnconfirmed)
            let alert = mode == .hardBlock || mode == .mismatch || mode == .softDegrade
            let weight: Font.Weight = alert ? .semibold : .regular
            let ideal = UIHostingController(rootView: Text(caption).scaledFont(size: 11, weight: weight).lineLimit(1)
                .fixedSize().environment(\.dynamicTypeSize, size)).sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
            let needs = Int((captionHeight(caption, weight: weight, width: textWidth, size: size) / line).rounded())
            let extent = try letteringExtent(c, size: setting, save: "\(dir)/\(c.name).png")
            let drawn = 1 + Int(((extent - reference) / line).rounded())
            print("CAPTION \(label) \(c.name) \"\(caption)\": ideal \(Int(ideal.rounded())) pt in \(Int(textWidth)) pt; needs \(needs) line(s), the pill draws \(drawn) (lettering \(Int(extent)) pt, one-line \(Int(reference)) pt, line \(Int(line)) pt)")
            if drawn < needs {
                failures.append("\(label) \(c.name): \"\(caption)\" is \(Int(ideal.rounded())) pt in \(Int(textWidth)) pt, needs \(needs) line(s), the pill draws \(drawn): truncated")
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testTheCaptionIsWholeOnTheSEAtTheDefaultSize() throws { try check(.large, label: "se-default") }

    /// The largest setting: the pill draws its cap, and the caption is still whole.
    func testTheCaptionIsWholeOnTheSEAtTheLargestText() throws { try check(.accessibility5, label: "se-largest") }

    /// One step past the cap draws exactly what the cap draws.
    func testThePillStopsGrowingAtItsCap() throws {
        let c = Self.cases.first!
        let atCap = try letteringExtent(c, size: TitlePill.largestTextSize)
        for setting in [DynamicTypeSize.xLarge, .xxxLarge, .accessibility3, .accessibility5] {
            XCTAssertEqual(try letteringExtent(c, size: setting), atCap, "\(setting) draws past the cap")
        }
    }
}

#endif
