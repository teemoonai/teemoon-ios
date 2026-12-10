//
//  ThemeMascotChatTests.swift
//  teemoonTests
//
//  The mascot as a user meets it, on the shipping ChatView in a window (android motion/ThemeMascotTest at a72975c9):
//  mochi's empty chat draws it over the composer's right end, larger than on a chat with turns; the default theme draws
//  none; a trust screen up over the chat takes it away. Measured in pixels: the bunny's dark outline in the strip above
//  the composer panel.
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class ThemeMascotChatTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private let width: CGFloat = 402
    /// Seen-keys this test added to UserDefaults.standard, taken back out in tearDown.
    private var markedSeen: [String] = []

    override func setUp() {
        super.setUp()
        TrustPresence.shared.count = 0
        // An earlier suite can load the live audits index into AuditIndex.shared (TrustLadderView does); ChatView then
        // puts its one-time incident sheet, a trust surface, over the strip unless this device has seen the incident.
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

    private func host<V: View>(_ view: V, height: CGFloat = 874, settle: Int = 10) -> UIWindow {
        // In the host's scene, drawn with drawHierarchy: what the screen shows. `layer.render` misses SwiftUI's drawing
        // layers next to a platform view (the composer's UITextView), so it never drew the mascot.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        pump(window, settle)
        return window
    }

    private func pump(_ window: UIWindow, _ n: Int = 6) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    }

    private func chat(theme: ThemeTokens, turns: Int = 0) -> some View {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        var thread: ChatThread?
        if turns > 0 {
            let t = ChatThread(); t.title = "two days in lisbon"; container.mainContext.insert(t)
            for i in 0..<turns {
                for (j, role) in [Role.user, .assistant].enumerated() {
                    let m = Message(role: role, content: role == .user ? "two days in lisbon?" : "start in alfama.", thread: t)
                    m.timestamp = Date().addingTimeInterval(Double(i * 2 + j - 100)); container.mainContext.insert(m)
                }
            }
            thread = t
        }
        let store = previewStore()
        let suite = "theme-mascot-chat"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        return MascotChatHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
            .modifier(LiftInk()).tint(theme.accentColor).environment(\.theme, theme)
    }

    private func composerField(_ v: UIView) -> UIView? {
        if v.accessibilityIdentifier == "chat.composer" { return v }
        for s in v.subviews { if let f = composerField(s) { return f } }
        return nil
    }

    /// Dark-outline pixels in the strip above the composer's right end, where the mascot peeks.
    private func mascotInk(_ window: UIWindow) throws -> (count: Int, rows: ClosedRange<Int>?) {
        let field = try XCTUnwrap(composerField(window), "no composer field")
        let top = Int(field.convert(field.bounds, to: window).minY)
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
        var count = 0, minY = Int.max, maxY = Int.min
        for y in max(0, top - 140)..<max(0, top - 4) {
            for x in (w - 150)..<(w - 16) {
                let i = (y * w + x) * 4
                let lum = (Int(data[i]) * 299 + Int(data[i + 1]) * 587 + Int(data[i + 2]) * 114) / 1000
                if lum < 120 { count += 1; minY = min(minY, y); maxY = max(maxY, y) }
            }
        }
        return (count, count > 0 ? minY...maxY : nil)
    }

    /// Mochi's empty chat: the bunny peeks over the composer (android: mochisEmptyChatHasItsMascot…, 96 dp there).
    func testMochisEmptyChatShowsTheMascotOverTheComposer() throws {
        let w = host(chat(theme: Themes.mochi))
        defer { w.isHidden = true }
        let ink = try mascotInk(w)
        XCTAssertGreaterThan(ink.count, 40, "no mascot over mochi's composer")
    }

    /// A chat with turns: the bunny still peeks, at its smaller size.
    func testMochisChatWithTurnsShowsTheMascot() throws {
        let w = host(chat(theme: Themes.mochi, turns: 1), settle: 12)
        defer { w.isHidden = true }
        let ink = try mascotInk(w)
        XCTAssertGreaterThan(ink.count, 40, "no mascot over mochi's composer on a chat with turns")
    }

    /// A short window (667 pt, an iPhone SE's; the keyboard up on a larger phone leaves about as much): the band left
    /// under the mascot is still over 200 pt, so it shows, on the empty chat and on a chat with turns. It never did: the
    /// chat's height was measured inside the composer's inset, so the composer counted twice and the strip the mascot
    /// adds shrank the height that decides it (between ~726 and ~775 pt it flipped on and off).
    func testAShortWindowStillShowsTheMascot() throws {
        for turns in [0, 1] {
            let w = host(chat(theme: Themes.mochi, turns: turns), height: 667, settle: 12)
            defer { w.isHidden = true }
            XCTAssertGreaterThan(try mascotInk(w).count, 40, "no mascot in a 667 pt window, \(turns) turns")
        }
    }

    /// A theme without a character draws nothing there: the measure's negative control. The default theme itself now has
    /// one, the moon (the maintainer 2026-11-30, "Keep it (Recommended)"; android 980df11d), so it is not that case any more.
    func testAThemeWithoutACharacterDrawsNone() throws {
        var plain = ThemeTokens.default
        plain.character = nil
        let w = host(chat(theme: plain))
        defer { w.isHidden = true }
        XCTAssertEqual(try mascotInk(w).count, 0)
    }

    /// A trust screen up over the chat takes the mascot away, and it comes back after
    /// (android: aTrustAskOverTheChatTakesTheMascotAndPatternAway).
    func testATrustScreenOverTheChatTakesTheMascotAway() throws {
        let w = host(chat(theme: Themes.mochi))
        defer { w.isHidden = true }
        XCTAssertGreaterThan(try mascotInk(w).count, 40)
        TrustPresence.shared.count = 1
        pump(w)
        XCTAssertEqual(try mascotInk(w).count, 0, "the mascot stayed under a trust screen")
        TrustPresence.shared.count = 0
        pump(w)
        XCTAssertGreaterThan(try mascotInk(w).count, 40, "the mascot did not come back")
    }

    /// The bottom band's clear hole is the drawn panel, not the panel plus the mascot's strip. the maintainer's 16 Pro, mochi
    /// light (2026-11-30 07:09, "looks like glass above composer"): the band was measured after the strip's padding, so
    /// its rounded hole and dim ramp sat a strip above the panel and tore the line scrolling under the bunny.
    func testTheBottomBandsHoleIsThePanelWithAMascot() throws {
        for theme in [Themes.mochi, ThemeTokens.default] {
            let w = host(chat(theme: theme, turns: 1), settle: 12)
            defer { w.isHidden = true }
            let field = try XCTUnwrap(composerField(w), "no composer field")
            let fieldTop = field.convert(field.bounds, to: w).minY
            let band = try XCTUnwrap(bottomBand(w), "no bottom band")
            let holeTop = band.convert(CGPoint(x: 0, y: 0), to: w).y
            XCTAssertEqual(holeTop, fieldTop, accuracy: 4,
                           "\(theme.id.label): the band's hole starts \(fieldTop - holeTop) pt above the panel")
        }
    }

    /// The coconut can's empty chat settles with the palm placed and the moon lifted clear of it. The moon's lift once
    /// read its own offset and never settled: the host hung on this screen (2026-11-30).
    func testTheCoconutCansEmptyChatSettles() throws {
        let w = host(chat(theme: Themes.coconutCan), settle: 6)
        defer { w.isHidden = true }
        let start = Date()
        pump(w, 4)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "the empty chat kept re-laying out")
        XCTAssertNotNil(composerField(w))
    }

    /// The transcript's bottom band: the shown fade view that runs to the transcript's bottom edge.
    private func bottomBand(_ window: UIWindow) -> UIView? {
        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        return all(window).compactMap { $0 as? GlassEdgeFadeView }
            .filter { !$0.isHidden && $0.frame.minY > 0 && abs($0.frame.maxY - ($0.superview?.bounds.maxY ?? 0)) < 1 }
            .max { $0.frame.height < $1.frame.height }
    }
}

struct MascotChatHost: View {
    let thread: ChatThread?
    @FocusState var focused: Bool
    var body: some View {
        ChatView(currentThread: .constant(thread), isPromptFocused: $focused, showChats: .constant(false),
                 showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
    }
}

#endif
