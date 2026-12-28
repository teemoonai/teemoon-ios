//
//  KeyFixButtonsTests.swift
//  teemoonTests
//
//  protects: the key card's two answers can be read whole (2026-12-25: "save and send…" and "send with something el…" at
//  the default text size). Each button is as wide on a phone as it is with all the room it wants.
//  Its paste button is whole at the largest text size (2026-12-26: "pas/te"), and fills the field.
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class KeyFixButtonsTests: XCTestCase {
    private static let ids = ["keyFix.save", "keyFix.somethingElse"]

    func testBothButtonsAreWholeOnTheSmallestPhone() throws {
        // 375 pt: the narrowest iPhone iOS 26 runs on. The card has the composer's 16 pt gutters.
        for size in [DynamicTypeSize.large, .xLarge, .xxLarge, .xxxLarge] {
            let roomy = try frames(width: 1200, size: size), phone = try frames(width: 375 - 32, size: size)
            for id in Self.ids {
                let want = try XCTUnwrap(roomy[id], "\(id) at \(size)"), got = try XCTUnwrap(phone[id], "\(id) at \(size)")
                XCTAssertGreaterThanOrEqual(got.width, want.width - 1, "\(id) is cut off at \(size)")
            }
            let save = try XCTUnwrap(phone["keyFix.save"]), other = try XCTUnwrap(phone["keyFix.somethingElse"])
            // Both whole: beside each other where they fit, else the main button on top.
            XCTAssertTrue(save.maxX <= other.minX || save.maxY <= other.minY, "the buttons overlap at \(size): \(save), \(other)")
        }
    }

    /// protects: a word never breaks inside itself. "paste" beside the field got a column of three letters at the largest size.
    func testPasteIsAWholeWordOnItsOwnLineAtTheLargestTextSize() throws {
        let ids = ["keyFix.field", "keyFix.paste", "keyFix.showKey"]
        let roomy = try frames(width: 1200, size: .accessibility5, ids: ids), phone = try frames(width: 375 - 32, size: .accessibility5, ids: ids)
        let want = try XCTUnwrap(roomy["keyFix.paste"]), got = try XCTUnwrap(phone["keyFix.paste"])
        XCTAssertEqual(got.width, want.width, accuracy: 1, "paste is squeezed")
        XCTAssertEqual(got.height, want.height, accuracy: 1, "paste takes a second line")
        XCTAssertLessThanOrEqual(try XCTUnwrap(phone["keyFix.field"]).maxY, got.minY, "paste is still beside the field")
        let normal = try frames(width: 375 - 32, size: .large, ids: ids)
        XCTAssertLessThan(try XCTUnwrap(normal["keyFix.field"]).maxX, try XCTUnwrap(normal["keyFix.paste"]).minX + 1, "at the default size it stays beside the field")
    }

    func testWithRoomTheButtonsStaySideBySide() throws {
        let wide = try frames(width: 600, size: .large)
        let save = try XCTUnwrap(wide["keyFix.save"]), other = try XCTUnwrap(wide["keyFix.somethingElse"])
        XCTAssertLessThan(save.maxX, other.minX)
        XCTAssertEqual(save.midY, other.midY, accuracy: 6)
    }

    /// protects: the system's paste button fills the card's field and goes; a tap with no text leaves both.
    func testAPasteFillsTheFieldAndNoTextLeavesIt() throws {
        try show(width: 375 - 32, size: .large) { window in
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            func button() -> KeyPasteHost? { all(window).lazy.compactMap { $0 as? KeyPasteHost }.first }
            func typed() -> String { all(window).lazy.compactMap { $0 as? UITextField }.first?.text ?? "" }
            func wait(_ seconds: Double = 3, _ done: () -> Bool) {
                let end = Date().addingTimeInterval(seconds)
                while !done(), Date() < end { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            }
            wait { button() != nil }
            try XCTUnwrap(button(), "no paste button").paste(itemProviders: [NSItemProvider(object: " " as NSString)])
            wait(0.5) { false }
            XCTAssertEqual(typed(), "")
            try XCTUnwrap(button(), "the button went without a key").paste(itemProviders: [NSItemProvider(object: "fake-key" as NSString)])
            wait { typed() == "fake-key" && button() == nil }
            XCTAssertEqual(typed(), "fake-key")
            XCTAssertNil(button(), "still offers a paste over a key")
        }
    }

    /// The buttons' frames in a card `width` points wide.
    private func frames(width: CGFloat, size: DynamicTypeSize, ids: [String] = KeyFixButtonsTests.ids) throws -> [String: CGRect] {
        var found: [String: CGRect] = [:]
        try show(width: width, size: size) { window in
            for _ in 0..<20 where found.count < ids.count {
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                found = [:]
                collect(ids, in: window, into: &found)
            }
        }
        return found
    }

    /// The card in a window `width` points wide, for as long as `body` runs.
    private func show(width: CGFloat, size: DynamicTypeSize, _ body: (UIWindow) throws -> Void) throws {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let sym = dlsym(handle, "_AXSApplicationAccessibilitySetEnabled") else { throw XCTSkip("no libAccessibility") }
        unsafeBitCast(sym, to: (@convention(c) (Bool) -> Void).self)(true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 667)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView:
            KeyFixCard(kind: .missing, provider: Provider.nearAI, onSaved: { _ in }, onSomethingElse: {}, onClose: {})
                .environment(ProviderStore(inMemory: true))
                .environment(\.dynamicTypeSize, size))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try body(window)
    }

    /// Views and their accessibility elements, as VoiceOver walks them.
    private func collect(_ ids: [String], in root: NSObject, into found: inout [String: CGRect]) {
        var stack = [root], seen = Set([ObjectIdentifier(root)])
        while let node = stack.popLast() {
            if node.responds(to: #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)),
               let id = node.value(forKey: "accessibilityIdentifier") as? String, ids.contains(id) {
                found[id] = node.accessibilityFrame
            }
            var kids: [NSObject] = (node as? UIView)?.subviews ?? []
            kids += (node.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            let count = node.accessibilityElementCount()
            if count != NSNotFound, count > 0 { kids += (0..<count).compactMap { node.accessibilityElement(at: $0) as? NSObject } }
            for kid in kids where seen.insert(ObjectIdentifier(kid)).inserted { stack.append(kid) }
        }
    }
}
#endif
