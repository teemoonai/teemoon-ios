//
//  ActivityChipFitTests.swift
//  teemoonTests
//
//  protects: the activity chip's text never draws past the chip's edge, in any state, at any text size, on the
//  narrowest phone (1.2.2: the maintainer saw "waiting for near.ai…" run past the chip, 2026-12-17).
//
//  The chip was a Capsule around a Text with no line policy. On a 343 pt row (375 pt SE minus the row's 16 pt
//  margins) a label that wraps — "preparing the model for images… this happens once", or "waiting for near.ai… 12s"
//  at an accessibility size — makes the capsule tall, its ends become half-circles as tall as the chip, and the
//  first and last line's corners land outside them, on the transcript.
//
//  Measured in pixels on white, implementation-neutral: the chip's fill is a light grey, its lettering darker. A
//  lettering pixel touching pure white is lettering outside the fill.
//

#if os(iOS)

import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class ActivityChipFitTests: XCTestCase {
    /// The SE (375 pt) minus `.padding()` on the transcript row.
    static let row: CGFloat = 375 - 32
    static let scale: CGFloat = 2
    static let margin: CGFloat = 20
    /// Evidence stills (not asserted); ACTIVITY_CHIP_OUT overrides.
    static var out: String {
        ProcessInfo.processInfo.environment["ACTIVITY_CHIP_OUT"] ?? NSTemporaryDirectory() + "activity-chip-fit"
    }

    typealias State = GenerationActivityChipView.ActivityState

    /// Every state the chip has, with its shortest and longest realistic text.
    static let cases: [(name: String, state: State, elapsed: TimeInterval?)] = [
        ("thinking", .thinking, nil),
        ("thinking-125s", .thinking, 125),
        ("thinking-harder", .thinkingHarder, nil),
        ("thinking-harder-125s", .thinkingHarder, 125),
        ("searching", .searching, 3),
        ("sources-1", .sourcesFound(1), 3),
        ("sources-12", .sourcesFound(12), 3),
        ("waiting-near-ai", .waitingForProvider("near.ai"), nil),
        ("waiting-near-ai-5s", .waitingForProvider("near.ai"), 5),
        ("waiting-near-ai-305s", .waitingForProvider("near.ai"), 305),
        // canonicalName falls back to the user's own label for an endpoint with no preset
        ("waiting-long-name-305s", .waitingForProvider("studio mac mini ollama on the home lan"), 305),
        ("loading-model", .loadingModel(EngineLoadLine.loading), 4),
        ("preparing-for-images", .loadingModel(EngineLoadLine.preparingForImages), 4),
        ("waiting-for-verification", .waitingForVerification, 2),
    ]

    private func render(_ c: (name: String, state: State, elapsed: TimeInterval?), size: DynamicTypeSize)
        throws -> (px: [UInt8], w: Int, h: Int, image: UIImage) {
        let chip = GenerationActivityChipView(state: c.state, elapsedTime: c.elapsed)
            .frame(maxWidth: Self.row, alignment: .leading)
            .padding(Self.margin)
            .background(Color.white)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: chip)
        r.proposedSize = ProposedViewSize(width: Self.row + 2 * Self.margin, height: nil)
        r.scale = Self.scale
        let cg = try XCTUnwrap(r.cgImage)
        let (w, h) = (cg.width, cg.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, w, h, UIImage(cgImage: cg))
    }

    /// Lettering pixels with pure white next to them: text drawn outside the chip's fill.
    private func strayInk(_ c: (name: String, state: State, elapsed: TimeInterval?), size: DynamicTypeSize,
                          save: String) throws -> (stray: Int, lines: String) {
        let img = try render(c, size: size)
        try? img.image.pngData()?.write(to: URL(fileURLWithPath: save))
        func luma(_ x: Int, _ y: Int) -> Int {
            let i = (y * img.w + x) * 4
            return (Int(img.px[i]) * 299 + Int(img.px[i + 1]) * 587 + Int(img.px[i + 2]) * 114) / 1000
        }
        // the chip's bounding box, and its fill sampled in the top padding at the middle
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        for y in 0..<img.h { for x in 0..<img.w where luma(x, y) < 252 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        XCTAssertLessThan(minX, maxX, "\(c.name): nothing drawn")
        let fill = luma((minX + maxX) / 2, minY + Int(2 * Self.scale))
        let ink = fill - 20
        var stray = 0
        for y in 1..<(img.h - 1) { for x in 1..<(img.w - 1) where luma(x, y) < ink {
            var touchesWhite = false
            for dy in -1...1 { for dx in -1...1 where luma(x + dx, y + dy) >= 252 { touchesWhite = true } }
            if touchesWhite { stray += 1 }
        } }
        let box = "\(Int(CGFloat(maxX - minX + 1) / Self.scale))×\(Int(CGFloat(maxY - minY + 1) / Self.scale)) pt"
        return (stray, box)
    }

    private func check(_ size: DynamicTypeSize, label: String) throws {
        let dir = "\(Self.out)/\(label)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var failures: [String] = []
        for c in Self.cases {
            let text = GenerationActivityChipView.label(for: c.state, elapsed: c.elapsed)
            let r = try strayInk(c, size: size, save: "\(dir)/\(c.name).png")
            print("CHIP \(label) \(c.name) \"\(text)\": chip \(r.lines), \(r.stray) px of text outside it")
            if r.stray > 0 { failures.append("\(label) \(c.name): \"\(text)\" draws \(r.stray) px outside the chip (\(r.lines))") }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testEveryStateFitsItsChipOnTheSEAtTheDefaultSize() throws { try check(.large, label: "se-default") }

    func testEveryStateFitsItsChipOnTheSEAtTheLargestText() throws { try check(.accessibility5, label: "se-largest") }
}

#endif
