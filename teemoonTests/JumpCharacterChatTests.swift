//
//  JumpCharacterChatTests.swift
//  teemoonTests
//
//  The jump character on the shipping ChatView in a window (android JumpCharacterTest and ComposerEdgeSeamTest at
//  87be0217 / 7195a8ab): every character stands whole on the composer's top edge, in front of it; scrolled up it is the
//  jump and no chevron shows beside it; the transcript runs on behind it to the fade at the panel's top. Measured in
//  pixels, drawn with drawHierarchy (what the screen shows).
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class JumpCharacterChatTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private let width: CGFloat = 402
    private var markedSeen: [String] = []
    /// Every window a test hosted: torn down in tearDown, so no chat outlives its test.
    private var hosted: [UIWindow] = []

    override func setUp() {
        super.setUp()
        TrustPresence.shared.reset()
        // A style no chat has: the process-wide row floors and the last chat's style go, as at a launch.
        TranscriptRowHeightCache.use(style: AnyHashable(UUID()))
        for n in IncidentNotice.all(.shared, now: Date()) where !IncidentSheetSeen.shared.isSeen(n) {
            IncidentSheetSeen.shared.markSeen(n)
            markedSeen.append(IncidentSheetSeen.key(n))
        }
    }

    override func tearDown() {
        for w in hosted { retire(w) }
        hosted = []
        TrustPresence.shared.reset()
        for key in markedSeen { UserDefaults.standard.removeObject(forKey: key) }
        markedSeen = []
        super.tearDown()
    }

    private func host<V: View>(_ view: V, settle: Int = 12, style: UIUserInterfaceStyle = .light) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        hosted.append(window)
        pump(window, settle)
        return window
    }

    /// Hidden is not gone: a hidden window keeps its chat, and every chat writes the process-wide row floors
    /// (TranscriptRowHeightCache) under its own theme. Dropping the root dismantles it.
    private func retire(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func pump(_ window: UIWindow, _ n: Int = 6) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    }

    private static let reply = String(repeating: "start in alfama, then walk down to the river and take the tram. ", count: 14)

    private func chat(theme: ThemeTokens, turns: Int, reply: String = JumpCharacterChatTests.reply, empty: Bool = false) -> some View {
        let container = try! TestStore.inMemory()
        Self.keep.append(container)
        let t = ChatThread(); t.title = "two days in lisbon"; container.mainContext.insert(t)
        for i in 0..<turns {
            for (j, role) in [Role.user, .assistant].enumerated() {
                let m = Message(role: role, content: role == .user ? "two days in lisbon?" : reply, thread: t)
                m.timestamp = Date().addingTimeInterval(Double(i * 2 + j - 1000)); container.mainContext.insert(m)
            }
        }
        let store = previewStore()
        let suite = "jump-character-chat"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        return MascotChatHost(thread: empty ? nil : t)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
            .modifier(LiftInk()).tint(theme.accentColor).environment(\.theme, theme)
    }

    private func find(_ v: UIView, _ match: (UIView) -> Bool) -> UIView? {
        if match(v) { return v }
        for s in v.subviews { if let f = find(s, match) { return f } }
        return nil
    }

    private func panelTop(_ window: UIWindow) throws -> CGFloat {
        let field = try XCTUnwrap(find(window) { $0.accessibilityIdentifier == "chat.composer" }, "no composer field")
        return field.convert(field.bounds, to: window).minY
    }

    private func pixels(_ window: UIWindow) -> (data: [UInt8], w: Int, h: Int) {
        let w = Int(window.bounds.width), h = Int(window.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            UIGraphicsPopContext()
        }
        return (data, w, h)
    }

    /// The dark-ink rows in `xs` × `ys` (luminance under 150: the outlines and the ink, never the light grounds).
    private func inkRows(_ p: (data: [UInt8], w: Int, h: Int), xs: Range<Int>, ys: Range<Int>) -> ClosedRange<Int>? {
        var lo = Int.max, hi = Int.min
        for y in ys where y >= 0 && y < p.h {
            for x in xs where x >= 0 && x < p.w {
                let i = (y * p.w + x) * 4
                let lum = (Int(p.data[i]) * 299 + Int(p.data[i + 1]) * 587 + Int(p.data[i + 2]) * 114) / 1000
                if lum < 150 { lo = min(lo, y); hi = max(hi, y); break }
            }
        }
        return lo <= hi ? lo...hi : nil
    }

    /// The asset's own top ink row at `size`, drawn alone (its transparent margin above the drawing).
    private func assetTopInk(_ asset: String, size: Int, ink: Ink) throws -> Int {
        let renderer = ImageRenderer(content: Image(asset).resizable().scaledToFit().frame(width: CGFloat(size), height: CGFloat(size))
            .background(Color.white))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: size * size * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        let box = try XCTUnwrap(inkBox((data, size, size), xs: 0..<size, ys: 0..<size, ink: ink), "\(asset) has no ink")
        return box.rows.lowerBound
    }

    /// The maintainer's call, 2026-12-01 (seen on Android first): "some of the character like the moon are covered by the composer ... it looks
    /// weird"; then (the maintainer's call, 2026-12-02) "animals peek, objects whole". At the bottom (the idle lifting it 0…6 pt), a stander's top ink sits where
    /// the whole drawing standing on the panel's top edge puts it (its size above the edge, less the asset's own margin);
    /// a peeker's sits `MascotPlacement.peek` of its size above the edge, the rest behind the panel.
    func testEachCharacterSitsOnThePanelsTopEdgeByItsSeat() throws {
        for theme in Themes.all {
            let character = try XCTUnwrap(theme.jumpCharacter, "\(theme.id.label) has no character")
            let w = host(chat(theme: theme, turns: 1, reply: "start in alfama."))
            defer { w.isHidden = true }
            let top = try panelTop(w)
            let size = Int(character.peek)
            // the theme's own ink test: the moon has no dark outline, only its pale disc off the ground
            let margin = try assetTopInk(character.asset, size: size, ink: ink(theme, ground: (255, 255, 255)))
            let shown = Int((CGFloat(size) - JumpCharacterGeometry.sink(CGFloat(size), character)).rounded())
            let p = pixels(w)
            let ink = try XCTUnwrap(inkBox(p, xs: (p.w - 110)..<(p.w - 12), ys: Int(top) - size - 24..<Int(top) - 6,
                                           ink: ink(theme, ground: screenGround(theme))),
                                    "\(theme.id.label): no character over the composer").rows
            let expected = Int(top) - shown + margin
            // the idle bob (the maintainer's call, 2026-12-02) lifts it 0…2×bob at whatever moment the frame is taken
            let lift = Int(2 * MascotMotion.bob)
            XCTAssert(ink.lowerBound >= expected - lift - 4 && ink.lowerBound <= expected + 4,
                      "\(theme.id.label) (\(character.seat)): the character's top is \(ink.lowerBound - expected) pt off (the idle lifts 0…\(lift))")
        }
    }

    /// the maintainer's call, 2026-12-02 ("It used to be half hidden by the composer which was nice"): a peeker's lower part is behind the
    /// panel, not clipped and not drawn over it. Every pixel of the panel's top band across the character's columns (clear
    /// of the panel's rounded corner) is the panel's own colour, as it is at the panel's middle; in dark, below the glass's rim.
    func testThePanelCoversAPeekersLowerPart() throws {
        // dark too: the glass there blurred what is behind it into a ghost of the lower body (179–301 px of the band)
        var darkRim = 0, darkRimChecked = 0, strayRim = 0
        for style in [UIUserInterfaceStyle.light, .dark] {
        for theme in Themes.all where theme.jumpCharacter?.seat == .peek {
            let character = try XCTUnwrap(theme.jumpCharacter)
            let w = host(chat(theme: theme, turns: 1, reply: "start in alfama."), style: style)
            defer { w.isHidden = true }
            let top = try panelTop(w)
            let size = character.peek
            let sink = Int(JumpCharacterGeometry.sink(size, character).rounded(.down))
            let p = pixels(w)
            // the character's art: `end` in from the panel's right (the inset's 16), `size` wide
            let right = p.w - 16 - Int(MascotPlacement.end), left = right - Int(size)
            let xs = (left + 4)..<min(right, p.w - 16 - Int(theme.shape.panelRadius) - 2)
            let rows = (Int(top) + 3)..<(Int(top) + sink - 1)
            var offByRow = [Int](repeating: 0, count: rows.count), checked = 0
            for (r, y) in rows.enumerated() {
                let ref = (y * p.w + p.w / 2) * 4
                for x in xs {
                    let i = (y * p.w + x) * 4
                    checked += 1
                    if (0..<3).contains(where: { abs(Int(p.data[i + $0]) - Int(p.data[ref + $0])) > 8 }) { offByRow[r] += 1 }
                }
            }
            let mode = style == .dark ? "dark" : "light"
            XCTAssertGreaterThan(checked, 100, "\(theme.id.label) \(mode): nothing measured")
            // the maintainer's call, 2026-12-02, option (a): in dark the glass may refract the peeker's chin into its rim band; the body may not show it.
            // A shallow peeker's band can be all rim (axolotl's): the body is then the rows past it, possibly none.
            let rim = style == .dark ? min(Self.glassRimRows, rows.count) : 0
            let rimOff = offByRow.prefix(rim).reduce(0, +), bodyOff = offByRow.dropFirst(rim).reduce(0, +)
            print("GHOST \(theme.id.label) \(mode): body \(bodyOff) of \((rows.count - rim) * xs.count), rim \(rimOff) of \(rim * xs.count), rows \(offByRow)")
            XCTAssertEqual(bodyOff, 0, "\(theme.id.label) \(mode): \(bodyOff) of \((rows.count - rim) * xs.count) pixels in the panel's body over the character (below a \(rim) pt rim) are not the panel's")
            if style == .dark {
                darkRim += rimOff; darkRimChecked += rim * xs.count
                // The chin: columns whose band just above the edge is not the ground at the panel's middle.
                func off(_ x: Int, _ y: Int) -> Bool {
                    let i = (y * p.w + x) * 4, ref = (y * p.w + p.w / 2) * 4
                    return (0..<3).contains { abs(Int(p.data[i + $0]) - Int(p.data[ref + $0])) > 8 }
                }
                // The rim is judged out past the art's leading side too: a wide peeker's chin spans every art column,
                // and a check with no column clear of the chin judges nothing.
                let rimXs = max(16 + Int(theme.shape.panelRadius) + 2, xs.lowerBound - Self.glassRimSide)..<xs.upperBound
                let chin = rimXs.filter { x in ((Int(top) - 6)..<(Int(top) - 2)).contains { off(x, $0) } }
                let clear = rimXs.filter { x in !chin.contains { abs($0 - x) <= Self.glassRimReach } }
                let stray = rows.prefix(rim).reduce(0) { sum, y in sum + clear.filter { off($0, y) }.count }
                strayRim += stray
                print("GHOST \(theme.id.label) dark rim: \(rimOff) off, \(stray) with no chin above; chin \(chin.count) of \(rimXs.count) columns, \(clear.count) clear")
                XCTAssertGreaterThanOrEqual(clear.count, Self.glassRimClear, "\(theme.id.label) dark: only \(clear.count) rim columns are clear of the chin, so the rim judges nothing")
            }
        }
        }
        // the maintainer's call, 2026-12-02, option (a) allows the chin in the rim, so its share is no measure of the cover (1718 vs 1780 of
        // 2128 with and without it on 26.5; the body check above is the cover's, 0 vs 331): only where it comes from is.
        print("GHOST dark rim, all peekers: \(darkRim) of \(darkRimChecked), \(strayRim) with no chin above")
        XCTAssertEqual(strayRim, 0, "dark: \(strayRim) rim pixels over the peekers are off where no chin is above them (\(darkRim) of \(darkRimChecked) off in all)")
    }

    /// `pixels` at `scale` pixels a point: the seat's measures want finer than a point (0.02 of a 62 pt drawing is 1.2 pt).
    private func pixels(_ window: UIWindow, scale k: Int) -> (data: [UInt8], w: Int, h: Int) {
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
        return (data, w, h)
    }

    private typealias Ink = (Int, Int, Int) -> Bool

    /// What counts as a character's ink: its dark outline (lum under 150) over a patterned ground; over a plain one (the
    /// moon has no outline) anything 20 off `ground`.
    private func ink(_ theme: ThemeTokens, ground: (Int, Int, Int)) -> Ink {
        if theme.background == nil { return { r, g, b in max(abs(r - ground.0), abs(g - ground.1), abs(b - ground.2)) > 20 } }
        return { r, g, b in (r * 299 + g * 587 + b * 114) / 1000 < 150 }
    }

    private func screenGround(_ theme: ThemeTokens) -> (Int, Int, Int) {
        let g = theme.tokens(dark: false).ground
        return (Int((g.r * 255).rounded()), Int((g.g * 255).rounded()), Int((g.b * 255).rounded()))
    }

    /// The ink's bounds in `xs` × `ys`: rows and columns.
    private func inkBox(_ p: (data: [UInt8], w: Int, h: Int), xs: Range<Int>, ys: Range<Int>,
                        ink: Ink = { r, g, b in (r * 299 + g * 587 + b * 114) / 1000 < 150 }) -> (rows: ClosedRange<Int>, cols: ClosedRange<Int>)? {
        var y0 = Int.max, y1 = Int.min, x0 = Int.max, x1 = Int.min
        for y in ys where y >= 0 && y < p.h {
            for x in xs where x >= 0 && x < p.w {
                let i = (y * p.w + x) * 4
                if ink(Int(p.data[i]), Int(p.data[i + 1]), Int(p.data[i + 2])) {
                    y0 = min(y0, y); y1 = max(y1, y); x0 = min(x0, x); x1 = max(x1, x)
                }
            }
        }
        return y0 <= y1 ? (y0...y1, x0...x1) : nil
    }

    /// The character drawn alone at rest (its part as the rest pose shows it) at `size` points, `k` px a point, on white.
    private func assetInk(_ theme: ThemeTokens, size: CGFloat, scale k: Int) throws -> (rows: ClosedRange<Int>, cols: ClosedRange<Int>) {
        let character = try XCTUnwrap(theme.jumpCharacter)
        let partAlpha = JumpReactions.rest(character.reaction).partAlpha
        let renderer = ImageRenderer(content: Image(character.asset).resizable().scaledToFit().frame(width: size, height: size)
            .overlay {
                if let part = character.part {
                    Image(part).resizable().scaledToFit().frame(width: size, height: size).opacity(partAlpha)
                }
            }
            .background(Color.white))
        renderer.scale = CGFloat(k)
        let image = try XCTUnwrap(renderer.cgImage)
        let n = image.width
        var data = [UInt8](repeating: 0, count: n * n * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        return try XCTUnwrap(inkBox((data, n, n), xs: 0..<n, ys: 0..<n, ink: ink(theme, ground: (255, 255, 255))), "\(character.asset) has no ink")
    }

    /// A chat with the keyboard up: the safe area grows by the keyboard (less the home indicator's inset) and the chat
    /// hears keyboardWillShow, as on the device.
    private func hostKeyboardUp<V: View>(_ view: V, keyboard: CGFloat) -> UIWindow {
        let w = host(view, settle: 2)
        w.rootViewController?.additionalSafeAreaInsets.bottom = keyboard - w.safeAreaInsets.bottom
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        pump(w, 10)
        return w
    }

    /// A character over the composer, `k` px a point: the panel's top edge, the ink's box at rest and the fit's worst
    /// miss. The idle bob runs from appear at an unknown phase, so the samples (two periods) are fitted to the bob's
    /// curve: each sample's top less the bob at its time is the rest top, for the phase that makes them agree best.
    private struct Seat { let edge: Int; let restTop: Double; let cols: ClosedRange<Int>; let miss: Double; let rose: Double; let widths: ClosedRange<Int> }

    private static func firstView<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let found = firstView(type, in: sub) { return found } }
        return nil
    }

    private func seat(_ w: UIWindow, _ theme: ThemeTokens, scale k: Int) throws -> Seat {
        let edge = Int((try panelTop(w)) * CGFloat(k))
        // the widest columns over every sample: one frame's faint outline pixels come and go with the bob's sub-pixel
        // offset, and a 1 px narrower frame read a 44 pt sloth as 43 (moon-green1.log)
        var samples: [(t: Double, top: Int)] = [], cols: ClosedRange<Int>?, widths: ClosedRange<Int>?
        let start = Date()
        // the chat in use (a scroll's delegate call), so the bob never rests mid-sample (JumpCharacterRestTests);
        // a wake while moving keeps the phase, so the fit is unchanged
        let transcript = Self.firstView(PinningCollectionView.self, in: w)
        for _ in 0..<26 {
            if let transcript { transcript.delegate?.scrollViewDidScroll?(transcript) }
            let t = Date().timeIntervalSince(start)
            let p = pixels(w, scale: k)
            // the character's columns, from 120 pt above the edge down to it (the hidden part draws nothing there)
            let box = try XCTUnwrap(inkBox(p, xs: (p.w - 130 * k)..<(p.w - 16 * k), ys: (edge - 120 * k)..<edge,
                                           ink: ink(theme, ground: screenGround(theme))),
                                    "\(theme.id.label): no character over the composer")
            samples.append((t, box.rows.lowerBound))
            cols = cols.map { min($0.lowerBound, box.cols.lowerBound)...max($0.upperBound, box.cols.upperBound) } ?? box.cols
            widths = widths.map { min($0.lowerBound, box.cols.count)...max($0.upperBound, box.cols.count) } ?? box.cols.count...box.cols.count
            RunLoop.main.run(until: Date().addingTimeInterval(MascotMotion.period / 12))
        }
        var best = (miss: Double.infinity, rest: 0.0, rose: 0.0)
        for i in 0..<240 {
            let t0 = MascotMotion.period * Double(i) / 240
            let rests = samples.map { Double($0.top) - Double(JumpCharacterMotion.bob(at: $0.t - t0)) * Double(k) }
            let mean = rests.reduce(0, +) / Double(rests.count)
            let miss = rests.map { abs($0 - mean) }.max()!
            if miss < best.miss {
                best = (miss, mean, -Double(samples.map { JumpCharacterMotion.bob(at: $0.t - t0) }.min()!))
            }
        }
        return Seat(edge: edge, restTop: best.rest, cols: cols!, miss: best.miss / Double(k), rose: best.rose, widths: widths!)
    }

    /// One character's measures with the keyboard down or up: hidden share of its drawing, its size, and failures.
    private func measure(_ theme: ThemeTokens, keyboard: CGFloat) throws -> (hidden: Double, below: Double, shown: Double, size: CGFloat, failures: [String]) {
        let k = 3, label = keyboard == 0 ? "chat" : "keyboard"
        let character = try XCTUnwrap(theme.jumpCharacter)
        // an open thread with no turns: the chat's size, and no text in the character's columns
        let view = chat(theme: theme, turns: 0)
        let w = keyboard == 0 ? host(view) : hostKeyboardUp(view, keyboard: keyboard)
        defer { w.isHidden = true }
        let s = try seat(w, theme, scale: k)
        // the size, read back from the ink's width on screen against the drawing alone
        // the size whose drawing alone is as wide as the widest frame on screen, from the sizes either side of the ratio's
        // (a ratio rounded alone read a 44 pt moon as 45 and a 44 pt sloth as 43)
        let natural = try assetInk(theme, size: character.peek, scale: k)
        let estimate = character.peek * CGFloat(s.cols.count) / CGFloat(natural.cols.count)
        var size = estimate.rounded(), widthAtSize = Int.max
        for candidate in stride(from: estimate.rounded(.down) - 1, through: estimate.rounded(.up) + 1, by: 1) {
            let alone = try assetInk(theme, size: candidate, scale: k).cols.count
            if abs(alone - s.cols.count) < abs(widthAtSize - s.cols.count) { size = candidate; widthAtSize = alone }
        }
        let drawn = Double(try assetInk(theme, size: size, scale: k).rows.count)
        // the screen's top ink row is the drawing's first: its last sits `drawn` rows on
        let below = s.restTop + drawn - Double(s.edge)
        let hidden = below / drawn
        print(String(format: "PEEK %@ %@ size %.0f: hidden %.3f (drawn %.1f pt, %.1f pt below the edge), fit miss %.2f pt, rose %.1f pt; ink %d…%d px wide over the samples, %d alone at %.0f pt",
                     theme.id.label, label, size, hidden, drawn / Double(k), below / Double(k), s.miss, s.rose,
                     s.widths.lowerBound, s.widths.upperBound, widthAtSize, size))
        var failures: [String] = []
        // the bob's peak is drawn whole: the samples ride its full curve (a cut top would miss it by up to 2×bob; a sway or
        // an ear's part moves the top up to 2 pt on its own)
        if s.miss > 2.5 || s.rose < 2 * Double(MascotMotion.bob) - 1 {
            failures.append(String(format: "%@ %@: the top misses the bob's curve by %.1f pt (peak sampled %.1f pt up)", theme.id.label, label, s.miss, s.rose))
        }
        let target = JumpCharacterGeometry.visibleHitArea(size: size, character: character)
        print(String(format: "TARGET %@ %@ size %.0f: %.1f × %.1f pt above the edge", theme.id.label, label, size, target.width, target.height))
        if target.height < 44 || target.width < 44 {
            failures.append("\(theme.id.label) \(label) at \(size) pt: a \(target.width)×\(target.height) pt target above the edge")
        }
        return (hidden, below / Double(k), (drawn - below) / Double(k), size, failures)
    }

    /// The maintainer's call, 2026-12-03 (kit: mascot 62, peek, 78% showing): "i think it looks better without paws but still behind composer".
    /// At a dev commit the seat hid 22% of the ART BOX, but the drawings start well inside it (the cloud sheep's ink begins
    /// 37% down its box, mochi's at 3%): measured, mochi hid 0.19 of its drawing and the cloud sheep 0.30. A peeker hides
    /// its `hides` share of its DRAWN height (its ink, the part as it rests) below the panel's top edge at rest, ±0.02;
    /// the bob's peak draws whole; the part above the edge keeps a 44 pt target.
    private func checkPeekers(keyboard: CGFloat) throws {
        executionTimeAllowance = 300
        var failures: [String] = []
        for theme in Themes.shown where theme.jumpCharacter?.seat == .peek {
            let m = try measure(theme, keyboard: keyboard)
            let c = theme.jumpCharacter!
            let want = Double(c.hides ?? 1 - MascotPlacement.peek)
            if abs(m.hidden - want) > 0.02 {
                failures.append(String(format: "%@: %.3f of the drawing hidden, want %.2f ± 0.02", theme.id.label, m.hidden, want))
            }
            // the maintainer's call, 2026-12-03: with the keyboard up a peeker shows no more than the same chat at rest, and still peeks
            if keyboard > 0 {
                let rest = Double((1 - (c.hides ?? 1 - MascotPlacement.peek)) * (c.ink.upperBound - c.ink.lowerBound) * c.peek)
                print(String(format: "PEEK %@ shown %.1f pt with the keyboard, %.1f pt at the chat's rest", theme.id.label, m.shown, rest))
                if m.shown > rest + 1 { failures.append(String(format: "%@: %.1f pt shows with the keyboard, over the chat's %.1f", theme.id.label, m.shown, rest)) }
                if m.below < 1 { failures.append(String(format: "%@: whole with the keyboard (%.1f pt below the edge)", theme.id.label, m.below)) }
            }
            failures += m.failures
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testAPeekerHidesItsShareOfItsDrawingAtTheChatSize() throws { try checkPeekers(keyboard: 0) }

    func testAPeekerHidesItsShareOfItsDrawingWithTheKeyboardUp() throws { try checkPeekers(keyboard: 336) }

    /// The maintainer's call, 2026-12-03 ("ok lets do b3", option b3): teemoon's moon is a moonrise, a 76 pt
    /// box in a chat with 0.45 ± 0.03 of its disc behind the panel, at rest and with the keyboard up; its part above the
    /// edge keeps a 44 pt target.
    func testTheMoonRisesWithItsLowerPartBehindThePanel() throws {
        executionTimeAllowance = 300
        var failures: [String] = []
        for keyboard: CGFloat in [0, 336] {
            let m = try measure(Themes.teemoon, keyboard: keyboard)
            if abs(m.hidden - 0.45) > 0.03 { failures.append(String(format: "keyboard %.0f: %.3f of the disc hidden, want 0.45 ± 0.03", keyboard, m.hidden)) }
            if keyboard == 0, abs(m.size - 76) > 1 { failures.append("a \(m.size) pt moon in a chat, want 76") }
            failures += m.failures
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// The moon's glow (moon-b3.svg): in dark a soft copy of its disc shows just outside it; in light nothing does, and
    /// never a ring. The ring 1.5 pt outside the disc, against the ground.
    func testTheMoonGlowsInDarkOnly() throws {
        let c = try XCTUnwrap(Themes.teemoon.jumpCharacter)
        let size: CGFloat = 76, k = 3
        for dark in [false, true] {
            let ground = Themes.teemoon.tokens(dark: dark).ground
            let g = (Int((ground.r * 255).rounded()), Int((ground.g * 255).rounded()), Int((ground.b * 255).rounded()))
            let suite = "jump-character-glow"
            UserDefaults().removePersistentDomain(forName: suite)
            let renderer = ImageRenderer(content: JumpCharacterView(character: c, size: size, model: JumpCharacterModel())
                .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!))
                .environment(\.colorScheme, dark ? .dark : .light)
                .padding(20)
                .background(Color(red: ground.r, green: ground.g, blue: ground.b)))
            renderer.scale = CGFloat(k)
            let image = try XCTUnwrap(renderer.cgImage)
            let (w, h) = (image.width, image.height)
            var data = [UInt8](repeating: 0, count: w * h * 4)
            data.withUnsafeMutableBytes { buf in
                let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            func off(_ x: Int, _ y: Int) -> Int {
                let i = (y * w + x) * 4
                return max(abs(Int(data[i]) - g.0), abs(Int(data[i + 1]) - g.1), abs(Int(data[i + 2]) - g.2))
            }
            // the disc: well off the ground (the glow's edge reaches ~40 in dark), the image's 1 px edge left out (it
            // read as ink once and made the whole frame the disc). Found, not placed: the idle's bob moves it up to 6 pt.
            let threshold = dark ? 60 : 20
            var x0 = Int.max, x1 = Int.min, y0 = Int.max, y1 = Int.min
            for y in 3..<(h - 3) { for x in 3..<(w - 3) where off(x, y) > threshold { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            XCTAssertLessThan(x0, x1, "\(dark ? "dark" : "light"): no moon")
            let cx = Double(x0 + x1) / 2, cy = Double(y0 + y1) / 2, r = Double(x1 - x0) / 2
            let drawn = Double(c.ink.upperBound - c.ink.lowerBound) / 2 * Double(size) * Double(k)
            XCTAssertEqual(r, drawn, accuracy: 1.5 * Double(k), "\(dark ? "dark" : "light"): the disc found is not the moon's")
            var ring: [Int] = []
            for a in stride(from: 0.0, to: 360.0, by: 10) {
                let rr = r + 1.5 * Double(k), t = a * .pi / 180
                let x = Int((cx + rr * cos(t)).rounded()), y = Int((cy + rr * sin(t)).rounded())
                if x >= 0, x < w, y >= 0, y < h { ring.append(off(x, y)) }
            }
            let mean = Double(ring.reduce(0, +)) / Double(max(1, ring.count))
            print(String(format: "GLOW %@: disc r %.1f pt, ring 1.5 pt out: mean %.1f, max %d off the ground (%d samples; centre %d, corner %d)",
                         dark ? "dark" : "light", r / Double(k), mean, ring.max() ?? -1, ring.count, off(Int(cx), Int(cy)), off(2, 2)))
            if dark {
                XCTAssertGreaterThan(mean, 8, "dark: no glow outside the disc")
                // a soft copy, not a ring: the glow fades outward
                XCTAssertLessThan(ring.max() ?? 0, 70, "dark: the glow's edge is hard")
            } else {
                XCTAssertLessThanOrEqual(ring.max() ?? 99, 4, "light: something is drawn outside the disc")
            }
        }
    }

    /// The review stills (peek-depth): each shown character over a chat with turns, light and dark, the
    /// keyboard down and up (the keyboard's space left blank), and mochi as the box-based seat drew it before (its ink
    /// read as the whole box), written to the runner's temp folder (the paths print).
    func testPeekStills() throws {
        executionTimeAllowance = 300
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("peek-stills")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var before = Themes.mochi
        before.mascot?.ink = 0...1
        let shots = Themes.shown.map { ($0, $0.id.rawValue) } + [(before, "mochi-before")]
        for (theme, name) in shots {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for keyboard in [false, true] where name != "mochi-before" || style == .light {
                    let view = chat(theme: theme, turns: 3, reply: "start in alfama, then walk down to the river.")
                    // the open settles first either way: a 2-pump open shoots the keyboard over an undrawn transcript
                    let w = host(view, settle: 14, style: style)
                    defer { w.isHidden = true }
                    if keyboard {
                        w.rootViewController?.additionalSafeAreaInsets.bottom = 336 - w.safeAreaInsets.bottom
                        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
                        pump(w, 14)
                    }
                    let image = UIGraphicsImageRenderer(bounds: w.bounds, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 3; return f }())
                        .image { _ in _ = w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
                    let url = dir.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light")\(keyboard ? "-keyboard" : "").png")
                    try XCTUnwrap(image.pngData()).write(to: url)
                    print("STILL \(url.path)")
                }
            }
        }
    }

    /// A chat window at the overlap test's config: `turns`, the keyboard up or down, `category`.
    private func hostChat(_ theme: ThemeTokens, turns: Int, keyboard: Bool, category: UIContentSizeCategory) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let w = UIWindow(windowScene: scene)
        w.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        w.overrideUserInterfaceStyle = .light
        w.traitOverrides.preferredContentSizeCategory = category
        w.rootViewController = UIHostingController(rootView: chat(theme: theme, turns: turns))
        w.makeKeyAndVisible()
        pump(w, keyboard ? 6 : 12)
        if keyboard {
            w.rootViewController?.additionalSafeAreaInsets.bottom = 336 - w.safeAreaInsets.bottom
            NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
            pump(w, 10)
        }
        return w
    }

    /// The maintainer's call, 2026-12-03 (Android found it): at the end of a chat the last turn ends above the character, never under it;
    /// with the keyboard up the chat is not pushed behind the composer. The lowest cell on screen against the character's
    /// drawing at the bob's peak, measured over the same chat with no turns (no text in its columns).
    private func checkLastTurnClearsTheCharacter(keyboard: Bool, category: UIContentSizeCategory) throws {
        executionTimeAllowance = 300
        var failures: [String] = []
        for theme in Themes.shown {
            let bare = hostChat(theme, turns: 0, keyboard: keyboard, category: category)
            let s = try seat(bare, theme, scale: 1)
            bare.isHidden = true
            let drawnTop = CGFloat(s.restTop - s.rose)
            for turns in [1, 8] {
                let label = "\(theme.id.label) \(keyboard ? "keyboard" : "chat") \(category == .large ? "default" : "AX3") \(turns == 1 ? "short" : "long")"
                let w = hostChat(theme, turns: turns, keyboard: keyboard, category: category)
                defer { w.isHidden = true }
                let cv = try XCTUnwrap(find(w) { $0 is PinningCollectionView } as? PinningCollectionView, label)
                guard let last = cv.visibleCells.map({ $0.convert($0.bounds, to: w) }).filter({ $0.height > 1 }).max(by: { $0.maxY < $1.maxY }) else {
                    failures.append("\(label): no cell on screen"); continue
                }
                let edge = try panelTop(w)
                let drawn = CGRect(x: CGFloat(s.cols.lowerBound), y: drawnTop, width: CGFloat(s.cols.count), height: edge - drawnTop)
                // the row's own bottom padding (MascotPlacement.rowEnd) is blank: its content ends above it
                let content = CGRect(x: last.minX, y: last.minY, width: last.width, height: last.height - MascotPlacement.rowEnd)
                print(String(format: "OVERLAP %@: last cell %.1f…%.1f (content to %.1f), character drawn top %.1f (bob peak), edge %.1f (bare %d), gap %.1f",
                             label, last.minY, last.maxY, content.maxY, drawnTop, edge, s.edge, drawnTop - content.maxY))
                if content.maxY > edge + 0.5 {
                    failures.append(String(format: "%@: the last turn ends %.1f pt behind the composer", label, content.maxY - edge))
                } else if content.intersects(drawn) {
                    failures.append(String(format: "%@: the last turn runs %.1f pt into the character", label, content.maxY - drawnTop))
                }
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testTheLastTurnClearsTheCharacterAtRest() throws { try checkLastTurnClearsTheCharacter(keyboard: false, category: .large) }
    func testTheLastTurnClearsTheCharacterAtRestAX3() throws { try checkLastTurnClearsTheCharacter(keyboard: false, category: .accessibilityExtraLarge) }
    func testTheLastTurnClearsTheCharacterWithTheKeyboard() throws { try checkLastTurnClearsTheCharacter(keyboard: true, category: .large) }
    func testTheLastTurnClearsTheCharacterWithTheKeyboardAX3() throws { try checkLastTurnClearsTheCharacter(keyboard: true, category: .accessibilityExtraLarge) }

    /// Dark glass's rim band below the 3 pt skipped: with the cover in, the 8 peekers' refraction reaches top+3…top+9 (top+9
    /// only as the idle bobs; seat3-ghost-measure.log, seat3-final-batch.log), top+10 on is clean. With it out, the summed
    /// rim is about twice (seat3-ghost-red.log).
    static let glassRimRows = 7
    /// How far sideways (pt) the dark glass's rim carries what is just above its edge.
    static let glassRimReach = 4
    /// How far (pt) past the art's leading side the dark rim is judged: columns there have no chin above them. 24, not
    /// 16: nap cat's and shiba's chins left 7 and 6 columns clear in dark (2026-12-25), too few to judge.
    static let glassRimSide = 24
    /// The fewest columns clear of the chin that still judge the rim.
    static let glassRimClear = 8

    /// The maintainer's call, 2026-12-01: "there's also a chevron visible ... next to the character that shouldnt be there". Scrolled up
    /// in a character's theme the jump is available and no chevron shows; in a theme without one the chevron stays.
    func testScrolledUpACharacterThemeShowsNoChevron() throws {
        var plain = ThemeTokens.default
        plain.character = nil   // every shipping theme has a character; a theme without one keeps the chevron
        for (theme, chevron) in [(Themes.mochi, false), (Themes.teemoon, false), (plain, true)] {
            let w = host(chat(theme: theme, turns: 12), settle: 14)
            defer { w.isHidden = true }
            let cv = try XCTUnwrap(find(w) { $0 is PinningCollectionView } as? PinningCollectionView)
            let transcript = try XCTUnwrap(cv.delegate as? TranscriptViewController)
            Thread.sleep(forTimeInterval: 1.6)   // outlive the open's settle
            cv.abandonGlide()
            cv.contentOffset.y = 0
            pump(w, 4)
            XCTAssertTrue(transcript.isJumpToLatestShown, "\(theme.id.label): scrolled up, the jump is available")
            let host = try XCTUnwrap(find(w) { $0.accessibilityIdentifier == "chat.jumpToLatest.host" })
            XCTAssertEqual(host.alpha > 0.5, chevron, "\(theme.id.label): the chevron \(chevron ? "must" : "must not") show")
        }
    }

    /// As on Android: the transcript fades at the composer's top edge, behind the character; the character's strip
    /// has no ground of its own. Scrolled a little up, the reply's text runs on through the strip, left of the character,
    /// to within the fade's reach of the panel.
    func testTheTranscriptRunsOnBehindTheCharacterToThePanel() throws {
        let w = host(chat(theme: Themes.mochi, turns: 6), settle: 14)
        defer { w.isHidden = true }
        let cv = try XCTUnwrap(find(w) { $0 is PinningCollectionView } as? PinningCollectionView)
        Thread.sleep(forTimeInterval: 1.6)
        cv.abandonGlide()
        for lift: CGFloat in [180, 193] {
            cv.contentOffset.y = cv.maxContentOffsetY - lift
            pump(w, 3)
            let top = try panelTop(w)
            let p = pixels(w)
            let ink = try XCTUnwrap(inkRows(p, xs: 24..<(p.w - 140), ys: Int(top) - 62..<Int(top) - 2),
                                    "lifted \(lift): no transcript text in the character's strip")
            XCTAssertGreaterThan(ink.upperBound, Int(top) - 40, "lifted \(lift): the text stops \(Int(top) - ink.upperBound) pt above the panel")
        }
    }
    // MARK: - one size: the keyboard and the empty chat never resize the character (the maintainer's call, 2026-12-03 and 2026-12-05)

    /// A chat with the keyboard down or up (keyboardWillShow first, then the safe area, as on the device); `empty` has no
    /// thread, else a thread with `turns` (none: the chat's size with no text in the character's columns).
    private func hostSized(_ theme: ThemeTokens, empty: Bool, turns: Int = 0, reply: String = JumpCharacterChatTests.reply,
                           keyboard: Bool, category: UIContentSizeCategory) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let w = UIWindow(windowScene: scene)
        w.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        w.overrideUserInterfaceStyle = .light
        w.traitOverrides.preferredContentSizeCategory = category
        w.rootViewController = UIHostingController(rootView: chat(theme: theme, turns: turns, reply: reply, empty: empty))
        w.makeKeyAndVisible()
        pump(w, 8)
        if keyboard {
            NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
            w.rootViewController?.additionalSafeAreaInsets.bottom = 336 - w.safeAreaInsets.bottom
            pump(w, 8)
        }
        return w
    }

    /// One size everywhere (the maintainer's call, 2026-12-05: "the moon icon (and perhaps others) is still oversized when the
    /// keyboard is showing"): the character is drawn at its chat size on an empty chat too, keyboard down or up, so the
    /// first send never resizes it. Every shown theme; the drawing's columns are read from the screen (the idle bob moves
    /// only its top), its size against the drawing alone at the chat size.
    private func checkTheKeyboardKeepsTheSize(category: UIContentSizeCategory) throws {
        executionTimeAllowance = 300
        var failures: [String] = []
        for theme in Themes.shown {
            let m = try XCTUnwrap(theme.jumpCharacter)
            let natural = m.peek
            // The drawing alone, once per theme: one reference for every pass. Re-rendered per pass it read mochi's
            // identical drawn columns (318...366 at rest and keyboard up) as 49 and 61 pt (Mac Renders run, 2026-12-19).
            let alone = try assetInk(theme, size: natural, scale: 1).cols.count
            var seen: [(label: String, size: CGFloat, cols: ClosedRange<Int>)] = []
            for empty in [false, true] {
                for keyboard in [false, true] {
                    let label = "\(empty ? "empty" : "chat") \(keyboard ? "keyboard" : "rest")"
                    let full = "\(theme.id.label) \(label) \(category == .large ? "default" : "AX3")"
                    let w = hostSized(theme, empty: empty, keyboard: keyboard, category: category)
                    defer { w.isHidden = true }
                    let edge = Int(try panelTop(w))
                    let p = pixels(w)
                    guard let box = inkBox(p, xs: (p.w - 150)..<(p.w - 16), ys: (edge - 150)..<edge,
                                           ink: ink(theme, ground: screenGround(theme))) else {
                        failures.append("\(full): no character drawn over the composer"); continue
                    }
                    let size = (natural * CGFloat(box.cols.count) / CGFloat(alone)).rounded()
                    print(String(format: "SIZE %@: about %.0f pt (chat size %.0f), drawn cols %d…%d (%d wide), top %d pt over the edge", full, size,
                                 natural, box.cols.lowerBound, box.cols.upperBound, box.cols.count, edge - box.rows.lowerBound))
                    seen.append((label, size, box.cols))
                }
            }
            guard let first = seen.first else { continue }
            for s in seen.dropFirst() where abs(first.size - s.size) > 2 || abs(first.cols.lowerBound - s.cols.lowerBound) > 2
                || abs(first.cols.upperBound - s.cols.upperBound) > 2 {
                failures.append("\(theme.id.label): \(first.size) pt over \(first.cols) (\(first.label)), \(s.size) pt over \(s.cols) (\(s.label))")
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testTheKeyboardKeepsTheCharactersSize() throws { try checkTheKeyboardKeepsTheSize(category: .large) }
    func testTheKeyboardKeepsTheCharactersSizeAX3() throws { try checkTheKeyboardKeepsTheSize(category: .accessibilityExtraLarge) }

    // MARK: - the end gap (the maintainer's call, 2026-12-03, on device: "Is there too much vertical padding at the end?")

    /// The maintainer's call, 2026-12-03: at the end of a chat the last text line ends the character's drawing above the panel's top edge
    /// plus 12 pt over that edge (16 with no character), ± 4: never the whole box plus the old padding. Every shown theme,
    /// the keyboard down and up; the text never reaches the character's columns at the bob's peak.
    func testTheEndGapIsTheCharactersDrawingPlus12() throws {
        executionTimeAllowance = 300
        var failures: [String] = []
        var plain = ThemeTokens.default
        plain.character = nil
        for theme in Themes.shown + [plain] {
            for keyboard in [false, true] {
                let label = "\(theme.jumpCharacter == nil ? "no character" : theme.id.label) \(keyboard ? "keyboard" : "rest")"
                let w = hostSized(theme, empty: false, turns: 3, reply: String(repeating: Self.reply, count: 3), keyboard: keyboard, category: .large)
                defer { w.isHidden = true }
                // at the chat's real end: its last turn is longer than the screen (no pinned-turn slack; one reply was not)
                let cv = try XCTUnwrap(find(w) { $0 is PinningCollectionView } as? PinningCollectionView, label)
                cv.abandonGlide()
                cv.contentOffset.y = cv.maxContentOffsetY
                pump(w, 3)
                let edge = try panelTop(w)
                let p = pixels(w)
                // the transcript's text: left of the character's columns, from the title bar down to the edge
                guard let rows = inkRows(p, xs: 24..<(p.w - 150), ys: 140..<Int(edge) - 1) else {
                    failures.append("\(label): no text above the composer"); continue
                }
                let last = rows.upperBound
                let gap = edge - CGFloat(last + 1)
                let want: CGFloat
                if let m = theme.jumpCharacter {
                    let size = MascotPlacement.size(m)
                    want = JumpCharacterGeometry.visible(size, m) - m.ink.lowerBound * size + 12
                } else { want = 16 }
                print(String(format: "ENDGAP %@: last text row %d, edge %.1f, gap %.1f pt, want %.1f", label, last, edge, gap, want))
                if abs(gap - want) > 4 { failures.append(String(format: "%@: %.1f pt from the last line to the composer, want %.1f ± 4", label, gap, want)) }
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }


    // MARK: - the theme row (the maintainer's call, 2026-12-03, "row"; ThemeRowPickerTests holds the motion)

    /// The chat's jump character model, through the transcript it hands the jump to.
    private func rowModel(_ window: UIWindow) throws -> JumpCharacterModel {
        func controllers(_ v: UIView) -> [TranscriptViewController] {
            (v.next as? TranscriptViewController).map { [$0] } ?? [] + v.subviews.flatMap(controllers)
        }
        let c = try XCTUnwrap(controllers(window).first, "no transcript")
        return try XCTUnwrap(c.jumpCharacter, "no jump character")
    }

    /// The panel's frame on screen (the composer field's container is the panel: its top edge and width).
    private func openRow(_ w: UIWindow, theme: ThemeTokens, reduceMotion: Bool) throws -> (JumpCharacterModel, ThemeRowLayout) {
        let model = try rowModel(w)
        let layout = try XCTUnwrap(model.rowLayout, "the chat wrote no row layout")
        let character = try XCTUnwrap(theme.jumpCharacter)
        XCTAssertTrue(model.openRow(current: theme.id, character: character, atGlobalX: layout.panelMinX + layout.homeX(layout.characters.firstIndex(of: character)!),
                                    reduceMotion: reduceMotion, now: Date()))
        pump(w, 7)
        XCTAssertEqual(model.row?.phase, .open, "the row did not settle open")
        return (model, layout)
    }

    /// The long press's row: all 7 shown characters drawn along the composer's top edge, one in each equal slot, each at its
    /// own seat depth (its top where the 44 pt drawing sunk by `JumpCharacterGeometry.sink` puts it), and the character at
    /// home gone from its spot. Reduce Motion holds them still at their seats.
    func testTheRowDrawsSevenCharactersAlongTheComposerAtTheirSeats() throws {
        let theme = Themes.teemoon
        let w = host(chat(theme: theme, turns: 0))
        defer { w.isHidden = true }
        let (model, layout) = try openRow(w, theme: theme, reduceMotion: true)
        defer { model.rowClosed() }
        let edge = Int(try panelTop(w))
        XCTAssertEqual(layout.count, 7)
        let p = pixels(w)
        var failures: [String] = []
        for i in 0..<7 {
            let m = layout.characters[i]
            let lo = Int(layout.panelMinX + layout.step * CGFloat(i)) + 1, hi = Int(layout.panelMinX + layout.step * CGFloat(i + 1)) - 1
            let margin = try assetTopInk(m.asset, size: 44, ink: ink(theme, ground: (255, 255, 255)))
            let expected = edge + Int((layout.rest(i) - 44).rounded()) + margin
            guard let box = inkBox(p, xs: lo..<hi, ys: (edge - 60)..<(edge - 2), ink: ink(theme, ground: screenGround(theme))) else {
                failures.append("slot \(i) (\(m.asset)): nothing drawn over the composer"); continue
            }
            print("ROW slot \(i) \(m.asset): top \(box.rows.lowerBound) want \(expected), bottom \(box.rows.upperBound), cols \(box.cols)")
            if abs(box.rows.lowerBound - expected) > 3 { failures.append("slot \(i) (\(m.asset)): top \(box.rows.lowerBound - expected) pt off its seat") }
            if box.rows.upperBound < edge - 4 { failures.append("slot \(i) (\(m.asset)): ends \(edge - box.rows.upperBound) pt above the edge") }
            let centre = Double(box.cols.lowerBound + box.cols.upperBound) / 2
            if abs(centre - Double(layout.panelMinX + layout.x(i))) > 6 { failures.append("slot \(i) (\(m.asset)): centred at \(centre), slot at \(layout.panelMinX + layout.x(i))") }
        }
        // the home spot, right of the last slot's character, is empty
        let home = inkBox(p, xs: Int(layout.panelMinX + layout.x(6)) + 24..<p.w - 16, ys: (edge - 60)..<(edge - 2),
                          ink: ink(theme, ground: screenGround(theme)))
        if let home { failures.append("the home spot still draws ink at \(home)") }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// No blur, dim or zoom, and the chat doesn't move: the transcript's text rows are where they were with the row open,
    /// while it slides, and after the close.
    func testTheTranscriptHoldsStillWhileTheRowIsOpen() throws {
        let theme = Themes.mochi
        let w = host(chat(theme: theme, turns: 3))
        defer { w.isHidden = true }
        let edge = Int(try panelTop(w))
        func rows() -> [Bool] {
            let p = pixels(w)
            return (140..<(edge - 130)).map { y in
                (16..<(p.w - 16)).contains { x in
                    let i = (y * p.w + x) * 4
                    return (Int(p.data[i]) * 299 + Int(p.data[i + 1]) * 587 + Int(p.data[i + 2]) * 114) / 1000 < 150
                }
            }
        }
        let before = rows()
        XCTAssertGreaterThan(before.filter { $0 }.count, 40, "no transcript text to watch")
        let (model, layout) = try openRow(w, theme: theme, reduceMotion: false)
        var failures: [String] = []
        func check(_ name: String) {
            let now = rows()
            let moved = zip(before, now).filter { $0 != $1 }.count
            print("ROW still \(name): \(moved) of \(before.count) rows changed")
            if moved > 0 { failures.append("\(name): \(moved) text rows changed") }
        }
        check("open")
        for slot in [6, 4, 2] {
            _ = model.moveRow(to: CGPoint(x: layout.panelMinX + layout.x(slot), y: layout.panelMinY), now: Date())
            pump(w, 3)
            check("on slot \(slot)")
        }
        XCTAssertEqual(model.row?.hover, 2)
        model.releaseRow(now: Date(), switcher: ThemeSwitcher(settings: AppSettings(defaults: UserDefaults(suiteName: "jump-character-chat")!)))
        pump(w, 10)
        XCTAssertNil(model.row, "the row did not close")
        check("closed")
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// A drag during the hold is the reader's: the reflow's anchor lets go at once and the offset they set stays.
    func testADragDuringTheReflowHoldWins() throws {
        let (view, settings) = followingChat(from: Themes.teemoon, turns: 12)
        let w = host(view, settle: 14)
        defer { w.isHidden = true }
        let cv = try XCTUnwrap(find(w) { $0 is PinningCollectionView } as? PinningCollectionView)
        let transcript = try XCTUnwrap(cv.delegate as? TranscriptViewController)
        Thread.sleep(forTimeInterval: 1.6)
        let (model, layout) = try openRow(w, theme: Themes.teemoon, reduceMotion: false)
        defer { model.rowClosed() }
        let slot = try XCTUnwrap(Themes.shown.firstIndex { $0.id == Themes.mochi.id })
        let id = try XCTUnwrap(model.moveRow(to: CGPoint(x: layout.panelMinX + layout.x(slot), y: layout.panelMinY), now: Date()))
        withAnimation(.easeInOut(duration: ThemeRowMotion.themeFade)) { ThemeSwitcher(settings: settings).preview(id) }
        w.layoutIfNeeded()   // the theme reaches the transcript and the hold is armed; its passes have not settled
        transcript.scrollViewWillBeginDragging(cv)
        let placed = cv.contentOffset.y - 300
        cv.contentOffset.y = placed
        pump(w, 6)
        print(String(format: "ROW anchor drag: placed %.1f, now %.1f", placed, cv.contentOffset.y))
        XCTAssertEqual(cv.contentOffset.y, placed, accuracy: 1, "the hold pulled the reader's drag back")
    }

    /// A chat whose theme follows the settings' shown theme (the preview over the saved one), as ContentView's root does:
    /// the row's hover changes the transcript's font. Returns the settings the switcher writes.
    private func followingChat(from theme: ThemeTokens, turns: Int) -> (some View, AppSettings) {
        let container = try! TestStore.inMemory()
        Self.keep.append(container)
        let t = ChatThread(); t.title = "two days in lisbon"; container.mainContext.insert(t)
        for i in 0..<turns {
            for (j, role) in [Role.user, .assistant].enumerated() {
                let m = Message(role: role, content: role == .user ? "two days in lisbon?" : Self.reply, thread: t)
                m.timestamp = Date().addingTimeInterval(Double(i * 2 + j - 1000)); container.mainContext.insert(m)
            }
        }
        let store = previewStore()
        let suite = "jump-character-chat-following"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        let view = ShownThemeHost(thread: t)
            .environment(settings).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
        return (view, settings)
    }

    /// The maintainer's call, 2026-12-03 ("shouldnt distort the screen when changing"), then the maintainer's call, 2026-12-06 (the row feel): a hover
    /// previews colours only, so hovering a theme with another font (teemoon's system font → mochi's M PLUS Rounded)
    /// reflows nothing; the release applies the font once, and the transcript holds at its bottom: at the end of a long
    /// chat the last message's bottom edge stays put; scrolled to the middle, the row nearest the chrome's top does.
    /// The viewport's bottom is the chrome's top, never `adjustedContentInset.bottom`: mid-chat that inset also carries
    /// the last prompt's reserve, so it names a row above the one the user reads at the panel, and the rows between rewrap.
    func testHoveringAThemeWithAnotherFontKeepsTheTranscriptsBottom() throws {
        var failures: [String] = []
        for place in ["end", "middle"] {
            let (view, settings) = followingChat(from: Themes.teemoon, turns: 12)
            let w = host(view, settle: 14)
            defer { retire(w) }
            let cv = try XCTUnwrap(find(w) { $0 is PinningCollectionView } as? PinningCollectionView)
            Thread.sleep(forTimeInterval: 1.6)   // outlive the open's settle
            if place == "middle" {
                cv.abandonGlide()
                cv.contentOffset.y = cv.maxContentOffsetY / 2
                pump(w, 4)
            }
            // Where the transcript ends for the reader: the bottom chrome's top (moved down by the character's end trim)
            // over the home indicator, the line the reflow hold anchors to.
            var responder: UIResponder? = cv
            while let r = responder, !(r is TranscriptViewController) { responder = r.next }
            let vc = try XCTUnwrap(responder as? TranscriptViewController, "\(place): no transcript controller")
            let viewportBottom = cv.convert(CGPoint(x: 0, y: cv.contentOffset.y + cv.bounds.height - vc.bottomChromeInset
                                                    - w.safeAreaInsets.bottom), to: w).y
            let field = try panelTop(w)
            let insetLine = cv.convert(CGPoint(x: 0, y: cv.contentOffset.y + cv.bounds.height - cv.adjustedContentInset.bottom), to: w).y
            func frame(_ ip: IndexPath) -> CGRect? {
                cv.layoutAttributesForItem(at: ip).map { cv.convert($0.frame, to: w) }
            }
            let shown = cv.indexPathsForVisibleItems.compactMap { ip in frame(ip).map { (ip, $0) } }.filter { $0.1.height > 1 }
            let pick = place == "end" ? shown.max { $0.1.maxY < $1.1.maxY }
                                      : shown.min { abs($0.1.maxY - viewportBottom) < abs($1.1.maxY - viewportBottom) }
            let (ip, before) = try XCTUnwrap(pick, "\(place): no row on screen")
            let byInset = shown.min { abs($0.1.maxY - insetLine) < abs($1.1.maxY - insetLine) }
            print(String(format: "ROW pick %@: chrome top %.1f (composer field %.1f) → row %d.%d (bottom %.1f); inset line %.1f → row %d.%d",
                         place, viewportBottom, field, ip.section, ip.item, before.maxY, insetLine,
                         byInset?.0.section ?? -1, byInset?.0.item ?? -1))
            let (model, layout) = try openRow(w, theme: Themes.teemoon, reduceMotion: false)
            let slot = try XCTUnwrap(Themes.shown.firstIndex { $0.id == Themes.mochi.id })
            let id = try XCTUnwrap(model.moveRow(to: CGPoint(x: layout.panelMinX + layout.x(slot), y: layout.panelMinY), now: Date()), "\(place): the hover changed nothing")
            XCTAssertEqual(id, Themes.mochi.id)
            withAnimation(.easeInOut(duration: ThemeRowMotion.themeFade)) { ThemeSwitcher(settings: settings).preview(id) }
            pump(w, 6)
            let hovered = try XCTUnwrap(frame(ip), "\(place): the row is gone")
            print(String(format: "ROW hover %@: row %d.%d bottom %.1f → %.1f (height %.1f → %.1f)",
                         place, ip.section, ip.item, before.maxY, hovered.maxY, before.height, hovered.height))
            if abs(hovered.height - before.height) >= 1 { failures.append("\(place): the hover re-fonted the transcript (height \(before.height) → \(hovered.height))") }
            if abs(hovered.maxY - before.maxY) > 1 { failures.append(String(format: "%@: the hover moved the anchored row's bottom %.1f pt", place, hovered.maxY - before.maxY)) }
            model.releaseRow(now: Date(), switcher: ThemeSwitcher(settings: settings))
            pump(w, 6)
            model.rowClosed()
            pump(w, 4)
            let after = try XCTUnwrap(frame(ip), "\(place): the row is gone after the release")
            let drift = after.maxY - before.maxY
            if let (other, was) = byInset, other != ip, let now = frame(other) {
                print(String(format: "ROW release %@: the inset line's row %d.%d moved %.1f pt (rewrap between it and the composer)",
                             place, other.section, other.item, now.maxY - was.maxY))
            }
            print(String(format: "ROW release %@: bottom %.1f → %.1f, drift %.1f pt (height %.1f → %.1f)",
                         place, before.maxY, after.maxY, drift, before.height, after.height))
            if settings.appTheme != Themes.mochi.id { failures.append("\(place): the release saved \(settings.appTheme), not mochi") }
            if abs(after.height - before.height) < 1 { failures.append("\(place): the release applied no font (height \(before.height))") }
            if abs(drift) > 1 { failures.append(String(format: "%@: the release moved the anchored row's bottom %.1f pt", place, drift)) }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }
}

/// The chat under the settings' shown theme and its fonts, as ContentView's root applies them.
private struct ShownThemeHost: View {
    let thread: ChatThread?
    @Environment(AppSettings.self) private var settings
    var body: some View {
        let theme = settings.shownTokens
        MascotChatHost(thread: thread)
            .modifier(AppFonts(theme: Themes.of(settings.appTheme), design: settings.appFontDesign, width: settings.appFontWidth))
            .modifier(LiftInk()).tint(theme.accentColor).environment(\.theme, theme)
    }
}

#endif
