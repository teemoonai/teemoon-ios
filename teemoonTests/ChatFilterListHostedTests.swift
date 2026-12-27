//
//  ChatFilterListHostedTests.swift — chat filter B in the real chats list, in a full-screen window in the host's scene
//  (UIKit draws the search field and its token there). The token's `.accessibilityAction` never reached VoiceOver
//  (the system UISearchToken drops it). The token's width is not checked here: this window cuts the label to
//  "may have been…" where the app on the same simulator shows it whole (the proof clip's frames), so judge it there.
//

#if os(iOS)
import ObjectiveC
import SwiftData
import SwiftUI
import XCTest
@testable import teemoon

@MainActor
final class ChatFilterListHostedTests: XCTestCase {
    /// Views can outlive the test; their stores must too, or SwiftData traps at teardown.
    private static var keep: [ModelContainer] = []

    /// `sealed` chats inside the preview incident's window (the filter keeps them), `open` ones that are not sealed.
    private func listWatch(sealed: Int, open: Int) throws -> (ModelContainer, ExposureWatch) {
        let container = try TestStore.inMemory()
        Self.keep.append(container)
        let inWindow = ISO8601DateFormatter().date(from: "2026-11-07T10:00:00Z")!
        for i in 0..<(sealed + open) {
            let isSealed = i < sealed
            let title = "\(isSealed ? "sealed" : "open") chat number \(i)"
            let t = ChatThread(); t.title = title; container.mainContext.insert(t)
            for (j, role) in [Role.user, .assistant].enumerated() {
                let m = Message(role: role, content: role == .user ? title : "an answer about \(title), long enough to wrap.",
                                thread: t, isE2EE: isSealed)
                m.timestamp = inWindow.addingTimeInterval(Double(i * 10 + j)); container.mainContext.insert(m)
            }
        }
        let watch = ExposureWatch(audit: previewIncidentAudit())
        watch.refresh(context: container.mainContext)
        return (container, watch)
    }

    private static func settings() -> AppSettings {
        let suite = "ai.teemoon.test.chatfilterlist"
        UserDefaults().removePersistentDomain(forName: suite)
        return AppSettings(defaults: UserDefaults(suiteName: suite)!)
    }

    /// AppTextSize reads the phone's size from UIApplication, so the getter is replaced for the test and restored after.
    private static func overridePhoneTextSize(_ size: UIContentSizeCategory) -> () -> Void {
        let method = class_getInstanceMethod(UIApplication.self, #selector(getter: UIApplication.preferredContentSizeCategory))!
        let block: @convention(block) (UIApplication) -> UIContentSizeCategory = { _ in size }
        let old = method_setImplementation(method, imp_implementationWithBlock(block))
        return { method_setImplementation(method, old) }
    }

    private func settle(_ window: UIWindow, _ n: Int = 8) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
    }

    /// The layout ContentView gives a window of this scene: split at regular width with the room (the iPad), else the
    /// phone's sheet. The list alone at regular width under `.stack` is a state the app never shows.
    private static func appLayout(_ scene: UIWindowScene) -> WindowLayout {
        let sizeClass: UserInterfaceSizeClass? = switch scene.traitCollection.horizontalSizeClass {
        case .regular: .regular
        case .compact: .compact
        default: nil
        }
        return WindowLayout.resolve(horizontalSizeClass: sizeClass, window: scene.coordinateSpace.bounds.size, device: .current)
    }

    /// The chats list in a full-screen window; `body` runs with the window up, then it is torn down. `appLayout`: under
    /// the layout the app resolves for this window instead of the phone's sheet.
    private func withList(filtered: Bool, dark: Bool = false, size: UIContentSizeCategory = .large,
                          sealed: Int = 2, open: Int = 1, appLayout: Bool = false, _ body: (UIWindow) throws -> Void) throws {
        let restore = Self.overridePhoneTextSize(size)
        defer { restore() }
        let (container, watch) = try listWatch(sealed: sealed, open: open)
        watch.openFilteredRequested = filtered
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let layout = appLayout ? Self.appLayout(scene) : .stack
        print("[layout] \(layout) at \(scene.traitCollection.horizontalSizeClass == .regular ? "regular" : "compact") width")
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = size
        window.rootViewController = UIHostingController(rootView:
            ListHost().environment(\.windowLayout, layout).environment(Self.settings()).environment(watch).modelContainer(container))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        settle(window, 10)
        try body(window)
    }

    private static func views(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(views) }

    private func field(_ window: UIWindow) throws -> UISearchTextField {
        try XCTUnwrap(Self.views(window).compactMap { $0 as? UISearchTextField }.first, "no search field")
    }

    /// The list's search field wherever the layout puts it: the system's field, or split's pill at the sidebar's foot
    /// (a text field in a `SidebarSearchLook.height` pill, measured as the pill).
    private func searchFieldFrame(_ window: UIWindow) throws -> CGRect {
        let views = Self.views(window)
        if let system = views.compactMap({ $0 as? UISearchTextField }).first { return system.convert(system.bounds, to: window) }
        let text = try XCTUnwrap(views.compactMap { $0 as? UITextField }.first, "no search field")
        let f = text.convert(text.bounds, to: window)
        return f.insetBy(dx: 0, dy: min(0, (f.height - SidebarSearchLook.height) / 2))
    }

    /// Every accessibility node under the window, as VoiceOver walks them: views, and their accessibility elements.
    private static func axNodes(_ root: NSObject) -> [NSObject] {
        var out: [NSObject] = [root], seen = Set<ObjectIdentifier>([ObjectIdentifier(root)])
        var stack: [NSObject] = [root]
        while let n = stack.popLast() {
            var kids: [NSObject] = (n as? UIView)?.subviews ?? []
            kids += (n.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            let count = n.accessibilityElementCount()
            if count != NSNotFound, count > 0 { kids += (0..<count).compactMap { n.accessibilityElement(at: $0) as? NSObject } }
            for k in kids where seen.insert(ObjectIdentifier(k)).inserted { out.append(k); stack.append(k) }
        }
        return out
    }

    // MARK: - VoiceOver's "remove filter"

    private static func removeFilter(on node: NSObject) -> UIAccessibilityCustomAction? {
        (node.accessibilityCustomActions ?? []).first { $0.name == ChatFilterCopy.removeFilter }
    }

    private static func run(_ action: UIAccessibilityCustomAction) {
        if let handler = action.actionHandler { _ = handler(action) }
        else { _ = (action.target as? NSObject)?.perform(action.selector, with: action) }
    }

    /// Where VoiceOver rests on the token: the search field itself carries "remove filter".
    func testRemoveFilterOnTheSearchFieldClearsTheToken() throws {
        try withList(filtered: true) { window in
            let field = try field(window)
            XCTAssertEqual(field.tokens.count, 1, "filtered, the field holds the filter's token")
            print("[ax] field actions=\((field.accessibilityCustomActions ?? []).map(\.name))")
            let action = try XCTUnwrap(Self.removeFilter(on: field), "the search field carries no \"remove filter\" action")
            Self.run(action)
            settle(window)
            XCTAssertEqual(field.tokens.count, 0, "\"remove filter\" on the field left the token in it")
            XCTAssertNil(Self.removeFilter(on: field), "the field still offers \"remove filter\" with no filter on")
        }
    }

    /// SwiftUI builds its accessibility tree only for a client that asks with accessibility on (as VoiceOver does).
    private static func enableAccessibility() throws {
        let handle = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), "no libAccessibility")
        let sym = try XCTUnwrap(dlsym(handle, "_AXSApplicationAccessibilitySetEnabled"), "no _AXSApplicationAccessibilitySetEnabled")
        unsafeBitCast(sym, to: (@convention(c) (Bool) -> Void).self)(true)
    }

    /// The qualifier at the top of the filtered list carries it too.
    func testRemoveFilterOnTheQualifierClearsTheToken() throws {
        try Self.enableAccessibility()
        try withList(filtered: true) { window in
            let field = try field(window)
            XCTAssertEqual(field.tokens.count, 1, "filtered, the field holds the filter's token")
            let carriers = Self.axNodes(window).filter { node in
                !(node is UISearchTextField) && !((node as? UIView)?.isHidden ?? false) && Self.removeFilter(on: node) != nil
            }
            for c in carriers { print("[ax] remove filter on \(type(of: c)) label=\(c.accessibilityLabel ?? "-")") }
            for n in Self.axNodes(window) where (n.accessibilityLabel ?? "").contains("encrypted near.ai") {
                print("[ax] qualifier node \(type(of: n)) actions=\((n.accessibilityCustomActions ?? []).map(\.name))")
            }
            let qualifier = try XCTUnwrap(carriers.first { ($0.accessibilityLabel ?? "").hasPrefix("encrypted near.ai messages") },
                                          "the qualifier carries no \"remove filter\" VoiceOver can reach")
            Self.run(try XCTUnwrap(Self.removeFilter(on: qualifier)))
            settle(window)
            XCTAssertEqual(field.tokens.count, 0, "\"remove filter\" on the qualifier left the token in the search field")
        }
    }

    // MARK: - "what happened" and the empty result (2026-12-06)

    private static func labels(_ window: UIWindow) -> [String] {
        axNodes(window).compactMap(\.accessibilityLabel).filter { !$0.isEmpty }
    }

    /// Filtered with matches: the qualifier ends with the divider's "what happened".
    func testTheQualifierEndsWithWhatHappened() throws {
        try Self.enableAccessibility()
        try withList(filtered: true) { window in
            let labels = Self.labels(window)
            XCTAssertTrue(labels.contains { $0.hasPrefix("encrypted near.ai messages") }, "no qualifier: \(labels)")
            XCTAssertTrue(labels.contains { $0.hasPrefix(IncidentExposureCopy.dividerLink) }, "the qualifier has no \"what happened\": \(labels)")
        }
    }

    /// Filtered with nothing marked: the approved empty state and "what happened" are the result, never "no results".
    func testNothingMarkedFilteredIsAResultWithWhatHappened() throws {
        try Self.enableAccessibility()
        try withList(filtered: true, sealed: 0, open: 3) { window in
            let labels = Self.labels(window)
            XCTAssertTrue(labels.contains { $0.hasPrefix("teemoon found no encrypted near.ai messages") }, "no empty state: \(labels)")
            XCTAssertTrue(labels.contains { $0.hasPrefix(IncidentExposureCopy.dividerLink) }, "the empty result has no \"what happened\": \(labels)")
            XCTAssertFalse(labels.contains("no results"), "a plain \"no results\" overclaims")
        }
    }

    // MARK: - "what happened" is drawn as a link

    /// Pixels inside `frame` (window points) within `tolerance` of `color` on every channel.
    private static func pixels(of color: LiftRGB, in frame: CGRect, _ window: UIWindow, tolerance: Int = 24) -> Int {
        // sRGB bytes, as LiftRGB is: the default extended range writes Display P3 values (#b65200 reads #aa581f)
        let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let cg = image.cgImage, let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return 0 }
        let scale = image.scale, bpr = cg.bytesPerRow, bpp = cg.bitsPerPixel / 8
        let bgra = cg.bitmapInfo.contains(.byteOrder32Little)
        let want = [Int((color.hex >> 16) & 0xFF), Int((color.hex >> 8) & 0xFF), Int(color.hex & 0xFF)]
        let px = frame.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        var n = 0
        for y in Int(px.minY)..<Int(px.maxY) {
            for x in Int(px.minX)..<Int(px.maxX) {
                let o = y * bpr + x * bpp
                let rgb = bgra ? [Int(p[o + 2]), Int(p[o + 1]), Int(p[o])] : [Int(p[o]), Int(p[o + 1]), Int(p[o + 2])]
                if zip(rgb, want).allSatisfy({ abs($0 - $1) <= tolerance }) { n += 1 }
            }
        }
        return n
    }

    /// Parity with android 11e7d36c (2026-12-07): the qualifier's "what happened" is the incident sheet's link colour
    /// (IncidentSheetColors.link, the accent), not the row's ink, at both counts and in both schemes.
    func testWhatHappenedIsDrawnInTheLinkColour() throws {
        try Self.enableAccessibility()
        for dark in [false, true] {
            for sealed in [2, 0] {
                try withList(filtered: true, dark: dark, sealed: sealed, open: 3 - sealed) { window in
                    let link = try XCTUnwrap(Self.axNodes(window).first { $0.accessibilityLabel?.hasPrefix(IncidentExposureCopy.dividerLink) == true },
                                             "no \"what happened\"")
                    let frame = link.accessibilityFrame
                    let accent = IncidentSheetColors.link(dark: dark)
                    let n = Self.pixels(of: accent, in: frame, window)
                    XCTAssertGreaterThan(n, 100, "\"what happened\" (dark \(dark), \(sealed) marked) has \(n) pixels of the link colour " +
                                         "#\(String(accent.hex, radix: 16)) in \(frame): it reads as plain text")
                }
            }
        }
    }

    // MARK: - AX3: the bottom search field over the list's end

    func testAX3ListEndClearsTheSearchField() throws {
        for dark in [false, true] {
            for filtered in [false, true] {
                try withList(filtered: filtered, dark: dark, size: .accessibilityExtraLarge, sealed: 4, open: 3,
                             appLayout: true) { window in
                    let name = "\(dark ? "dark" : "light") \(filtered ? "filtered" : "unfiltered")"
                    let fieldFrame = try searchFieldFrame(window)
                    // Search is at the bottom in every layout the app shows (the maintainer's rule, 2026-12-18).
                    XCTAssertGreaterThan(fieldFrame.midY, window.bounds.midY, "\(name): the search field is not at the bottom (\(fieldFrame))")
                    let list = try XCTUnwrap(Self.views(window).compactMap { $0 as? UICollectionView }.first, "no list")
                    let bottom = list.convert(list.bounds, to: window).maxY - fieldFrame.minY
                    print("[ax3] \(name) field=\(fieldFrame) insetBottom=\(list.adjustedContentInset.bottom) needs=\(bottom) "
                          + "content=\(list.contentSize.height) bounds=\(list.bounds.height)")
                    XCTAssertGreaterThanOrEqual(list.adjustedContentInset.bottom + 0.5, bottom,
                                                "\(name): the list's bottom inset does not account for the search field")
                    // rows self-size as they come on screen, so the end moves; scroll to it until it stays put
                    for _ in 0..<6 {
                        let end = max(-list.adjustedContentInset.top,
                                      list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
                        list.setContentOffset(CGPoint(x: 0, y: end), animated: false)
                        settle(window, 2)
                    }
                    print("[ax3] \(name) at end: offset=\(list.contentOffset.y) content=\(list.contentSize.height) "
                          + "inset=\(list.adjustedContentInset.bottom)")
                    let cells = list.visibleCells.filter { !$0.isHidden && $0.bounds.height > 1 }
                    XCTAssertFalse(cells.isEmpty, "\(name): no rows")
                    for cell in cells {
                        let f = cell.convert(cell.bounds, to: window)
                        XCTAssertFalse(f.intersects(fieldFrame), "\(name): a row (\(f)) runs under the search field (\(fieldFrame)) at the list's end")
                    }
                }
            }
        }
    }
}

private struct ListHost: View {
    @FocusState var focused: Bool
    var body: some View { ChatsListView(currentThread: .constant(nil), isPromptFocused: $focused) }
}
#endif
