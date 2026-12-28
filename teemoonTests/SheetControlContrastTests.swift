//
//  SheetControlContrastTests.swift
//  teemoonTests
//
//  A sheet's close and back controls on the rendered pixels (kit 0.2.0 `contrast.sheetControl`, WCAG 1.4.11, review + android
//  2026-12-02): the glyph reads 3:1 on its disc and on the sheet's ground; a disc under 1.5:1 on the ground is a surface
//  tone and needs no edge; one from 1.5 to 3 is neither and fails. The control is the leading button of the sheet's
//  navigation bar, found by its accessibility frame. Its disc is the most common colour inside that frame, its ground
//  the most common colour in a ring 24-32 px outside it (the glass
//  overhangs the frame), its glyph the pixel in the frame's middle half standing furthest
//  from the disc (after dropping the top 2%, as RenderedContrast.measure).
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

struct SheetControlReading: CustomStringConvertible {
    let label: String
    let glyph: UInt32, disc: UInt32, ground: UInt32
    var glyphDisc: Double { Self.r(glyph, disc) }
    var glyphGround: Double { Self.r(glyph, ground) }
    var discGround: Double { Self.r(disc, ground) }
    static func r(_ a: UInt32, _ b: UInt32) -> Double { RenderedContrast.ratio(RenderedContrast.luminance(a), RenderedContrast.luminance(b)) }

    static let floor = 3.0
    static let nearGround = 1.5

    /// The rule's breaches, empty when the control reads.
    var breaches: [String] {
        var out: [String] = []
        if glyphDisc < Self.floor - 0.005 { out.append("glyph/disc under 3") }
        if glyphGround < Self.floor - 0.005 { out.append("glyph/ground under 3") }
        if discGround >= Self.nearGround, discGround < Self.floor - 0.005 { out.append("disc/ground between 1.5 and 3") }
        return out
    }

    var description: String {
        String(format: "\"%@\" glyph/disc %.2f glyph/ground %.2f disc/ground %.2f (glyph %@ disc %@ ground %@)", label,
               glyphDisc, glyphGround, discGround, RenderedContrast.hex(glyph), RenderedContrast.hex(disc), RenderedContrast.hex(ground))
    }

    /// The leading button of the frame's navigation bar (a close, back or cancel control) and its reading.
    @MainActor static func read(_ frame: ContrastHost.Frame) -> (SheetControlReading, PixelBox)? {
        let bars = ContrastWalk.views(UINavigationBar.self, in: frame.window).map { $0.convert($0.bounds, to: frame.window) }
        let buttons = frame.nodes.filter { n in
            n.traits.contains(.button) && bars.contains { $0.contains(CGPoint(x: n.frame.midX, y: n.frame.midY)) }
        }
        guard let n = buttons.min(by: { $0.frame.minX < $1.frame.minX }) else { return nil }
        let px = ContrastPixels(frame.image)
        let s = ContrastHost.scale
        let f = PixelBox(x0: Int((n.frame.minX * s).rounded()), y0: Int((n.frame.minY * s).rounded()),
                         x1: Int((n.frame.maxX * s).rounded()), y1: Int((n.frame.maxY * s).rounded()))
        let disc = px.mode(f)
        var counts: [UInt32: Int] = [:]
        // The glass disc overhangs the accessibility frame by ~7 pt: the ground is read 12-16 pt out.
        let outer = px.clamp(f.inset(-32)), inner = f.inset(-24)
        for y in outer.y0..<outer.y1 { for x in outer.x0..<outer.x1
            where !(x >= inner.x0 && x < inner.x1 && y >= inner.y0 && y < inner.y1) { counts[px[x, y], default: 0] += 1 } }
        let ground = counts.max { $0.value < $1.value }?.key ?? disc
        let mid = PixelBox(x0: f.x0 + f.width / 4, y0: f.y0 + f.height / 4, x1: f.x1 - f.width / 4, y1: f.y1 - f.height / 4)
        let ld = RenderedContrast.luminance(disc)
        var inks: [(Double, UInt32)] = []
        for y in mid.y0..<mid.y1 { for x in mid.x0..<mid.x1 {
            let c = px[x, y]
            if RenderedContrast.channelDelta(c, disc) > 12 { inks.append((RenderedContrast.ratio(RenderedContrast.luminance(c), ld), c)) }
        } }
        inks.sort { $0.0 > $1.0 }
        let glyph = inks.isEmpty ? disc : inks[min(inks.count - 1, inks.count / 50)].1
        return (SheetControlReading(label: n.label, glyph: glyph, disc: disc, ground: ground), f)
    }
}

@MainActor
final class SheetControlContrastTests: SheetContrastCase {
    /// The glyph's core against the theme's ink, per channel (anti-aliasing and the glass's sheen stay under it).
    static let inkDelta = 24

    /// Every theme × light/dark × default and AX3: the sheet's leading bar control read and judged.
    /// `ownControl`: our button, so on a theme's own dark ground its glyph is the theme's ink (2026-12-02), within
    /// `inkDelta` per channel; the system's back control keeps the system's white.
    private func controls(_ sheet: String, modes: [Bool] = [false, true], sizes: [DynamicTypeSize] = SheetContrastCase.sizes,
                          ownControl: Bool = true,
                          _ make: (ContrastHost) -> ContrastHost.Frame) {
        var failed: [String] = []
        var lowGlyph = Double.infinity, highDisc = 0.0, count = 0, worstInk = 0
        for t in Themes.all { for dark in modes { for size in sizes {
            let h = ContrastHost(theme: t, dark: dark, size: size)
            let frame = make(h)
            guard let (r, box) = SheetControlReading.read(frame) else { failed.append("\(sheet) \(h.name): no bar control found"); continue }
            count += 1
            lowGlyph = min(lowGlyph, r.glyphDisc, r.glyphGround)
            highDisc = max(highDisc, r.discGround)
            print("[sheet-control] \(sheet) \(h.name): \(r)")
            // The system's back control: its glyph must read; its glass disc is system chrome (the maintainer's call, 2026-12-02).
            var breaches = ownControl ? r.breaches : r.breaches.filter { !$0.hasPrefix("disc/ground") }
            if ownControl, dark, !t.isDefault {
                let ink = t.tokens(dark: true).ink.hex, d = RenderedContrast.channelDelta(r.glyph, ink)
                worstInk = max(worstInk, d)
                print("[sheet-control-ink] \(sheet) \(h.name): glyph \(RenderedContrast.hex(r.glyph)) ink \(RenderedContrast.hex(ink)) delta \(d)")
                if d > Self.inkDelta { breaches.append("glyph \(RenderedContrast.hex(r.glyph)) is not the ink \(RenderedContrast.hex(ink))") }
            }
            if !breaches.isEmpty { failed.append("\(sheet) \(h.name): \(r) — \(breaches.joined(separator: ", "))") }
            if t.id == .pond, dark, size == .accessibility3, sheet.hasPrefix("where") { explain(frame, box, sheet: sheet, h) }
            save(frame, box, sheet: sheet, h)
        } } }
        ContrastHost.retire()
        print(String(format: "[sheet-control-summary] %@: %ld cases, lowest glyph %.2f:1, highest disc/ground %.2f:1, worst ink delta %ld", sheet, count,
                     lowGlyph.isFinite ? lowGlyph : 0, highDisc, worstInk))
        for line in failed { print("[sheet-control-miss] \(line)") }
        XCTAssertGreaterThan(count, 0, "\(sheet): no control read")
        XCTAssertTrue(failed.isEmpty, "\(failed.count) sheet controls under the rule:\n" + failed.joined(separator: "\n"))
    }

    /// The case that started this (pond dark AX3, "close" 1.65:1, #0F1B14 on #2F4238): the text sweep's runs on the
    /// control's node, and where the pixels darker than both the disc and the ground sit relative to its frame.
    private func explain(_ frame: ContrastHost.Frame, _ f: PixelBox, sheet: String, _ h: ContrastHost) {
        let (_, runs) = h.measure(frame, sheet: "explain-\(sheet)")
        let px = ContrastPixels(frame.image)
        let s = ContrastHost.scale
        let fr = f.rect(scale: s)
        for r in runs where r.rect.intersects(fr.insetBy(dx: -8, dy: -8)) {
            print(String(format: "[sheet-control-explain] %@ %@: text run %@ ; control frame %.1f,%.1f %.1f×%.1f", sheet, h.name,
                         r.description, fr.minX, fr.minY, fr.width, fr.height))
        }
        guard let r = SheetControlReading.read(frame)?.0 else { return }
        var box = PixelBox(x0: .max, y0: .max, x1: .min, y1: .min), n = 0, inFrame = 0
        let area = px.clamp(f.inset(-12))
        func below(_ c: UInt32, _ ref: UInt32) -> Bool { [16, 8, 0].allSatisfy { ((c >> $0) & 0xFF) < ((ref >> $0) & 0xFF) } }
        var colours: [UInt32: Int] = [:]
        for y in area.y0..<area.y1 { for x in area.x0..<area.x1 {
            let c = px[x, y]
            guard below(c, r.ground), below(c, r.disc) else { continue }
            n += 1; colours[c, default: 0] += 1
            if x >= f.x0, x < f.x1, y >= f.y0, y < f.y1 { inFrame += 1 }
            box = PixelBox(x0: min(box.x0, x), y0: min(box.y0, y), x1: max(box.x1, x + 1), y1: max(box.y1, y + 1))
        } }
        let top = colours.sorted { $0.value > $1.value }.prefix(5).map { "\(RenderedContrast.hex($0.key))×\($0.value)" }
        print("[sheet-control-explain] \(sheet) \(h.name): frame px \(f); \(n) px darker than disc and ground (\(inFrame) inside the frame), bbox \(box), top \(top)")
        // The row through the frame's middle and the column through its middle, every 2 px.
        let midY = (f.y0 + f.y1) / 2, midX = (f.x0 + f.x1) / 2
        let row = stride(from: max(0, f.x0 - 12), to: f.x1 + 12, by: 2).map { RenderedContrast.hex(px[$0, midY]) }
        let col = stride(from: max(0, f.y0 - 12), to: f.y1 + 12, by: 2).map { RenderedContrast.hex(px[midX, $0]) }
        print("[sheet-control-explain] row y=\(midY) from x=\(max(0, f.x0 - 12)): \(row.joined(separator: " "))")
        print("[sheet-control-explain] col x=\(midX) from y=\(max(0, f.y0 - 12)): \(col.joined(separator: " "))")
    }

    /// TEST_RUNNER_TEEMOON_CONTRAST_OUT=<dir>: the control and 16 px round it, ×4.
    private func save(_ frame: ContrastHost.Frame, _ f: PixelBox, sheet: String, _ h: ContrastHost) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_CONTRAST_OUT"].map({ URL(fileURLWithPath: $0) }),
              let cg = frame.image.cgImage else { return }
        let b = ContrastPixels(frame.image).clamp(f.inset(-16))
        guard let crop = cg.cropping(to: CGRect(x: b.x0, y: b.y0, width: b.width, height: b.height)) else { return }
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let size = CGSize(width: b.width * 4, height: b.height * 4)
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            ctx.cgContext.interpolationQuality = .none
            UIImage(cgImage: crop).draw(in: CGRect(origin: .zero, size: size))
        }
        let url = dir.appendingPathComponent("sheet-control/\(sheet)/\(h.name.replacingOccurrences(of: " ", with: "-")).png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
    }

    // MARK: the sheets with a close, back or cancel control

    func testWhereFirstRunClose() {
        controls("where-first-run") { h in h.host(WhereSheetView().environment(ProviderStore(inMemory: true)), height: 1000) }
    }

    func testWhereClose() { controls("where") { h in whereSetUp(h) } }

    func testSettingsClose() { controls("settings") { h in h.host(h.env(ControlSettingsHost(), h.container()), height: 1200) } }

    func testChatsClose() { controls("chats") { h in h.host(h.env(ControlListHost(), h.container())) } }

    func testSourcesClose() { controls("sources") { h in h.host(GroundingSourcesView(sources: Self.sources)) } }

    func testRenameCancel() {
        controls("rename") { h in
            let c = h.container()
            return h.host(h.env(RenameChatSheet(thread: thread("two days in lisbon", "Start in Alfama.", in: c, ago: 60)), c), settle: 8)
        }
    }

    // The ladder renders slowly (~10 s each): one appearance and size per test keeps each under the 5-minute allowance.
    func testTrustLadderCloseLight() { controls("trust-ladder", modes: [false], sizes: [.large]) { h in ladder(h) } }
    func testTrustLadderCloseLightAX3() { controls("trust-ladder", modes: [false], sizes: [.accessibility3]) { h in ladder(h) } }
    func testTrustLadderCloseDark() { controls("trust-ladder", modes: [true], sizes: [.large]) { h in ladder(h) } }
    func testTrustLadderCloseDarkAX3() { controls("trust-ladder", modes: [true], sizes: [.accessibility3]) { h in ladder(h) } }

    func testVerificationRunClose() {
        controls("verification-run") { h in h.host(h.env(NavigationStack { VerificationRunView() }, h.container()), height: 1000) }
    }

    /// A settings page pushed: its back control's glyph reads on every theme. Its glass disc (1.50-1.53:1 on themes' own
    /// dark grounds) is system chrome by the maintainer's call, 2026-12-02, and is not judged.
    func testAppearanceBack() {
        controls("appearance-back", ownControl: false) { h in
            h.host(h.env(NavigationStack {
                Color.clear.navigationTitle("settings")
                    .navigationDestination(isPresented: .constant(true)) { AppearanceSettingsView() }
            }, h.container()), height: 1000, settle: 9)
        }
    }
}

private struct ControlListHost: View {
    @FocusState var focused: Bool
    var body: some View { ChatsListView(currentThread: .constant(nil), isPromptFocused: $focused) }
}

private struct ControlSettingsHost: View {
    var body: some View {
        SettingsView(currentThread: .constant(nil), openToProviders: .constant(false), openToSearch: .constant(false))
    }
}

#endif
