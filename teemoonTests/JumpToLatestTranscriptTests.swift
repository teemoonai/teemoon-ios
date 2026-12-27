//
//  JumpToLatestTranscriptTests.swift
//  teemoonTests
//
//  Jump to the latest message on the real collection view: the distance read from the scroll view, the button's
//  threshold, and the tap — one glide to where the follow holds the end, which resumes the follow. Android's
//  JumpToLatestScreenTest caught the trap these pin: aiming at the last row while the phase-A reserve stands left the
//  reserve below the fold and the reply grew out of sight.
//

#if os(iOS)

import XCTest
import SwiftUI
import Textual
@testable import teemoon

@MainActor
final class JumpToLatestTranscriptTests: XCTestCase {

    private let rowHeight: CGFloat = 200
    private static let thread = UUID()
    /// The composer inset: the panel 16pt below its top, 60pt tall, 8pt under it.
    private let band = ChatFadeBand(chipTop: 16, chipBottom: 76, insetHeight: 84)

    private func rows(_ count: Int) -> [TranscriptItem] {
        (0..<count).map { _ in TranscriptItem.message(UUID()) }
    }

    private func transcript(items: [TranscriptItem], generating: Bool, interrupted: Bool,
                            streamingHeight: CGFloat? = nil, anchor: TranscriptItem? = nil,
                            row: AnyView? = nil, tailCardHeight: CGFloat? = nil, tailCardKey: String = "card",
                            tailCardView: AnyView? = nil, scrollToEndToken: Int = 0, scrollToEndAnimated: Bool = false,
                            heights: [TranscriptItem: CGFloat]? = nil,
                            builder: ((TranscriptItem) -> AnyView)? = nil,
                            onInterruptionChanged: @escaping (Bool) -> Void = { _ in }) -> TranscriptView {
        TranscriptView(
            transcript: items,
            tail: [],
            threadID: Self.thread,
            isGenerating: generating,
            interrupted: interrupted,
            volatileItems: [],
            chrome: ChatChrome(bottom: band),
            streamingContent: streamingHeight.map { AnyView(Color.clear.frame(height: $0)) },
            tailCard: tailCardView ?? tailCardHeight.map { AnyView(Color.gray.frame(height: $0)) },
            tailCardKey: (tailCardHeight != nil || tailCardView != nil) ? tailCardKey : nil,
            anchorItem: anchor,
            scrollToEndToken: scrollToEndToken,
            scrollToEndAnimated: scrollToEndAnimated,
            onInterruptionChanged: onInterruptionChanged,
            rowBuilder: { [rowHeight] item in
                builder?(item) ?? row ?? AnyView(Color.clear.frame(height: heights?[item] ?? rowHeight))
            })
    }

    private struct Hosted {
        let window: UIWindow
        let controller: UIHostingController<TranscriptView>
        let collection: PinningCollectionView
        let transcript: TranscriptViewController
    }

    private func host(_ view: TranscriptView) -> Hosted {
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        settle(window)
        guard let collection = Self.first(PinningCollectionView.self, in: window),
              let transcript = collection.delegate as? TranscriptViewController else {
            XCTFail("no transcript in the hosted view")
            fatalError("unreachable — XCTFail above")
        }
        return Hosted(window: window, controller: controller, collection: collection, transcript: transcript)
    }

    private func settle(_ window: UIWindow, passes: Int = 6) {
        for _ in 0..<passes {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date())
        }
    }

    /// Outlives the open's 1.5 s settle (and any glide: the display link never fires in a test runloop).
    private func outliveTheLanding(_ h: Hosted) {
        Thread.sleep(forTimeInterval: 1.6)
        h.collection.abandonGlide()
        settle(h.window)
    }

    /// The display link never fires here, so play its last step: wait out each ride, write where it ends (what
    /// `stepGlide` writes on a finished glide), then a layout pass. Rows that realised on the way move the end, and
    /// the follow's next pin glides again; the loop rides those too.
    private func rideTheGlide(_ h: Hosted) {
        buildTheJump(h)
        for _ in 0..<8 {
            guard let glide = h.collection.glide else { return }
            Thread.sleep(forTimeInterval: max(0, glide.start + glide.duration - CACurrentMediaTime()) + 0.05)
            h.collection.abandonGlide()
            h.collection.contentOffset.y = glide.to
            settle(h.window)
        }
    }

    /// A far jump builds its rows a frame at a time before it shows them and rides (JumpBuildAhead): play those frames.
    private func buildTheJump(_ h: Hosted) {
        var frames = 0
        while h.collection.isBuildingAhead, frames < 60 {
            h.collection.stepGlide(at: CACurrentMediaTime())
            frames += 1
        }
        XCTAssertFalse(h.collection.isBuildingAhead, "the build did not land in \(frames) frames")
    }

    private static func first<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let found = first(type, in: sub) { return found } }
        return nil
    }

    /// Lands the viewport at `y` as a reader would leave it.
    private func scroll(_ h: Hosted, to y: CGFloat) {
        h.collection.contentOffset.y = y
        settle(h.window)
    }

    // MARK: - Show and hide

    func testHiddenAtTheEndShownPastOneScreenHiddenBackWithinTheThreshold() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false))
        outliveTheLanding(h)
        XCTAssertLessThan(h.collection.distanceFromEnd, 1, "the open lands at the end")
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "at the end")

        scroll(h, to: h.collection.maxContentOffsetY - 400)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "within one screen")

        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown, "past one screen")

        scroll(h, to: h.collection.maxContentOffsetY - 300)
        XCTAssertTrue(h.transcript.isJumpToLatestShown, "on the way down it stays")

        scroll(h, to: h.collection.maxContentOffsetY - 40)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "within 50 of the end it goes")
    }

    /// With a jump character (a mascot theme), the character is the jump (the maintainer 2026-12-01, android 2330ed2e): the
    /// transcript tells it when the jump is available, its tap takes the same glide, and the chevron never shows.
    func testWithACharacterTheJumpGoesToItAndNoChevronShows() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false))
        let character = JumpCharacterModel()
        h.transcript.jumpCharacter = character
        outliveTheLanding(h)
        XCTAssertFalse(character.jumpAvailable, "at the end: not available, the character is still")

        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)
        XCTAssertTrue(character.jumpAvailable, "scrolled up: the character beckons")
        XCTAssertFalse(h.transcript.isJumpChevronShown, "no chevron beside the character")

        character.tap(reduceMotion: false)
        XCTAssertFalse(character.jumpAvailable, "the tap takes the jump")
        rideTheGlide(h)
        XCTAssertLessThan(h.collection.distanceFromEnd, 1, "the tap lands the end")
        XCTAssertFalse(h.transcript.isJumpChevronShown)

        // the theme changes to one without a character: the chevron is back while scrolled up (after the tap's landing,
        // which may only hide the jump)
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)
        h.transcript.jumpCharacter = nil
        XCTAssertTrue(h.transcript.isJumpChevronShown)
    }

    /// The maintainer's pick (2026-11-28, "Right-aligned (Recommended)"; android 2832817a): past one screen the disc floats at
    /// the right over the text, 8pt above the panel, its right edge on the send disc's (the panel's 16 + the send
    /// target's 4 + half the 10pt between the 44 target and the 34 disc); no band fades the text under it.
    func testShownPastOneScreenFloatingAtTheRightWithNoBand() throws {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        settle(h.window)
        let button = try XCTUnwrap(Self.first(identifier: "chat.jumpToLatest.host", in: h.window))
        let frame = button.convert(button.bounds, to: h.window)
        let disc = JumpToLatestGeometry.disc(fontScale: 1)
        let panelTop = h.window.bounds.height - h.window.safeAreaInsets.bottom - band.insetHeight + band.chipTop
        XCTAssertEqual(frame.midX + disc / 2, h.window.bounds.width - 25, accuracy: 0.5, "the disc's right edge is the send's")
        XCTAssertEqual(frame.midY + disc / 2, panelTop - 8, accuracy: 0.5, "the disc sits 8 above the panel")
        let bands = Self.all(GlassEdgeFadeView.self, in: h.window).filter {
            $0.alpha > 0.01 && abs($0.convert($0.bounds, to: h.window).maxY - panelTop) < 1
        }
        XCTAssertTrue(bands.isEmpty, "a band fades the text under the button")
    }

    private static func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// a test phone (2026-11-29): the button sometimes went while he was not at the end. With developer mode on, the
    /// request card hosts after the last cell, and the distance read only the last cell: the button went once the last
    /// message's bottom came within 50 of the visible end, the card and the true end still below. The end is the card's.
    // MARK: - The card's late growth (the maintainer 2026-12-06 on near.ai: the title request's row joins the card seconds after
    // the turn, under a new key, and the card's foot sat under the composer; android fix/120-follow-debug-card 02b5d4e2)

    func testACardRemountedTallerAtTheEndIsFollowedToItsFoot() {
        let items = rows(40)
        let h = host(transcript(items: items, generating: false, interrupted: false, tailCardHeight: 200, tailCardKey: "turn"))
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "the turn lands on the card's foot")
        h.controller.rootView = transcript(items: items, generating: false, interrupted: false,
                                           tailCardHeight: 260, tailCardKey: "turn-titled")
        settle(h.window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        settle(h.window)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                          "the titled card is \(h.collection.distanceFromEnd) pt past the reader: its foot is under the composer")
    }

    func testACardGrowingInPlaceAtTheEndIsFollowedToItsFoot() {
        let box = CardHeight(200)
        let h = host(transcript(items: rows(40), generating: false, interrupted: false, tailCardHeight: 200,
                                tailCardView: AnyView(GrowingCard(box: box))))
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "the turn lands on the card's foot")
        box.height = 260
        settle(h.window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        settle(h.window)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                          "the grown card is \(h.collection.distanceFromEnd) pt past the reader: its foot is under the composer")
    }

    /// The turn's end as the app does it (trace 2026-12-08, the late-card clip): the host bumps scrollToEndToken with
    /// scrollToEndAnimated in the same update that mounts the new card, and the real card measures a moment after it
    /// mounts. The reveal aimed at the end without the card and cleared the settle, so the reader stopped short of the
    /// card's foot (the clip: its top three lines above the composer).
    func testTheAnimatedRevealOfACardThatMeasuresLateLandsOnItsFoot() {
        let items = rows(40)
        let h = host(transcript(items: items, generating: false, interrupted: false))
        outliveTheLanding(h)
        h.controller.rootView = transcript(items: items, generating: false, interrupted: false, tailCardKey: "turn",
                                           tailCardView: AnyView(LateCard(height: 245)),
                                           scrollToEndToken: 1, scrollToEndAnimated: true)
        settle(h.window)
        for _ in 0..<12 {   // the reveal's 0.4 s animation and the passes after it
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            settle(h.window, passes: 2)
        }
        rideTheGlide(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                          "the revealed card is \(h.collection.distanceFromEnd) pt past the reader: its foot is under the composer")
    }

    /// The clip's shape: one short turn (an 80 pt prompt, a 544 pt reply), so prompt + reply + card (870 pt) is about
    /// the viewport's height and the end is only the insets past the top.
    func testTheAnimatedRevealOnAShortChatLandsOnTheCardsFoot() {
        let items = rows(2)
        let heights = [items[0]: CGFloat(80), items[1]: CGFloat(544)]
        let h = host(transcript(items: items, generating: false, interrupted: false, anchor: items[0], heights: heights))
        outliveTheLanding(h)
        h.controller.rootView = transcript(items: items, generating: false, interrupted: false, anchor: items[0],
                                           tailCardKey: "turn", tailCardView: AnyView(LateCard(height: 245)),
                                           scrollToEndToken: 1, scrollToEndAnimated: true, heights: heights)
        settle(h.window)
        for _ in 0..<12 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            settle(h.window, passes: 2)
        }
        rideTheGlide(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                          "on a short chat the revealed card is \(h.collection.distanceFromEnd) pt past the reader "
                          + "(offset \(h.collection.contentOffset.y), end \(h.collection.maxContentOffsetY))")
    }

    /// The late-card trace (2026-12-08): the card's height is added to contentSize with no layout invalidation, so the
    /// next layout pass's offset check used the cells-only size and UIKit animated the reader back to the end without the
    /// card (setContentOffset(animated:) from inside UICollectionView's layout), on both short and long chats.
    func testALayoutPassAfterTheCardLandsKeepsTheReaderOnItsFoot() {
        for (name, items, heights) in [("short", rows(2), nil as [TranscriptItem: CGFloat]?), ("long", rows(40), nil)] {
            let anchor = items.first
            let shortHeights = name == "short" ? [items[0]: CGFloat(80), items[1]: CGFloat(544)] : heights
            let h = host(transcript(items: items, generating: false, interrupted: false, anchor: anchor,
                                    tailCardHeight: 245, heights: shortHeights))
            outliveTheLanding(h)
            XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "\(name): lands on the card's foot")
            h.collection.collectionViewLayout.invalidateLayout()
            settle(h.window)
            for _ in 0..<6 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                settle(h.window, passes: 2)
            }
            XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                              "\(name): a layout pass moved the reader \(h.collection.distanceFromEnd) pt off the card's foot "
                              + "(offset \(h.collection.contentOffset.y), end \(h.collection.maxContentOffsetY))")
        }
    }

    /// docs/LATE_CARD_FOLLOW.md: the guard refuses only UIKit's animated clamp to the cells-only end from inside the
    /// card's range; the same animated target from above (a jump, a fling's end) passes through.
    func testTheClampGuardRefusesOnlyTheCellsOnlyEndFromTheCard() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false, tailCardHeight: 245))
        outliveTheLanding(h)
        let cv = h.collection
        let cellsEnd = cv.maxContentOffsetY - 245
        XCTAssertLessThan(abs(cv.distanceFromEnd), 1, "lands on the card's foot")
        cv.setContentOffset(CGPoint(x: 0, y: cellsEnd), animated: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertLessThan(abs(cv.distanceFromEnd), 1, "from the card's foot the clamp to the cells-only end is refused")

        cv.setContentOffset(CGPoint(x: 0, y: cellsEnd - 600), animated: false)
        settle(h.window)
        cv.setContentOffset(CGPoint(x: 0, y: cellsEnd), animated: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(cv.contentOffset.y, cellsEnd, accuracy: 1, "from above, the same animated target passes through")
    }

    /// A failed turn's card: it mounts at 0 pt with no reveal scroll and measures a moment later; a reader who was at
    /// the end lands on its foot (LateCardFollowUITests.testAFailedTurnsCardIsShownToItsFoot).
    func testACardThatMountsWithNoRevealIsFollowedOnItsFirstMeasure() {
        let items = rows(40)
        let h = host(transcript(items: items, generating: false, interrupted: false))
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "precondition: at the end")
        h.controller.rootView = transcript(items: items, generating: false, interrupted: false, tailCardKey: "error",
                                           tailCardView: AnyView(LateCard(height: 244)))
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            settle(h.window, passes: 2)
        }
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                          "the card that arrived is \(h.collection.distanceFromEnd) pt past the reader")
    }

    func testAReaderAboveTheEndKeepsTheirPlaceWhenTheCardGrows() {
        let items = rows(40)
        let h = host(transcript(items: items, generating: false, interrupted: false, tailCardHeight: 200, tailCardKey: "turn"))
        outliveTheLanding(h)
        scroll(h, to: h.collection.maxContentOffsetY - 400)
        let before = h.collection.contentOffset.y
        h.controller.rootView = transcript(items: items, generating: false, interrupted: false,
                                           tailCardHeight: 260, tailCardKey: "turn-titled")
        settle(h.window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        settle(h.window)
        XCTAssertEqual(h.collection.contentOffset.y, before, accuracy: 0.5, "a reader above the end was moved")
    }

    func testTheTailCardCountsAsTheEnd() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false, tailCardHeight: 600))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown, "past one screen")
        scroll(h, to: h.collection.maxContentOffsetY - 450)
        XCTAssertTrue(h.transcript.isJumpToLatestShown, "450 above the end, the card still below: the button stays")
        scroll(h, to: h.collection.maxContentOffsetY - 20)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "at the card's end it goes")
    }

    /// The smoke tour at a dev commit (2026-12-05) failed 252.9 pt short of the end with the card on screen: a finished
    /// turn's end must still be the card's bottom on the panel, the last line one card above it, as before the card
    /// counted in `contentSize`. Measured, not derived from the size.
    func testAfterTheTapAFinishedTurnsLastLineSitsOneCardAboveThePanel() {
        let card: CGFloat = 230
        let h = host(transcript(items: rows(40), generating: false, interrupted: false, tailCardHeight: card))
        outliveTheLanding(h)
        scroll(h, to: 0)
        h.transcript.jumpToLatest()
        rideTheGlide(h)
        outliveTheLanding(h)
        let cv = h.collection
        guard let last = transcriptLastMessageIndexPath(in: cv), let row = cv.cellForItem(at: last)?.frame else { return XCTFail("the last row is not on screen") }
        let rest = cv.adjustedContentInset.bottom - cv.contentInset.bottom + band.insetHeight
        let panelTop = cv.contentOffset.y + cv.bounds.height - rest
        XCTAssertEqual(panelTop - row.maxY, card, accuracy: 1, "the last line to the panel: one card, nothing more")
        XCTAssertLessThan(abs(cv.distanceFromEnd), 1, "landed on the end")
    }

    /// A new chat's first open has no message row: nothing to jump to, wherever the offset sits (Android 8a9a3c9f).
    func testNeverShownOnAnEmptyChat() {
        let h = host(transcript(items: [], generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "no rows, no button")
        scroll(h, to: -400)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "pulled down, still no button")
    }

    /// A chat that empties while the button shows (the thread cleared under it) hides it.
    func testAChatEmptiedWhileItShowsHidesIt() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)
        h.controller.rootView = transcript(items: [], generating: false, interrupted: false)
        settle(h.window)
        outliveTheLanding(h)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "emptied, the button goes")
    }

    // MARK: - Renders (a tool, not a gate)

    /// Shown, dark and light, at the default size and AX5, over text rows. Skips unless
    /// TEEMOON_RENDER_JUMP=1 (xcodebuild: TEST_RUNNER_TEEMOON_RENDER_JUMP=1, TEST_RUNNER_TEEMOON_RENDER_OUT=<dir>).
    /// Asserts only the one thing a picture can't: the disc wholly above the panel's top at every size.
    func testRenderShown() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["TEEMOON_RENDER_JUMP"] == "1", "a render tool, not a test")
        let out = URL(fileURLWithPath: env["TEEMOON_RENDER_OUT"] ?? NSTemporaryDirectory() + "jump-ios")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let text = AnyView(Text(String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 4))
            .font(.body).foregroundStyle(.primary).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: rowHeight, alignment: .top))
        for (name, category) in [("default", UIContentSizeCategory.large), ("ax5", .accessibilityExtraExtraExtraLarge)] {
            for dark in [true, false] {
                let h = host(transcript(items: rows(40), generating: false, interrupted: false, row: text))
                h.window.overrideUserInterfaceStyle = dark ? .dark : .light
                h.window.traitOverrides.preferredContentSizeCategory = category
                h.window.backgroundColor = .systemBackground
                outliveTheLanding(h)
                scroll(h, to: h.collection.maxContentOffsetY - 3_000)
                XCTAssertTrue(h.transcript.isJumpToLatestShown)
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))   // the fade-in
                settle(h.window)
                let button = try XCTUnwrap(Self.first(identifier: "chat.jumpToLatest.host", in: h.window))
                let frame = button.convert(button.bounds, to: h.window)
                let panelTop = h.window.bounds.height - h.window.safeAreaInsets.bottom - band.insetHeight + band.chipTop
                let disc = JumpToLatestGeometry.disc(fontScale: name == "ax5" ? 53.0 / 17 : 1)
                XCTAssertLessThanOrEqual(frame.midY + disc / 2, panelTop - 7.5, "\(name): the disc sits on the panel")
                // layer.render, as TrustUi112RenderTests: drawHierarchy draws an off-screen test window blank. It
                // skips the glass and the blur; the fills and the edge draw.
                let img = UIGraphicsImageRenderer(bounds: h.window.bounds).image { ctx in
                    h.window.layer.render(in: ctx.cgContext)
                }
                let url = out.appendingPathComponent("jump_shown_\(dark ? "dark" : "light")_\(name).png")
                try img.pngData()?.write(to: url)
                print("[render] \(url.path) button=\(frame)")
                h.window.isHidden = true
            }
        }
    }

    private static func first(identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for sub in view.subviews { if let found = first(identifier: identifier, in: sub) { return found } }
        return nil
    }

    // MARK: - The tap

    /// At rest: one glide lands the last row on the panel's edge (the end of the range) and the button goes at once.
    func testTheTapLandsTheEnd() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)

        h.transcript.jumpToLatest()
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "the tap hides it at once")
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "landed on the end")
        XCTAssertFalse(h.transcript.isJumpToLatestShown)
    }

    /// Mid-reply, the reader scrolled away (the follow stopped). The tap lands where the follow holds the end — the
    /// end of the range, reserve included — and resumes the follow, so the reply keeps arriving on screen.
    func testTheTapDuringTheReserveLandsOnTheFollowsEndAndResumesTheFollow() {
        let items = rows(30)
        var reported: [Bool] = []
        // The host is authoritative for the flag: like ConversationView (llm.scrollInterrupted), feed it back.
        weak var hosting: UIHostingController<TranscriptView>?
        func view(interrupted: Bool) -> TranscriptView {
            transcript(items: items, generating: true, interrupted: interrupted, streamingHeight: 120,
                       anchor: items.last, onInterruptionChanged: { value in
                           reported.append(value)
                           hosting?.rootView = view(interrupted: value)
                       })
        }
        let h = host(view(interrupted: true))
        hosting = h.controller
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)

        // The reserve stands: the end of the range sits well below the reply's bottom on the panel.
        let rest = h.collection.adjustedContentInset.bottom - h.collection.contentInset.bottom + band.insetHeight
        let replyBottom = h.collection.cellsEnd + 120
        let lastRowOnThePanel = replyBottom - (h.collection.bounds.height - rest)
        XCTAssertGreaterThan(h.collection.maxContentOffsetY - lastRowOnThePanel, 100,
                             "no reserve: this test cannot tell the two aims apart")

        h.transcript.jumpToLatest()
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1,
                          "aimed at \(h.collection.contentOffset.y), the follow's end is \(h.collection.maxContentOffsetY)")
        XCTAssertEqual(reported.last, false, "the tap resumes the follow")

        // The reply's bottom is on screen above the panel, with the reserve below it to grow into. Read it again: the
        // rows the ride realised moved it.
        let landedReplyBottom = h.collection.cellsEnd + 120
        let visibleEnd = h.collection.contentOffset.y + h.collection.bounds.height - rest
        XCTAssertLessThanOrEqual(landedReplyBottom, visibleEnd)
        XCTAssertGreaterThan(landedReplyBottom, h.collection.contentOffset.y)
        XCTAssertFalse(h.transcript.isJumpToLatestShown)
    }

    /// A long way up, the tap does not walk the whole thread: the glide starts one screen above the end.
    func testAFarTapStartsItsGlideOneScreenFromTheEnd() {
        let h = host(transcript(items: rows(120), generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        h.transcript.jumpToLatest()
        buildTheJump(h)
        guard let glide = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        XCTAssertLessThanOrEqual(glide.to - glide.from, h.collection.bounds.height + 1)
        // The plan's glide (JumpPlan): from rest, within the maintainer's 300 ms.
        XCTAssertEqual(glide, JumpPlan.ride(from: glide.from, to: glide.to, start: glide.start))
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1)
    }

    /// a test phone (2026-11-29): "tap top … then tap chevron, the screen stutters as its scrolling". Rows far
    /// taller than the layout's 120pt estimate, with the middle of the chat never laid out (the status bar's scroll to
    /// the top passes over it). Once the snap's own rows have measured, what is left of the ride is at most one screen,
    /// and the end does not move again while it flies.
    func testAFarTapOverUnmeasuredRowsGlidesOnlyTheLastScreen() {
        let items = rows(80)
        let heights = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1, CGFloat(500 + ($0 % 5) * 150)) })
        let h = host(transcript(items: items, generating: false, interrupted: false, heights: heights))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)

        h.transcript.jumpToLatest()
        buildTheJump(h)
        settle(h.window)
        guard let glide = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        let end = h.collection.maxContentOffsetY
        let left = glide.to - h.collection.contentOffset.y
        XCTAssertLessThanOrEqual(left, h.collection.bounds.height + 1,
                                 "after the snap's rows measured, the glide still has \(Int(left))pt to go")
        XCTAssertEqual(glide.to, end, accuracy: 1, "the glide is not aimed at the end")
        // Step the ride as the display link would, a frame at a time: the end must hold still under it.
        let step: CFTimeInterval = 1.0 / 120
        var t = glide.start
        var moves: [Int] = []
        var frames = 0
        while let g = h.collection.glide, t < g.start + g.duration, frames < 600 {
            t += step; frames += 1
            h.collection.contentOffset.y = g.offset(at: t)
            h.window.layoutIfNeeded()
            if abs(h.collection.maxContentOffsetY - end) > 1 { moves.append(Int(h.collection.maxContentOffsetY - end)) }
        }
        XCTAssertTrue(moves.isEmpty, "the end moved under the glide: \(moves.prefix(10))")
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1)
    }
    /// 2026-12-20 (matching Android): the character's tap always jumps. A little way up, short of the jump's
    /// threshold (the character not beckoning), the tap glides back to the end; at the end it lands where it is.
    func testATapALittleWayUpBelowTheThresholdLandsTheEnd() {
        let h = host(transcript(items: rows(40), generating: false, interrupted: false))
        let character = JumpCharacterModel()
        h.transcript.jumpCharacter = character
        outliveTheLanding(h)

        character.tap(reduceMotion: false)
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "a tap at the end moved the transcript")

        scroll(h, to: h.collection.maxContentOffsetY - 200)
        XCTAssertFalse(character.jumpAvailable, "200 pt up is past the threshold here; the test needs a shorter scroll")
        XCTAssertGreaterThan(h.collection.distanceFromEnd, 150)
        character.tap(reduceMotion: false)
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "the tap below the threshold did not jump back to the end")
        XCTAssertFalse(character.jumpAvailable)
    }

    /// The 463-row chat (2026-12-03, the maintainer: "Tapping character when chat is at top shows rough scrolling"): rows of
    /// 500-1100 pt against the layout's 120 pt estimate, the middle never laid out. From the top, the character's tap
    /// snaps a screen above the end, glides the last screen from rest, and lands exactly on the end with the last
    /// message above the composer.
    private func longChat(_ count: Int = 463) -> (items: [TranscriptItem], heights: [TranscriptItem: CGFloat]) {
        let items = rows(count)
        return (items, Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1, CGFloat(500 + ($0 % 5) * 150)) }))
    }

    func testFromTheTopOfA463RowChatTheCharactersTapLandsExactlyOnTheEnd() {
        let chat = longChat()
        let h = host(transcript(items: chat.items, generating: false, interrupted: false, heights: chat.heights))
        let character = JumpCharacterModel()
        h.transcript.jumpCharacter = character
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(character.jumpAvailable)

        character.tap(reduceMotion: false)
        buildTheJump(h)
        guard let glide = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        XCTAssertEqual(glide.velocity(at: glide.start), 0, "the glide does not start from rest")
        XCTAssertLessThanOrEqual(glide.duration, 0.3, "the glide is longer than the review's 300 ms")
        XCTAssertEqual(h.collection.contentOffset.y, glide.from, accuracy: 0.5, "the build's last frame is not the snap")
        XCTAssertEqual(glide.to - glide.from, h.collection.bounds.height, accuracy: 1, "the glide is not the last screen")
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 0.5, "landed \(h.collection.distanceFromEnd)pt off the end")
        guard let last = transcriptLastMessageIndexPath(in: h.collection),
              let cell = h.collection.cellForItem(at: last) else { return XCTFail("the last message is not on screen") }
        let rest = h.collection.adjustedContentInset.bottom - h.collection.contentInset.bottom + band.insetHeight
        let visibleEnd = h.collection.contentOffset.y + h.collection.bounds.height - rest
        XCTAssertLessThanOrEqual(cell.frame.maxY, visibleEnd + 0.5, "the last message's bottom is under the composer")
        XCTAssertGreaterThan(cell.frame.maxY, h.collection.contentOffset.y)
    }

    /// The snap frame (Release simulator, 463-message chat, 2026-12-04: 66-99 ms against 17 ms ride frames): the tap
    /// configured the last screen's cells and the landing screen's in one frame. Android 4b75502b (JumpSnapFrameTest)
    /// builds the rows from the end up, a row or so per frame, before the snap. Here: the tap, every frame until the
    /// ride starts, and every frame of the ride configure at most two cells, and the ride lands on the end.
    func testAFarJumpConfiguresAtMostTwoCellsInAnyFrame() {
        // The seeded chat's mix: a short question, then a reply of 300-660 pt.
        let items = rows(463)
        let heights = Dictionary(uniqueKeysWithValues: items.enumerated().map {
            ($1, $0.isMultiple(of: 2) ? CGFloat(100) : CGFloat(300 + ($0 % 7) * 60))
        })
        let h = host(transcript(items: items, generating: false, interrupted: false, heights: heights))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)

        var perFrame: [Int] = []
        var before = TranscriptCellBuilds.count
        h.transcript.jumpToLatest()
        h.window.layoutIfNeeded()
        perFrame.append(TranscriptCellBuilds.count - before)
        // The display link never fires here: play its frames at 60 Hz, each with the layout pass that frame commits.
        var t = CACurrentMediaTime()
        var frames = 0
        while h.collection.glide != nil, frames < 120 {
            t += 1.0 / 60; frames += 1
            before = TranscriptCellBuilds.count
            h.collection.stepGlide(at: t)
            h.window.layoutIfNeeded()
            perFrame.append(TranscriptCellBuilds.count - before)
        }
        print("[jump-cells] per frame from the tap: \(perFrame)")
        XCTAssertNil(h.collection.glide, "the jump did not finish in \(frames) frames")
        XCTAssertGreaterThan(perFrame.reduce(0, +), 0, "no cell was configured: the counter is not wired")
        XCTAssertLessThanOrEqual(perFrame.max() ?? 0, 2, "cells configured per frame, from the tap: \(perFrame)")
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 0.5, "landed \(h.collection.distanceFromEnd)pt off the end")
    }

    /// Two screens or nearer, the glide alone: no snap over text the reader can see coming.
    func testANearTapGlidesFromWhereTheReaderIs() {
        let chat = longChat(60)
        let h = host(transcript(items: chat.items, generating: false, interrupted: false, heights: chat.heights))
        outliveTheLanding(h)
        let from = h.collection.maxContentOffsetY - h.collection.bounds.height * 1.5
        scroll(h, to: from)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)
        h.transcript.jumpToLatest()
        guard let glide = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        XCTAssertEqual(h.collection.contentOffset.y, from, accuracy: 0.5, "a jump 1.5 screens from the end snapped")
        XCTAssertEqual(glide.from, from, accuracy: 0.5)
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 0.5)
    }

    /// A reply the way the chat draws one: Textual over markdown with a heading, a list, code and a table.
    private static func markdownRow(_ k: Int) -> AnyView {
        let words = ["attestation", "marinade", "quantisation", "simmer", "provenance", "cardamom", "verifier", "enclave"]
        func sentence(_ n: Int, _ seed: Int) -> String {
            (0..<n).map { words[($0 * 7 + seed) % words.count] }.joined(separator: " ") + "."
        }
        var blocks = ["## \(sentence(4, k))", sentence(30, k) + " " + sentence(22, k + 1)]
        blocks.append((0..<(3 + k % 4)).map { "- **\(words[($0 + k) % words.count])** \(sentence(7, $0))" }.joined(separator: "\n"))
        if k % 2 == 0 {
            blocks.append("```swift\n" + (0..<(6 + k % 8)).map { "let v\($0) = \(words[$0 % 8]).map { $0.next(\($0)) }" }
                .joined(separator: "\n") + "\n```")
        } else {
            blocks.append("| a | b | c |\n|---|---|---|\n" + (0..<(3 + k % 5)).map { "| \(words[$0 % 8]) | \($0) | \(k) |" }
                .joined(separator: "\n"))
        }
        blocks.append(sentence(40, k + 2))
        return AnyView(StructuredText.cached(blocks.joined(separator: "\n\n")).chatTextualStyles()
            .padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading))
    }

    /// Simulator trace (trace/jump-stutter 018a295b, Release, teemoon-ci27, 60-message markdown chat, n=6): the snap's
    /// frame took 50-107 ms (median 84) building and drawing the rows it lands on, and the spring's clock ran from the
    /// tap through it, so the next frame leapt ~280 of the ride's 546 pt: a freeze, then half the ride in one frame. The
    /// tap lays out the snap's rows itself, and the ride's clock starts on its first frame.
    func testAFarTapLaysOutTheSnapAndAStalledFirstFrameDoesNotLeap() {
        let items = rows(60)
        let index = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1, $0) })
        let h = host(transcript(items: items, generating: false, interrupted: false,
                                builder: { Self.markdownRow(index[$0] ?? 0) }))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)

        h.transcript.jumpToLatest()
        buildTheJump(h)
        guard let glide = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        let snap = CGRect(x: 0, y: h.collection.contentOffset.y, width: h.collection.bounds.width,
                          height: h.collection.bounds.height)
        XCTAssertTrue(h.collection.visibleCells.contains { $0.frame.intersects(snap) },
                      "the build left the snap's rows to the next frame: they build while the ride's clock runs")
        // After-trace f6cedcc2: the follow's pin ran in the tap's own layout and put the offset back on the end, so
        // the frame the tap commits would draw the end and the ride then starts a screen above it.
        XCTAssertEqual(h.collection.contentOffset.y, glide.from, accuracy: 0.5, "the build's last frame is not the snap")

        // The snap's frame, as long as the trace's median.
        Thread.sleep(forTimeInterval: 0.084)
        h.collection.stepGlide(at: CACurrentMediaTime())
        let oneFrame = (glide.to - glide.from) * FollowGlide.jumpLaunch / 60 + 2
        let leapt = h.collection.contentOffset.y - glide.from
        XCTAssertLessThanOrEqual(leapt, oneFrame, "the first frame after a stalled snap leapt \(Int(leapt))pt")
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1)
    }

    /// Review of an earlier commit: the ride held at its start on every late frame, so a link running at 30 Hz (33 ms frames, all
    /// "late") never moved it. The hold covers the snap's frame and one more, never the whole ride.
    func testARideOnASlowLinkStillMoves() {
        let items = rows(60)
        let h = host(transcript(items: items, generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        h.transcript.jumpToLatest()
        buildTheJump(h)
        guard let glide = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        let t0 = CACurrentMediaTime()
        for i in 0..<8 { h.collection.stepGlide(at: t0 + Double(i) / 30) }
        XCTAssertGreaterThan(h.collection.contentOffset.y - glide.from, (glide.to - glide.from) / 4,
                             "eight 30 Hz frames moved the ride \(Int(h.collection.contentOffset.y - glide.from))pt")
    }

    /// While a ride flies the button stays down, whatever the tap's deadline; a ride re-aimed on the way (the end moved:
    /// rows realising, a reply landing) lands the moved end without stepping.
    func testARideReAimedOnTheWayKeepsTheButtonDownAndLandsTheMovedEnd() {
        let items = rows(80)
        let h = host(transcript(items: items, generating: false, interrupted: false))
        outliveTheLanding(h)
        scroll(h, to: 0)
        XCTAssertTrue(h.transcript.isJumpToLatestShown)

        h.transcript.jumpToLatest()
        buildTheJump(h)
        guard let first = h.collection.glide else {
            return XCTFail("the tap did not glide (Reduce Motion on in this simulator?)")
        }
        // A frame of the ride, then the end moves under it.
        h.collection.stepGlide(at: first.start + 1.0 / 60)
        h.collection.stepGlide(at: first.start + 2.0 / 60)
        guard let flying = h.collection.glide else { return XCTFail("the ride ended after two frames") }
        Thread.sleep(forTimeInterval: max(0, flying.start + flying.duration / 2 - CACurrentMediaTime()))
        h.controller.rootView = transcript(items: items + rows(10), generating: false, interrupted: false)
        settle(h.window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        settle(h.window, passes: 1)
        guard let reAimed = h.collection.glide, reAimed.to > first.to + 100 else {
            return XCTFail("the moved end did not re-aim the ride (to \(h.collection.glide?.to ?? -1), first \(first.to))")
        }
        // Re-aimed in place on its own clock (FollowGlideTests.theJumpRideReAimsWhereItIs: no step).
        XCTAssertEqual(reAimed.curve, .jump)
        XCTAssertEqual(reAimed.start, flying.start, accuracy: 0.001)
        XCTAssertEqual(reAimed.duration, flying.duration, accuracy: 0.001)
        // The next geometry read, as a frame of the ride makes it (the link never fires here).
        h.collection.contentOffset.y += 1
        settle(h.window, passes: 1)
        XCTAssertFalse(h.transcript.isJumpToLatestShown, "the button came back mid-ride")
        rideTheGlide(h)
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1)
    }
}

/// A card whose height changes after it mounts, as the title request's row or a late verification makes it.
@Observable private final class CardHeight {
    var height: CGFloat
    init(_ height: CGFloat) { self.height = height }
}

private struct GrowingCard: View {
    let box: CardHeight
    var body: some View { Color.gray.frame(height: box.height) }
}

/// A card that is 0 pt on its first render and its real height a moment later, as RequestDebugView measures.
private struct LateCard: View {
    let height: CGFloat
    @State private var shown: CGFloat = 0
    var body: some View {
        Color.gray.frame(height: shown).onAppear { DispatchQueue.main.async { shown = height } }
    }
}

#endif
