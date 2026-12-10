//
//  CoconutKeyboardTests.swift
//  teemoonTests
//
//  the maintainer's phone (coconut can, empty chat, pm 2026-11-30 14:47: "Have you tested?? This is unusable. Cant send
//  message"): with the keyboard up, the can face was taller than the band between the poster header and the composer.
//  The screen shifted up: the controls went under the status bar, the banner under the clock, and the composer's send
//  row under the keyboard. Hosted with the keyboard's 336 pt as a bottom safe-area inset (a 16 Pro's keyboard).
//

#if os(iOS)

import XCTest
import SwiftUI
import SwiftData
@testable import teemoon

@MainActor
final class CoconutKeyboardTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private static let keyboard: CGFloat = 336

    private func host(theme: ThemeTokens, dark: Bool, turns: Int, keyboard: Bool) -> UIWindow {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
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
        let suite = "coconut-keyboard"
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
        for _ in 0..<12 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        return window
    }

    private func first(_ id: String, in v: UIView) -> UIView? {
        if v.accessibilityIdentifier == id { return v }
        for s in v.subviews { if let f = first(id, in: s) { return f } }
        return nil
    }

    private func image(_ window: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }

    private func pixel(_ img: UIImage, x: CGFloat, y: CGFloat) -> (r: Int, g: Int, b: Int) {
        let cg = img.cgImage!
        let s = img.scale
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -x * s, y: -(CGFloat(cg.height) - y * s), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    private func save(_ img: UIImage, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
    }

    /// Across the status bar's strip, only the theme's ground: the poster's content starts under it.
    private func assertGroundUnderTheStatusBar(_ img: UIImage, _ w: UIWindow, dark: Bool, _ name: String) {
        let g = Themes.coconutCan.tokens(dark: dark).ground
        let want = (Int(g.r * 255), Int(g.g * 255), Int(g.b * 255))
        for x in stride(from: 40.0, through: w.bounds.width - 40, by: 40) {
            let p = pixel(img, x: x, y: max(2, w.safeAreaInsets.top / 2))
            let near = abs(p.r - want.0) < 24 && abs(p.g - want.1) < 24 && abs(p.b - want.2) < 24
            XCTAssertTrue(near, "\(name): not the ground under the status bar at x \(x): \(p) vs \(want)")
            if !near { return }
        }
    }

    /// The composer's whole panel above the keyboard, and nothing of the poster under the status bar: empty and
    /// mid-chat, light and dark.
    func testWithTheKeyboardUpTheComposerAndTheHeaderStayOnScreen() throws {
        for turns in [0, 2] { for dark in [false, true] {
            let name = "coconut-\(turns == 0 ? "empty" : "chat")-\(dark ? "dark" : "light")"
            let w = host(theme: Themes.coconutCan, dark: dark, turns: turns, keyboard: true)
            defer { w.isHidden = true }
            let img = image(w)
            save(img, name + "-keyboard")
            let field = try XCTUnwrap(first("chat.composer", in: w), name)
            let f = field.convert(field.bounds, to: w)
            let keyboardTop = w.bounds.height - Self.keyboard
            // the pills row (≥ 44 pt) sits under the field, inside the panel
            XCTAssertLessThanOrEqual(f.maxY + 44, keyboardTop, "\(name): the send row is under the keyboard")
            XCTAssertGreaterThan(f.minY, w.safeAreaInsets.top, "\(name): the composer went under the status bar")
            assertGroundUnderTheStatusBar(img, w, dark: dark, name)
        } }
    }

    /// Every theme, keyboard up and down, mid-chat and empty: the composer whole above the keyboard (pm's gate before
    /// any install, 2026-11-30). Screenshots only land with TEEMOON_RENDER_OUT.
    func testEveryThemeKeepsTheComposerAboveTheKeyboard() throws {
        for t in Themes.all { for turns in [0, 2] { for dark in [false, true] { for kb in [false, true] {
            let name = "\(t.id.rawValue)-\(turns == 0 ? "empty" : "chat")-\(dark ? "dark" : "light")\(kb ? "-keyboard" : "")"
            let w = host(theme: t, dark: dark, turns: turns, keyboard: kb)
            defer { w.isHidden = true }
            save(image(w), "all/" + name)
            let field = try XCTUnwrap(first("chat.composer", in: w), name)
            let f = field.convert(field.bounds, to: w)
            let bottom = w.bounds.height - (kb ? Self.keyboard : w.safeAreaInsets.bottom)
            XCTAssertLessThanOrEqual(f.maxY + 44, bottom, "\(name): the send row is under the keyboard or off screen")
            XCTAssertGreaterThan(f.minY, w.safeAreaInsets.top, "\(name)")
        } } } }
    }

    /// The gate's other half: the same screens with the keyboard down, for the install's screenshots.
    func testTheCoconutScreensWithTheKeyboardDown() throws {
        for turns in [0, 2] { for dark in [false, true] {
            let name = "coconut-\(turns == 0 ? "empty" : "chat")-\(dark ? "dark" : "light")"
            let w = host(theme: Themes.coconutCan, dark: dark, turns: turns, keyboard: false)
            defer { w.isHidden = true }
            let img = image(w)
            save(img, name)
            assertGroundUnderTheStatusBar(img, w, dark: dark, name)
        } }
    }
}

#endif
