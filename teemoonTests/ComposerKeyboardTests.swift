//
//  ComposerKeyboardTests.swift
//  teemoonTests
//
//  a test phone (2026-11-30, "Cant send message"): with the keyboard up, the composer's send row went under
//  the keyboard. Every theme, empty and mid-chat, keyboard up and down: the composer stays whole above it. Hosted with the
//  keyboard's 336 pt as a bottom safe-area inset (a 16 Pro's keyboard).
//
//  One test per theme (1.2.2): the single every-theme loop overran its 2-minute allowance. 112 hosts each slept a fixed
//  2.4 s and drew a screenshot nobody saved; the settle now ends once the composer's frame holds still, and the image
//  is drawn only with TEEMOON_RENDER_OUT. `testEveryThemeHasItsOwnTest` keeps a new theme from going unchecked.
//

#if os(iOS)

import XCTest
import SwiftUI
import SwiftData
@testable import teemoon

@MainActor
final class ComposerKeyboardTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private static let keyboard: CGFloat = 336

    private func host(theme: ThemeTokens, dark: Bool, turns: Int, keyboard: Bool) -> UIWindow {
        let container = try! TestStore.inMemory()
        Self.keep.append(container)
        var thread: ChatThread?
        if turns > 0 {
            let t = ChatThread(); t.title = "is ban tai too sleepy for a month"; container.mainContext.insert(t)
            for i in 0..<turns {
                for (j, role) in [Role.user, .assistant].enumerated() {
                    let m = Message(role: role, content: role == .user ? "is ban tai too sleepy for a month?" : "It is quiet, but 30 days there suits a slow month.", thread: t)
                    m.timestamp = Date().addingTimeInterval(Double(i * 2 + j - 100)); container.mainContext.insert(m)
                }
            }
            thread = t
        }
        let store = previewStore()
        let suite = "composer-keyboard"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        let view = MascotChatHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
            .modifier(LiftInk()).tint(theme.accentColor).environment(\.theme, theme)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let controller = UIHostingController(rootView: view)
        if keyboard { controller.additionalSafeAreaInsets.bottom = Self.keyboard }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        settle(window)
        return window
    }

    /// Up to the old 2.4 s, but done once the composer has held the same frame for three 50 ms steps.
    private func settle(_ window: UIWindow) {
        var last: CGRect?, still = 0
        let deadline = Date().addingTimeInterval(2.4)
        while Date() < deadline, still < 3 {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let frame = first("chat.composer", in: window).map { $0.convert($0.bounds, to: window) }
            if let frame, frame == last { still += 1 } else { still = 0 }
            last = frame
        }
    }

    private func first(_ id: String, in v: UIView) -> UIView? {
        if v.accessibilityIdentifier == id { return v }
        for s in v.subviews { if let f = first(id, in: s) { return f } }
        return nil
    }

    private func image(_ window: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }

    private func save(_ img: UIImage, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
    }

    /// Keyboard up and down, mid-chat and empty: the composer whole above the keyboard (the maintainer's gate before any install,
    /// 2026-11-30). Screenshots only land with TEEMOON_RENDER_OUT.
    private func checkComposerAboveTheKeyboard(_ id: ThemeID) throws {
        let t = Themes.of(id)
        XCTAssertEqual(t.id, id, "\(id) is not in Themes.all")
        for turns in [0, 2] { for dark in [false, true] { for kb in [false, true] {
            let name = "\(t.id.rawValue)-\(turns == 0 ? "empty" : "chat")-\(dark ? "dark" : "light")\(kb ? "-keyboard" : "")"
            let w = host(theme: t, dark: dark, turns: turns, keyboard: kb)
            defer { w.isHidden = true }
            if ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] != nil { save(image(w), "all/" + name) }
            let field = try XCTUnwrap(first("chat.composer", in: w), name)
            let f = field.convert(field.bounds, to: w)
            let bottom = w.bounds.height - (kb ? Self.keyboard : w.safeAreaInsets.bottom)
            XCTAssertLessThanOrEqual(f.maxY + 44, bottom, "\(name): the send row is under the keyboard or off screen")
            XCTAssertGreaterThan(f.minY, w.safeAreaInsets.top, "\(name)")
        } } }
    }

    /// The themes the tests below cover; a theme added to Themes.all needs its own test and a line here.
    private static let covered: Set<ThemeID> = [.teemoon, .mochi, .napCat, .pond, .slowSloth, .axolotl, .shiba]

    func testEveryThemeHasItsOwnTest() {
        XCTAssertEqual(Set(Themes.all.map(\.id)), Self.covered, "a theme has no composer-above-keyboard test")
    }

    func testTeemoonKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.teemoon) }
    func testMochiKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.mochi) }
    func testNapCatKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.napCat) }
    func testPondKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.pond) }
    func testSlowSlothKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.slowSloth) }
    func testAxolotlKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.axolotl) }
    func testShibaKeepsTheComposerAboveTheKeyboard() throws { try checkComposerAboveTheKeyboard(.shiba) }
}

#endif
