//
//  FoundKeysLargestTextTests.swift
//  teemoonTests
//
//  protects: at the largest text on the smallest phone the found card keeps its side margins (filmed 2026-12-26: it ran off both
//  sides of the screen). Its buttons wrap, and so does a long variable name. At the default size a button is one line.
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class FoundKeysLargestTextTests: XCTestCase {
    /// The narrowest iPhone iOS 26 runs on.
    private static let phone: CGFloat = 375
    /// The page's margin and the card's own.
    private static let margin: CGFloat = 16, inset: CGFloat = 14
    private static let longName = "COMPANY_PRODUCTION_BACKEND_OPENROUTER_FALLBACK_API_KEY"
    private static let paste = """
        \(longName)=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
        XAI_API_KEY=xai-TESTxTESTxTESTxTEST0123456789abcdefABCDEF0123456789abcdefABCDEF0123456789
        """

    /// The card's texts and buttons once the page has settled. xai has a key already, so its row asks which one to keep.
    private func nodes(at size: DynamicTypeSize) throws -> [ContrastNode] {
        _ = ContrastWalk.enableAccessibility
        let store = ProviderStore(inMemory: true)
        store.addProvider(.grok)
        try store.setCredential("xai-TESTxOLDx0123456789abcdef", forProviderID: Provider.grok.id)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.phone, height: 3_600)
        window.rootViewController = UIHostingController(rootView:
            NavigationStack { AddKeysView(previewPaste: Self.paste) }
                .environment(store).environment(AppSettings()).environment(\.dynamicTypeSize, size)
                // A hosted view has no scene and reads .background: its checks would wait for the app.
                .environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            try? store.setCredential("", forProviderID: Provider.grok.id)
        }
        var found: [ContrastNode] = []
        let end = Date().addingTimeInterval(10)
        // The buttons are drawn once the paste's own drawing is over, and the question once the check has answered.
        while Date() < end, !(Self.has(KeyAddCopy.pasteAgain, found) && Self.has(KeyAddCopy.keepSaved, found)) {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            found = ContrastWalk.nodes(in: window).filter { $0.inScroll && !$0.label.isEmpty }
        }
        return found
    }

    private static func has(_ label: String, _ nodes: [ContrastNode]) -> Bool { nodes.contains { $0.label == label } }

    func testTheCardStaysInsideItsMargins() throws {
        let nodes = try nodes(at: .accessibility5)
        for label in [KeyAddCopy.pasteAgain, KeyAddCopy.replaceYes, KeyAddCopy.keepSaved, Self.longName] {
            XCTAssertTrue(Self.has(label, nodes), "not drawn: \(label) in \(nodes.map(\.label))")
        }
        let left = Self.margin + Self.inset - 1, right = Self.phone - Self.margin - Self.inset + 1
        for node in nodes {
            XCTAssertGreaterThanOrEqual(node.frame.minX, left, "\(node.label) starts at \(node.frame.minX)")
            XCTAssertLessThanOrEqual(node.frame.maxX, right, "\(node.label) ends at \(node.frame.maxX)")
        }
    }

    func testAtTheDefaultSizeTheButtonsAreOneLineSideBySide() throws {
        let nodes = try nodes(at: .large)
        let again = try XCTUnwrap(nodes.first { $0.label == KeyAddCopy.pasteAgain }).frame
        let replace = try XCTUnwrap(nodes.first { $0.label == KeyAddCopy.replaceYes }).frame
        let keep = try XCTUnwrap(nodes.first { $0.label == KeyAddCopy.keepSaved }).frame
        for frame in [again, replace, keep] { XCTAssertLessThan(frame.height, 40) }
        XCTAssertEqual(replace.midY, keep.midY, accuracy: 1)
        XCTAssertLessThan(replace.maxX, keep.minX)
    }
}
#endif
