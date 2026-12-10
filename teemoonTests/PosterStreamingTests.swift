//
//  PosterStreamingTests.swift
//  teemoonTests
//
//  1.2.0. the maintainer via pm 2026-11-30: "Coconut theme renders and streams in plain
//  text then changes the color and theme after its done streaming." A streaming reply sits on the panel it will land
//  on from the first token: same fill, same lead, same enlarged numbers, same height. Landing re-colours and
//  re-lays-out nothing. A theme without a poster streams exactly as before.
//

#if os(iOS)
import SwiftData
import SwiftUI
import XCTest
@testable import teemoon

@MainActor
final class PosterStreamingTests: XCTestCase {
    private let width: CGFloat = 393
    private static var keep: [ModelContainer] = []

    /// A lead that fits, then one body paragraph with digit runs on every line (the panel's number ink).
    private let reply = "Dried chickpeas need a soak first. Soak them for 8 hours, then simmer 45 minutes in 3 cups of "
        + "water with 1 bay leaf, 2 garlic cloves and 10 g of salt, and they keep for 4 days."

    private func styled(_ v: some View, poster: PosterStyle?) -> some View {
        let theme = poster == nil ? ThemeTokens.default : Themes.coconutCan
        return v.environment(\.posterStyle, poster).environment(\.theme, theme).chatTextualStyles()
            .frame(width: width)
    }

    private func streamRow(_ text: String, poster: PosterStyle?, replyIndex: Int = 0) -> some View {
        let llm = ChatGeneration()
        llm.output = text
        return styled(StreamingMessageView(replyIndex: replyIndex).environment(llm).transcriptRowPadding(), poster: poster)
    }

    private func landedRow(_ text: String, poster: PosterStyle?, replyIndex: Int = 0) -> some View {
        let c = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                    configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c)
        let t = ChatThread(); c.mainContext.insert(t)
        let m = Message(role: .assistant, content: text, thread: t); m.timestamp = Date()
        c.mainContext.insert(m)
        return styled(MessageView(message: m, isLLMRunning: false, replyIndex: replyIndex).transcriptRowPadding(), poster: poster)
    }

    private struct Shot {
        let height: CGFloat
        let pixels: [UInt32]
        let w: Int, h: Int
        let image: UIImage
        func at(_ x: Int, _ y: Int) -> UInt32 { pixels[y * w + x] }
    }

    /// Settled in a window (the pacer reveals, Textual applies its spacing), then drawn at 1×. Under the stall chip's 3 s.
    private func shoot(_ view: some View) -> Shot {
        let host = UIHostingController(rootView: AnyView(view))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 900))
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<24 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        let height = host.sizeThatFits(in: CGSize(width: width, height: 2_000)).height
        // the window fits the row: a hosting controller centres a shorter view in its frame
        window.frame.size.height = height.rounded(.up)
        for _ in 0..<4 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        let w = Int(width), h = Int(height.rounded(.up))
        var pixels = [UInt32](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            window.layer.render(in: ctx)
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { window.layer.render(in: $0.cgContext) }
        window.isHidden = true
        return Shot(height: height, pixels: pixels, w: w, h: h, image: image)
    }

    /// Pixels within a few levels of `c` per channel (the render's colour conversion rounds).
    private func count(_ s: Shot, _ c: LiftRGB, rows: Range<Int>) -> Int {
        let want = [Int((c.hex >> 16) & 0xFF), Int((c.hex >> 8) & 0xFF), Int(c.hex & 0xFF)]
        var n = 0
        for y in rows where y < s.h {
            for x in 0..<s.w {
                let p = s.at(x, y).bigEndian
                let got = [Int((p >> 24) & 0xFF), Int((p >> 16) & 0xFF), Int((p >> 8) & 0xFF)]
                if zip(got, want).allSatisfy({ abs($0 - $1) <= 8 }) { n += 1 }
            }
        }
        return n
    }

    /// The streaming row and the landed row of the same text: the same panel, the same lead, the same big numbers,
    /// the same height. Compared pixel for pixel above the fine print (whose clock reads the landing time).
    func testAStreamingReplyIsOnItsLandedPanelFromTheStart() throws {
        _ = ThemeFont.registerBundled()
        let can = try XCTUnwrap(Themes.coconutCan.poster)
        XCTAssertNotNil(PosterMeasure.lead(reply, font: can.font, size: 17 * can.leadScale, width: width - 48 - 20),
                        "the fixture must have a lead")
        for index in [0, 1] {
            let panel = can.panel(index)
            let stream = shoot(streamRow(reply, poster: can, replyIndex: index))
            let landed = shoot(landedRow(reply, poster: can, replyIndex: index))
            let all = 0..<landed.h
            let fillL = count(landed, panel.fill, rows: all), fillS = count(stream, panel.fill, rows: all)
            XCTAssertGreaterThan(fillL, landed.w * landed.h / 3,
                                 "panel \(index): the landed row is on its panel; at its centre \(String(landed.at(landed.w / 2, 4).bigEndian, radix: 16))")
            XCTAssertEqual(Double(fillS), Double(fillL), accuracy: Double(fillL) * 0.02,
                           "panel \(index): the streaming row's panel fill (\(fillS) px) vs the landed row's (\(fillL) px)")
            // the body half: below the lead, only the enlarged numbers take the number ink
            let body = (landed.h / 2)..<(landed.h - 24)
            XCTAssertGreaterThan(count(stream, panel.number, rows: body), 40, "panel \(index): the stream's numbers are in the number ink")
            XCTAssertEqual(stream.height, landed.height, accuracy: 1, "panel \(index): landing changes the height")
            let compared = 0..<(min(stream.h, landed.h) - 24)
            var differ = 0
            for y in compared { for x in 0..<landed.w where stream.at(x, y) != landed.at(x, y) { differ += 1 } }
            XCTAssertLessThan(Double(differ) / Double(compared.count * landed.w), 0.005,
                              "panel \(index): \(differ) px change at landing (lead, inks or numbers differ)")
        }
    }

    /// A frame mid-stream, beside the landed row, into TEEMOON_RENDER_OUT/poster-stream/ (a look, not a check).
    func testRenderAMidStreamFrame() throws {
        let path = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"]
        try XCTSkipUnless(path != nil, "a render tool, not a test: set TEEMOON_RENDER_OUT")
        let out = URL(fileURLWithPath: path!)
        _ = ThemeFont.registerBundled()
        let can = try XCTUnwrap(Themes.coconutCan.poster)
        let dir = out.appendingPathComponent("poster-stream")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, n) in [("1-before-the-first-sentence", 24), ("2-lead-set", 60), ("3-mid-body", 140)] {
            try shoot(streamRow(String(reply.prefix(n)), poster: can, replyIndex: 1)).image.pngData()?
                .write(to: dir.appendingPathComponent("\(name).png"))
        }
        try shoot(landedRow(reply, poster: can, replyIndex: 1)).image.pngData()?.write(to: dir.appendingPathComponent("4-landed.png"))
    }

    /// The landed row's FIRST measurement already has the lead: no frame without it (no jump at landing).
    func testTheLandedRowsFirstMeasureHasTheLead() throws {
        _ = ThemeFont.registerBundled()
        let can = try XCTUnwrap(Themes.coconutCan.poster)
        func firstMeasure() -> CGFloat {
            UIHostingController(rootView: AnyView(landedRow(reply, poster: can))).sizeThatFits(in: CGSize(width: width, height: 2_000)).height
        }
        CanPanelWidth.last = 0
        let blind = firstMeasure()
        _ = shoot(streamRow(reply, poster: can))
        let first = firstMeasure()
        let lead = try XCTUnwrap(PosterMeasure.lead(reply, font: can.font, size: can.leadSize(1), width: width - 48 - 20))
        let leadHeight = UIHostingController(rootView: CanLeadLine(text: lead.lead, size: can.leadSize(1), panel: can.panel(0), poster: can)
            .frame(width: width - 48 - 20)).sizeThatFits(in: CGSize(width: width - 48 - 20, height: 2_000)).height
        // Textual's first measure is short of its settled one on every row (StructuredTextMeasurementTests); the lead is not
        XCTAssertGreaterThan(first - blind, leadHeight * 0.8,
                             "the landed row's first layout has no lead: \(first) pt vs \(blind) pt without one; the lead is \(leadHeight) pt")
    }

    /// No poster: the stream draws what it always drew, the answer's markdown in the row, nothing round it.
    func testAThemeWithoutAPosterStreamsAsBefore() {
        let stream = shoot(streamRow(reply, poster: nil))
        let before = shoot(styled(StreamingMarkdownView(content: reply).frame(maxWidth: .infinity, alignment: .leading)
            .transcriptRowPadding(), poster: nil))
        XCTAssertEqual(stream.height, before.height, accuracy: 0.5)
        XCTAssertEqual(stream.pixels, before.pixels, "a theme without a poster streams differently")
    }
}
#endif
