//
//  ComposerKeyboardTests.swift
//  teemoonTests
//
//  the maintainer's phone (pm 2026-11-30 14:47: "Cant send message"): with the keyboard up, the composer's send row went under the
//  keyboard. Every theme, empty and mid-chat, keyboard up and down: the composer stays whole above it. Hosted with the
//  keyboard's 336 pt as a bottom safe-area inset (a 16 Pro's keyboard).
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

    private func save(_ img: UIImage, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? img.pngData()?.write(to: url)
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
}

#endif
