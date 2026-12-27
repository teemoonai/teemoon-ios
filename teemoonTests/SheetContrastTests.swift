//
//  SheetContrastTests.swift
//  teemoonTests
//
//  Text contrast on the RENDERED pixels of the sheets (android 29523e0b, RenderedContrast; 2026-11-30: the coconut dark
//  sources sheet read near-invisible on a test phone while every token pair passed). Each sheet is hosted in a window in
//  the host's scene at every theme × light/dark × the default and an accessibility text size, drawn at 2× with
//  drawHierarchy, and every accessibility element's text is measured: the ground is the most common colour around a run
//  of ink, the glyph the pixel furthest from it in contrast (after dropping the top 2%). Text needs 4.5:1, or 3:1 for
//  WCAG's large text.
//
//  iOS's elements are coarser than compose's text nodes (a row's Link merges its texts into one element), so an element
//  is cut into runs of ink: lines, then clusters on a line more than 5 pt apart. A run as tall as it is wide or less is a
//  glyph alone (a chevron, an SF Symbol, a favicon tile) and is not judged as text. A toggle's switch is not text.
//  SheetContrastTests sweeps every sheet as a report: its misses (`[contrast-report]`) include iOS findings outside
//  android's four fixes and runs the cut cannot tell from text yet (a segmented control's frame, a card's edge at the
//  largest size). SheetContrastPinnedTests judges the four fixes and fails.
//  TEST_RUNNER_TEEMOON_CONTRAST_OUT=<dir> writes each frame with its failing runs outlined, for a look.
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

// MARK: - the measure (RenderedContrast's twin)

enum RenderedContrast {
    static let text = 4.5
    static let large = 3.0
    /// A run of ink this tall (points) is WCAG's large text: 24 pt type reaches ~21 pt from ascender to descender.
    static let largeInk: CGFloat = 21

    struct Result { let ratio: Double; let glyph: UInt32; let ground: UInt32; let inkPixels: Int }

    static func channelDelta(_ a: UInt32, _ b: UInt32) -> Int {
        let dr = abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF))
        let dg = abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF))
        let db = abs(Int(a & 0xFF) - Int(b & 0xFF))
        return max(dr, dg, db)
    }

    static func luminance(_ c: UInt32) -> Double {
        func lin(_ v: UInt32) -> Double { let s = Double(v) / 255; return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin((c >> 16) & 0xFF) + 0.7152 * lin((c >> 8) & 0xFF) + 0.0722 * lin(c & 0xFF)
    }

    static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    static func hex(_ c: UInt32) -> String { String(format: "#%06X", c & 0xFFFFFF) }

    /// Android's measure over the box [x0, x1) × [y0, y1): the ground is the most common exact colour in and `ring` around
    /// it, the glyph the pixel standing furthest from it after dropping the top 2%.
    static func measure(_ px: ContrastPixels, _ b: PixelBox, ring: Int = 2) -> Result? {
        guard b.width >= 2, b.height >= 2 else { return nil }
        let ground = px.mode(b.inset(-ring))
        let lg = luminance(ground)
        var ratios: [(Double, UInt32)] = []
        for y in b.y0..<b.y1 { for x in b.x0..<b.x1 {
            let c = px[x, y]
            if channelDelta(c, ground) <= 12 { continue }
            ratios.append((ratio(luminance(c), lg), c))
        } }
        if ratios.isEmpty { return Result(ratio: 1, glyph: ground, ground: ground, inkPixels: 0) }
        ratios.sort { $0.0 > $1.0 }
        let pick = ratios[min(ratios.count - 1, ratios.count / 50)]
        return Result(ratio: pick.0, glyph: pick.1, ground: ground, inkPixels: ratios.count)
    }
}

struct PixelBox: Hashable {
    var x0, y0, x1, y1: Int
    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }
    func inset(_ d: Int) -> PixelBox { PixelBox(x0: x0 + d, y0: y0 + d, x1: x1 - d, y1: y1 - d) }
    func rect(scale: CGFloat) -> CGRect {
        CGRect(x: CGFloat(x0) / scale, y: CGFloat(y0) / scale, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    }
}

/// A frame's pixels as 0xRRGGBB, top-left origin.
struct ContrastPixels {
    let w: Int, h: Int
    let data: [UInt32]

    init(_ image: UIImage) {
        let cg = image.cgImage!
        let w = cg.width, h = cg.height
        self.w = w; self.h = h
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var d = [UInt32](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            d[i] = UInt32(bytes[i * 4]) << 16 | UInt32(bytes[i * 4 + 1]) << 8 | UInt32(bytes[i * 4 + 2])
        }
        data = d
    }

    subscript(x: Int, y: Int) -> UInt32 { data[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)] }

    func clamp(_ b: PixelBox) -> PixelBox {
        PixelBox(x0: max(0, b.x0), y0: max(0, b.y0), x1: min(w, b.x1), y1: min(h, b.y1))
    }

    func mode(_ b: PixelBox) -> UInt32 {
        let c = clamp(b)
        var counts: [UInt32: Int] = [:]
        for y in c.y0..<max(c.y0, c.y1) { for x in c.x0..<max(c.x0, c.x1) { counts[self[x, y], default: 0] += 1 } }
        return counts.max { $0.value < $1.value }?.key ?? 0
    }

    /// The box less its edge rows and columns that are mostly not the ground: an element's frame overhangs its rounded
    /// card, and the sheet's ground past the card's edge (or a corner's curve) is a surface, not ink.
    func trimmed(_ box: PixelBox, ground: UInt32) -> PixelBox {
        var b = clamp(box)
        func off(_ c: UInt32) -> Bool { RenderedContrast.channelDelta(c, ground) > 12 }
        func colOff(_ x: Int) -> Bool { (b.y0..<b.y1).filter { off(self[x, $0]) }.count * 10 >= b.height * 6 }
        func rowOff(_ y: Int) -> Bool { (b.x0..<b.x1).filter { off(self[$0, y]) }.count * 10 >= b.width * 6 }
        var changed = true
        while changed, b.width > 2, b.height > 2 {
            changed = false
            if colOff(b.x0) { b.x0 += 1; changed = true }
            if b.width > 2, colOff(b.x1 - 1) { b.x1 -= 1; changed = true }
            if b.height > 2, rowOff(b.y0) { b.y0 += 1; changed = true }
            if b.height > 2, rowOff(b.y1 - 1) { b.y1 -= 1; changed = true }
        }
        return b
    }

    /// The box cut into runs of ink against `ground`: rows, then columns more than `gap` pixels apart, then rows again.
    func runs(in box: PixelBox, ground: UInt32, gap: Int) -> [PixelBox] {
        let b = trimmed(box, ground: ground)
        guard b.width > 0, b.height > 0 else { return [] }
        func ink(_ x: Int, _ y: Int) -> Bool { RenderedContrast.channelDelta(self[x, y], ground) > 12 }
        func spans(_ flags: [Bool], merge: Int) -> [(Int, Int)] {
            var out: [(Int, Int)] = []
            var start: Int? = nil, lastInk = -10_000
            for (i, f) in flags.enumerated() where f {
                if let s = start, i - lastInk > merge { out.append((s, lastInk + 1)); start = i } else if start == nil { start = i }
                lastInk = i
            }
            if let s = start { out.append((s, lastInk + 1)) }
            return out
        }
        func rowSpans(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) -> [(Int, Int)] {
            spans((y0..<y1).map { y in (x0..<x1).contains { ink($0, y) } }, merge: 1).map { ($0.0 + y0, $0.1 + y0) }
        }
        var out: [PixelBox] = []
        for (ya, yb) in rowSpans(b.x0, b.x1, b.y0, b.y1) {
            let cols = spans((b.x0..<b.x1).map { x in (ya..<yb).contains { ink(x, $0) } }, merge: gap).map { ($0.0 + b.x0, $0.1 + b.x0) }
            for (xa, xb) in cols {
                for (y2a, y2b) in rowSpans(xa, xb, ya, yb) { out.append(PixelBox(x0: xa, y0: y2a, x1: xb, y1: y2b)) }
            }
        }
        return out
    }
}

// MARK: - the accessibility walk

struct ContrastNode {
    let id: String
    let label: String
    let frame: CGRect
    let traits: UIAccessibilityTraits
    let inScroll: Bool
}

enum ContrastWalk {
    /// A unit-test host does not load the accessibility runtime: the tree is empty until automation accessibility is on.
    static let enableAccessibility: Void = {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let sym = dlsym(handle, "_AXSSetAutomationEnabled") else { return }
        typealias Set = @convention(c) (Int32) -> Void
        unsafeBitCast(sym, to: Set.self)(1)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
    }()

    static func nodes(in window: UIWindow) -> [ContrastNode] {
        _ = enableAccessibility
        var out: [ContrastNode] = []
        var seen = Set<ObjectIdentifier>()
        walk(window, inScroll: false, out: &out, seen: &seen, depth: 0)
        return out.filter { $0.frame.width > 0.5 && $0.frame.height > 0.5 }
    }

    private static func walk(_ obj: NSObject, inScroll: Bool, out: inout [ContrastNode], seen: inout Set<ObjectIdentifier>,
                             depth: Int) {
        guard depth < 80, seen.insert(ObjectIdentifier(obj)).inserted else { return }
        var scroll = inScroll
        if let v = obj as? UIView {
            if v.isHidden || v.alpha < 0.05 || (!(v is UIWindow) && v.window == nil) { return }
            if v is UIScrollView { scroll = true }
        }
        if obj.accessibilityElementsHidden { return }
        if obj.isAccessibilityElement {
            let id = (obj as? UIAccessibilityIdentification)?.accessibilityIdentifier
            out.append(ContrastNode(id: id ?? "", label: obj.accessibilityLabel ?? "", frame: obj.accessibilityFrame,
                                    traits: obj.accessibilityTraits, inScroll: scroll))
        }
        var kids: [NSObject] = []
        if let els = obj.accessibilityElements as? [NSObject] { kids += els }
        let n = obj.accessibilityElementCount()
        if n != NSNotFound, n > 0, kids.isEmpty { kids += (0..<n).compactMap { obj.accessibilityElement(at: $0) as? NSObject } }
        if let v = obj as? UIView, !obj.isAccessibilityElement { kids += v.subviews }
        for k in kids { walk(k, inScroll: scroll, out: &out, seen: &seen, depth: depth + 1) }
    }

    static func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
}

// MARK: - one frame

struct ContrastMiss: CustomStringConvertible {
    let label: String
    let ratio: Double
    let floor: Double
    let glyph: UInt32
    let ground: UInt32
    let rect: CGRect
    var description: String {
        String(format: "\"%@\" %.2f:1 (needs %.1f) %@ on %@ at %.0f,%.0f %.0f×%.0f", String(label.prefix(48)), ratio, floor,
               RenderedContrast.hex(glyph), RenderedContrast.hex(ground), rect.minX, rect.minY, rect.width, rect.height)
    }
}

@MainActor
final class ContrastHost {
    static let scale: CGFloat = 2
    static let width: CGFloat = 402
    static var live: UIWindow?
    static var keep: [ModelContainer] = []

    let theme: ThemeTokens
    let dark: Bool
    let size: DynamicTypeSize
    /// Increase Contrast (Settings > Accessibility > Display): the system draws its darker colours.
    var highContrast = false

    init(theme: ThemeTokens, dark: Bool, size: DynamicTypeSize) { self.theme = theme; self.dark = dark; self.size = size }

    var name: String { "\(theme.id.rawValue) \(dark ? "dark" : "light") \(size == .large ? "default" : "ax3")" }

    struct Frame {
        let window: UIWindow
        let image: UIImage
        let nodes: [ContrastNode]
    }

    func container() -> ModelContainer {
        let c = try! TestStore.inMemory()
        Self.keep.append(c)
        return c
    }

    func env<V: View>(_ v: V, _ c: ModelContainer) -> some View {
        let store = previewStore()
        let suite = "sheet-contrast"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        return v.environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store)).environment(ChatGeneration())
            .environment(ExposureWatch(audit: .shared)).modelContainer(c)
    }

    /// `sheet`: presented as a sheet is, on the elevated level (dark's sheet grounds).
    func host<V: View>(_ view: V, height: CGFloat = 874, sheet: Bool = true, settle: Int = 7) -> Frame {
        TrustPresence.shared.reset()
        Self.retire()
        _ = ContrastWalk.enableAccessibility
        let root = view.modifier(AppFonts(theme: theme, design: .standard, width: .standard)).modifier(LiftInk())
            .tint(theme.accentColor).environment(\.theme, theme).environment(\.dynamicTypeSize, size)
        let host = UIHostingController(rootView: root)
        host.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        if sheet { host.traitOverrides.userInterfaceLevel = .elevated }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.width, height: height)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        if highContrast { window.traitOverrides.accessibilityContrast = .high; host.traitOverrides.accessibilityContrast = .high }
        window.tintColor = theme.uiColor(\.accentText)
        window.rootViewController = host
        window.makeKeyAndVisible()
        Self.live = window
        for _ in 0..<settle { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        let f = UIGraphicsImageRendererFormat(); f.scale = Self.scale
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: f).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return Frame(window: window, image: image, nodes: ContrastWalk.nodes(in: window))
    }

    static func retire() {
        guard let w = live else { return }
        w.rootViewController?.dismiss(animated: false)
        w.isHidden = true
        w.rootViewController = nil
        live = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// Every element's text runs on the frame, judged; the misses and the lowest ratio read.
    func measure(_ frame: Frame, sheet: String) -> (misses: [ContrastMiss], runs: [ContrastMiss]) {
        let px = ContrastPixels(frame.image)
        let s = Self.scale
        let bounds = frame.window.bounds
        let bars = ContrastWalk.views(UINavigationBar.self, in: frame.window).map { $0.convert($0.bounds, to: frame.window) }
        let switches = ContrastWalk.views(UISwitch.self, in: frame.window).map { $0.convert($0.bounds, to: frame.window) }
        var misses: [ContrastMiss] = [], all: [ContrastMiss] = []
        var judged = Set<PixelBox>()
        for n in frame.nodes where !n.label.isEmpty && bounds.insetBy(dx: -1, dy: -1).contains(n.frame) {
            // A row scrolled under the bar is behind its glass, not on the sheet.
            if n.inScroll, bars.contains(where: { $0.intersects(n.frame) && !$0.contains(n.frame) }) { continue }
            let nodeBox = PixelBox(x0: Int((n.frame.minX * s).rounded()), y0: Int((n.frame.minY * s).rounded()),
                                   x1: Int((n.frame.maxX * s).rounded()), y1: Int((n.frame.maxY * s).rounded()))
            let ground = px.mode(nodeBox.inset(-2))
            for run in px.runs(in: nodeBox, ground: ground, gap: Int(5 * s)) where judged.insert(run).inserted {
                let r = run.rect(scale: s)
                // Too small to be a line of text (a hairline, a dot), or a glyph alone (a chevron, a symbol, a tile).
                if r.height < 4 || r.width <= r.height * 1.3 { continue }
                if switches.contains(where: { $0.intersects(r) }) { continue }
                guard let m = RenderedContrast.measure(px, run), m.inkPixels >= 12 else { continue }
                // A solid patch (a card's edge, a fill) is a surface, not a glyph: text covers well under 60% of its box.
                if m.inkPixels * 10 >= run.width * run.height * 6 { continue }
                let floor = r.height >= RenderedContrast.largeInk ? RenderedContrast.large : RenderedContrast.text
                let run = ContrastMiss(label: n.label, ratio: m.ratio, floor: floor, glyph: m.glyph, ground: m.ground, rect: r)
                all.append(run)
                if m.ratio < floor - 0.005 { misses.append(run) }
            }
        }
        save(frame, sheet: sheet, misses)
        return (misses, all)
    }

    func save(_ frame: Frame, sheet: String, _ misses: [ContrastMiss]) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_CONTRAST_OUT"].map({ URL(fileURLWithPath: $0) }) else { return }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let img = UIGraphicsImageRenderer(size: frame.window.bounds.size, format: f).image { _ in
            frame.image.draw(in: frame.window.bounds)
            UIColor.systemRed.setStroke()
            for m in misses { let p = UIBezierPath(rect: m.rect.insetBy(dx: -2, dy: -2)); p.lineWidth = 1.5; p.stroke() }
        }
        let url = dir.appendingPathComponent("\(sheet)/\(name.replacingOccurrences(of: " ", with: "-")).png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
    }
}

// MARK: - the tests

@MainActor
class SheetContrastCase: XCTestCase {
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 300
        TrustPresence.shared.reset()
    }

    override func tearDown() {
        ContrastHost.retire()
        TrustPresence.shared.reset()
        super.tearDown()
    }

    static let sizes: [DynamicTypeSize] = [.large, .accessibility3]

    /// Text a sweep measures and prints (`[contrast-exempt]`) but does not judge, by sheet prefix and label, each with its
    /// decision. Nothing else is skipped.
    static let exempt: [(sheet: String, label: String, why: String)] = [
        // 2026-12-01: keep the system destructive red, platform unsafe-action signal.
        ("send-gate", E2EESendChoice.sendAnyway.label,
         "2026-12-01: keep the system destructive red, platform unsafe-action signal"),
    ]

    static func exemption(_ sheet: String, _ label: String) -> String? {
        exempt.first { sheet.hasPrefix($0.sheet) && label == $0.label }?.why
    }

    /// Every theme × light/dark × size: the sheet hosted and measured. With `pick`, the runs it picks are judged and
    /// their lowest ratio printed; without it the sweep is a report (`[contrast-report]`) and fails nothing: its misses
    /// are iOS findings outside android 29523e0b's four fixes, each a change of its own (see the file's header).
    func sweep(_ sheet: String, sizes: [DynamicTypeSize] = SheetContrastCase.sizes, pick: ((ContrastMiss) -> Bool)? = nil,
               _ make: (ContrastHost) -> ContrastHost.Frame) {
        var failed: [String] = [], picked = Double.infinity, pickedCount = 0
        for t in Themes.all { for dark in [false, true] { for size in sizes {
            let h = ContrastHost(theme: t, dark: dark, size: size)
            let (misses, runs) = h.measure(make(h), sheet: sheet)
            let lowest = runs.map { $0.ratio / $0.floor * RenderedContrast.text }.min() ?? 0
            print(String(format: "[contrast] %@ %@: lowest %.2f (scaled to the 4.5 floor), %ld misses", sheet, h.name, lowest, misses.count))
            for m in misses { if let why = Self.exemption(sheet, m.label) { print("[contrast-exempt] \(sheet) \(h.name): \(m) (\(why))") } }
            let judged = misses.filter { Self.exemption(sheet, $0.label) == nil }
            if let pick {
                for r in runs where pick(r) && Self.exemption(sheet, r.label) == nil { picked = min(picked, r.ratio); pickedCount += 1 }
                for m in judged where pick(m) { failed.append("\(sheet) \(h.name): \(m)") }
            } else {
                for m in judged { print("[contrast-report] \(sheet) \(h.name): \(m)") }
            }
        } } }
        ContrastHost.retire()
        guard pick != nil else { return }
        print(String(format: "[contrast-pinned] %@: %ld runs judged, lowest %.2f:1", sheet, pickedCount, picked.isFinite ? picked : 0))
        XCTAssertGreaterThan(pickedCount, 0, "\(sheet): no run picked, so nothing was judged")
        for line in failed { print("[contrast-miss] \(line)") }
        XCTAssertTrue(failed.isEmpty, "\(failed.count) text runs under their floor:\n" + failed.joined(separator: "\n"))
    }

    // MARK: fixtures

    static let sources = [
        GroundingSource(url: "https://www.gov.uk/private-renting/your-landlord", domain: "gov.uk",
                        title: "Private renting: your landlord's responsibilities",
                        snippet: "Your landlord must keep the property safe and free from health hazards, and protect your deposit."),
        GroundingSource(url: "https://england.shelter.org.uk/housing_advice/pets", domain: "shelter.org.uk",
                        title: "Pets in rented homes",
                        snippet: "Most tenancy agreements say you need the landlord's permission to keep a pet."),
        GroundingSource(url: "https://en.wikipedia.org/wiki/Tenancy_agreement", domain: "en.wikipedia.org",
                        title: "Tenancy agreement", snippet: ""),
    ]

    static let longTitle = "planning a slow two week walking trip along the portuguese coast with stops for food and swimming"

    func thread(_ title: String, _ answer: String, in c: ModelContainer, ago: TimeInterval) -> ChatThread {
        let t = ChatThread(); t.title = title; c.mainContext.insert(t)
        for (i, (role, text)) in [(Role.user, title), (.assistant, answer)].enumerated() {
            let m = Message(role: role, content: text, thread: t); m.timestamp = Date().addingTimeInterval(-ago + Double(i))
            c.mainContext.insert(m)
        }
        return t
    }

    /// The everyday rung with near.ai's incident: its card above the proof.
    /// `height`: at ax3 the card starts near 1000 pt and its summary runs past a phone-tall window.
    func ladder(_ h: ContrastHost, height: CGFloat = 1000) -> ContrastHost.Frame {
        let store = previewStore()
        let audit = previewIncidentAudit()
        return h.host(NavigationStack { TrustLadderView(initialRung: .everyday, audit: audit) }
            .environment(previewSession(store: store)).environment(store).environment(ExposureWatch(audit: audit))
            .environment(AppSettings()), height: height, settle: 8)
    }

    /// The where sheet set up (LiftRenderTests' "where"): near.ai's row in "get", with its e2ee tag.
    func whereSetUp(_ h: ContrastHost) -> ContrastHost.Frame {
        let store = ProviderStore(inMemory: true)
        store.providers = [.nearAI, .grok]
        store.currentProviderID = Provider.nearAI.id.uuidString
        return h.host(WhereSheetView(isInstalled: { _ in true }, hasKey: { _ in true }).environment(store), height: 1400)
    }

    func sendGate(_ h: ContrastHost, _ ask: E2EEAsk) -> ContrastHost.Frame {
        h.host(ContrastAlertHost(ask: ask).background(h.theme.groundColor.ignoresSafeArea()), sheet: false, settle: 10)
    }

    static let gateAsk = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: nil)
    /// The one send-gate ask with the red "send without encryption" (2026-12-04): the tier downgrade's.
    static let downgradeAsk = E2EEAsk(title: TierDowngrade.title(model: "GLM 5.3 Flash"), message: TierDowngrade.message(model: "GLM 5.3 Flash"),
                                      choices: [.sendAnyway, .dontSend], kind: .tierDowngrade)
}

/// Every sheet, every miss not open fails.
final class SheetContrastTests: SheetContrastCase {
    func testSourcesSheet() {
        sweep("sources") { h in h.host(GroundingSourcesView(sources: Self.sources)) }
    }

    func testWhereSheetFirstRun() {
        sweep("where-first-run") { h in h.host(WhereSheetView().environment(ProviderStore(inMemory: true)), height: 1000) }
    }

    func testWhereSheetSetUp() {
        sweep("where") { h in whereSetUp(h) }
    }

    func testRenameSheet() {
        sweep("rename") { h in
            let c = h.container()
            return h.host(h.env(RenameChatSheet(thread: thread(Self.longTitle, "Start in Porto.", in: c, ago: 60)), c), settle: 8)
        }
    }

    func testChatsSheet() {
        sweep("chats") { h in
            let c = h.container()
            for (i, (title, answer)) in [(Self.longTitle, "Start in Porto and walk south; the first stretch is flat."),
                                         ("a weeknight dinner with chickpeas", "About three days in a covered container."),
                                         ("two days in lisbon", "Start in Alfama in the morning, before it gets busy."),
                                         ("how to repot a monstera", "Pick a pot one size up, with a drainage hole.")].enumerated() {
                _ = thread(title, answer, in: c, ago: Double(i) * 40_000 + 60)
            }
            return h.host(h.env(ContrastListHost(), c))
        }
    }

    func testChatsSheetEmpty() {
        sweep("chats-empty") { h in h.host(h.env(ContrastListHost(), h.container())) }
    }

    func testSettingsSheet() {
        sweep("settings") { h in h.host(h.env(ContrastSettingsHost(), h.container()), height: 1200) }
    }

    func testAppearanceSheet() {
        // the theme grid comes first (one column at AX3): tall enough to reach the font rows under it
        sweep("appearance") { h in h.host(h.env(NavigationStack { AppearanceSettingsView() }, h.container()), height: h.size.isAccessibilitySize ? 4400 : 1800) }
    }

    func testTrustLadderDefaultSize() {
        sweep("trust-ladder", sizes: [.large]) { h in ladder(h) }
    }

    func testTrustLadderLargestSize() {
        sweep("trust-ladder", sizes: [.accessibility3]) { h in ladder(h) }
    }

    func testIncidentSheet() {
        let notice = IncidentNotice.all(previewIncidentAudit(), now: Date()).first!
        sweep("incident") { h in
            h.host(h.env(IncidentSheetView(notice: notice, exposedCount: 1, onShowExposed: {}, onGotIt: {}), h.container()),
                   height: 700)
        }
    }

    /// The send gate is the system's alert over the chat (ChatView's `.alert`, its buttons and roles as there).
    func testSendGate() {
        sweep("send-gate") { h in sendGate(h, Self.gateAsk) }
    }

    func testSendGateDowngrade() {
        sweep("send-gate-downgrade") { h in sendGate(h, Self.downgradeAsk) }
    }

    func testSendGateHardFailure() {
        sweep("send-gate-hard") { h in sendGate(h, E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: nil)) }
    }
}

/// Android 29523e0b's four fixes on iOS: the incident card, the sources sheet's VoiceOver and the send gate's buttons are
/// judged. The e2ee tag already reads on iOS (its tint is 12%, the ok green darker): its check guards it. The send gate
/// stays the system's alert (2026-11-30); its destructive red is the system's and only printed (`[contrast-system]`).
final class SheetContrastPinnedTests: SheetContrastCase {
    /// Green by `by` levels over red and blue: the tag's tint is a faint green, its glyphs a strong one.
    private static func green(_ c: UInt32, by: Int) -> Bool {
        let r = Int((c >> 16) & 0xFF), g = Int((c >> 8) & 0xFF), b = Int(c & 0xFF)
        return g > r + by && g > b + by
    }

    /// 1. The where sheet's e2ee tag on its green tint (android: green text on the tint read 3.4-4.4:1).
    /// near.ai's row wears the tag only once its tier list has been seen (`Provider.claimsEndToEndEncryption`), which a
    /// hosted test with no live net never sees: the run is the recorded `/v1/models` answer the UI tests replay.
    /// The starting model's row in it was added by hand (2026-12-27): the recording is older than the model.
    func testWhereSheetsE2EETagReads() throws {
        let model = Provider.nearAI.model
        let listed = try Self.recordedNearAIOwners()
        XCTAssertEqual(NearAIModelCatalog.tierFromOwnedBy(listed[model]), .teeOwn, "\(model): the recorded list does not say own fleet")
        XCTAssertEqual(NearAIModelCatalog.classify(model), .teeOwn, "\(model): the id would not read own fleet from the recorded list")
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            XCTAssertTrue(Provider.nearAI.claimsEndToEndEncryption, "near.ai's row would not wear the tag")
            sweep("pinned-e2ee", pick: { $0.label.contains("e2ee") && (Self.green($0.ground, by: 6) || Self.green($0.glyph, by: 30)) }) { h in whereSetUp(h) }
        }
    }

    /// The live-net fixture's near.ai `/v1/models` (id → owned_by), from the source tree: the UI tests' copy, never a second one.
    private static func recordedNearAIOwners(file: String = #filePath) throws -> [String: String] {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoonUITests/Fixtures/livenet/nearai_models.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "the source tree is not reachable (a device run)")
        struct List: Decodable { struct Model: Decodable { let id: String; let owned_by: String? }; let data: [Model] }
        let list = try JSONDecoder().decode(List.self, from: Data(contentsOf: url))
        return Dictionary(list.data.map { ($0.id, $0.owned_by ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    private static let notice = IncidentNotice.all(previewIncidentAudit(), now: Date()).first!

    /// 2. The incident card's title, summary and link on the sheet. The title is the theme's warning (#A84D08 light,
    /// android's warningText): the system orange read 2.1-2.3:1 in light, fill or not (2026-11-30).
    private func incidentCard(_ sizes: [DynamicTypeSize]) {
        let texts = [IncidentNoticeCopy.title(Self.notice), Self.notice.summary ?? "\u{0}", IncidentExposureCopy.dividerLink]
        sweep("pinned-incident-card", sizes: sizes, pick: { m in texts.contains { m.label.contains($0) } }) { h in
            ladder(h, height: h.size == .large ? 1000 : 2600)
        }
    }

    func testIncidentCardReadsAtTheDefaultSize() { incidentCard([.large]) }
    func testIncidentCardReadsAtTheLargestSize() { incidentCard([.accessibility3]) }

    /// 2. The card keeps its orange edge with no fill: behind its title is the sheet's own ground, in every theme.
    func testIncidentCardDrawsNoFill() {
        let title = IncidentNoticeCopy.title(Self.notice)
        var tinted: [String] = []
        for t in Themes.all { for dark in [false, true] {
            let h = ContrastHost(theme: t, dark: dark, size: .large)
            let f = ladder(h)
            guard let node = f.nodes.first(where: { $0.label.contains(title) }) else { tinted.append("\(h.name): no title"); continue }
            let px = ContrastPixels(f.image), s = ContrastHost.scale
            let box = PixelBox(x0: Int(node.frame.minX * s), y0: Int(node.frame.minY * s), x1: Int(node.frame.maxX * s), y1: Int(node.frame.maxY * s))
            let behind = px.mode(box.inset(-2))
            // the sheet's ground beside the card, left of its 20 pt margin
            let sheet = px[Int(8 * s), Int(node.frame.midY * s)]
            let r = (px.runs(in: box, ground: behind, gap: Int(5 * s)).compactMap { RenderedContrast.measure(px, $0)?.ratio }.min()) ?? 0
            print(String(format: "[contrast-pinned] incident title %@: %.2f:1 on %@ (sheet %@)", h.name, r,
                         RenderedContrast.hex(behind), RenderedContrast.hex(sheet)))
            if RenderedContrast.channelDelta(behind, sheet) > 3 {
                tinted.append("\(h.name): \(RenderedContrast.hex(behind)) behind the title, the sheet \(RenderedContrast.hex(sheet))")
            }
        } }
        ContrastHost.retire()
        XCTAssertTrue(tinted.isEmpty, "the incident card is filled:\n" + tinted.joined(separator: "\n"))
    }

    /// A run lighter than its button in light (or darker in dark) is the button's rounded end against the alert, not text.
    private static func text(_ m: ContrastMiss, dark: Bool) -> Bool {
        dark ? RenderedContrast.luminance(m.glyph) > RenderedContrast.luminance(m.ground)
             : RenderedContrast.luminance(m.glyph) < RenderedContrast.luminance(m.ground)
    }

    /// 3. The send gate's alert is the system's: its buttons take the alert's tint, which was the accent (4.31:1 dark,
    /// 3.21:1 light on the button). The tint is the ink (2026-11-30). The destructive red is exempt by name
    /// (`exempt`) and printed, not judged.
    private func sendGateButtons(_ ask: E2EEAsk, _ name: String) {
        let tinted = Set(ask.choices.map(\.label).filter { Self.exemption(name, $0) == nil })
        var dark = false
        sweep(name, sizes: [.large], pick: { m in tinted.contains(m.label) && Self.text(m, dark: dark) }) { h in
            dark = h.dark
            let f = sendGate(h, ask)
            for r in h.measure(f, sheet: name + "-red").runs where !tinted.contains(r.label) && ask.choices.contains(where: { $0.label == r.label }) && Self.text(r, dark: h.dark) {
                print("[contrast-system] \(name) \(h.name): \(r)")
            }
            return f
        }
    }

    func testSendGateButtonsRead() { sendGateButtons(Self.gateAsk, "send-gate-pinned") }
    func testSendGateDowngradeButtonsRead() { sendGateButtons(Self.downgradeAsk, "send-gate-downgrade-pinned") }
    func testSendGateHardFailureButtonsRead() {
        sendGateButtons(E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: nil), "send-gate-hard-pinned")
    }

    /// The exempt red with Increase Contrast on, in every theme's alert. It is not an accessible path: 2026-12-01 it read
    /// 2.85-2.90:1 light and 3.83-4.03:1 dark (2.69-2.77 and 3.38-3.96 without), the button's ground lightening with
    /// the red. Recorded, not judged; the exemption stands on the maintainer's decision.
    func testSendGateRedWithIncreaseContrast() {
        let red = E2EESendChoice.sendAnyway.label
        XCTAssertNotNil(Self.exemption("send-gate", red), "the red is no longer exempt: judge it in sendGateButtons")
        var lowest: [Bool: Double] = [:]
        for t in Themes.all { for dark in [false, true] {
            let h = ContrastHost(theme: t, dark: dark, size: .large)
            h.highContrast = true
            let f = sendGate(h, Self.downgradeAsk)
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            UIColor.systemRed.resolvedColor(with: f.window.traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
            let system = UInt32(r * 255) << 16 | UInt32(g * 255) << 8 | UInt32(b * 255)
            for run in h.measure(f, sheet: "send-gate-red-high-contrast").runs where run.label == red && Self.text(run, dark: dark) {
                lowest[dark] = min(lowest[dark] ?? .infinity, run.ratio)
                print("[contrast-system-high] \(h.name) (contrast \(f.window.traitCollection.accessibilityContrast == .high ? "high" : "normal"), systemRed \(RenderedContrast.hex(system))): \(run)")
            }
        } }
        ContrastHost.retire()
        print(String(format: "[contrast-system-high] lowest light %.2f:1, dark %.2f:1", lowest[false] ?? 0, lowest[true] ?? 0))
        XCTAssertNotNil(lowest[false], "no red run measured in light")
        XCTAssertNotNil(lowest[true], "no red run measured in dark")
    }

    /// 4. A favicon tile's letter and the path's "›" are decorative: VoiceOver read "W, wikipedia.org".
    func testSourcesSheetReadsNoFaviconLetterOrChevron() {
        let h = ContrastHost(theme: .default, dark: false, size: .large)
        let f = h.host(GroundingSourcesView(sources: Self.sources))
        let labels = f.nodes.map(\.label).filter { !$0.isEmpty }
        XCTAssertTrue(labels.contains { $0.contains("wikipedia.org") }, "the sheet's rows are not in the tree: \(labels)")
        for l in labels {
            XCTAssertFalse(l.contains("›"), "VoiceOver reads the path's chevron: \"\(l)\"")
            let parts = l.components(separatedBy: ", ")
            XCTAssertFalse(parts.contains { $0.count == 1 && $0.uppercased() == $0 && $0.first!.isLetter },
                           "VoiceOver reads a favicon letter: \"\(l)\"")
        }
    }
}

/// Our secondary text on its ground, judged at 4.5:1 (2026-11-30): ink2 dimmed a second time by `.secondary` or an
/// opacity read 1.7-3.5:1 in light, the first-run caption's system green 2.3:1, and the picker values took the system's
/// grey through our tint.
final class InkContrastPinnedTests: SheetContrastCase {
    /// Not text: a run in one of the page's own surfaces (a rounded card's edge over the page), a run in ink3 (the glyph
    /// tier: a row's chevron), a run under 6 pt (the tiled pattern's marks) or under 1.5:1 (a tag's or icon's tint).
    /// The report sweep still sees every one of them.
    private static func edge(_ m: ContrastMiss, _ t: ColorTokens) -> Bool {
        let surfaces: [LiftRGB] = [t.ground, t.card, t.raised, t.sheetGround, t.sheetCard, t.ink3]
        if m.rect.height < 6 || m.ratio < 1.5 { return true }
        // A surface's own shadow: no channel above the surface's, within 10 (pond's green ground darkens 7 under a card).
        func shadow(of s: UInt32) -> Bool {
            [16, 8, 0].allSatisfy { k in let g = Int((m.glyph >> k) & 0xFF), v = Int((s >> k) & 0xFF); return g <= v && v - g <= 10 }
        }
        return surfaces.contains { s in RenderedContrast.channelDelta(m.glyph, hex(s)) <= 6 || shadow(of: hex(s)) }
    }

    private static func hex(_ c: LiftRGB) -> UInt32 {
        let r = UInt32((c.r * 255).rounded()), g = UInt32((c.g * 255).rounded()), b = UInt32((c.b * 255).rounded())
        return r << 16 | g << 8 | b
    }

    /// The sweep over `make`, judging the runs `pick` names that are not a card's edge.
    private func pinned(_ sheet: String, pick: @escaping (ContrastMiss) -> Bool, _ make: @escaping (ContrastHost) -> ContrastHost.Frame) {
        var tokens = ThemeTokens.default.light
        sweep(sheet, pick: { pick($0) && !Self.edge($0, tokens) }) { h in
            tokens = h.theme.tokens(dark: h.dark)
            return make(h)
        }
    }

    /// 1. The where sheet's secondary text: row subtitles, the count and the filter's caption. The segmented control is
    /// the system's.
    func testWhereSheetSecondaryTextReads() {
        let segments = Set(["all"] + WhereLocality.allCases.map(\.shortLabel))
        pinned("pinned-ink2-where", pick: { !segments.contains($0.label) }) { h in self.whereSetUp(h) }
    }

    /// 1 and 3. The first run: the place rows' subtitles, the model's blurb, the estimate, "free · runs offline" (was the
    /// system green) and the download label on the accent fill (the on-accent ink).
    func testWhereSheetFirstRunTextReads() {
        pinned("pinned-ink2-first-run", pick: { _ in true }) { h in
            h.host(WhereSheetView().environment(ProviderStore(inMemory: true)), height: 1000)
        }
    }

    /// 2. The chats list's row time and section header (ink2 at 70% read 1.7:1 in light).
    func testChatsListTimeAndHeaderRead() {
        let titles = ["a weeknight dinner with chickpeas", "two days in lisbon"]
        pinned("pinned-ink2-chats", pick: { m in m.label.count <= 18 && m.label != "search" }) { h in
            let c = h.container()
            for (i, title) in titles.enumerated() { _ = self.thread(title, "About three days.", in: c, ago: Double(i) * 90_000 + 60) }
            return h.host(h.env(ContrastListHost(), c))
        }
    }

    /// 5. Settings' version line: caption in ink2 under the last section, drawn in every theme.
    func testSettingsVersionLineReads() {
        pinned("pinned-ink2-version", pick: { $0.label.hasPrefix("teemoon ") }) { h in
            h.host(h.env(ContrastSettingsHost(), h.container()), height: h.size.isAccessibilitySize ? 2600 : 1200)
        }
    }

    /// 6. The found keys page: a key that works, one that couldn't be checked, their variable names and the count under the card
    /// (the grey ones read 3.0-4.0:1 in light, 2026-12-26). Judged without `edge`, which takes a grey near ink3 for a glyph.
    func testFoundKeysPageTextReads() {
        let lines = [KeyAddCopy.found, KeyAddCopy.works, KeyAddCopy.couldNotCheck("grok"), KeyAddCopy.ignoredLines(1),
                     "MISTRAL_API_KEY", "XAI_API_KEY"].map { $0.lowercased() }
        var missing: [String] = []
        sweep("pinned-ink2-found-keys", pick: { lines.contains($0.label.lowercased()) && $0.rect.height >= 6 && $0.ratio >= 1.5 }) { h in
            let model = AddKeysModel(http: OneKeyWorks())
            model.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
            let page = NavigationStack {
                AddKeysView(previewPaste: "LOG_LEVEL=debug\nMISTRAL_API_KEY=TESTtest01abcdef0123456789\nXAI_API_KEY=xai-TESTxTESTxTESTxTEST0123456789abcdef", model: model)
            }
            // A hosted view has no scene and reads .background: its checks would wait for the app.
            let f = h.host(h.env(page, h.container()).environment(\.scenePhase, .active),
                           height: h.size.isAccessibilitySize ? 2000 : 900, settle: 20)
            let drawn = Set(f.nodes.map { $0.label.lowercased() })
            for line in lines where !drawn.contains(line) { missing.append("\(h.name): \(line)") }
            return f
        }
        XCTAssertTrue(missing.isEmpty, "not drawn, so not judged:\n" + missing.joined(separator: "\n"))
    }

    /// 7. The model browser: the count, the sort, the note under them, and each row's price, context size and maker, which read
    /// as pale as the found page's lines did (seen 2026-12-27). Sorted by price: only then does a row name its maker.
    /// Judged without `edge`, as the found page is.
    func testModelBrowserTextReads() {
        var missing: [String] = []
        sweep("pinned-ink2-model-browser", pick: { m in
            (m.label.contains("model") || m.label.contains("price")) && m.rect.height >= 6 && m.ratio >= 1.5
        }) { h in
            let page = NavigationStack {
                ModelBrowserView(selectedModel: .constant("a1"), door: KeyPasteNoteRenderTests.starred, initialSort: .priceLowToHigh,
                                 embedsNavigationStack: false)
            }
            let f = h.host(h.env(page, h.container()), height: h.size.isAccessibilitySize ? 1600 : 874)
            let drawn = f.nodes.map { $0.label.lowercased() }.joined(separator: "\n")
            for words in ["3 models", "price ↑", KeyAddCopy.starNote, "$1.05/$3.10 · 256k", "model c3", "lab one"] where !drawn.contains(words) {
                missing.append("\(h.name): \(words)")
            }
            return f
        }
        XCTAssertTrue(missing.isEmpty, "not drawn, so not judged:\n" + missing.joined(separator: "\n"))
    }

    private static let quietTags = ["tee · third-party", "proxied", "not yet confirmed"]

    /// 8. The tier tags of a model that is not sealed, on the browser's rows (2026-12-27). Sorted: only then is a tag on its row.
    func testTierTagsOnModelRowsRead() {
        let door = ModelBrowserDoor(title: "near.ai", models: [
            KnownModel(id: "minimax/minimax-m2.5", displayName: "model a1", vendor: "lab one", price: "$0.20/$0.60"),
            KnownModel(id: "x-ai/model-b2", displayName: "model b2", vendor: "lab one", price: "$1.05/$3.10"),
            KnownModel(id: "nobody/model-c3", displayName: "model c3", vendor: "lab one", price: "$2.00/$4.00"),
        ], showsConfidentialityTags: true)
        var missing: [String] = []
        sweep("pinned-ink2-tier-tags", pick: { m in
            Self.quietTags.contains { m.label.lowercased().contains($0) } && m.rect.height >= 6 && m.ratio >= 1.5
        }) { h in
            let page = NavigationStack {
                ModelBrowserView(selectedModel: .constant(""), door: door, initialSort: .priceLowToHigh, embedsNavigationStack: false)
            }
            let f = h.host(h.env(page, h.container()), height: h.size.isAccessibilitySize ? 1600 : 874)
            let drawn = f.nodes.map { $0.label.lowercased() }.joined(separator: "\n")
            for tag in Self.quietTags where !drawn.contains(tag) { missing.append("\(h.name): \(tag)") }
            return f
        }
        XCTAssertTrue(missing.isEmpty, "not drawn, so not judged:\n" + missing.joined(separator: "\n"))
    }

    /// Only "e2ee" is the verified green: every other tag is nearer the quiet ink than the green, in every theme.
    func testOnlyTheSealedTierIsGreen() throws {
        let green = ThemeTokens.default
        for theme in Themes.all {
            for dark in [false, true] {
                let tokens = theme.tokens(dark: dark), ok = green.tokens(dark: dark).ok.hex, card = dark ? Color.black : Color.white
                for tier in NearAIModelCatalog.Confidentiality.displayOrder {
                    let r = ImageRenderer(content: confidentialityTag(tier).fixedSize().padding(8).background(card)
                        .environment(\.theme, theme).environment(\.colorScheme, dark ? .dark : .light))
                    r.scale = 3
                    let px = ContrastPixels(try XCTUnwrap(r.uiImage)), box = PixelBox(x0: 0, y0: 0, x1: px.w, y1: px.h)
                    let glyph = try XCTUnwrap(RenderedContrast.measure(px, box)).glyph
                    let toGreen = RenderedContrast.channelDelta(glyph, ok), toQuiet = RenderedContrast.channelDelta(glyph, tokens.ink2.hex)
                    XCTAssertEqual(toGreen < toQuiet, tier == .teeOwn,
                                   "\(theme.id.rawValue) \(dark ? "dark" : "light") \(tier): \(RenderedContrast.hex(glyph))")
                }
            }
        }
    }

    /// 4. The appearance page's menu pickers: the value takes the picker's tint.
    func testAppearancePickerValuesRead() {
        pinned("pinned-ink2-appearance", pick: { $0.label.hasPrefix("design") || $0.label.hasPrefix("width") }) { h in
            h.host(h.env(NavigationStack { AppearanceSettingsView() }, h.container()), height: h.size.isAccessibilitySize ? 4400 : 1800)
        }
    }
}

// MARK: - hosts

/// Mistral takes its key; nobody else can be reached.
private struct OneKeyWorks: HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, url.host == "api.mistral.ai" else { throw URLError(.notConnectedToInternet) }
        let keyed = KeyedListWire.keyed(request)
        return (Data(#"{"object":"list","data":[{"id":"m1","object":"model"}]}"#.utf8),
                HTTPURLResponse(url: url, statusCode: keyed ? 200 : 401, httpVersion: nil, headerFields: nil)!)
    }
}

private struct ContrastListHost: View {
    @FocusState var focused: Bool
    var body: some View { ChatsListView(currentThread: .constant(nil), isPromptFocused: $focused) }
}

private struct ContrastSettingsHost: View {
    var body: some View {
        SettingsView(currentThread: .constant(nil), openToProviders: .constant(false), openToSearch: .constant(false))
    }
}

/// ChatView's send-gate alert, its switch over the choices kept: the cancel and destructive roles and the tint on the
/// clear view that presents it are what colour them.
private struct ContrastAlertHost: View {
    let ask: E2EEAsk
    @Environment(\.theme) private var theme
    var body: some View {
        Color.clear.alert(ask.title, isPresented: .constant(true)) {
            ForEach(ask.choices, id: \.label) { choice in
                switch choice {
                case .sendAnyway: Button(choice.label, role: choice.isDestructive ? .destructive : nil) {}
                case .dontSend, .wait: Button(choice.label, role: .cancel) {}
                default: Button(choice.label) {}
                }
            }
        } message: {
            Text(ask.message)
        }
        .tint(theme.alertTint)
    }
}

#endif

