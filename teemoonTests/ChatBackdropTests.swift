//
//  ChatBackdropTests.swift
//  teemoonTests
//
//  a test phone (nap cat, dark, 2026-11-30): "shouldnt background extend under and bellw composer? Under and above
//  tktle?" The dots stopped short of the title and the composer: the transcript's edge fades dimmed to the plain ground,
//  over the pattern as well as the text. The fades draw the chat's own ground and pattern instead, cut from one
//  window-sized picture, so the theme runs edge to edge.
//

#if os(iOS)

import XCTest
import SwiftUI
@testable import teemoon

@MainActor
final class ChatBackdropTests: XCTestCase {
    /// The chat's theme, changed while the transcript is up, as the appearance page does.
    @Observable final class Pick { var theme: ThemeTokens; init(_ t: ThemeTokens) { theme = t } }
    struct Themed<Content: View>: View {
        let pick: Pick
        let content: Content
        var body: some View { content.environment(\.theme, pick.theme) }
    }

    private func host(theme: ThemeTokens, dark: Bool, decorHidden: Bool = false) -> (UIWindow, TranscriptViewController) {
        host(pick: Pick(theme), dark: dark, decorHidden: decorHidden)
    }

    private func host(pick: Pick, dark: Bool, decorHidden: Bool = false) -> (UIWindow, TranscriptViewController) {
        let rows = (0..<40).map { _ in TranscriptItem.message(UUID()) }
        let view = TranscriptView(
            transcript: rows, tail: [], threadID: UUID(), isGenerating: false, interrupted: false, volatileItems: [],
            chrome: ChatChrome(bottom: ChatFadeBand(chipTop: 16, chipBottom: 76, insetHeight: 84)),
            streamingContent: nil, scrollToEndToken: 0, onInterruptionChanged: { _ in },
            rowBuilder: { _ in AnyView(Color.clear.frame(height: 200)) })
        // Laid out as ConversationView lays it: under the bars (`.ignoresSafeArea(.container, edges: [.top, .bottom])`).
        let controller = UIHostingController(rootView: Themed(pick: pick, content: view
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .environment(\.chatDecorHidden, decorHidden)))
        controller.overrideUserInterfaceStyle = dark ? .dark : .light
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        var found: TranscriptViewController?
        for _ in 0..<10 where found == nil {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            found = Self.first(PinningCollectionView.self, in: window)?.delegate as? TranscriptViewController
        }
        guard let found else { XCTFail("no transcript"); fatalError() }
        for _ in 0..<6 { window.layoutIfNeeded(); RunLoop.main.run(until: Date()) }
        return (window, found)
    }

    private static func first<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let v = view as? T { return v }
        for sub in view.subviews { if let v = first(type, in: sub) { return v } }
        return nil
    }

    /// The top is the system's edge effect on iOS 26 (ScrollEdgeTopTests): the bottom fade alone draws the pattern.
    func testAPatternThemesBottomFadeDrawsItsGroundAndPatternToTheScreensEdges() throws {
        for dark in [false, true] {
            let (window, transcript) = host(theme: Themes.napCat, dark: dark)
            defer { window.isHidden = true }
            let crops = transcript.fadeBackdropCrops
            let bottom = try XCTUnwrap(crops[1], "the bottom fade draws the pattern (dark: \(dark))")
            XCTAssertEqual(bottom.maxY, 1, accuracy: 0.002, "it reaches the screen's bottom edge")
            XCTAssertEqual(bottom.minX, 0, accuracy: 0.002)
            XCTAssertEqual(bottom.width, 1, accuracy: 0.002)
        }
    }

    func testEveryPatternThemeDrawsItAndAPlainThemeDimsAsBefore() {
        for theme in Themes.all {
            let (window, transcript) = host(theme: theme, dark: true)
            defer { window.isHidden = true }
            XCTAssertEqual(transcript.fadeBackdropCrops[1] != nil, theme.background != nil, theme.id.label)
        }
    }

    /// protects: no strip of an old theme's colour under the composer (2026-12-25: a chat opened in mochi, then nap cat,
    /// then teemoon from settings, kept mochi's pink there until the next chat).
    func testAThemePickedWithTheChatOpenTakesTheFadesGroundWithIt() {
        for dark in [false, true] {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            let pick = Pick(Themes.mochi)
            let (window, transcript) = host(pick: pick, dark: dark)
            defer { window.isHidden = true }
            for theme in [Themes.napCat, Themes.teemoon] {
                pick.theme = theme
                for _ in 0..<6 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                XCTAssertEqual(transcript.ground.resolvedColor(with: traits), theme.uiGround.resolvedColor(with: traits),
                               "\(theme.id.label), dark: \(dark)")
            }
            XCTAssertNil(transcript.fadeBackdropCrops[1], "teemoon has no pattern: the ground is what shows")
        }
    }

    func testNoPatternWhileATrustScreenIsUp() {
        let (window, transcript) = host(theme: Themes.napCat, dark: true, decorHidden: true)
        defer { window.isHidden = true }
        XCTAssertEqual(transcript.fadeBackdropCrops.compactMap { $0 }.count, 0)
    }

    func testTheBackdropIsTheGroundAndPatternAtTheWindowsSize() throws {
        let source = try XCTUnwrap(ChatBackdrop.source(theme: Themes.napCat, dark: true, decorHidden: false))
        let image = try XCTUnwrap(ChatBackdrop.render(source, size: CGSize(width: 393, height: 852), scale: 2))
        XCTAssertEqual(image.size, CGSize(width: 393, height: 852))
        XCTAssertNil(ChatBackdrop.source(theme: Themes.teemoon, dark: true, decorHidden: false))
    }
}

#endif
