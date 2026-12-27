//
//  DeveloperCardToggleTranscriptTests.swift
//  teemoonTests
//
//   (the maintainer, 2026-12-13, release/1.2.1 an earlier commit, grok 4.7 + web, one finished reply): developer mode on shows
//  the reply's card; turning it off in Settings and coming back left the card's space empty below "8 sources".
//  The card's height leaves `contentSize` in `setTrailing`, but once the open's settle has run out the viewport is
//  `.free` and nothing clamped `contentOffset`: the reader stayed parked past the new end, the gap was the card's old
//  band, and UIKit's own clamp landed it later — the jump when the next message arrives.
//
//  Pinned here: toggling the card off after a finished turn lays the transcript out exactly as a chat that never had
//  developer mode (offset, end, last line to the composer), and stays there through a later layout pass; toggling it on
//  shows the card under the reply, never over it, with the reader on its foot; a section the reader opens in it
//  moves the chat only to show it.
//

#if os(iOS)

import XCTest
import SwiftUI
@testable import teemoon

@MainActor
final class DeveloperCardToggleTranscriptTests: XCTestCase {

    private static let thread = UUID()
    private let band = ChatFadeBand(chipTop: 16, chipBottom: 76, insetHeight: 84)
    private let card: CGFloat = 245

    private struct Chat {
        let name: String
        let items: [TranscriptItem]
        let heights: [TranscriptItem: CGFloat]
        var anchor: TranscriptItem? { items.first }
    }

    /// One turn: a short reply that fits the viewport (the prompt's reserve is in play) and a long web-search reply
    /// that runs past it (the reported shape: sources under a long answer).
    private func chats() -> [Chat] {
        let short = [TranscriptItem.message(UUID()), .message(UUID())]
        let long = [TranscriptItem.message(UUID()), .message(UUID())]
        return [
            Chat(name: "short", items: short, heights: [short[0]: 80, short[1]: 420]),
            Chat(name: "long", items: long, heights: [long[0]: 80, long[1]: 2_400]),
        ]
    }

    private func transcript(_ chat: Chat, card: CGFloat?) -> TranscriptView {
        TranscriptView(
            transcript: chat.items,
            tail: [],
            threadID: Self.thread,
            isGenerating: false,
            interrupted: false,
            volatileItems: [],
            chrome: ChatChrome(bottom: band),
            streamingContent: nil,
            tailCard: card.map { AnyView(Color.gray.frame(height: $0)) },
            tailCardKey: card == nil ? nil : "debug-1-false",
            anchorItem: chat.anchor,
            scrollToEndToken: 0,
            scrollToEndAnimated: false,
            onInterruptionChanged: { _ in },
            rowBuilder: { item in AnyView(Color.clear.frame(height: chat.heights[item] ?? 200)) })
    }

    private struct Hosted {
        let window: UIWindow
        let controller: UIHostingController<TranscriptView>
        let collection: PinningCollectionView
    }

    private func host(_ view: TranscriptView) -> Hosted {
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        settle(window)
        guard let collection = Self.first(PinningCollectionView.self, in: window) else {
            XCTFail("no transcript in the hosted view")
            fatalError("unreachable — XCTFail above")
        }
        return Hosted(window: window, controller: controller, collection: collection)
    }

    private func settle(_ window: UIWindow, passes: Int = 6) {
        for _ in 0..<passes {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date())
        }
    }

    /// Outlives the open's 1.5 s settle, so the viewport is `.free` — a finished chat a reader is looking at.
    private func outliveTheLanding(_ h: Hosted) {
        Thread.sleep(forTimeInterval: 1.6)
        h.collection.abandonGlide()
        settle(h.window)
    }

    private func letItSettle(_ h: Hosted) {
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            settle(h.window, passes: 2)
        }
    }

    private static func first<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews { if let found = first(type, in: sub) { return found } }
        return nil
    }

    private struct Layout {
        let offset: CGFloat
        let end: CGFloat
        let scrollableHeight: CGFloat
        /// The reply's last line to the composer's top: the band a reader sees below "8 sources".
        let gapUnderReply: CGFloat
    }

    private func layout(_ h: Hosted) -> Layout {
        let cv = h.collection
        let replyMaxY = transcriptMessageFrames(in: cv).last?.maxY ?? 0
        let rest = cv.adjustedContentInset.bottom - cv.contentInset.bottom + band.insetHeight
        let composerTop = cv.contentOffset.y + cv.bounds.height - rest
        return Layout(offset: cv.contentOffset.y, end: cv.maxContentOffsetY,
                      scrollableHeight: cv.contentSize.height + cv.adjustedContentInset.bottom,
                      gapUnderReply: composerTop - replyMaxY)
    }

    private func baseline(_ chat: Chat) -> Layout {
        let h = host(transcript(chat, card: nil))
        outliveTheLanding(h)
        return layout(h)
    }

    // MARK: - A late change

    @MainActor @Observable final class CardHeight {
        var value: CGFloat = 242
    }

    private struct LateCard: View {
        let height: CardHeight
        var body: some View { Color.gray.frame(height: height.value) }
    }

    /// A 2026-12 LateCardFollow log: the settle landed on the card's foot (off 88 = end 88); 3.5 s later,
    /// settle and follow off, the card grew 242 -> 245 and nothing followed (off 88, end 91). The card's geometry
    /// callback follows only when its height differs from the last measure, and a layout pass that measured it first
    /// (the title row lays the transcript out) had already taken the new height. A reader on the foot stays on it.
    func testALateGrowthOfTheCardKeepsAReaderOnItsFoot() {
        let chat = chats()[1]
        let height = CardHeight()
        let view = TranscriptView(
            transcript: chat.items, tail: [], threadID: Self.thread, isGenerating: false, interrupted: false,
            volatileItems: [], chrome: ChatChrome(bottom: band), streamingContent: nil,
            tailCard: AnyView(LateCard(height: height)), tailCardKey: "debug-1-true", anchorItem: chat.anchor,
            scrollToEndToken: 0, scrollToEndAnimated: false, onInterruptionChanged: { _ in },
            rowBuilder: { item in AnyView(Color.clear.frame(height: chat.heights[item] ?? 200)) })
        let h = host(view)
        defer { h.window.isHidden = true }
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "precondition: on the card's foot")
        let endBefore = h.collection.maxContentOffsetY

        // THE ORDER, DRIVEN: the card's graph takes 245 (its `sizeThatFits` answers it without laying the host view
        // out, so its geometry callback has not run), then a pass measures it, then the callback runs. Round 8's
        // version forced the pass right after the change and passed on the old code: the card still answered 242.
        guard let transcript = h.collection.delegate as? TranscriptViewController,
              let cardHost = transcript.children.compactMap({ $0 as? UIHostingController<AnyView> }).first else {
            return XCTFail("fixture: no card host")
        }
        let width = h.collection.bounds.width
        func cardAnswers() -> CGFloat {
            cardHost.sizeThatFits(in: CGSize(width: width, height: CardAtTheTop.measuring)).height
        }
        height.value = 245
        var turns = 0
        while cardAnswers() < 244.5, turns < 200 {
            _ = CFRunLoopRunInMode(.defaultMode, 0, true)
            turns += 1
        }
        XCTAssertEqual(cardAnswers(), 245, accuracy: 0.5, "fixture: the card never answered 245 (\(turns) turns)")
        print("[late-card] the card answered 245 after \(turns) runloop turns")
        h.collection.setNeedsLayout()
        h.collection.layoutIfNeeded()
        letItSettle(h)

        XCTAssertEqual(h.collection.maxContentOffsetY - endBefore, 3, accuracy: 0.5, "fixture: the card did not grow")
        XCTAssertLessThanOrEqual(h.collection.distanceFromEnd, 0.5,
            "the reader stopped \(Int(h.collection.distanceFromEnd)) pt short of the card's foot")
    }

    // MARK: - A section the reader opens

    @MainActor private final class SectionTap {
        var toggle: (@MainActor () -> Void)?
        /// Where the card's first row was in the window, each time it moved.
        var tops: [CGFloat] = []
    }

    /// A card with one section under its last row, toggled the way the request and failure cards toggle theirs.
    private struct SectionCard: View {
        static let row = CGRect(x: 0, y: 201, width: 393, height: 44)
        let tap: SectionTap
        let section: CGFloat
        @State private var open = false
        @CardDisclosure private var disclose

        var body: some View {
            let disclose = self.disclose, binding = $open
            VStack(spacing: 0) {
                Color.gray.frame(height: Self.row.maxY)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { tap.tops.append($0) }
                if open { Color.gray.frame(height: section) }
            }
            .onAppear { tap.toggle = { disclose(binding, Self.row) } }
        }
    }

    private func hostSection(_ chat: Chat, _ section: CGFloat) throws -> (h: Hosted, tap: SectionTap, toggle: @MainActor () -> Void) {
        let tap = SectionTap()
        let h = host(TranscriptView(
            transcript: chat.items, tail: [], threadID: Self.thread, isGenerating: false, interrupted: false,
            volatileItems: [], chrome: ChatChrome(bottom: band), streamingContent: nil,
            tailCard: AnyView(SectionCard(tap: tap, section: section)), tailCardKey: "error-1", anchorItem: chat.anchor,
            scrollToEndToken: 0, scrollToEndAnimated: false, onInterruptionChanged: { _ in },
            rowBuilder: { item in AnyView(Color.clear.frame(height: chat.heights[item] ?? 200)) }))
        outliveTheLanding(h)
        XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "\(chat.name): precondition, on the card's foot")
        return (h, tap, try XCTUnwrap(tap.toggle, "fixture: the card never appeared"))
    }

    /// Runs to the pass that takes the closed section off the content, no further.
    private func closeToItsPass(_ h: Hosted, _ toggle: @MainActor () -> Void) {
        let opened = h.collection.contentSize.height
        toggle()
        for _ in 0..<200 where h.collection.contentSize.height > opened - 0.5 {
            RunLoop.main.run(until: Date())
            h.window.layoutIfNeeded()
        }
    }

    private func cardView(_ h: Hosted) throws -> UIView {
        let transcript = try XCTUnwrap(h.collection.delegate as? TranscriptViewController)
        return try XCTUnwrap(transcript.children.compactMap { $0 as? UIHostingController<AnyView> }.first?.view, "fixture: no card")
    }

    /// The toggle and what follows it. The display link may not fire here: the ride's last frame is played by hand.
    private func play(_ h: Hosted, _ toggle: @MainActor () -> Void) {
        toggle()
        letItSettle(h)
        if let glide = h.collection.glide { h.collection.stepGlide(at: glide.start + glide.duration) }
        settle(h.window)
    }

    /// protects: opening "details" on a failed turn's card moves nothing when they fit (2026-12-26, near.ai busy): the transcript
    /// took the card's growth for a late row and glided to its new foot. Closing neither: the card's view was cut to its new
    /// height at once, and its root, still taller, was centred in it, half the loss up (filmed the same day).
    func testASectionThatFitsMovesNothing() throws {
        let items = [TranscriptItem.message(UUID()), .message(UUID())]
        // A short turn: the prompt's reserve under the card has the section's room.
        let chat = Chat(name: "reserve", items: items, heights: [items[0]: 80, items[1]: 60])
        let (h, tap, toggle) = try hostSection(chat, 120)
        defer { h.window.isHidden = true }
        let cv = h.collection, offset = cv.contentOffset.y, content = cv.contentSize.height
        play(h, toggle)
        XCTAssertEqual(cv.contentSize.height - content, 120, accuracy: 0.5, "fixture: the section did not open")
        XCTAssertEqual(cv.contentOffset.y, offset, accuracy: 0.5, "opening a section that fits moved the chat")
        let view = try cardView(h), open = view.frame.height, top = view.convert(CGPoint.zero, to: nil).y
        tap.tops = []
        closeToItsPass(h, toggle)
        XCTAssertEqual(view.frame.height, open, accuracy: 0.5, "the card's view was cut while its section folds")
        letItSettle(h)
        XCTAssertEqual(view.frame.height, open - 120, accuracy: 0.5, "the card's view kept the closed section's room")
        XCTAssertTrue(tap.tops.allSatisfy { abs($0 - top) < 0.5 }, "the card's first row left the card's top (\(top)): \(tap.tops)")
        XCTAssertEqual(cv.contentSize.height, content, accuracy: 0.5, "fixture: the section did not close")
        XCTAssertEqual(cv.contentOffset.y, offset, accuracy: 0.5, "closing it moved the chat")
    }

    /// protects: a section opened at the composer's edge is shown (2026-12-26): the chat rides up to its foot, or until the tapped
    /// row is at the band under the title, never past either. Closed, it comes back to the end in the same one ride, not in one
    /// frame (filmed the same day: about 190 pt).
    func testASectionOpenedAtTheFootIsShownAndTheTappedRowStays() throws {
        for (section, fits) in [(CGFloat(200), true), (900, false)] {
            let (h, _, toggle) = try hostSection(chats()[1], section)
            defer { h.window.isHidden = true }
            let cv = h.collection, end = cv.maxContentOffsetY
            let transcript = try XCTUnwrap(cv.delegate as? TranscriptViewController)
            let cardTop = transcriptMessageFrames(in: cv).last?.maxY ?? 0
            play(h, toggle)
            XCTAssertEqual(cv.maxContentOffsetY - end, section, accuracy: 0.5, "fixture: the section did not open")
            let rowOnScreen = cardTop + SectionCard.row.minY - cv.contentOffset.y
            let bandTop = transcript.chrome.topOverlayHeight(titleMaxYInCanvas: 0)
            if fits {
                XCTAssertEqual(cv.distanceFromEnd, 0, accuracy: 0.5, "the section's foot is behind the composer")
                XCTAssertGreaterThanOrEqual(rowOnScreen, bandTop - 0.5, "the tapped row left the screen")
            } else {
                XCTAssertEqual(rowOnScreen, bandTop, accuracy: 0.5, "the tapped row is not at the band's top")
            }
            let from = cv.contentOffset.y
            closeToItsPass(h, toggle)
            let ride = try XCTUnwrap(cv.glide, "closed: the chat came back with no ride, to \(cv.contentOffset.y) of \(from)")
            XCTAssertEqual(ride.curve, .disclosure)
            XCTAssertEqual(ride.from, from, accuracy: 0.5, "the ride does not start where the reader was")
            XCTAssertEqual(ride.to, end, accuracy: 0.5, "the ride is not to the new end")
            cv.stepGlide(at: ride.start + ride.duration / 2)
            XCTAssertEqual(cv.contentOffset.y, (from + end) / 2, accuracy: 1, "halfway through, the reader is not halfway")
            cv.stepGlide(at: ride.start + ride.duration)
            letItSettle(h)
            XCTAssertEqual(cv.contentOffset.y, end, accuracy: 0.5, "closed: the reader is not at the end")
        }
    }

    // MARK: - A retry on the failure card

    /// A question longer than the screen, its failure card and what comes after a tap on "retry".
    private func retryView(_ items: [TranscriptItem], card: Bool, pending: Bool = false, stream: CardHeight? = nil,
                           generating: Bool = false, interrupted: Bool = false, reply: CGFloat = 90, key: String = "error-1") -> TranscriptView {
        TranscriptView(
            transcript: items, tail: pending ? [.pending] : [], threadID: Self.thread, isGenerating: generating, interrupted: interrupted,
            volatileItems: [], chrome: ChatChrome(bottom: band),
            streamingContent: stream.map { AnyView(LateCard(height: $0)) },
            tailCard: card ? AnyView(Color.gray.frame(height: 122)) : nil, tailCardKey: card ? key : nil,
            tailCardFadesOut: card, anchorItem: items[0], scrollToEndToken: 0, scrollToEndAnimated: false,
            onInterruptionChanged: { _ in },
            rowBuilder: { item in AnyView(Color.clear.frame(height: item == .pending ? 40 : item == items[0] ? 1_200 : reply)) })
    }

    @MainActor private final class Places { var seen: [CGFloat] = [] }

    /// The question's foot on screen at the end of every layout pass from here on.
    private func watchTheQuestion(_ h: Hosted) -> Places {
        let places = Places(), cv = h.collection
        cv.didLayoutPass = { [unowned cv] offset, _ in
            MainActor.assumeIsolated {
                if let foot = transcriptMessageFrames(in: cv).first?.maxY { places.seen.append(foot - offset) }
            }
        }
        return places
    }

    private func assertStill(_ places: Places, at place: CGFloat, _ when: String, line: UInt = #line) {
        XCTAssertFalse(places.seen.isEmpty, "fixture: no pass, \(when)", line: line)
        let moved = places.seen.filter { abs($0 - place) > 1 }
        XCTAssertTrue(moved.isEmpty, "\(when): the question was at \(place), then at \(moved)", line: line)
        places.seen = []
    }

    private func finishTheRide(_ h: Hosted) {
        if let glide = h.collection.glide { h.collection.stepGlide(at: glide.start + glide.duration) }
        settle(h.window)
    }

    /// protects: a retry under a long question moves nothing above the card (filmed 2026-12-26: the question fell by the card's
    /// 122 pt, then 40 more, then slid back): not as the card goes, nor as the waiting chip and the reply take its place; and what
    /// a short reply does not fill is gone once the turn has landed.
    func testARetryUnderALongQuestionDoesNotMoveIt() throws {
        let items = [TranscriptItem.message(UUID())], h = host(retryView(items, card: true))
        defer { h.window.isHidden = true }
        outliveTheLanding(h)
        let cv = h.collection, foot = try XCTUnwrap(transcriptMessageFrames(in: cv).first?.maxY), place = foot - cv.contentOffset.y
        XCTAssertLessThan(abs(cv.distanceFromEnd), 1, "precondition: on the card's foot")
        let places = watchTheQuestion(h)

        h.controller.rootView = retryView(items, card: false, pending: true)
        letItSettle(h)
        assertStill(places, at: place, "the card went and the chip came")

        let stream = CardHeight()
        stream.value = 33
        h.controller.rootView = retryView(items, card: false, stream: stream, generating: true)
        letItSettle(h)
        assertStill(places, at: place, "the turn started")
        stream.value = 90
        h.collection.setNeedsLayout()
        letItSettle(h)
        assertStill(places, at: place, "the reply grew into the card's room")

        let answered = items + [.message(UUID())]
        h.controller.rootView = retryView(answered, card: false, reply: 90)
        letItSettle(h); letItSettle(h)
        finishTheRide(h)
        cv.didLayoutPass = nil
        XCTAssertLessThan(abs(layout(h).gapUnderReply), 1, "a blank band stayed under the reply")
        XCTAssertLessThan(abs(cv.distanceFromEnd), 1)
    }

    /// protects: a retry that fails again moves nothing (filmed 2026-12-26: the question fell by the waiting chip's height as the
    /// second card came).
    func testARetryThatFailsAgainDoesNotMoveTheQuestion() throws {
        let items = [TranscriptItem.message(UUID())], h = host(retryView(items, card: true))
        defer { h.window.isHidden = true }
        outliveTheLanding(h)
        let cv = h.collection, stream = CardHeight()
        let place = try XCTUnwrap(transcriptMessageFrames(in: cv).first?.maxY) - cv.contentOffset.y
        let places = watchTheQuestion(h)
        h.controller.rootView = retryView(items, card: false, pending: true)
        letItSettle(h)
        stream.value = 48
        h.controller.rootView = retryView(items, card: false, stream: stream, generating: true)
        letItSettle(h)
        // The turn has ended and its card is an update away.
        h.controller.rootView = retryView(items, card: false)
        settle(h.window)
        assertStill(places, at: place, "the turn ended")
        // The card comes while the chat still says that it waits.
        h.controller.rootView = retryView(items, card: true, pending: true, key: "error-2")
        letItSettle(h)
        assertStill(places, at: place, "the second card came")
        h.controller.rootView = retryView(items, card: true, key: "error-2")
        letItSettle(h); letItSettle(h)
        finishTheRide(h)
        cv.didLayoutPass = nil
        assertStill(places, at: place, "it failed again")
    }

    /// protects: a reader who scrolled up in a long question stays where they are when the reply lands (found 2026-12-26: the
    /// question's new row was 120 pt for a pass, and the chat moved by the rest of it).
    func testAReaderUpInALongQuestionStaysWhenTheReplyLands() throws {
        for up in [CGFloat(60), 219, 420] {
            let items = [TranscriptItem.message(UUID())], h = host(retryView(items, card: false))
            defer { h.window.isHidden = true }
            outliveTheLanding(h)
            let cv = h.collection, stream = CardHeight()
            h.controller.rootView = retryView(items, card: false, pending: true)
            letItSettle(h)
            stream.value = 33
            h.controller.rootView = retryView(items, card: false, stream: stream, generating: true)
            letItSettle(h)
            cv.moveOffset(to: cv.contentOffset.y - up, "test: the reader")
            h.controller.rootView = retryView(items, card: false, stream: stream, generating: true, interrupted: true)
            letItSettle(h)
            stream.value = 1_100
            cv.setNeedsLayout()
            letItSettle(h)
            let place = try XCTUnwrap(transcriptMessageFrames(in: cv).first?.maxY) - cv.contentOffset.y
            let places = watchTheQuestion(h)
            h.controller.rootView = retryView(items + [.message(UUID())], card: false, interrupted: true, reply: 1_100)
            letItSettle(h); letItSettle(h)
            cv.didLayoutPass = nil
            assertStill(places, at: place, "\(up) pt up, the reply landed")
            XCTAssertEqual(transcriptMessageFrames(in: cv).first?.height ?? 0, 1_200, accuracy: 1, "\(up) pt up: the question's row is not its height")
        }
    }

    /// protects: no blank band stays when no turn comes after the card.
    func testTheCardsRoomGoesWhenNoTurnComes() throws {
        let items = [TranscriptItem.message(UUID())], h = host(retryView(items, card: true))
        defer { h.window.isHidden = true }
        outliveTheLanding(h)
        let cv = h.collection, end = cv.maxContentOffsetY
        h.controller.rootView = retryView(items, card: false)
        settle(h.window)
        XCTAssertEqual(cv.maxContentOffsetY, end, accuracy: 1, "the end came in with the card")
        letItSettle(h); letItSettle(h)
        finishTheRide(h)
        XCTAssertEqual(cv.maxContentOffsetY, end - 122, accuracy: 1, "the card's room stayed")
        XCTAssertLessThan(abs(cv.distanceFromEnd), 1, "the reader is past the end")
    }

    // MARK: - Off after the turn

    func testTurningTheCardOffAfterTheTurnLaysOutAsAChatThatNeverHadIt() {
        for chat in chats() {
            let never = baseline(chat)
            let h = host(transcript(chat, card: card))
            outliveTheLanding(h)
            XCTAssertLessThan(abs(h.collection.distanceFromEnd), 1, "\(chat.name): precondition, on the card's foot")

            h.controller.rootView = transcript(chat, card: nil)
            settle(h.window)
            let off = layout(h)

            XCTAssertEqual(off.scrollableHeight, never.scrollableHeight, accuracy: 0.5,
                           "\(chat.name): the content still reserves \(off.scrollableHeight - never.scrollableHeight) pt")
            XCTAssertEqual(off.end, never.end, accuracy: 0.5, "\(chat.name): the end moved")
            XCTAssertEqual(off.offset, never.offset, accuracy: 0.5,
                           "\(chat.name): the reader is parked \(off.offset - off.end) pt past the end, in the card's old band")
            XCTAssertEqual(off.gapUnderReply, never.gapUnderReply, accuracy: 0.5,
                           "\(chat.name): \(off.gapUnderReply - never.gapUnderReply) pt of empty space where the card was")
        }
    }

    /// No jump later: the next layout pass (the next message's, a rotation's) finds nothing to correct.
    func testAfterTheCardGoesALaterLayoutPassDoesNotMoveTheReader() {
        for chat in chats() {
            let h = host(transcript(chat, card: card))
            outliveTheLanding(h)
            h.controller.rootView = transcript(chat, card: nil)
            settle(h.window)
            let before = h.collection.contentOffset.y
            let replyBefore = (transcriptMessageFrames(in: h.collection).last?.maxY ?? 0) - before
            // UIKit's full invalidation (a trait or size change) re-estimates the off-screen first row at 120 pt
            // (80 pt drawn): it once moved the long chat's reader 40 pt ( follow-up).
            h.collection.collectionViewLayout.invalidateLayout()
            settle(h.window)
            letItSettle(h)
            let replyAfter = (transcriptMessageFrames(in: h.collection).last?.maxY ?? 0) - h.collection.contentOffset.y
            XCTAssertEqual(replyAfter, replyBefore, accuracy: 0.5,
                           "\(chat.name): a later pass moved the reply on screen \(replyAfter - replyBefore) pt")
            if chat.name == "short" {
                // every row on screen: nothing re-estimates, so not even the offset moves
                XCTAssertEqual(h.collection.contentOffset.y, before, accuracy: 0.5,
                               "\(chat.name): a later pass moved the offset \(h.collection.contentOffset.y - before) pt")
            }
            XCTAssertLessThanOrEqual(h.collection.contentOffset.y, h.collection.maxContentOffsetY + 0.5,
                                     "\(chat.name): past the end")
        }
    }

    /// A reader who scrolled up keeps their place when the card goes: only an offset past the new end is brought in.
    func testAReaderAboveTheEndKeepsTheirPlaceWhenTheCardGoes() {
        guard let chat = chats().last else { return }
        let h = host(transcript(chat, card: card))
        outliveTheLanding(h)
        h.collection.contentOffset.y = 400
        settle(h.window)
        h.controller.rootView = transcript(chat, card: nil)
        settle(h.window)
        letItSettle(h)
        XCTAssertEqual(h.collection.contentOffset.y, 400, accuracy: 0.5, "a reader above the end was moved")
    }

    // MARK: - On after the turn

    func testTurningTheCardOnAfterTheTurnShowsItUnderTheReplyWithTheReaderOnItsFoot() {
        for chat in chats() {
            let h = host(transcript(chat, card: nil))
            outliveTheLanding(h)
            h.controller.rootView = transcript(chat, card: card)
            settle(h.window)
            letItSettle(h)
            let cv = h.collection
            let replyMaxY = transcriptMessageFrames(in: cv).last?.maxY ?? 0
            guard let cardView = cv.subviews.first(where: { abs($0.frame.height - card) < 0.5 }) else {
                return XCTFail("\(chat.name): no card mounted")
            }
            XCTAssertGreaterThanOrEqual(cardView.frame.minY, replyMaxY - 0.5,
                                        "\(chat.name): the card overlaps the reply by \(replyMaxY - cardView.frame.minY) pt")
            XCTAssertLessThan(abs(cv.distanceFromEnd), 1,
                              "\(chat.name): the card's foot is \(cv.distanceFromEnd) pt below the reader")
        }
    }
}

#endif
