//
//  TranscriptHandoffTests.swift
//  teemoonTests
//
//  THE END OF A TURN MUST NOT MOVE A VIEWPORT THE READER PLACED.
//
//  Reported: "if I'm scrolled away from the bottom while it's generating, I'm
//  auto-scrolled to the beginning of the generation when generation finishes."
//
//  The mechanism is geometric, not a stray `scrollTo`. While a turn runs the
//  reply lives in the trailing streaming view, whose height is paid for by
//  `contentInset.bottom`, so the scrollable range includes it. At the hand-off
//  that inset drops and the reply becomes a CELL — which contributes its height
//  only once realised. A reader who scrolled away is not looking at the end, so
//  that cell is off screen and carried at the layout's estimate: the content
//  end jumps up by nearly the whole reply and `UIScrollView` clamps the offset
//  to it. The clamped offset IS the top of the new reply, which is exactly what
//  the report describes.
//
//  These drive the real representable — the same collection view, the same
//  hand-off ordering in `updateUIViewController` — because the bug lives in the
//  interaction between the inset, the estimate and the clamp. Nothing smaller
//  than the real thing can host it.
//

#if os(iOS)

import XCTest
import SwiftUI
@testable import teemoon

@MainActor
final class TranscriptHandoffTests: XCTestCase {

    private let rowHeight: CGFloat = 200
    private let streamingHeight: CGFloat = 3_000

    /// Fixed-height rows, so every number in the assertions is exact.
    private func rows(_ count: Int) -> [TranscriptItem] {
        (0..<count).map { _ in TranscriptItem.message(UUID()) }
    }

    /// The reply's row, once persisted, renders the SAME MARKDOWN the
    /// streaming view was rendering — so in production the two heights differ
    /// only by the reasoning fold, not by an order of magnitude. An early
    /// version of this fixture left the reply at the ordinary 200pt row height
    /// against a 3,000pt streaming view, and that 15x gap is not a hand-off:
    /// it made "hold the distance from the end" look correct and "hold the
    /// offset" look broken, which is the reverse of what the device showed.
    private var replyRowHeight: CGFloat { streamingHeight - 583 }
    /// A one-line prompt bubble: shorter than the layout's 120pt estimate,
    /// which is the case the `.latest` refresh gate treats as "cannot move".
    private let promptRowHeight: CGFloat = 75

    private func transcript(items: [TranscriptItem],
                            generating: Bool,
                            interrupted: Bool,
                            streaming: Bool,
                            tallItem: TranscriptItem? = nil,
                            shortItem: TranscriptItem? = nil,
                            streamingHeight: CGFloat? = nil,
                            replyHeight: CGFloat? = nil) -> TranscriptView {
        let streamingHeight = streamingHeight ?? self.streamingHeight
        let replyRowHeight = replyHeight ?? self.replyRowHeight
        return TranscriptView(
            transcript: items,
            tail: [],
            threadID: Self.thread,
            isGenerating: generating,
            interrupted: interrupted,
            volatileItems: [],
            chrome: ChatChrome(bottom: ChatFadeBand(chipTop: 16, chipBottom: 60, insetHeight: 0)),
            streamingContent: streaming
                ? AnyView(Color.clear.frame(height: streamingHeight))
                : nil,
            scrollToEndToken: 0,
            onInterruptionChanged: { _ in },
            rowBuilder: { [rowHeight, replyRowHeight, promptRowHeight] item in
                let height = item == tallItem ? replyRowHeight
                    : item == shortItem ? promptRowHeight : rowHeight
                return AnyView(Color.clear.frame(height: height))
            })
    }

    private static let thread = UUID()

    private func host(_ view: TranscriptView)
        -> (UIWindow, UIHostingController<TranscriptView>, PinningCollectionView) {
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        settle(window)
        guard let collection = Self.firstCollectionView(in: window) as? PinningCollectionView else {
            XCTFail("no PinningCollectionView in the hosted transcript")
            fatalError("unreachable — XCTFail above")
        }
        return (window, controller, collection)
    }

    /// SwiftUI applies a `rootView` change on its own schedule; the collection
    /// view then needs layout passes to realise cells and self-size them.
    private func settle(_ window: UIWindow, passes: Int = 6) {
        for _ in 0..<passes {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date())
        }
    }

    private static func firstCollectionView(in view: UIView) -> UICollectionView? {
        if let collection = view as? UICollectionView { return collection }
        for sub in view.subviews {
            if let found = firstCollectionView(in: sub) { return found }
        }
        return nil
    }

    // MARK: - The turn-start move

    /// The reserve pushing the end down at a send is ONE eased glide, and the
    /// throttled pin does not re-issue it. Device trace 2026-10-07 (iPhone 16
    /// Pro, send into a long thread): the 475pt move ran as seven 120ms linear
    /// glides, one restarted at every 40ms pin because `shouldRetarget` keys
    /// on the distance LEFT — velocity 3950, 2550, 1700, 1100, 700, 480, 300
    /// pt/s over 400ms, an exponential approach with a kink at each restart.
    /// Reported as "looks 30fps". A wrap still takes the linear glide.
    ///
    /// The stream is mounted once per turn and never re-pushed, so the end
    /// cannot be moved from here; the offset is moved instead. The pin sees
    /// only the delta between the two.
    func testATurnStartMoveIsOneEasedGlideTheThrottledPinDoesNotRestart() {
        let existing = rows(20)
        let (window, _, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        // The display link never fires here, so the open's own glide stays
        // in flight: outlive it and stop it, then arrive at the end.
        Thread.sleep(forTimeInterval: 0.3)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)
        XCTAssertNil(collection.glide)

        // A reserve's worth from the end.
        collection.contentOffset.y = collection.maxContentOffsetY - 475
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let started = collection.glide else { return XCTFail("the move did not glide") }
        XCTAssertEqual(started.curve, .spring(FollowGlide.jumpSpring), "a reserve-sized move takes the send's spring")
        XCTAssertEqual(started.to, collection.maxContentOffsetY, accuracy: 0.5)

        // Past the 40ms pin floor, the next passes must leave that glide alone.
        Thread.sleep(forTimeInterval: 0.05)
        collection.setNeedsLayout()
        settle(window, passes: 2)
        XCTAssertEqual(collection.glide, started, "the throttled pin re-issued the glide")

        // A wrap takes the follow's spring.
        Thread.sleep(forTimeInterval: 0.3)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY - 23
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let wrap = collection.glide else { return XCTFail("the wrap did not glide") }
        XCTAssertEqual(wrap.curve, .spring(FollowGlide.followSpring))
    }

    /// Velocity of a glide at `t`, by finite difference — the same on every curve the glide has had. Keep `h` tiny:
    /// a re-aim steps the acceleration (~70k pt/s² for 46pt), and at 1 ms that alone reads as a 30 pt/s jump.
    private func speed(_ glide: FollowGlide, at t: CFTimeInterval, before: Bool) -> CGFloat {
        let h: CFTimeInterval = 0.00001
        return before ? (glide.offset(at: t) - glide.offset(at: t - h)) / CGFloat(h)
                      : (glide.offset(at: t + h) - glide.offset(at: t)) / CGFloat(h)
    }

    /// A send's move is moving on its first 120 Hz frame. The 0.40 s smoothstep covered 0.1% there: an ease-in the
    /// eye reads as the content lagging the tap.
    func testASendMoveIsMovingOnItsFirstFrame() {
        let existing = rows(20)
        let (window, _, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)
        collection.contentOffset.y = collection.maxContentOffsetY - 475
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let move = collection.glide else { return XCTFail("the move did not glide") }
        let firstFrame = (move.offset(at: move.start + 1.0 / 120) - move.from) / (move.to - move.from)
        XCTAssertGreaterThanOrEqual(firstFrame, Self.sendFirstFrameMin, "first 120 Hz frame covers \(firstFrame)")
        XCTAssertEqual(move.offset(at: move.start + 5), move.to, accuracy: 0.5)
    }

    static let sendFirstFrameMin: CGFloat = 0.02

    /// A follow whose target moves mid-glide keeps the speed it had. Device trace 2026-11-26: the streaming
    /// follow restarted its 0.12 s ramp six times in 0.5 s, and each restart changed the speed in one frame.
    func testAFollowWhoseTargetMovesMidGlideKeepsItsSpeed() {
        let existing = rows(20)
        let (window, _, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)
        collection.contentOffset.y = collection.maxContentOffsetY - 23
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let wrap = collection.glide else { return XCTFail("the wrap did not glide") }
        // Two more wraps land while it is in flight: the end moves 46pt. Past the 40ms pin floor. The growth rides
        // the trailing-view pass, which rewrites the reserve on every layout (a bare inset write is undone).
        let reserve = collection.layoutTrailingView
        collection.layoutTrailingView = { [weak collection] in
            reserve?()
            collection?.contentInset.bottom += 46
        }
        Thread.sleep(forTimeInterval: 0.05)
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let next = collection.glide, next != wrap else {
            return XCTFail("the moved end left the glide alone (to \(collection.glide?.to ?? -1), end \(collection.maxContentOffsetY))")
        }
        XCTAssertEqual(next.to, collection.maxContentOffsetY, accuracy: 0.5)
        let t = next.start
        XCTAssertEqual(next.offset(at: t), wrap.offset(at: t), accuracy: 0.5, "the re-aim stepped the offset")
        let before = speed(wrap, at: t, before: true), after = speed(next, at: t, before: false)
        XCTAssertEqual(after, before, accuracy: max(10, abs(before) * 0.05),
                       "speed \(before) pt/s before the re-aim, \(after) after")
    }

    /// A GLIDE NEVER WRITES PAST THE END. An end that came in is the glide's new aim on the very next layout pass, not
    /// 40 ms later behind the pin's floor: a frame stepped in between wrote the stale aim and the next pass pulled the
    /// offset back (`layout pass` steps of 10-66 pt mid-glide in a CI trace, 2026-12). Not a clamp
    /// on the frame: a clamped ride plateaus on a transient end and lands short.
    /// protects: : the reader doesn't move while a reply streams or finishes
    func testAGlideNeverWritesPastTheEnd() {
        let existing = rows(20)
        let (window, _, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)
        collection.contentOffset.y = collection.maxContentOffsetY - 23
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let glide = collection.glide else { return XCTFail("the wrap did not glide") }
        // The end comes in by 46 pt on a layout pass inside the pin's 40 ms floor (the trailing pass rewrites the
        // reserve every pass, so the shrink rides it), then the link's next frame.
        let reserve = collection.layoutTrailingView
        collection.layoutTrailingView = { [weak collection] in
            reserve?()
            collection?.contentInset.bottom -= 46
        }
        collection.setNeedsLayout()
        collection.layoutIfNeeded()
        collection.stepGlide(at: glide.start + 5)
        XCTAssertLessThanOrEqual(collection.contentOffset.y, collection.maxContentOffsetY + 0.5,
            "the glide wrote \(Int(collection.contentOffset.y - collection.maxContentOffsetY)) pt past the end")
        collection.layoutTrailingView = reserve
    }

    /// A 2026-12 live trace: the settle's first glide step went UP 6 pt (33237 -> 33231). The offset had been
    /// written ahead of the curve after the glide started (the hand-off anchor, UIKit's compensation), and the step
    /// wrote the curve. A ride down holds until its curve passes the offset; it never steps up.
    func testAGlideDownNeverStepsUp() {
        let existing = rows(20)
        let (window, _, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)
        collection.contentOffset.y = collection.maxContentOffsetY - 23
        collection.setNeedsLayout()
        settle(window, passes: 1)
        guard let glide = collection.glide, glide.to > glide.from + 12 else {
            return XCTFail("the wrap did not glide down")
        }
        let ahead = glide.from + 12
        collection.moveOffset(to: ahead, "offset write: test")
        collection.stepGlide(at: glide.start)
        XCTAssertGreaterThanOrEqual(collection.contentOffset.y, ahead - 0.5,
            "a glide down stepped up \(Int(ahead - collection.contentOffset.y)) pt")
    }

    // MARK: - The regression

    /// A reader parked in the HISTORY — above the answer being written —
    /// stays exactly where they were when the turn ends.
    func testATurnEndingWhileReadingHistoryLeavesTheReaderWhereTheyWere() {
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))

        // Somewhere in the middle of the transcript, well inside drawn
        // content — the "I scrolled up to re-read something" case.
        collection.contentOffset.y = 800
        controller.rootView = transcript(items: existing, generating: true,
                                         interrupted: true, streaming: true)
        settle(window)
        // READ THE BASELINE BACK rather than asserting the number that was
        // written. What is under test is the DELTA across the hand-off; where
        // the fixture's own layout settles beforehand is not the property, and
        // pinning it makes the test fail for reasons that have nothing to do
        // with the reader being moved.
        let reading = collection.contentOffset.y
        XCTAssertLessThan(reading + collection.bounds.height, collection.cellsEnd,
                          "fixture: the reader should be above the answer, inside drawn content")
        // The row at the reader's eye: what they are reading, measured on the content rather than the offset.
        let eyeY = reading + collection.bounds.height / 2
        guard let eye = (0..<existing.count).map({ IndexPath(item: $0, section: TranscriptSection.transcript.rawValue) })
            .first(where: { collection.layoutAttributesForItem(at: $0)?.frame.contains(CGPoint(x: 1, y: eyeY)) == true })
        else { return XCTFail("fixture: no row under the reader's eye") }
        let rowTop = { collection.layoutAttributesForItem(at: eye)?.frame.minY ?? .nan }
        let rowOnScreen = rowTop() - reading

        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: true, streaming: false, tallItem: reply)
        settle(window)

        XCTAssertEqual(rowTop() - collection.contentOffset.y, rowOnScreen, accuracy: 2,
                       "the hand-off moved a reader who had scrolled away")
        assertNothingBlank(collection, "after the hand-off")
    }

    /// A reader parked INSIDE the answer as it streams keeps their place in
    /// it — measured from the newest text, which is the only thing that
    /// survives the hand-off intact.
    ///
    /// Their offset is past the cells — they are looking at the trailing
    /// streaming view, which lives in reserved inset. At the hand-off that
    /// view goes and the reply becomes a cell that contributes its height
    /// only once REALISED — and it cannot realise, because it is carried at
    /// the layout's 120pt estimate and therefore sits outside the region the
    /// viewport is in. Nothing can be drawn where the reader is standing.
    ///
    /// So the transcript takes them to the end of what IS drawn. That is the
    /// old jump, and it is not good — but the alternative, tried and reverted
    /// on 2026-08-22, is to hold them where they were over a reserved band
    /// with nothing in it, which is a blank screen. NEVER BLANK is the
    /// invariant; landing on the answer is the preference.
    ///
    /// The real fix is an anchor-relative hold (the reply's cell begins at the
    /// same y the streaming view did, so the offset INTO the answer is
    /// preserved once that cell can be measured) and it needs the cell's
    /// height to be knowable before realisation — which the compositional
    /// layout's single `.estimated` does not allow. Not attempted here.
    func testAReaderInsideTheAnswerKeepsTheirPlaceInIt() {
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))

        // Past the cells: inside the streaming view.
        controller.rootView = transcript(items: existing, generating: true,
                                         interrupted: true, streaming: true)
        settle(window)
        // Placed AFTER the settle window has run itself out, so the position
        // under test is the one the hand-off sees. Setting it earlier lets the
        // turn-start settle move the reader before the hand-off, which is the
        // fixture's own behaviour and not the property being measured.
        collection.contentOffset.y = collection.maxContentOffsetY - 900
        let reading = collection.contentOffset.y
        XCTAssertGreaterThan(reading + collection.bounds.height, collection.cellsEnd,
                             "fixture: the reader should be inside the streaming view")
        let answerTopOnScreen = collection.cellsEnd - reading


        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: true, streaming: false, tallItem: reply)
        settle(window)

        assertNothingBlank(collection, "after the hand-off from inside the answer")
        // THE SAME CONTENT UNDER THEM, i.e. the absolute offset. The reply's
        // cell begins at exactly the y the streaming view did, so the answer
        // does not move out from under a reader standing on it — only its TAIL
        // shortens, by the fold. A "distance from the newest text" hold was
        // tried here and is wrong for the case that matters: a reader deep in
        // a long answer is thousands of points from the end, and tying them to
        // it feeds every height change below them into their position (device
        // trace, 2026-08-22: it moved the reader 583pt and took the paragraph
        // they were reading off the top of the screen).
        // Measured on the answer, not the offset: a row above it re-estimated at the hand-off moves the answer, and the
        // reader goes with it (StreamJumpReplayTests).
        guard let last = transcriptLastMessageIndexPath(in: collection),
              let replyTop = collection.layoutAttributesForItem(at: last)?.frame.minY else {
            return XCTFail("the reply's cell has no layout attributes")
        }
        XCTAssertEqual(replyTop - collection.contentOffset.y, answerTopOnScreen, accuracy: 8,
                       "the answer moved out from under a reader standing on it")
    }

    /// THE REPLY'S CELL IS AS TALL AS THE REPLY, AND NO TALLER.
    ///
    /// Reported with a screenshot: a large empty band between the end of an
    /// answer and the next message. The hand-off seeds the persisted row's
    /// height cache with the STREAMING VIEW's height so the first paint is not
    /// the layout's 120pt estimate — but that value becomes a
    /// `UIHostingConfiguration.minSize`, and the persisted row is legitimately
    /// SHORTER than the stream it replaces: the reasoning block folds when
    /// MessageView takes over (~1,800pt measured; 583pt in the device trace of
    /// 2026-08-22). The difference is a floor the content cannot fill.
    func testTheRepliesCellDoesNotKeepTheStreamingViewsHeight() {
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        settle(window)

        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: false, streaming: false, tallItem: reply)
        settle(window)

        guard let last = transcriptLastMessageIndexPath(in: collection) else {
            return XCTFail("the reply's cell has no index path")
        }
        guard let attributes = collection.layoutAttributesForItem(at: last) else {
            return XCTFail("the reply's cell has no layout attributes")
        }
        XCTAssertEqual(attributes.size.height, replyRowHeight, accuracy: 2,
            "the reply's cell is \(Int(attributes.size.height - replyRowHeight))pt taller than "
            + "the reply — that is empty space under the last message")
    }

    /// THE PROMPT KEEPS ITS HEIGHT THROUGH THE HAND-OFF. Device 2026-09-08,
    /// turn-end dump after a reply landed:
    ///
    ///     row 0 y=0.0 h=120.0 realised=n floor=96.3   (the prompt)
    ///     row 1 y=120.0 …                              (the reply, 24pt lower than it streamed)
    ///
    /// The prompt had been alone in `.latest`; the hand-off moved it into
    /// history, and the layout laid it out at the estimate again. A short
    /// reply keeps the prompt on screen, so this is the reader's own view.
    /// (A long reply scrolls it off, where the estimate is what off-screen
    /// rows are carried at by design — `testTheRepliesCellDoesNotKeepTheStreamingViewsHeight`.)
    func testAPromptOnScreenKeepsItsHeightThroughTheHandoff() {
        let existing = rows(3)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true,
                            streamingHeight: 300))
        settle(window)

        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: false, streaming: false,
                                         tallItem: reply, replyHeight: 250)
        settle(window, passes: 12)

        let prompt = IndexPath(item: existing.count - 1, section: TranscriptSection.transcript.rawValue)
        guard let promptHeight = collection.layoutAttributesForItem(at: prompt)?.size.height,
              let last = transcriptLastMessageIndexPath(in: collection),
              let replyHeightNow = collection.layoutAttributesForItem(at: last)?.size.height else {
            return XCTFail("no layout attributes after the hand-off")
        }
        XCTAssertEqual(promptHeight, rowHeight, accuracy: 2,
            "the prompt left `.latest` at \(Int(promptHeight))pt, not its measured \(Int(rowHeight))pt")
        XCTAssertEqual(replyHeightNow, 250, accuracy: 2, "the short reply did not self-size")
    }

    /// THE SEND AFTER A TALL REPLY. Device 2026-09-08, turn-start column dump:
    ///
    ///     row 11 y=3588.0 h=120.0   realised=y floor=-1.0  content=1138.7   (the reply)
    ///     row 12 y=3708.0 h=1170.7  realised=y floor=75.3  content=43.3     (the prompt)
    ///
    /// The reply had been alone in `.latest` at its measured height. The send
    /// moved it into history and put the prompt in `.latest`, and the two rows
    /// came out with each other's heights: the prompt in a cell the size of the
    /// reply (a blank band under the bubble, the thinking chip a screen away)
    /// and the reply at the 120pt estimate (its text cut off above the bubble).
    func testASendAfterATallReplyDoesNotSwapTheTwoRowsHeights() {
        // The reply arrives the way it does in production: by hand-off from
        // the streaming view, then relaxed once its cell is on screen.
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        // The open's follow glide never lands in a unit test (no display link frames): clear it, as the link would
        // have long before the turn ends. Left in flight, the turn's end cancels it where it is (offset ~48).
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)
        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: false, streaming: false, tallItem: reply)
        settle(window, passes: 12)
        guard let latest = transcriptLastMessageIndexPath(in: collection),
              let before = collection.layoutAttributesForItem(at: latest) else {
            return XCTFail("the reply has no layout attributes")
        }
        XCTAssertEqual(before.size.height, replyRowHeight, accuracy: 2, "precondition: the reply self-sized")

        // The send: a one-line prompt joins, the reply moves into history.
        let prompt = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply, prompt], generating: true,
                                         interrupted: false, streaming: true,
                                         tallItem: reply, shortItem: prompt)
        settle(window, passes: 12)

        guard let promptPath = transcriptLastMessageIndexPath(in: collection),
              let promptFrame = collection.layoutAttributesForItem(at: promptPath)?.frame else {
            return XCTFail("the prompt has no layout attributes")
        }
        let replyPath = IndexPath(item: existing.count, section: TranscriptSection.transcript.rawValue)
        guard let replyFrame = collection.layoutAttributesForItem(at: replyPath)?.frame else {
            return XCTFail("the reply has no layout attributes after the send")
        }
        XCTAssertEqual(promptFrame.height, promptRowHeight, accuracy: 2,
            "the prompt's cell is \(Int(promptFrame.height - promptRowHeight))pt taller than the prompt")
        XCTAssertEqual(replyFrame.height, replyRowHeight, accuracy: 2,
            "the reply's cell is \(Int(replyRowHeight - replyFrame.height))pt shorter than the reply")
    }

    /// THE OTHER HALF OF "DON'T MOVE THEM": THERE HAS TO BE SOMETHING THERE.
    ///
    /// Holding an offset is only a fix if content is drawn under it. The
    /// first version of the hold reserved `contentInset.bottom` to stop the
    /// content end moving up — but the streaming view that used to occupy
    /// that space is gone by then, so it reserved a band with NOTHING IN IT
    /// and pinned the reader inside it: a blank screen for the length of the
    /// hold, reported as "the screen blanks after generation if I'm scrolled
    /// up". The test above passed throughout, because it only asked where the
    /// viewport was and never whether anything was under it.
    ///
    /// This is the transcript's own overscroll metric — the one the
    /// out-of-band trace analyzer counts and the UIKit transcript's
    /// target is zero of.
    /// The trailing streaming view's height, or 0 when it is not mounted.
    private func assertNothingBlank(_ collection: PinningCollectionView,
                                    _ when: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        // AGAINST `contentSize`, NOT against the inset. The bottom inset is
        // exactly where a reserved-but-empty band would hide, so measuring the
        // content end as `contentSize + inset` is a tautology — the first
        // version of this assertion did that and passed against a screen that
        // was demonstrably blank. The fixture draws no chrome, so the real end
        // of drawn content IS `contentSize.height` here.
        // The streaming host, while mounted, is REAL CONTENT counted in
        // `contentSize` (TranscriptLayout.trailingInk). Chrome is not content,
        // but the transcript legitimately scrolls under it.
        let viewportBottom = collection.contentOffset.y + collection.bounds.height
        let chrome = collection.window?.safeAreaInsets.bottom ?? 0
        let drawnEnd = collection.contentSize.height + chrome
        XCTAssertLessThanOrEqual(viewportBottom, drawnEnd + 1,
            "\(when): the viewport is \(Int(viewportBottom - drawnEnd))pt past the last "
            + "drawn content — that band is blank",
            file: file, line: line)
    }

    /// The first touch outranks the hold. Whatever the transcript was holding,
    /// a reader who starts scrolling owns the offset from then on.
    func testATouchDuringTheHoldGivesTheOffsetBackToTheReader() {
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        collection.contentOffset.y = collection.maxContentOffsetY - 900
        controller.rootView = transcript(items: existing, generating: true,
                                         interrupted: true, streaming: true)
        settle(window)

        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: true, streaming: false, tallItem: reply)
        settle(window)

        // A drag begins, and lands somewhere else entirely.
        collection.delegate?.scrollViewWillBeginDragging?(collection)
        let chosen = collection.contentOffset.y - 600
        collection.contentOffset.y = chosen
        settle(window)

        XCTAssertEqual(collection.contentOffset.y, chosen, accuracy: 2,
                       "the hold dragged the reader back after they scrolled")
    }

    /// The other half of the rule, and the reason the hold is conditional: a
    /// reader still at the end when the answer lands should be taken to the
    /// answer, not frozen mid-transcript.
    func testATurnEndingWhileFollowingStillLandsOnTheAnswer() {
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        // The open's follow glide never lands in a unit test (no display link frames): clear it, as the link would
        // have long before the turn ends. Left in flight, the turn's end cancels it where it is (offset ~48).
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)

        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false,
                                         interrupted: false, streaming: false, tallItem: reply)
        settle(window)

        XCTAssertEqual(collection.contentOffset.y, collection.maxContentOffsetY, accuracy: 2,
                       "a following reader should end the turn at the end of the content")
        // A receding end is what was above the reader going away: met in the same pass, never glided.
        XCTAssertNil(collection.glide, "the finish glided to an end that came in")
    }

    // MARK: - The finish's landing glides (the maintainer's call, 2026-12-16, as Android: 0.12 s, 0.40 s past 80 pt)

    /// protects: : the reader doesn't move while a reply streams or finishes. Frame-driven: the display link never
    /// fires in a unit test, so each frame is played with `stepGlide(at:)`.
    func testAFinishThatGrowsTheEndGlidesThereInATenthOfASecond() {
        assertFinishGlide(growth: 40, duration: 0.12)
    }

    func testAFinishThatGrowsTheEndPastEightyPointsGlidesThereInPointFourSeconds() {
        assertFinishGlide(growth: 200, duration: 0.40)
    }

    /// Opening a chat keeps its snap: there is no reader position yet to glide from.
    func testOpeningAChatStillSnapsToTheEnd() {
        let (window, _, collection) =
            host(transcript(items: rows(20), generating: false, interrupted: false, streaming: false))
        settle(window)
        XCTAssertNil(collection.glide, "opening a chat glided")
        XCTAssertEqual(collection.contentOffset.y, collection.maxContentOffsetY, accuracy: 2)
    }

    private func assertFinishGlide(growth: CGFloat, duration: CFTimeInterval,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let existing = rows(20)
        let (window, controller, collection) =
            host(transcript(items: existing, generating: true, interrupted: false, streaming: true))
        Thread.sleep(forTimeInterval: 0.6)
        collection.abandonGlide()
        collection.contentOffset.y = collection.maxContentOffsetY
        settle(window)

        // The persisted reply is taller than the stream by `growth` (a footer, a sources chip): the end moves on.
        let reply = TranscriptItem.message(UUID())
        controller.rootView = transcript(items: existing + [reply], generating: false, interrupted: false,
                                         streaming: false, tallItem: reply, replyHeight: streamingHeight + growth)
        settle(window, passes: 3)
        guard let glide = collection.glide else {
            return XCTFail("the finish snapped \(Int(growth)) pt instead of gliding", file: file, line: line)
        }
        // Smoothstep at a fixed length that re-aims from where it is: an end that moves mid-ride never steps it.
        XCTAssertEqual(glide.curve, .jump, file: file, line: line)
        XCTAssertEqual(glide.duration, duration, accuracy: 0.001, file: file, line: line)
        collection.stepGlide(at: glide.start + duration / 2)
        XCTAssertGreaterThan(collection.contentOffset.y, glide.from + 0.5, "no progress at half time", file: file, line: line)
        XCTAssertLessThan(collection.contentOffset.y, glide.to - 0.5, "landed at half time", file: file, line: line)
        collection.stepGlide(at: glide.start + duration)
        XCTAssertNil(collection.glide, "still gliding after its duration", file: file, line: line)
        XCTAssertEqual(collection.contentOffset.y, collection.maxContentOffsetY, accuracy: 0.5, file: file, line: line)
    }
}

extension PinningCollectionView {
    /// Where the cells end: `contentSize` also carries the stream and the card (TranscriptLayout.trailingInk).
    var cellsEnd: CGFloat { (collectionViewLayout as? TranscriptLayout)?.cellsHeight ?? contentSize.height }
}

#endif
