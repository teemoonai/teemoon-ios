//
//  PhotoTurnGapTests.swift
//  teemoonTests
//
//  the maintainer's phone (pm 2026-12-01 09:11, an on-device chat with a photo): the photo turn touched the reply above and below
//  with no turn gap. Measured on the shipping ChatView in a window, from the rendered pixels.
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class PhotoTurnGapTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private static let width: CGFloat = 402
    private var markedSeen: [String] = []

    override func setUp() {
        super.setUp()
        TrustPresence.shared.reset()
        for n in IncidentNotice.all(.shared, now: Date()) where !IncidentSheetSeen.shared.isSeen(n) {
            IncidentSheetSeen.shared.markSeen(n)
            markedSeen.append(IncidentSheetSeen.key(n))
        }
    }

    override func tearDown() {
        TrustPresence.shared.reset()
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

    /// Each visible transcript cell's ink, top to bottom, scanning only `xs`.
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

    /// A photo-only user turn keeps the same empty ground above and below it as a text user turn does.
    func testAPhotoTurnHasTheTurnGapOfATextTurn() throws {
        for id in [ThemeID.teemoon, .mochi] {
            for dark in [true, false] {
                let theme = Themes.of(id)
                let name = "photo-gap-\(id.rawValue)-\(dark ? "dark" : "light")"
                let v = chat([("say hi", Self.shortReply), (nil, Self.shortReply)], suite: "photo-gap-\(id.rawValue)", theme: id)
                let w = host(v, dark: dark, height: 1400)
                defer { w.isHidden = true }
                try scroll(w, toTop: true)
                save(w, name)
                let side = 12
                let ink = try cellInk(w, theme: theme, dark: dark, xs: side..<(Int(Self.width) - side))
                let gaps = zip(ink, ink.dropFirst()).map { $1.lowerBound - $0.upperBound }
                print("PHOTOGAP \(name) ink=\(ink) gaps=\(gaps)")
                // text turn, reply, photo turn, reply
                XCTAssertEqual(gaps.count, 3, "\(name): \(ink.count) inked cells, want 4")
                guard gaps.count == 3 else { continue }
                // The row padding is the gap, photo or text (red 2026-12-01: 24–36 pt; kept as is).
                for g in gaps { XCTAssertGreaterThanOrEqual(g, 20, "\(name): a turn gap of \(g) pt") }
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
