//
//  CoconutTitleRenameTests.swift
//  teemoonTests
//
//  1.2.0: the poster title bar carries the plain bar's rename (android
//  CoconutTitleRenameTest at 3cab98b0): the long-press (a context menu on iOS) and VoiceOver's custom action, named
//  "rename" (the maintainer's approved word), on both bars; the tap stays the trust ladder. Hosted in a real window.
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class CoconutTitleRenameTests: XCTestCase {
    private func host(_ view: some View) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 400)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        pump(window)
        return window
    }

    private func pump(_ window: UIWindow, _ n: Int = 6) {
        for _ in 0..<n { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    }

    /// The accessibility element with `id`, walking SwiftUI's element tree and the view tree.
    private func element(_ id: String, in root: NSObject, depth: Int = 0) -> NSObject? {
        if depth > 40 { return nil }
        if (root as? UIAccessibilityIdentification)?.accessibilityIdentifier == id { return root }
        for child in root.accessibilityElements ?? [] {
            if let o = child as? NSObject, let hit = element(id, in: o, depth: depth + 1) { return hit }
        }
        let count = root.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
            for i in 0..<count {
                if let o = root.accessibilityElement(at: i) as? NSObject, let hit = element(id, in: o, depth: depth + 1) { return hit }
            }
        }
        if let v = root as? UIView {
            for sub in v.subviews { if let hit = element(id, in: sub, depth: depth + 1) { return hit } }
        }
        return nil
    }

    private func hasContextMenu(_ view: UIView) -> Bool {
        view.interactions.contains { $0 is UIContextMenuInteraction } || view.subviews.contains(where: hasContextMenu)
    }

    private func bar(poster: PosterStyle?, renames: @escaping () -> Void) -> some View {
        let store = ProviderStore(inMemory: true)
        let session = ConfidentialSession(providers: store)
        Self.keep.append((store, session))
        return E2EETitleBlock(title: "coconut facts", state: .ok,
                              provider: Provider(name: "near.ai", endpoint: "https://api.near.ai/v1", model: "zai-org/GLM-5.1-FP8"),
                              showsModel: false, onRename: renames, poster: poster, date: "26 nov")
            .environment(store).environment(session)
            .environment(\.theme, poster == nil ? ThemeTokens.default : Themes.coconutCan)
    }

    private static var keep: [(ProviderStore, ConfidentialSession)] = []

    func testThePosterTitleLongPressRenamesAndTheTapStaysTheTrustLadder() throws {
        for poster in [nil, PosterStyle.can] {
            let what = poster == nil ? "plain" : "poster"
            var renames = 0
            let window = host(bar(poster: poster) { renames += 1 })
            let root = try XCTUnwrap(window.rootViewController?.view)
            // the long-press: the context menu that holds "rename"
            XCTAssertTrue(hasContextMenu(root), "\(what): a long-press menu is attached")
            // SwiftUI builds its accessibility tree only while an assistive technology is on; without it the action
            // and the tap cannot be reached from a unit host, and this says so rather than passing.
            guard let title = element("chat.titleBlock", in: root) else {
                window.isHidden = true
                throw XCTSkip("\(what): no accessibility tree in this host; the rename action and the tap are unverified here")
            }

            // VoiceOver: a custom action named "rename" that renames
            let actions = title.accessibilityCustomActions ?? []
            let rename = try XCTUnwrap(actions.first { $0.name == ChatRename.title }, "\(what): \(actions.map(\.name))")
            XCTAssertEqual(rename.name, "rename")
            if let handler = rename.actionHandler { _ = handler(rename) }
            else if let target = rename.target as? NSObject { _ = target.perform(rename.selector, with: rename) }
            pump(window, 2)
            XCTAssertEqual(renames, 1, "\(what): the action renames")

            // the tap: the trust ladder, not a rename
            XCTAssertTrue(title.accessibilityActivate(), "\(what): the title activates")
            pump(window, 6)
            XCTAssertNotNil(window.rootViewController?.presentedViewController, "\(what): the tap opens the trust ladder")
            XCTAssertEqual(renames, 1, "\(what): a tap is not a rename")
            window.rootViewController?.dismiss(animated: false)
            pump(window, 2)
            window.isHidden = true
        }
    }
}

#endif
