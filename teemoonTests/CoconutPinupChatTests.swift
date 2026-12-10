//
//  CoconutPinupChatTests.swift
//  teemoonTests
//
//  The pin-up's rules on the shipping ChatView in a window (kit 0.2.0 rules.hero): never on a trust surface, so while a
//  trust screen is up over the coconut chat neither the face's figure nor the banner's peek is drawn (pm 2026-12-01: "the
//  pin-up is never on trust surfaces"); and never covered by the jump character. The pin-up is found by its skin tones,
//  which no coconut colour, pattern or character carries; measured in pixels with drawHierarchy (what the screen shows).
//

#if os(iOS)

import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class CoconutPinupChatTests: XCTestCase {
    private static var keep: [ModelContainer] = []
    private let width: CGFloat = 402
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

    private func host<V: View>(_ view: V, settle: Int = 12) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        pump(window, settle)
        return window
    }

    private func pump(_ window: UIWindow, _ n: Int = 6) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    }

    /// The coconut chat: empty (the face, its figure and the banner's peek) or with turns (the banner's peek).
    private func chat(turns: Int?) -> some View {
        let container = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(container)
        var thread: ChatThread?
        if let turns {
            let t = ChatThread(); t.title = "two days in lisbon"; container.mainContext.insert(t)
            for i in 0..<turns {
                for (j, role) in [Role.user, .assistant].enumerated() {
                    let m = Message(role: role, content: role == .user ? "two days in lisbon?" : "start in alfama, then the river.", thread: t)
                    m.timestamp = Date().addingTimeInterval(Double(i * 2 + j - 1000)); container.mainContext.insert(m)
                }
            }
            thread = t
        }
        let theme = Themes.coconutCan
        let store = previewStore()
        let suite = "coconut-pinup-chat"
        UserDefaults().removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)!.set(theme.id.rawValue, forKey: UserDefaultsKey.appTheme)
        return MascotChatHost(thread: thread)
            .environment(AppSettings(defaults: UserDefaults(suiteName: suite)!)).environment(store)
            .environment(previewSession(store: store))
            .environment(ChatGeneration()).environment(ExposureWatch(audit: .shared)).modelContainer(container)
            .modifier(LiftInk()).tint(theme.accentColor).environment(\.theme, theme)
    }

    private struct Pixels { let data: [UInt8]; let w: Int; let h: Int }

    private func pixels(_ window: UIWindow) -> Pixels {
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
        return Pixels(data: data, w: w, h: h)
    }

    /// The pin-up's skin: warm, light, red over green over blue. No coconut role, block, palm or coconut is this colour.
    private static func skin(_ r: Int, _ g: Int, _ b: Int) -> Bool {
        r >= 190 && (120...215).contains(g) && (90...190).contains(b) && r - g >= 20 && g - b >= 8
    }

    /// The skin pixels: how many, and the box round them (window points).
    private func skin(_ p: Pixels, rows: Range<Int>? = nil) -> (count: Int, box: CGRect) {
        var n = 0, x0 = Int.max, y0 = Int.max, x1 = Int.min, y1 = Int.min
        for y in (rows ?? 0..<p.h).clamped(to: 0..<p.h) {
            for x in 0..<p.w {
                let i = (y * p.w + x) * 4
                if Self.skin(Int(p.data[i]), Int(p.data[i + 1]), Int(p.data[i + 2])) {
                    n += 1; x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
                }
            }
        }
        return (n, n == 0 ? .null : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1))
    }

    private func find(_ v: UIView, _ match: (UIView) -> Bool) -> UIView? {
        if match(v) { return v }
        for s in v.subviews { if let f = find(s, match) { return f } }
        return nil
    }

    /// The jump character's frame (ChatView): its target square standing on the poster panel's top edge, `end` from the
    /// right. The panel's top is the composer field's less the frame's inset.
    private func characterFrame(_ window: UIWindow) throws -> CGRect {
        let field = try XCTUnwrap(find(window) { $0.accessibilityIdentifier == "chat.composer" }, "no composer field")
        let top = field.convert(field.bounds, to: window).minY - PosterComposerFrame.topInset
        let character = try XCTUnwrap(Themes.coconutCan.jumpCharacter)
        let side = JumpCharacterGeometry.target(MascotPlacement.size(character))
        return CGRect(x: window.bounds.width - MascotPlacement.end - side, y: top - side, width: side, height: side)
    }

    /// pm 2026-12-01: "the pin-up is never on trust surfaces". With a trust screen up over the coconut chat the pattern and
    /// the character already hid; the face's figure and the banner's peek stayed. Empty chat (figure and peek) and a chat
    /// with turns (the peek): drawn with nothing over it, gone while a trust screen is up.
    func testATrustScreenOverTheChatHidesThePinup() throws {
        for turns in [nil, 2] as [Int?] {
            let label = turns == nil ? "empty chat" : "chat with turns"
            TrustPresence.shared.count = 0
            let w = host(chat(turns: turns))
            defer { w.isHidden = true }
            let shown = skin(pixels(w))
            XCTAssertGreaterThan(shown.count, 400, "\(label): the pin-up should be drawn with no trust screen up (the measure)")
            TrustPresence.shared.count = 1
            pump(w, 6)
            let hidden = skin(pixels(w))
            XCTAssertLessThan(hidden.count, 20, "\(label): \(hidden.count) pin-up pixels drawn under a trust screen, in \(hidden.box)")
            TrustPresence.shared.count = 0
        }
    }

    /// rules.hero: never covered by the jump character. Empty (the figure and the peek) and with turns (the peek): in the
    /// character's rows, the box round the pin-up's pixels misses the character's frame (a figure behind it would show
    /// on both sides of it, or in its transparent margin).
    func testTheJumpCharacterNeverCoversThePinup() throws {
        for turns in [nil, 2] as [Int?] {
            let label = turns == nil ? "empty chat" : "chat with turns"
            let w = host(chat(turns: turns))
            defer { w.isHidden = true }
            let frame = try characterFrame(w)
            let p = pixels(w)
            XCTAssertGreaterThan(skin(p).count, 400, "\(label): no pin-up drawn")
            let beside = skin(p, rows: Int(frame.minY)..<Int(frame.maxY.rounded(.up)))
            XCTAssertFalse(frame.intersects(beside.box), "\(label): the character \(frame) covers the pin-up at \(beside.box)")
        }
    }
}

#endif
