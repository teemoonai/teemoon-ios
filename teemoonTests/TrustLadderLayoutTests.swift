//
//  TrustLadderLayoutTests.swift
//  teemoonTests
//
//  Pins the attestation sheet's section stack as EAGER.
//
//  2026-08-25: at the expert rung, scrolling down toward the self-verify
//  script made the offset lurch, and once wedged the main thread for 1,075 s
//  inside a single `flushTransactions` that never converged (533 hang-reporter
//  samples, all in SwiftUI layout, no app frames). Cause: the section stack was
//  a `LazyVStack` (added as a first-render optimisation), which estimates the height of
//  every off-screen section and revises it on realization. These sections vary
//  far too much for that — the last one is a 300 pt window onto a ~600-line
//  script — so the content height moved under the scroll on the way down.
//
//  The invariant below is what a LazyVStack cannot satisfy and an eager stack
//  gets for free: the same document measures the same height regardless of the
//  viewport it is opened into. MEASURED at the expert rung, 393pt wide:
//
//      LazyVStack   240pt viewport -> 1308pt content   852pt -> 2391pt
//      VStack       240pt viewport -> 2391pt content   852pt -> 2391pt
//
//  That 1083pt disagreement is the jump: it is resolved by scrolling, under
//  the reader's finger. Two earlier versions of this test asserted stability
//  across layout passes and across a scroll-to-end instead; BOTH PASSED under
//  the LazyVStack, because a hosted window realizes every row and never
//  estimates. Only varying the viewport reproduces it off-device.
//

// UIKit-hosted (UIWindow/UIHostingController) — no macOS equivalent.
#if canImport(UIKit)

import XCTest
import SwiftUI
@testable import teemoon

@MainActor
final class TrustLadderLayoutTests: XCTestCase {

    /// Depth-first search for the sheet's scroll view.
    private func scrollView(in root: UIView) -> UIScrollView? {
        if let scroll = root as? UIScrollView { return scroll }
        for sub in root.subviews {
            if let found = scrollView(in: sub) { return found }
        }
        return nil
    }

    private func settle(_ window: UIWindow) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date())
        window.layoutIfNeeded()
    }

    /// Host the sheet at an explicit viewport height. A fixed audit index: the sheet loads `.shared` from GitHub.
    private func host(rung: TrustRung, height: CGFloat,
                      session: ConfidentialSession, store: ProviderStore) -> UIWindow {
        let audit = SendGateRuleTests.emptyAudit()
        let host = UIHostingController(
            rootView: NavigationStack { TrustLadderView(initialRung: rung, audit: audit) }
                .environment(session)
                .environment(store))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: height))
        window.rootViewController = host
        window.makeKeyAndVisible()
        settle(window)
        return window
    }

    /// THE VIEWPORT MUST NOT DECIDE THE DOCUMENT. An eager stack measures every
    /// section, so the content height is the same whether the sheet is opened
    /// tall or short. A `LazyVStack` realizes only what a short viewport needs
    /// and estimates the rest, so the two disagree — and that difference is
    /// exactly what moved under the scroll on the way to the script.
    func testContentHeightDoesNotDependOnViewportHeight() throws {
        let (session, store) = OfflineTrustFixtures.offlineVerifiedSession()

        let tall = host(rung: .expert, height: 852, session: session, store: store)
        defer { tall.isHidden = true }
        let tallHeight = try XCTUnwrap(scrollView(in: tall)).contentSize.height

        let (session2, store2) = OfflineTrustFixtures.offlineVerifiedSession()
        let short = host(rung: .expert, height: 240, session: session2, store: store2)
        defer { short.isHidden = true }
        let shortHeight = try XCTUnwrap(scrollView(in: short)).contentSize.height

        XCTAssertGreaterThan(tallHeight, 852, "expert rung should exceed one viewport")
        XCTAssertEqual(shortHeight, tallHeight, accuracy: 1,
                       "content height depends on viewport (\(shortHeight) vs "
                       + "\(tallHeight)) — the section stack is estimating again")
    }

    /// At the largest text size the whole sheet once laid out wider than the phone and was centred, cutting
    /// every line off on the left (1.0.6 too): a one-line piece that refuses to wrap widens the column. The
    /// sheet's scroll view still reports the window's width then, so the pieces are measured, at a 402 pt
    /// phone's 361 pt column. MEASURED before the fix: script card 528 pt.
    func testTheExpertSheetsOneLinePiecesFitThePhoneAtTheLargestTextSize() {
        func width<V: View>(_ v: V) -> CGFloat {
            UIHostingController(rootView: v.dynamicTypeSize(.accessibility5))
                .sizeThatFits(in: CGSize(width: 361, height: 10_000)).width
        }
        XCTAssertLessThanOrEqual(width(TrustSeamDivider(binding: .bound)), 361, "the seam caption")
        XCTAssertLessThanOrEqual(width(SelfVerifyScriptCard(script: "print(1)\n")), 361, "the script card's header")
    }

    /// Cut for the grown sizes the script is still the script: every line once, in order, its own number beside it, and no
    /// piece ends in an empty line (a `Text`'s last empty line is no line high, and the numbers would drift).
    func testTheScriptsPiecesAreTheWholeScript() {
        let script = (1...203).map { $0 % 7 == 0 || $0 == 40 || $0 == 41 ? "" : "line \($0) # 'quote" }.joined(separator: "\n")
        let pieces = SelfVerifyScriptCard.pieces(of: script)
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertEqual(pieces.map { $0.code }.joined(separator: "\n"), script)
        let render = SelfVerifyScriptCard.ScriptRender(script: script)
        XCTAssertEqual(render.pieces.map(\.gutter).joined(separator: "\n"), render.gutter)
        for piece in pieces.dropLast() {
            XCTAssertFalse(piece.code.hasSuffix("\n"), "the piece from line \(piece.first) ends in an empty line")
            XCTAssertLessThan(piece.count, 50)
        }
        XCTAssertEqual(SelfVerifyScriptCard.pieces(of: "").map { $0.code }, [""])
    }

    /// At the largest text size the card showed its line numbers and no code (2026-11-07, and again on 2026-12-26 once the
    /// script had grown to 1,025 lines of up to 139 characters): drawn at that length, the code's own columns have ink.
    func testTheWholeScriptIsDrawnAtTheLargestTextSize() throws {
        let script = [String](repeating: String(repeating: "x", count: 139), count: 1025).joined(separator: "\n")
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 361, height: 700)
            window.windowLevel = .alert + 1
            window.rootViewController = UIHostingController(rootView: SelfVerifyScriptCard(script: script)
                .frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea().dynamicTypeSize(size))
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            for _ in 0..<5 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
            // The card ends at the window's foot: its last 200 points are script, right of the numbers and left of the fade.
            let area = CGRect(x: 90, y: 480, width: 230, height: 200)
            let w = Int(area.width) * 2, h = Int(area.height) * 2
            var data = [UInt8](repeating: 0, count: w * h * 4)
            data.withUnsafeMutableBytes { buf in
                let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 2, y: -2)
                ctx.translateBy(x: -area.minX, y: -area.minY)
                UIGraphicsPushContext(ctx)
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                UIGraphicsPopContext()
            }
            // The panel is under 40 in every channel, the code's ink 217 and up.
            let ink = stride(from: 0, to: data.count, by: 4).filter { data[$0] > 120 && data[$0 + 1] > 120 }.count
            XCTAssertGreaterThan(ink, w * h / 50, "no code is drawn at \(size)")
        }
    }
}

#endif
