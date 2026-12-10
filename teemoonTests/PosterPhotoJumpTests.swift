//
//  PosterPhotoJumpTests.swift
//  teemoonTests
//
//  the maintainer's phone (coconut can, dark, on-device chat with a photo, pm 2026-12-01 09:11): the photo turn touched the reply
//  above and the panel below with no turn gap; the round jump chevron sat over the reply's last line ("ta…" cut at its
//  edge); the where-line ("on this device") drew as a grey line under the poster's strip while the strip's white middle
//  stood empty. Measured on the shipping ChatView in a window, from the rendered pixels.
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class PosterPhotoJumpTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private static let width: CGFloat = 402
    private var markedSeen: [String] = []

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

    // MARK: Hosting

    private static let shortReply = "That looks like a nice view! It appears to be a sunny day with a clear blue sky over a city."

    private static let longReply = """
    That looks like a nice view! It appears to be a sunny day with a clear blue sky over a city skyline and water. \
    There's also a cup of what looks like coffee or tea on the desk.

    Is there anything specific you'd like to talk about in the picture, the skyline, the water or the light? \
    I can describe the buildings, guess the time of day from the shadows, or say what the weather looks like.
    """

    /// A flat test image (never a real photo): a solid mid-teal JPEG.
    private static func photo() -> (data: Data, thumb: Data) {
        let size = CGSize(width: 300, height: 200)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.2, green: 0.55, blue: 0.6, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let data = image.jpegData(compressionQuality: 0.9)!
        return (data, data)
    }

    /// `turns`: each a user turn (text, or `nil` for a photo-only turn) and the reply under it.
    private func chat(_ turns: [(String?, String)], suite: String, theme: ThemeID) -> AnyView {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let t = ChatThread(); t.title = "say hi"; container.mainContext.insert(t)
        for (i, (user, reply)) in turns.enumerated() {
            let u = Message(role: .user, content: user ?? "", thread: t)
            u.timestamp = Date().addingTimeInterval(Double(i * 2 - 100)); container.mainContext.insert(u)
            if user == nil {
                let p = Self.photo()
                container.mainContext.insert(ImageAttachment(id: UUID(), messageID: u.id, index: 0, mimeType: "image/jpeg",
                                                             width: 300, height: 200, data: p.data, thumbnail: p.thumb))
            }
            let a = Message(role: .assistant, content: reply, thread: t, generatingTime: 2.2)
            a.timestamp = Date().addingTimeInterval(Double(i * 2 + 1 - 100)); container.mainContext.insert(a)
        }
        let store = previewStore()
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.rawValue, forKey: UserDefaultsKey.appTheme)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        let view = PhotoThemedHost(thread: t)
            .environment(settings).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
        return AnyView(view)
    }

    private func host(_ view: AnyView, dark: Bool, height: CGFloat = 874) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.width, height: height)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        pump(window, 12)
        return window
    }

    private func pump(_ window: UIWindow, _ n: Int = 8) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    }

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func scroll(_ w: UIWindow, toTop: Bool) throws {
        let cv = try XCTUnwrap(all(w).compactMap { $0 as? UICollectionView }.first, "no transcript")
        for _ in 0..<4 {
            let y = toTop ? -cv.adjustedContentInset.top
                : max(-cv.adjustedContentInset.top, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            cv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            pump(w, 3)
        }
    }

    // MARK: Pixels

    private struct Bitmap {
        let w: Int, h: Int, data: [UInt8]
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * w + x) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
    }

    private func bitmap(_ view: UIView) -> Bitmap {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            UIGraphicsPopContext()
        }
        return Bitmap(w: w, h: h, data: data)
    }

    private func save(_ view: UIView, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] else { return }
        let img = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
    }

    private static func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tol: Int = 10) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol
    }

    private static func rgb(_ c: LiftRGB) -> (Int, Int, Int) { (Int(c.r * 255), Int(c.g * 255), Int(c.b * 255)) }

    /// Ground, or the line from the ground to the theme's pattern colour (the dots and their antialiased edges).
    private func isGround(_ p: (Int, Int, Int), ground: (Int, Int, Int), pattern: (Int, Int, Int)?) -> Bool {
        if Self.near(p, ground) { return true }
        guard let q = pattern else { return false }
        for s in stride(from: 0.0, through: 1.0, by: 0.1) {
            let m = (Int(Double(ground.0) + s * Double(q.0 - ground.0)),
                     Int(Double(ground.1) + s * Double(q.1 - ground.1)),
                     Int(Double(ground.2) + s * Double(q.2 - ground.2)))
            if Self.near(p, m) { return true }
        }
        return false
    }

    private func groundAndPattern(_ theme: ThemeTokens, dark: Bool) -> ((Int, Int, Int), (Int, Int, Int)?) {
        let g = theme.uiGround.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, gg: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        g.getRed(&r, green: &gg, blue: &b, alpha: &a)
        let pattern = theme.background.map { bg -> (Int, Int, Int) in
            let c = bg.colour(dark: dark); return (Int(c.r * 255), Int(c.g * 255), Int(c.b * 255))
        }
        return ((Int(r * 255), Int(gg * 255), Int(b * 255)), pattern)
    }

    /// Each visible transcript cell's ink, top to bottom, scanning only `xs` (a poster's columns are not a turn's ink).
    private func cellInk(_ window: UIWindow, theme: ThemeTokens, dark: Bool, xs: Range<Int>) throws -> [ClosedRange<Int>] {
        let cv = try XCTUnwrap(all(window).compactMap { $0 as? UICollectionView }.first, "no transcript")
        let bmp = bitmap(window)
        let (ground, pattern) = groundAndPattern(theme, dark: dark)
        let cells = cv.visibleCells.map { $0.convert($0.bounds, to: window) }.sorted { $0.minY < $1.minY }
        var out: [ClosedRange<Int>] = []
        for f in cells {
            let y0 = max(0, Int(f.minY.rounded(.up))), y1 = min(bmp.h - 1, Int(f.maxY.rounded(.down)) - 1)
            guard y1 > y0 else { continue }
            var top: Int?, bottom: Int?
            for y in y0...y1 {
                var ink = 0
                for x in xs where !isGround(bmp.rgb(x, y), ground: ground, pattern: pattern) {
                    ink += 1
                    if ink >= 2 { break }
                }
                if ink >= 2 { if top == nil { top = y }; bottom = y }
            }
            if let top, let bottom { out.append(top...bottom) }
        }
        return out
    }

    // MARK: Bug 1: the photo turn's gap

    /// A photo-only user turn keeps the same empty ground above and below it as a text user turn does, in every theme
    /// the poster's and the plain ones (the maintainer's phone: the photo touched the reply's fine print above and the panel below).
    func testAPhotoTurnHasTheTurnGapOfATextTurn() throws {
        for id in [ThemeID.coconutCan, .teemoon, .mochi] where Themes.all.contains(where: { $0.id == id }) {
            for dark in [true, false] {
                let theme = Themes.of(id)
                let name = "photo-gap-\(id.rawValue)-\(dark ? "dark" : "light")"
                let v = chat([("say hi", Self.shortReply), (nil, Self.shortReply)], suite: "photo-gap-\(id.rawValue)", theme: id)
                let w = host(v, dark: dark, height: 1400)
                defer { w.isHidden = true }
                try scroll(w, toTop: true)
                save(w, name)
                let side = theme.poster.map { Int($0.columnWidth) + 6 } ?? 12
                let ink = try cellInk(w, theme: theme, dark: dark, xs: side..<(Int(Self.width) - side))
                let gaps = zip(ink, ink.dropFirst()).map { $1.lowerBound - $0.upperBound }
                print("PHOTOGAP \(name) ink=\(ink) gaps=\(gaps)")
                // text turn, reply, photo turn, reply
                XCTAssertEqual(gaps.count, 3, "\(name): \(ink.count) inked cells, want 4")
                guard gaps.count == 3 else { continue }
                if let poster = theme.poster {
                    // The poster's panels touch; a user turn keeps the token gap. A photo does not tilt, so its gap
                    // reads whole (a text sticker's tilted corners eat into its own).
                    let token = Int(poster.userTurnGap) - 1
                    XCTAssertGreaterThanOrEqual(gaps[1], token, "\(name): the photo sits \(gaps[1]) pt under the reply, the turn gap is \(Int(poster.userTurnGap))")
                    XCTAssertGreaterThanOrEqual(gaps[2], token, "\(name): the reply sits \(gaps[2]) pt under the photo, the turn gap is \(Int(poster.userTurnGap))")
                } else {
                    // Plain themes: the row padding is the gap, photo or text (red 2026-12-01: 24–36 pt; kept as is).
                    for g in gaps { XCTAssertGreaterThanOrEqual(g, 20, "\(name): a turn gap of \(g) pt") }
                }
            }
        }
    }

    // MARK: Bug 2: the jump button over text

}

// MARK: Bug 4: the where-line in the strip

@MainActor
final class PosterWhereLineTests: XCTestCase {
    private static let width: CGFloat = 402

    private func render(caption: String, size: DynamicTypeSize, name: String, alert: Bool = false,
                        color: Color = .secondary) -> (UIView, UIWindow) {
        let poster = PosterStyle.can
        let bar = CanTitleBar(poster: poster, title: "say hi", caption: caption, captionAlert: alert, captionColor: color,
                              captionInBanner: false, stamp: false, place: "gemma 4 e2b", date: "1 dec")
            .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.black)
            .environment(\.dynamicTypeSize, size)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.width, height: 400)
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: bar)
        host.view.backgroundColor = .black
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<6 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        if let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] {
            let img = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try? img.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        return (host.view, window)
    }

    private struct Bitmap {
        let w: Int, h: Int, data: [UInt8]
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * w + x) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
    }

    private func bitmap(_ view: UIView) -> Bitmap {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            UIGraphicsPopContext()
        }
        return Bitmap(w: w, h: h, data: data)
    }

    private static func near(_ a: (Int, Int, Int), _ b: LiftRGB, _ tol: Int = 12) -> Bool {
        abs(a.0 - Int(b.r * 255)) <= tol && abs(a.1 - Int(b.g * 255)) <= tol && abs(a.2 - Int(b.b * 255)) <= tol
    }

    struct Strip {
        let top: Int, bottom: Int, frameBottom: Int, placeEnd: Int, dateStart: Int
        /// The where-line's ink: in the strip's middle, or on its own line under the ends (AX), inside the frame.
        let ink: Int, inkMinX: Int, inkMaxX: Int
        let below: Int
        var span: Int { ink == 0 ? 0 : inkMaxX - inkMinX }
    }

    /// The cells strip: the rows the provider cell's red fills at its left; on its top row, where the red run ends and
    /// the date's blue run starts; the frame's foot; the where-line's ink inside the frame; anything lit under it.
    private func strip(_ bmp: Bitmap) -> Strip? {
        let poster = PosterStyle.can
        let probeX = 12
        let rows = (0..<bmp.h).filter { Self.near(bmp.rgb(probeX, $0), poster.providerCell.fill) }
        guard let top = rows.first, let bottom = rows.last else { return nil }
        // On the strip's top row (no lettering there): the white middle's first and last pixel.
        let white = (0..<bmp.w).filter { Self.near(bmp.rgb($0, top + 1), poster.captionCell.fill) }
        guard let firstWhite = white.first, let lastWhite = white.last else { return nil }
        let placeEnd = firstWhite - 1, dateStart = lastWhite + 1
        // The frame's foot: the last yellow row at the frame's left edge.
        guard let frameBottom = (bottom..<bmp.h).last(where: { Self.near(bmp.rgb(7, $0), poster.frame, 40) }) else { return nil }
        var ink = 0, minX = Int.max, maxX = Int.min
        func count(_ x: Int, _ y: Int) {
            let p = bmp.rgb(x, y)
            guard !Self.near(p, poster.captionCell.fill, 30), !Self.near(p, poster.frame, 40) else { return }
            ink += 1; minX = min(minX, x); maxX = max(maxX, x)
        }
        for y in (top + 1)..<bottom { for x in (placeEnd + 1)..<dateStart { count(x, y) } }
        for y in (bottom + 1)..<max(bottom + 1, frameBottom - 3) { for x in 12..<(bmp.w - 12) { count(x, y) } }
        var below = 0
        for yy in (frameBottom + 2)..<bmp.h { for x in 0..<bmp.w {
            let p = bmp.rgb(x, yy); if p.0 + p.1 + p.2 > 60 { below += 1 }
        } }
        return Strip(top: top, bottom: bottom, frameBottom: frameBottom, placeEnd: placeEnd, dateStart: dateStart,
                     ink: ink, inkMinX: minX, inkMaxX: maxX, below: below)
    }

    /// "on this device" draws in the strip's white middle, clear of the lock + model on the left and the date on the
    /// right, and nothing draws under the frame (the old grey line), at the default size and AX3; a long caption shrinks
    /// and truncates instead of pushing the ends.
    func testTheWhereLineSitsInTheStripBetweenItsEnds() throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            let (_, shortWindow) = render(caption: "on this device", size: size, name: "whereline-\(size)")
            defer { shortWindow.isHidden = true }
            let s = try XCTUnwrap(strip(bitmap(shortWindow)), "\(size): no strip")
            let (_, longWindow) = render(caption: "on this device, nothing leaves the phone and nothing is logged anywhere",
                                         size: size, name: "whereline-long-\(size)")
            defer { longWindow.isHidden = true }
            let l = try XCTUnwrap(strip(bitmap(longWindow)), "\(size): no strip (long)")
            print("WHERELINE \(size) short=\(s) long=\(l)")
            XCTAssertGreaterThan(s.ink, 20, "\(size): nothing drawn in the strip's white middle")
            // whole words, not a sliver squeezed between the ends ("on this device" is ~90 pt at 13 pt)
            XCTAssertGreaterThan(s.span, 60, "\(size): the where-line is \(s.span) pt wide")
            XCTAssertEqual(s.below, 0, "\(size): \(s.below) px lit under the poster's frame (the old grey line)")
            XCTAssertGreaterThan(l.ink, 20, "\(size): the long caption is not in the strip")
            XCTAssertGreaterThan(l.span, 60, "\(size): the long where-line is \(l.span) pt wide")
            XCTAssertEqual(l.placeEnd, s.placeEnd, accuracy: 2, "\(size): a long caption squeezed the model cell")
            XCTAssertEqual(l.dateStart, s.dateStart, accuracy: 2, "\(size): a long caption squeezed the date cell")
            XCTAssertEqual(l.below, 0, "\(size): the long caption drew under the frame")
        }
    }

    /// pm 2026-12-01 (the maintainer's rule "a", android BannerCaption): a degraded trust state's caption leaves the strip and
    /// draws under the poster in its own trust colour; only the normal where-line sits in the strip. Never the poster's red.
    func testADegradedStatesCaptionLeavesTheStripInItsWarningColour() throws {
        let warning = LiftRGB(hex: 0xFF9F0A)  // the warning token, dark (the test window is dark)
        let states = ["soft degrade": "verifying took too long", "hard block": "couldn't verify the enclave",
                      "mismatch": "the enclave doesn't match", "degraded": "verified without the gpu",
                      "incident": "an incident affects this place"]
        for (state, caption) in states.sorted(by: { $0.key < $1.key }) {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let (_, window) = render(caption: caption, size: size, name: "degraded-\(state)-\(size)", alert: true,
                                         color: Color(red: warning.r, green: warning.g, blue: warning.b))
                defer { window.isHidden = true }
                let bmp = bitmap(window)
                let s = try XCTUnwrap(strip(bmp), "\(state) \(size): no strip")
                var warm = 0
                for y in (s.frameBottom + 2)..<bmp.h { for x in 0..<bmp.w where Self.near(bmp.rgb(x, y), warning, 40) { warm += 1 } }
                print("DEGRADED \(state) \(size) strip=\(s.ink) below=\(s.below) warning=\(warm)")
                XCTAssertEqual(s.ink, 0, "\(state) \(size): \(s.ink) px of caption inside the strip")
                XCTAssertGreaterThan(warm, 20, "\(state) \(size): no caption under the frame in the warning colour")
            }
        }
    }
}

/// The chat as ContentView themes it.
private struct PhotoThemedHost: View {
    let thread: ChatThread?
    @Environment(AppSettings.self) private var settings
    var body: some View {
        MascotChatHost(thread: thread)
            .tint(Themes.of(settings.appTheme).accentColor)
            .modifier(ThemeMotionScope())
            .environment(\.theme, Themes.of(settings.appTheme))
            .modifier(AppFonts(theme: Themes.of(settings.appTheme), design: settings.appFontDesign, width: settings.appFontWidth))
            .modifier(LiftInk())
    }
}

#endif
