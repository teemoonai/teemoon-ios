//
//  ReadyNoticeOfferRenderTests.swift
//  teemoonTests
//
//  The offer card floats over the transcript (no shelf behind the composer on iOS). A see-through fill showed a "("
//  from the reply behind it past the card's left edge (Mac run, 2026-12-19). The card's fill must not depend on what is
//  behind it, light and dark. TEEMOON_RENDER_OUT=<dir> also writes the four renders as PNGs for review.
//

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import teemoon

@MainActor
struct ReadyNoticeOfferRenderTests {
    private func render(over backdrop: Color, dark: Bool) throws -> UIImage {
        let view = ReadyNoticeOffer(onAllow: {}, onNotNow: {})
            .frame(width: 370)
            .background(backdrop)
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try #require(renderer.uiImage)
    }

    private func pixel(_ image: UIImage, x: Int, y: Int) throws -> [UInt8] {
        let cg = try #require(image.cgImage)
        var rgba = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
        return rgba
    }

    @Test(arguments: [false, true])
    func theCardIsOpaqueOverWhateverIsBehindIt(dark: Bool) throws {
        let onRed = try render(over: .red, dark: dark), onBlue = try render(over: .blue, dark: dark)
        let h = try #require(onRed.cgImage).height
        // Inside the card's left padding at mid-height (x 6 px = 3 pt, inside the 12 pt padding and past the corner).
        for (x, y) in [(6, h / 2), (6, h / 2 - 4), (6, h / 2 + 4)] {
            let a = try pixel(onRed, x: x, y: y), b = try pixel(onBlue, x: x, y: y)
            #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "the backdrop shows through at \(x),\(y): \(a) vs \(b)")
        }
        if let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("ready-offer-\(dark ? "dark" : "light").png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try render(over: Color(.systemBackground), dark: dark).pngData()?.write(to: url)
        }
    }
}
#endif
