//
//  CharacterInkRowsTests.swift
//  teemoonTests
//
//  Every character's `ink` (the kit's character.ink, conformance/design/tokens.json) is the rows its art really draws.
//  Android's CharacterSeatKitTest found the objects (boat, ink drop, coconut) and three round-2 standers shipped 0…1.
//  Ink is the drawing's dark outline (luminance under 150 over white: JumpCharacterChatTests' test), never the soft
//  16% shadow halo around it; art with no dark outline (the moon's pale disc) counts every row with alpha > 0.
//

#if os(iOS)
import Testing
import UIKit
@testable import teemoon

@MainActor
struct CharacterInkRowsTests {
    /// The kit rounds to 0.01; a 512 px raster adds 0.002.
    static let tolerance: CGFloat = 0.012
    static let side = 512

    /// The asset's ink rows as fractions of its height: (first row, one past the last row) / side.
    static func measuredInk(_ asset: String) throws -> ClosedRange<CGFloat> {
        let image = try #require(UIImage(named: asset), "\(asset) is not in the bundle")
        let n = side
        var data = [UInt8](repeating: 0, count: n * n * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(n)); ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            image.draw(in: CGRect(x: 0, y: 0, width: n, height: n))
            UIGraphicsPopContext()
        }
        func rows(_ hit: (Int) -> Bool) -> ClosedRange<Int>? {
            var lo = Int.max, hi = Int.min
            for y in 0..<n where (0..<n).contains(where: { hit((y * n + $0) * 4) }) { lo = min(lo, y); hi = max(hi, y) }
            return lo <= hi ? lo...hi : nil
        }
        let dark = rows { i in
            let a = Int(data[i + 3])   // premultiplied over white: c + (255 − a)
            let lum = ((Int(data[i]) + 255 - a) * 299 + (Int(data[i + 1]) + 255 - a) * 587 + (Int(data[i + 2]) + 255 - a) * 114) / 1000
            return lum < 150
        }
        let r = try #require(dark ?? rows { data[$0 + 3] > 0 }, "\(asset) draws nothing")
        return CGFloat(r.lowerBound) / CGFloat(n)...CGFloat(r.upperBound + 1) / CGFloat(n)
    }

    @Test func everyCharactersInkIsItsArt() throws {
        var wrong: [String] = []
        for theme in Themes.all {
            guard let c = theme.jumpCharacter else { continue }
            let m = try Self.measuredInk(c.asset)
            let line = String(format: "%@ %@: kit %.3f…%.3f, art %.4f…%.4f", theme.id.label, c.asset,
                              c.ink.lowerBound, c.ink.upperBound, m.lowerBound, m.upperBound)
            print("[ink] \(line)")
            if abs(m.lowerBound - c.ink.lowerBound) > Self.tolerance || abs(m.upperBound - c.ink.upperBound) > Self.tolerance {
                wrong.append(line)
            }
        }
        #expect(wrong.isEmpty, "character.ink is not the art:\n\(wrong.joined(separator: "\n"))")
    }

    /// The measure itself: the moon's disc is r 11 of 32, centred.
    @Test func measuresTheMoonsDisc() throws {
        let m = try Self.measuredInk("JumpMoon")
        #expect(abs(m.lowerBound - 0.15625) < 0.003 && abs(m.upperBound - 0.84375) < 0.003, "moon measured \(m)")
    }
}
#endif
