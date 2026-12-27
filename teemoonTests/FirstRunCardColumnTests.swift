//
//  FirstRunCardColumnTests.swift
//  teemoonTests
//
//   (1.2.2): on a fresh iPhone the first-run card was taller than the room left above the keyboard. ChatView drew
//  it as VStack { Spacer; card; Spacer }, which cannot shrink below the card, so the chat column grew past its space and
//  was re-centred: the card slid up under the title pill and the composer's safeAreaInset was pushed ~28 pt down, under
//  the keyboard (send at y 559.7–603.7 with the keyboard's top at 583; the chip row hidden). FirstRunCardColumn keeps
//  the column at its proposed height and scrolls the card instead. The UI proof is ComposerTypingUITests.
//  Written without Xcode: not compiled or run here.
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class FirstRunCardColumnTests: XCTestCase {
    private final class Frames { var card = CGRect.null; var inset = CGRect.null }

    /// A 402 × `height` window: the column above an inset of `insetHeight`, as ChatView's composer inset.
    private func lay(column: (AnyView) -> AnyView, cardHeight: CGFloat, insetHeight: CGFloat,
                     height: CGFloat) -> Frames {
        let frames = Frames()
        let card = AnyView(Color.red.frame(height: cardHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.card = $0 })
        let root = column(card)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.blue.frame(height: insetHeight)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.inset = $0 }
            }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: height))
        window.rootViewController = UIHostingController(rootView: root.ignoresSafeArea())
        window.makeKeyAndVisible()
        for _ in 0..<5 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        window.isHidden = true
        return frames
    }

    private let shipped: (AnyView) -> AnyView = { card in AnyView(FirstRunCardColumn { card }) }

    func testACardTallerThanTheRoomLeavesTheInsetOnScreen() {
        let f = lay(column: shipped, cardHeight: 420, insetHeight: 150, height: 400)
        XCTAssertEqual(f.inset.maxY, 400, accuracy: 0.5, "the composer's inset left the window: \(f.inset)")
        XCTAssertEqual(f.inset.minY, 250, accuracy: 0.5)
        // Scrolled to its top: the card starts at the column's top, never above it (under the title pill).
        XCTAssertGreaterThanOrEqual(f.card.minY, -0.5, "the card slid above the column: \(f.card)")
    }

    func testACardThatFitsIsCentredInTheRoomAboveTheInset() {
        let f = lay(column: shipped, cardHeight: 100, insetHeight: 150, height: 400)
        XCTAssertEqual(f.card.midY, 125, accuracy: 0.5, "the card is off the room's centre: \(f.card)")
        XCTAssertEqual(f.inset.maxY, 400, accuracy: 0.5)
    }

    /// The control: the stack it replaced overflows on the same numbers, so the first test can tell the two apart.
    func testTheBareStackItReplacedPushedTheInsetDown() {
        let bare: (AnyView) -> AnyView = { card in
            AnyView(VStack { Spacer(); card; Spacer() }.frame(maxWidth: .infinity, maxHeight: .infinity))
        }
        let f = lay(column: bare, cardHeight: 420, insetHeight: 150, height: 400)
        XCTAssertGreaterThan(f.inset.maxY, 400.5, "the bare stack no longer overflows: \(f.inset)")
    }
}
#endif
