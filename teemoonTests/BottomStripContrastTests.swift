//
//  BottomStripContrastTests.swift
//  teemoonTests
//
//  The strip under the composer (the maintainer via pm 2026-12-05, "Match": Claude iOS's strip keeps ~0.10 of the text's
//  contrast, heavily blurred: shapes, not words). Replaces the 2026-12-04 "blurred but readable, ≥ 0.45" margin.
//  Measured in pixels (drawHierarchy) on the shipping ChatView: plain text and an all-link reply, teemoon dark and
//  nap cat light. Contrast kept = the text's largest RGB distance from the ground in the strip, against the same text
//  unbanded (bands hidden): (ground − darkest text pixel) / (ground − text on the plain ground). Above the composer the
//  text stays untouched and no band starts at the composer's top.
//
//  drawHierarchy does not show the blur's radius (2 to 8 pt read the same, 2026-12-05) nor the system's bottom edge
//  effect: the contrast here is the wash's. The radius is ChatFadeBandTests' and the simulator stills'.
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class BottomStripContrastTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private let width: CGFloat = 402
    private let k = 2
    private var markedSeen: [String] = []

    /// Claude's strip keeps ~0.10 (darkest 222 on a ~247 ground, 2026-12-03 reference); ours may keep at most this.
    static let keptAtMost = 0.12
    /// Fine detail left in the strip against the unbanded text: words can't be read.
    static let sharpAtMost = 0.05
    /// Above the composer nothing covers the text.
    static let untouchedAtLeast = 0.99
    /// A band's own row-mean change on the ground (luma levels) at the composer's top, outside the panel.
    static let stepAtMost = 1.0

    override func setUp() {
        super.setUp()
        TrustPresence.shared.count = 0
        for n in IncidentNotice.all(.shared, now: Date()) where !IncidentSheetSeen.shared.isSeen(n) {
            IncidentSheetSeen.shared.markSeen(n)
            markedSeen.append(IncidentSheetSeen.key(n))
        }
    }

    override func tearDown() {
        TrustPresence.shared.count = 0
        for key in markedSeen { UserDefaults.standard.removeObject(forKey: key) }
        markedSeen = []
        super.tearDown()
    }

    private static let plain = String(repeating: "start in alfama, then walk down to the river and take the tram. ", count: 42)
    private static let links = String(repeating: "[the river tram](https://example.com/tram) ", count: 90)

    private func chat(theme: ThemeTokens, reply: String) -> some View {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let t = ChatThread(); t.title = "two days in lisbon"; container.mainContext.insert(t)
        for i in 0..<3 {
            for (j, role) in [Role.user, .assistant].enumerated() {
                let m = Message(role: role, content: role == .user ? "two days in lisbon?" : reply, thread: t)
                m.timestamp = Date().addingTimeInterval(Double(i * 2 + j - 1000)); container.mainContext.insert(m)
            }
        }
        let store = previewStore()
        let suite = "bottom-strip-contrast"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        return MascotChatHost(thread: t)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
            .modifier(LiftInk()).tint(theme.accentColor).environment(\.theme, theme)
    }

    private func pump(_ window: UIWindow, _ n: Int = 6) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    }

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    /// sRGB, `k` px a point.
    private struct RGB { let v: [Double]; let w: Int; let h: Int }

    private func rgb(_ window: UIWindow) -> RGB {
        let w = Int(window.bounds.width) * k, h = Int(window.bounds.height) * k
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: CGFloat(k), y: -CGFloat(k))
            UIGraphicsPushContext(ctx)
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            UIGraphicsPopContext()
        }
        var v = [Double](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { for c in 0..<3 { v[i * 3 + c] = Double(data[i * 4 + c]) } }
        return RGB(v: v, w: w, h: h)
    }

    private func px(_ xs: Range<CGFloat>, _ ys: Range<CGFloat>, _ p: RGB) -> [Int] {
        let x0 = max(Int(xs.lowerBound) * k, 1), x1 = min(Int(xs.upperBound) * k, p.w - 1)
        let y0 = max(Int(ys.lowerBound * CGFloat(k)), 1), y1 = min(Int(ys.upperBound * CGFloat(k)), p.h - 1)
        guard x1 > x0, y1 > y0 else { return [] }
        return (y0..<y1).flatMap { y in (x0..<x1).map { y * p.w + $0 } }
    }

    /// Largest RGB distance between `a` and `b` (the text and its ground) over the zone.
    private func maxDistance(_ a: RGB, _ b: RGB, xs: Range<CGFloat>, ys: Range<CGFloat>) -> Double {
        px(xs, ys, a).reduce(0.0) { m, i in
            let d = (0..<3).reduce(0.0) { s, c in let e = a.v[i * 3 + c] - b.v[i * 3 + c]; return s + e * e }
            return max(m, d.squareRoot())
        }
    }

    /// Variance of the 4-neighbour Laplacian of the luma of `a − b` over the zone.
    private func lapVar(_ a: RGB, _ b: RGB, xs: Range<CGFloat>, ys: Range<CGFloat>) -> Double {
        func l(_ i: Int) -> Double {
            0.299 * (a.v[i * 3] - b.v[i * 3]) + 0.587 * (a.v[i * 3 + 1] - b.v[i * 3 + 1]) + 0.114 * (a.v[i * 3 + 2] - b.v[i * 3 + 2])
        }
        var s = 0.0, s2 = 0.0, n = 0.0
        for i in px(xs, ys, a) {
            let v = 4 * l(i) - l(i - 1) - l(i + 1) - l(i - a.w) - l(i + a.w)
            s += v; s2 += v * v; n += 1
        }
        return n > 0 ? s2 / n - (s / n) * (s / n) : 0
    }

    private func rowMeanLuma(_ p: RGB, y: CGFloat, xs: Range<CGFloat>) -> Double {
        let row = min(max(Int(y * CGFloat(k)), 0), p.h - 1)
        let x0 = max(Int(xs.lowerBound) * k, 0), x1 = min(Int(xs.upperBound) * k, p.w)
        guard x1 > x0 else { return 0 }
        var s = 0.0
        for x in x0..<x1 { let i = (row * p.w + x) * 3; s += 0.299 * p.v[i] + 0.587 * p.v[i + 1] + 0.114 * p.v[i + 2] }
        return s / Double(x1 - x0)
    }

    struct Reading { var kept: Double; var sharp: Double; var above: Double; var step: Double; var refMax: Double; var tile: Data? = nil }

    /// The rows `ys` (points) of `p` as a PNG: the contact sheet's tile.
    private func png(_ p: RGB, ys: Range<CGFloat>) -> Data? {
        let y0 = max(Int(ys.lowerBound * CGFloat(k)), 0), y1 = min(Int(ys.upperBound * CGFloat(k)), p.h)
        guard y1 > y0 else { return nil }
        var bytes = [UInt8](repeating: 255, count: p.w * (y1 - y0) * 4)
        for y in y0..<y1 { for x in 0..<p.w {
            let i = y * p.w + x, o = ((y - y0) * p.w + x) * 4
            for c in 0..<3 { bytes[o + c] = UInt8(max(0, min(255, p.v[i * 3 + c]))) }
        } }
        let image: CGImage? = bytes.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: p.w, height: y1 - y0, bitsPerComponent: 8, bytesPerRow: p.w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
        return image.flatMap { UIImage(cgImage: $0).pngData() }
    }

    /// One chat: the strip's contrast kept and sharpness (worst over a few scroll offsets), the text above the
    /// composer, and the band's step at the composer's top.
    private func read(_ theme: ThemeTokens, dark: Bool, reply: String, label: String) throws -> Reading {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let w = UIWindow(windowScene: scene)
        w.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        w.overrideUserInterfaceStyle = dark ? .dark : .light
        w.rootViewController = UIHostingController(rootView: chat(theme: theme, reply: reply))
        w.makeKeyAndVisible()
        pump(w, 8)
        defer { w.isHidden = true }
        let cv = try XCTUnwrap(all(w).first { $0 is PinningCollectionView } as? PinningCollectionView, label)
        Thread.sleep(forTimeInterval: 1.6)
        cv.abandonGlide()
        cv.contentOffset.y = max(cv.maxContentOffsetY - 700, 0)
        pump(w, 4)

        let field = try XCTUnwrap(all(w).first { $0.accessibilityIdentifier == "chat.composer" }, "\(label): no composer")
        let edge = field.convert(field.bounds, to: w).minY - (theme.poster != nil ? PosterComposerFrame.topInset : 0)
        let transcript = try XCTUnwrap(cv.delegate as? TranscriptViewController, label)
        let band = transcript.chrome.bottom
        let canvas = transcript.view.convert(transcript.view.bounds, to: w)
        let panelBottom = edge + band.ramp
        let bar = all(w).first { $0 is UINavigationBar }
        let fades = all(w).compactMap { $0 as? GlassEdgeFadeView }
        let shown = fades.map(\.isHidden)
        func capture(text: Bool, bands: Bool) -> RGB {
            cv.isHidden = !text
            bar?.layer.opacity = 0
            for (f, wasHidden) in zip(fades, shown) { f.isHidden = bands ? wasHidden : true }
            defer { cv.isHidden = false; bar?.layer.opacity = 1; for (f, wasHidden) in zip(fades, shown) { f.isHidden = wasHidden } }
            return rgb(w)
        }
        let xs: Range<CGFloat> = 24..<(width - 150)   // left of the character's columns
        let strip: Range<CGFloat> = (panelBottom + 1)..<canvas.maxY
        let above: Range<CGFloat> = (edge - 40)..<edge
        XCTAssertGreaterThan(strip.upperBound - strip.lowerBound, 8, "\(label): no strip under the composer")

        var r = Reading(kept: 0, sharp: 0, above: 1, step: 0, refMax: 0)
        let start = cv.contentOffset.y
        for shift: CGFloat in [0, 8, 16, 60, 68] {
            cv.contentOffset.y = start - shift
            pump(w, 2)
            let screen = capture(text: true, bands: true), g = capture(text: false, bands: true)
            let bare = capture(text: true, bands: false), bg = capture(text: false, bands: false)
            let ref = maxDistance(bare, bg, xs: xs, ys: strip)
            r.refMax = max(r.refMax, ref)
            guard ref > 20 else { continue }   // no text in the strip at this offset
            r.kept = max(r.kept, maxDistance(screen, g, xs: xs, ys: strip) / ref)
            if r.tile == nil { r.tile = png(screen, ys: (edge - 120)..<canvas.maxY) }
            r.sharp = max(r.sharp, lapVar(screen, g, xs: xs, ys: strip) / max(lapVar(bare, bg, xs: xs, ys: strip), 1e-6))
            let refAbove = lapVar(bare, bg, xs: xs, ys: above)
            if refAbove > 1 { r.above = min(r.above, lapVar(screen, g, xs: xs, ys: above) / refAbove) }
            let fieldX = field.convert(field.bounds, to: w).minX
            let side: Range<CGFloat> = 0..<max(min(10, fieldX - 2), 2)
            for y in stride(from: edge - 16, to: edge + 12, by: 1.0 / CGFloat(k)) {
                let cols = y < edge ? 0..<width : side
                r.step = max(r.step, abs(rowMeanLuma(g, y: y, xs: cols) - rowMeanLuma(bg, y: y, xs: cols)))
            }
        }
        print(String(format: "STRIP %@: strip %.0f-%.0f pt | kept %.3f | sharp %.3f | above %.3f | step %.2f | text distance %.0f",
                     label, strip.lowerBound, strip.upperBound, r.kept, r.sharp, r.above, r.step, r.refMax))

        return r
    }

    /// Every reading is one CSV line (STRIPCSV in the log); with STRIP_TILE_DIR set (TEST_RUNNER_ prefix) the strip
    /// region of the links chat is written there as tile-<theme>-<mode>.png for the contact sheet.
    private func check(_ theme: ThemeTokens, dark: Bool) throws {
        executionTimeAllowance = 600
        var failures: [String] = []
        let mode = dark ? "dark" : "light"
        for (name, reply) in [("text", Self.plain), ("links", Self.links)] {
            let label = "\(theme.id.label) \(mode) \(name)"
            let r = try read(theme, dark: dark, reply: reply, label: label)
            print(String(format: "STRIPCSV %@,%@,%@,%.3f,%.3f,%.3f,%.2f,%.0f", theme.id.rawValue, mode, name,
                         r.kept, r.sharp, r.above, r.step, r.refMax))
            if name == "links", let dir = ProcessInfo.processInfo.environment["STRIP_TILE_DIR"], let tile = r.tile {
                try tile.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tile-\(theme.id.rawValue)-\(mode).png"))
            }
            if r.refMax <= 20 { failures.append("\(label): no text in the strip to measure"); continue }
            if r.kept > Self.keptAtMost { failures.append(String(format: "%@: the strip keeps %.3f of the text's contrast, want ≤ %.2f", label, r.kept, Self.keptAtMost)) }
            if r.sharp > Self.sharpAtMost { failures.append(String(format: "%@: the strip is sharp (%.3f), want ≤ %.2f", label, r.sharp, Self.sharpAtMost)) }
            if r.above < Self.untouchedAtLeast { failures.append(String(format: "%@: the text above the composer is touched (%.3f)", label, r.above)) }
            if r.step > Self.stepAtMost { failures.append(String(format: "%@: a %.2f luma step at the composer's top", label, r.step)) }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testTheStripTeemoonDark() throws { try check(Themes.teemoon, dark: true) }
    func testTheStripNapCatLight() throws { try check(Themes.napCat, dark: false) }
    // Every other shown theme and mode (Themes.shown, pinned by testEveryShownThemeIsChecked).
    func testTheStripTeemoonLight() throws { try check(Themes.teemoon, dark: false) }
    func testTheStripNapCatDark() throws { try check(Themes.napCat, dark: true) }
    func testTheStripMochiLight() throws { try check(Themes.mochi, dark: false) }
    func testTheStripMochiDark() throws { try check(Themes.mochi, dark: true) }
    func testTheStripPondLight() throws { try check(Themes.pond, dark: false) }
    func testTheStripPondDark() throws { try check(Themes.pond, dark: true) }
    func testTheStripSlowSlothLight() throws { try check(Themes.slowSloth, dark: false) }
    func testTheStripSlowSlothDark() throws { try check(Themes.slowSloth, dark: true) }
    func testTheStripAxolotlLight() throws { try check(Themes.axolotl, dark: false) }
    func testTheStripAxolotlDark() throws { try check(Themes.axolotl, dark: true) }
    func testTheStripShibaLight() throws { try check(Themes.shiba, dark: false) }
    func testTheStripShibaDark() throws { try check(Themes.shiba, dark: true) }

    /// A theme added to Themes.shown gets its two strip tests above.
    func testEveryShownThemeIsChecked() {
        XCTAssertEqual(Set(Themes.shown.map(\.id)), [.teemoon, .napCat, .mochi, .pond, .slowSloth, .axolotl, .shiba])
    }
}

#endif
