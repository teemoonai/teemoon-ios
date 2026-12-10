//
//  TurnGapTitleTests.swift
//  teemoonTests
//
//  the maintainer's phone (mochi, dark, 7bc39215, pm 2026-11-30 18:21): "Inter message Spacing is off. And title text extends past
//  button". About 120 pt of empty ground between a user turn and the reply under it, and under the reply's "7 sources"
//  chip; the sticker title ran under the gear and off the screen's right edge. Measured on the shipping ChatView in a
//  window, the way ContentView themes it, with the gaps read from the rendered transcript cells' ink.
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class TurnGapTitleTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private static let width: CGFloat = 402
    private static let longTitle = "claude code with deepseek abliterated: which harness is best for it"
    private var markedSeen: [String] = []

    override func setUp() {
        super.setUp()
        // Two tests walk every sticker theme in light and dark (~8 s each); 2 min is too short at 11 themes.
        executionTimeAllowance = 300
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

    private static let reply = """
    Based on current comparisons, the best harness for the model is **OpenCode**, with a couple of alternatives \
    depending on your workflow:

    ### 1. OpenCode (top pick)

    - Native support for any OpenAI-compatible provider: you add the `https://cloud-api.example/v1` endpoint and the model id.
    - Tool calling and structured output work reliably.

    ### 2. Aider

    Good for focused edits in one repository, with git built in.
    """

    private static let sources: String = {
        let list = (1...7).map { GroundingSource(url: "https://example.com/\($0)", domain: "example.com", title: "source \($0)") }
        return String(data: try! JSONEncoder().encode(list), encoding: .utf8)!
    }()

    /// A fresh chat (new message ids, so no remembered row heights) of three turns, each reply long with 7 sources.
    private func chat(turns: Int = 3, suite: String, theme: ThemeID) -> (AnyView, AppSettings) {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        let t = ChatThread(); t.title = Self.longTitle; container.mainContext.insert(t)
        for i in 0..<turns {
            let u = Message(role: .user, content: "Whats the best harness to use with it then", thread: t)
            u.timestamp = Date().addingTimeInterval(Double(i * 2 - 100)); container.mainContext.insert(u)
            let a = Message(role: .assistant, content: Self.reply, thread: t, sourcesJSON: Self.sources)
            a.timestamp = Date().addingTimeInterval(Double(i * 2 + 1 - 100)); container.mainContext.insert(a)
        }
        let store = previewStore()
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.rawValue, forKey: UserDefaultsKey.appTheme)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        let view = ThemedChatHost(thread: t)
            .environment(settings).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
        return (AnyView(view), settings)
    }

    private func host(_ view: AnyView, dark: Bool, height: CGFloat) -> UIWindow {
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

    private func first(_ id: String, in v: UIView) -> UIView? {
        all(v).first { $0.accessibilityIdentifier == id }
    }

    // MARK: Pixels

    private struct Bitmap {
        let w: Int, h: Int, data: [UInt8]
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * w + x) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
    }

    private func bitmap(_ window: UIWindow) -> Bitmap {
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
        return Bitmap(w: w, h: h, data: data)
    }

    private func save(_ window: UIWindow, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] else { return }
        let img = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
    }

    /// A pixel is ground when it lies on the line from the theme's ground to its pattern's colour (the dots and their
    /// antialiased edges); anything else is ink.
    private func isGround(_ p: (Int, Int, Int), ground: (Int, Int, Int), pattern: (Int, Int, Int)?) -> Bool {
        func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
            abs(a.0 - b.0) <= 10 && abs(a.1 - b.1) <= 10 && abs(a.2 - b.2) <= 10
        }
        if near(p, ground) { return true }
        guard let q = pattern else { return false }
        for s in stride(from: 0.0, through: 1.0, by: 0.1) {
            let m = (Int(Double(ground.0) + s * Double(q.0 - ground.0)),
                     Int(Double(ground.1) + s * Double(q.1 - ground.1)),
                     Int(Double(ground.2) + s * Double(q.2 - ground.2)))
            if near(p, m) { return true }
        }
        return false
    }

    /// Each visible transcript cell's ink: its first and last row that is not ground, in window points, top to bottom.
    private func cellInk(_ window: UIWindow, theme: ThemeTokens, dark: Bool) throws -> [ClosedRange<Int>] {
        let cv = try XCTUnwrap(all(window).compactMap { $0 as? UICollectionView }.first, "no transcript")
        let bmp = bitmap(window)
        let g = theme.uiGround.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, gg: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        g.getRed(&r, green: &gg, blue: &b, alpha: &a)
        let ground = (Int(r * 255), Int(gg * 255), Int(b * 255))
        let pattern = theme.background.map { bg -> (Int, Int, Int) in
            let c = bg.colour(dark: dark); return (Int(c.r * 255), Int(c.g * 255), Int(c.b * 255))
        }
        let cells = cv.visibleCells.map { $0.convert($0.bounds, to: window) }.sorted { $0.minY < $1.minY }
        var out: [ClosedRange<Int>] = []
        for f in cells {
            let y0 = max(0, Int(f.minY.rounded(.up))), y1 = min(bmp.h - 1, Int(f.maxY.rounded(.down)) - 1)
            guard y1 > y0 else { continue }
            var top: Int?, bottom: Int?
            for y in y0...y1 {
                var ink = 0
                for x in stride(from: 12, to: bmp.w - 12, by: 1) where !isGround(bmp.rgb(x, y), ground: ground, pattern: pattern) {
                    ink += 1
                    if ink >= 2 { break }
                }
                if ink >= 2 { if top == nil { top = y }; bottom = y }
            }
            if let top, let bottom { out.append(top...bottom) }
        }
        return out
    }

    /// The empty ground between consecutive turns' ink.
    private func gaps(_ ink: [ClosedRange<Int>]) -> [Int] {
        zip(ink, ink.dropFirst()).map { $1.lowerBound - $0.upperBound }
    }

    private static let gapThemes: [ThemeID] = [.mochi, .napCat, .cloudSheep, .teemoon] + (Themes.all.contains { $0.id == .coconutCan } ? [.coconutCan] : [])

    // MARK: Bug 1: the gap between turns

    /// The phone's path: the chat was on screen in another theme (the poster's taller rows), then the theme changed
    /// under it. Every gap within 4 pt of the same theme's fresh open.
    func testTurnGapsFollowAThemeChange() throws {
        let dark = true
        // From the poster's taller rows into each theme, and between two plain themes whose fonts differ.
        let poster = Themes.all.first { $0.poster != nil }?.id
        let pairs: [(ThemeID, ThemeID)] = Self.gapThemes.compactMap { id in poster.flatMap { $0 == id ? nil : ($0, id) } }
            + [(.mochi, .teemoon)]
        for (previous, id) in pairs {
            let (fresh, _) = chat(turns: 4, suite: "turn-gap-fresh-\(id.rawValue)", theme: id)
            let fw = host(fresh, dark: dark, height: 874)
            try scroll(fw, toTop: true)
            let want = gaps(try cellInk(fw, theme: Themes.of(id), dark: dark))
            save(fw, "fresh-top-\(id.rawValue)-dark")
            fw.isHidden = true

            // Read top to bottom in the previous theme, so every row is measured there; then the theme changes and the
            // reader scrolls back up through rows the list dequeues again.
            let (v, settings) = chat(turns: 4, suite: "turn-gap-switch-\(id.rawValue)", theme: previous)
            let w = host(v, dark: dark, height: 874)
            defer { w.isHidden = true }
            try scroll(w, toTop: true); try scroll(w, toTop: false)
            settings.appTheme = id
            pump(w, 6)
            try scroll(w, toTop: true)
            let name = "switched-\(previous.rawValue)-to-\(id.rawValue)-dark"
            save(w, name)
            let got = gaps(try cellInk(w, theme: Themes.of(id), dark: dark))
            print("TURNGAP \(name) fresh=\(want) got=\(got)")
            XCTAssertEqual(got.count, want.count, "\(name): \(got) vs a fresh open's \(want)")
            for (i, (g, d)) in zip(got, want).enumerated() {
                XCTAssertLessThanOrEqual(abs(g - d), 4, "\(name): gap \(i) is \(g) pt, a fresh open's \(d) pt")
            }
        }
    }

    private func scroll(_ w: UIWindow, toTop: Bool) throws {
        let cv = try XCTUnwrap(all(w).compactMap { $0 as? UICollectionView }.first, "no transcript")
        for _ in 0..<4 {
            let y = toTop ? -cv.adjustedContentInset.top
                : max(-cv.adjustedContentInset.top, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            cv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            pump(w, 3)
        }
    }

    /// The phone's other path: a reply streamed and landed in a themed chat. Each realised row's cell is the row's own
    /// height in that theme, not a floor taken somewhere else (the spare height centres the row: a band above it and
    /// one under its sources chip).
    func testALandedReplyKeepsNoSpareHeightInAThemedChat() throws {
        for id in Self.gapThemes {
            let theme = Themes.of(id)
            func m(_ role: Role, _ text: String) -> Message {
                Message(role: role, content: text, generatingTime: role == .assistant ? 2.1 : nil,
                        sourcesJSON: role == .assistant ? Self.sources : nil)
            }
            let messages = [m(.user, "Whats the best harness to use with it then"), m(.assistant, Self.reply),
                            m(.user, "and with deepseek?"), m(.assistant, Self.reply),
                            m(.user, "Whats the best harness to use with it then"), m(.assistant, Self.reply)]
            let byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
            let items = messages.map { TranscriptItem.message($0.id) }
            let settings = AppSettings(defaults: UserDefaults(suiteName: "turn-gap-handoff")!)
            func row(_ item: TranscriptItem) -> AnyView {
                guard case .message(let mid) = item, let message = byID[mid] else { return AnyView(EmptyView()) }
                return AnyView(MessageView(message: message, isLLMRunning: false).transcriptRowPadding()
                    .environment(settings).chatTextualStyles())
            }
            func themed<V: View>(_ v: V) -> some View {
                v.environment(\.theme, theme)
                    .modifier(AppFonts(theme: theme, design: settings.appFontDesign, width: settings.appFontWidth))
                    .modifier(LiftInk())
            }
            func view(_ upTo: Int, generating: Bool) -> AnyView {
                AnyView(themed(TranscriptView(
                    transcript: Array(items.prefix(upTo)), tail: [], threadID: Self.handoffThread,
                    isGenerating: generating, interrupted: false, volatileItems: [],
                    chrome: ChatChrome(bottom: ChatFadeBand(chipTop: 16, chipBottom: 60, insetHeight: 132)),
                    streamingContent: generating ? row(items[upTo]) : nil, scrollToEndToken: 0,
                    onInterruptionChanged: { _ in }, rowBuilder: row)))
            }
            let controller = UIHostingController(rootView: view(4, generating: false))
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: Self.width, height: 2600)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            pump(window, 6)
            controller.rootView = view(5, generating: true)   // the send, the reply streaming
            pump(window, 6)
            controller.rootView = view(6, generating: false)  // the hand-off
            pump(window, 10)
            save(window, "handoff-\(id.rawValue)")

            let cv = try XCTUnwrap(all(window).compactMap { $0 as? UICollectionView }.first)
            var report = "HANDOFF \(id.rawValue):"
            var heights: [TranscriptItem: CGFloat] = [:]
            for cell in cv.visibleCells {
                guard let path = cv.indexPath(for: cell), path.section != TranscriptSection.tail.rawValue,
                      let item = (cv.dataSource as? UICollectionViewDiffableDataSource<TranscriptSection, TranscriptItem>)?
                        .itemIdentifier(for: path) else { continue }
                let fitted = UIHostingController(rootView: themed(row(item)))
                    .sizeThatFits(in: CGSize(width: cv.bounds.width, height: UIView.layoutFittingExpandedSize.height)).height
                let plain = UIHostingController(rootView: row(item))
                    .sizeThatFits(in: CGSize(width: cv.bounds.width, height: UIView.layoutFittingExpandedSize.height)).height
                let h = cell.bounds.height
                report += " [\(path.section).\(path.item) cell=\(Int(h)) themed=\(Int(fitted)) plain=\(Int(plain))]"
                heights[item] = h
            }
            print(report)
            // The first reply has only ever been self-sized by the list: the height every reply of the same text has.
            let truth = try XCTUnwrap(heights[items[1]], "\(id.rawValue): the first reply is not on screen")
            for i in [3, 5] {
                let h = try XCTUnwrap(heights[items[i]], "\(id.rawValue): reply \(i) is not on screen")
                XCTAssertEqual(h, truth, accuracy: 4, "\(id.rawValue): reply \(i) is \(Int(h)) pt, the same reply self-sized is \(Int(truth)) pt")
            }
            let ink = gaps(try cellInk(window, theme: theme, dark: true))
            print("HANDOFF-GAPS \(id.rawValue) \(ink)")
        }
    }

    private static let handoffThread = UUID()

    // MARK: Bug 2: the title past the gear

    /// The bar places its title at the title view's own size (the maintainer's phone: the title from x 72 to past the screen's
    /// edge, under the gear, never shrunk or cut). So the block's ideal width must already fit the slot between the two
    /// round controls (402 pt: 16 margin + 44 control + 12 gap a side, 258 pt), in every sticker theme and the default.
    func testTheTitleBlocksOwnWidthFitsTheBarSlot() {
        for theme in Themes.all where theme.title == .sticker || theme.isDefault { for state in [AttestationState.none, .ok] {
            // As ChatView builds it: the slot from the bar's width.
            let block = E2EETitleBlock(title: Self.longTitle, state: state, provider: state == .none ? nil : Provider.nearAI,
                                       slotWidth: ChatTitleSlot.width(bar: Self.width))
                .environment(\.theme, theme)
                .modifier(AppFonts(theme: theme, design: .standard, width: .standard))
            let host = UIHostingController(rootView: block)
            let ideal = host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 44))
            print("TITLEWIDTH \(theme.id.rawValue) \(state) ideal=\(ideal)")
            XCTAssertLessThanOrEqual(ideal.width, 258.5, "\(theme.id.rawValue) \(state): the title block asks for \(Int(ideal.width)) pt, the slot is 258")
        } }
    }

    /// Every sticker theme, a long title that arrives after the chat is up (the first reply names the chat): the title
    /// block between the two bar buttons, inside the window, and none of its lettering under or past the gear.
    func testALongStickerTitleStaysBetweenTheBarButtons() throws {
        for theme in Themes.all where theme.title == .sticker && theme.poster == nil { for dark in [true, false] {
            let name = "title-\(theme.id.rawValue)-\(dark ? "dark" : "light")"
            let (v, _) = chat(turns: 1, suite: "turn-title-\(theme.id.rawValue)", theme: theme.id)
            let w = host(v, dark: dark, height: 874)
            defer { w.isHidden = true }
            Self.keep.last!.mainContext.fetchThread()?.title = Self.longTitle + " and more"
            pump(w, 6)
            save(w, name)
            let bar = try XCTUnwrap(all(w).compactMap { $0 as? UINavigationBar }.first, "\(name): no bar")
            // The two round controls: the bar's square subviews, leftmost and rightmost.
            let frames: [CGRect] = all(bar).map { (v: UIView) -> CGRect in v.convert(v.bounds, to: w) }
            let squares: [CGRect] = frames.filter { (f: CGRect) -> Bool in
                f.width >= 36 && f.width <= 60 && abs(f.width - f.height) < 4
            }
            let list: CGRect = try XCTUnwrap(squares.min { (a: CGRect, b: CGRect) -> Bool in a.minX < b.minX }, "\(name): no list button")
            let gear: CGRect = try XCTUnwrap(squares.max { (a: CGRect, b: CGRect) -> Bool in a.maxX < b.maxX }, "\(name): no gear")
            // The title's lettering: title-coloured pixels across the bar's row.
            let ink = theme.tokens(dark: dark).title
            let want = (Int(ink.r * 255), Int(ink.g * 255), Int(ink.b * 255))
            let bmp = bitmap(w)
            var minX = Int.max, maxX = Int.min
            for y in max(0, Int(gear.minY))..<min(bmp.h, Int(gear.maxY)) {
                for x in 0..<bmp.w {
                    let p = bmp.rgb(x, y)
                    if abs(p.0 - want.0) < 24 && abs(p.1 - want.1) < 24 && abs(p.2 - want.2) < 24 {
                        minX = min(minX, x); maxX = max(maxX, x)
                    }
                }
            }
            print("TITLE \(name) ink=\(minX)...\(maxX) list=\(list) gear=\(gear)")
            XCTAssertGreaterThan(maxX, minX, "\(name): no title lettering found")
            XCTAssertLessThan(CGFloat(maxX), gear.minX, "\(name): the title runs to x \(maxX), under the gear at \(gear.minX)")
            XCTAssertGreaterThan(CGFloat(minX), list.maxX, "\(name): the title starts at x \(minX), under the list button")
            XCTAssertLessThan(maxX, Int(w.bounds.width), "\(name): the title leaves the window")
        } }
    }
}

private extension ModelContext {
    func fetchThread() -> ChatThread? { try? fetch(FetchDescriptor<ChatThread>()).first }
}

/// The chat as ContentView themes it: the theme, fonts and ink follow the settings, so a theme change lands in place.
private struct ThemedChatHost: View {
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
