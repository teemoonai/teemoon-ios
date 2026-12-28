//
//  StreamJumpReplayTests.swift
//  teemoonTests
//
//  protects: : the reader doesn't move while a reply streams or finishes
//
//  The maintainer, 2026-12-16, DeepSeek abliterated on near.ai: "the screen jumping around a few lines when generation is
//  happening especially at end of generation".
//
//  OFFLINE REPLAY: no host, no network, ever. A DeepSeek-shaped stream is scripted as the height each chunk gives the
//  streaming view (reasoning, answer, the trailing activity chip that a >3 s stall mounts) and fed one chunk at a time
//  through the REAL `TranscriptView`: the collection view, its follow and glide, the trailing stream, the hand-off to
//  the persisted row, the hold, the developer card. Heights, not Textual, because what is under test is what the
//  transcript does with a height sequence; the heights are the ones each markdown event gives on device (a wrap is
//  22 pt, the chip 33 pt: 21 + 4 padding + 8 spacing, `StreamingMessageView`).
//
//  The persisted row folds its reasoning exactly when `MessageView` would: unless `DisclosureState` says the reader
//  has it open. At the hand-off it FOLDS, as on Android (the maintainer's call, 2026-12-16): the reasoning collapses when the answer lands,
//  and the text under the reader stays where it was in the same pass.
//
//  THE ANCHOR, per chunk and per pass of the finish:
//  - following: the screen y of the text drawn up to the previous chunk. The follow may carry it UP (new ink below
//    it); it may never carry it DOWN. Across the finish it may move up only by the ink that appears below it (the
//    footer line, the developer card), never down.
//  - scrolled up: the screen y of the line at the reader's eye (parked 80 pt above the end, outside the 50 pt band
//    that resumes the follow). It may not move at all.
//  A jump is either rule broken by more than 1 pt.
//
//  Run on the Mac:
//    xcodebuild test -project teemoon.xcodeproj -scheme teemoon \
//      -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
//      -only-testing:teemoonTests/StreamJumpReplayTests 2>&1 | tail -80
//

#if os(iOS)

import XCTest
import SwiftUI
@testable import teemoon

@MainActor
final class StreamJumpReplayTests: XCTestCase {

    // MARK: - Shapes

    private enum Size {
        static let line: CGFloat = 22
        /// The "thinking… / thought for 9s" row above the reasoning.
        static let label: CGFloat = 20
        /// The VStack spacing between the reasoning and the answer (MessageView, StreamingMessageView).
        static let gap: CGFloat = 16
        /// The trailing activity chip: 21 pt chip, 4 pt padding, 8 pt spacing.
        static let chip: CGFloat = 33
        static let historyRow: CGFloat = 200
        /// A one-line prompt: under the layout's 120 pt estimate.
        static let prompt: CGFloat = 75
    }

    private struct Chunk {
        var think: CGFloat
        var answer: CGFloat
        var chip = false
    }

    private struct Script {
        let name: String
        let hasThink: Bool
        let chunks: [Chunk]
        /// The persisted row's own footer (near.ai's "sent while … still being checked" mark).
        var footer: CGFloat = 0
        /// The tail card after the hand-off, in order: the developer card, then the same card re-keyed when the
        /// chat's title request lands (`ConversationView.tailCard`).
        var cards: [(key: String, height: CGFloat)] = []

        var last: Chunk { chunks[chunks.count - 1] }
    }

    @MainActor @Observable
    final class ReplayStream {
        var think: CGFloat = 0
        var answer: CGFloat = 0
        var chip = false
    }

    private struct ReplayStreamView: View {
        let stream: ReplayStream
        let hasThink: Bool
        var body: some View {
            VStack(spacing: 0) {
                if hasThink { Color.clear.frame(height: Size.label + stream.think) }
                if stream.answer > 0 { Color.clear.frame(height: (hasThink ? Size.gap : 0) + stream.answer) }
                if stream.chip { Color.clear.frame(height: Size.chip) }
            }
        }
    }

    /// Where a line is, from the top of the reply.
    private enum Point {
        /// Above the reply (the prompt, history), measured from the reply's top: negative.
        case above(CGFloat)
        case think(CGFloat)
        case answer(CGFloat)
    }

    /// The line at `y` from the reply's top, while the reasoning is drawn open.
    private static func point(at y: CGFloat, hasThink: Bool, think: CGFloat) -> Point {
        if y < 0 { return .above(y) }
        if hasThink, y < Size.label + think { return .think(y - Size.label) }
        return .answer(y - (hasThink ? Size.label + think + Size.gap : 0))
    }

    private static func y(_ point: Point, hasThink: Bool, think: CGFloat, folded: Bool) -> CGFloat? {
        switch point {
        case .above(let y):
            return y
        case .think(let y):
            return folded ? nil : Size.label + y
        case .answer(let y):
            return (hasThink ? Size.label + (folded ? 0 : think) + Size.gap : 0) + y
        }
    }

    private static func lastLine(of chunk: Chunk) -> Point {
        chunk.answer > 0 ? .answer(chunk.answer) : .think(chunk.think)
    }

    // MARK: - Streams

    /// Enough answer above every event that the reply is past the viewport: the follow pins the end there (phase B).
    nonisolated private static func prose(to height: CGFloat, step: CGFloat, think: CGFloat = 0) -> [Chunk] {
        stride(from: step, through: height, by: step).map { Chunk(think: think, answer: $0) }
    }

    /// (a) Reasoning, then the answer. The persisted row draws the reasoning folded unless it is held open.
    private static let thinkThenAnswer = Script(
        name: "a-think-then-answer", hasThink: true,
        chunks: {
            var chunks: [Chunk] = stride(from: CGFloat(66), through: 660, by: 66).map { Chunk(think: $0, answer: 0) }
            chunks += prose(to: 528, step: 44, think: 660)
            return chunks
        }())

    /// (b) A code fence opened mid-stream and closed in the last chunk: the raw closing line (22) becomes the box's
    /// bottom padding (12).
    private static let codeFence = Script(
        name: "b-code-fence", hasThink: false,
        chunks: {
            var chunks = prose(to: 660, step: 66)
            chunks.append(Chunk(think: 0, answer: 694))
            chunks += stride(from: CGFloat(716), through: 804, by: 22).map { Chunk(think: 0, answer: $0) }
            chunks.append(Chunk(think: 0, answer: 794))
            return chunks
        }())

    /// (c) A table and a list arriving piecewise: the header row is raw text until its delimiter arrives, a column
    /// settles its width and a wrapped cell unwraps (-22), then a list.
    private static let tableAndList = Script(
        name: "c-table-and-list", hasThink: false,
        chunks: {
            var chunks = prose(to: 660, step: 66)
            let piecewise: [CGFloat] = [682, 692, 722, 774, 752, 790, 812]
            chunks += piecewise.map { Chunk(think: 0, answer: $0) }
            return chunks
        }())

    /// (d) One long paragraph from a slow host: two stalls mount the activity chip, and text replaces it.
    private static let longParagraph = Script(
        name: "d-long-paragraph", hasThink: false,
        chunks: {
            var chunks = prose(to: 528, step: 44)
            chunks.append(Chunk(think: 0, answer: 528, chip: true))
            chunks.append(Chunk(think: 0, answer: 550))
            chunks += prose(to: 682, step: 44).filter { $0.answer > 550 }
            chunks.append(Chunk(think: 0, answer: 682, chip: true))
            chunks.append(Chunk(think: 0, answer: 726))
            chunks += prose(to: 880, step: 44).filter { $0.answer > 726 }
            return chunks
        }())

    /// (e) What arrives at the finish: the chip waiting for `[DONE]`, the footer mark, the developer card, and the card
    /// re-keyed when the generated title lands.
    private static let finishExtras = Script(
        name: "e-finish-extras", hasThink: true,
        chunks: {
            var chunks: [Chunk] = stride(from: CGFloat(44), through: 132, by: 44).map { Chunk(think: $0, answer: 0) }
            chunks += prose(to: 792, step: 66, think: 132)
            chunks.append(Chunk(think: 132, answer: 792, chip: true))
            return chunks
        }(),
        footer: 18,
        cards: [(key: "debug-1-false", height: 300), (key: "debug-1-true", height: 328)])

    // MARK: - Tests

    func testFollowingThinkThenAnswer() { replay(Self.thinkThenAnswer, following: true) }
    func testFollowingCodeFence() { replay(Self.codeFence, following: true) }
    func testFollowingTableAndList() { replay(Self.tableAndList, following: true) }
    func testFollowingLongParagraph() { replay(Self.longParagraph, following: true) }
    func testFollowingFinishExtras() { replay(Self.finishExtras, following: true) }

    func testScrolledUpThinkThenAnswer() { replay(Self.thinkThenAnswer, following: false) }
    func testScrolledUpCodeFence() { replay(Self.codeFence, following: false) }
    func testScrolledUpTableAndList() { replay(Self.tableAndList, following: false) }
    func testScrolledUpLongParagraph() { replay(Self.longParagraph, following: false) }
    func testScrolledUpFinishExtras() { replay(Self.finishExtras, following: false) }

    /// UIKit keeps its own copy of the content size, read from the layout at its last invalidation, and re-applies it
    /// between invalidations. The stream's ink is set by hand since then (TranscriptLayout.trailingInk is never moved by
    /// an invalidation), so that copy is short by everything streamed since: a 2026-12 CI trace shows one UIKit
    /// pass per replay taking the offset 650-700 pt to 1737 or 1757, the end with the stream as it stood at turn start
    /// (20 pt apart: the reasoning label). A size re-applied from the copy keeps today's ink, and a clamp to the end the
    /// copy gives is refused: the reader never moves.
    func testUIKitsCopyOfTheContentSizeNeverClampsTheFollow() {
        let replyID = UUID()
        let turn = Turn(history: (0..<12).map { _ in .message(UUID()) }, prompt: .message(UUID()),
                        reply: .message(replyID), replyID: replyID, stream: ReplayStream(), script: Self.longParagraph)
        let controller = UIHostingController(rootView: view(turn, generating: true, interrupted: false))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        settle(window, nil)
        guard let collection = Self.firstCollectionView(in: window) as? PinningCollectionView else {
            return XCTFail("no PinningCollectionView in the hosted transcript")
        }
        settle(window, collection, seconds: 1.7)
        turn.stream.answer = 440
        settle(window, collection)
        // What UIKit is told when it reads the layout (an invalidation): the cells and the stream at 440 pt.
        let told = collection.collectionViewLayout.collectionViewContentSize
        turn.stream.answer = 880
        settle(window, collection)
        let offset = collection.contentOffset.y
        let truth = collection.contentSize.height
        let end = collection.maxContentOffsetY
        XCTAssertGreaterThan(truth - told.height, 400, "fixture: the stream did not grow by hand")

        collection.contentSize = told
        XCTAssertEqual(collection.contentSize.height, truth, accuracy: 0.5,
                       "UIKit's copy took \(Int(truth - collection.contentSize.height)) pt of the stream off the content")
        XCTAssertEqual(collection.contentOffset.y, offset, accuracy: 0.5,
                       "UIKit's copy moved the reader \(Int(collection.contentOffset.y - offset)) pt")

        let staleEnd = told.height + collection.adjustedContentInset.bottom - collection.bounds.height
        collection.setContentOffset(CGPoint(x: 0, y: staleEnd), animated: false)
        XCTAssertEqual(collection.contentOffset.y, offset, accuracy: 0.5,
                       "a clamp to the copy's end (\(Int(staleEnd)), end \(Int(end))) moved the reader "
                       + "\(Int(collection.contentOffset.y - offset)) pt")
    }

    /// The reply's measures in the swap pass come back short of the re-measure on the next runloop turn: the off-window
    /// fit the hand-off floors the cell with, and the cell's first build. Then every measure is true.
    @MainActor private final class FirstMeasure {
        var short: CGFloat
        var shortBuilds = 0
        /// The first build of the swap, the hand-off's fold measure: the zero of the printed times.
        private(set) var firstBuildAt: CFTimeInterval?
        private var clearing = false
        init(short: CGFloat) { self.short = short }

        func height(_ truth: CGFloat) -> CGFloat {
            guard short > 0 else { return truth }
            shortBuilds += 1
            if firstBuildAt == nil { firstBuildAt = CACurrentMediaTime() }
            if !clearing {
                clearing = true
                // Queued from the hand-off's own fold measure, so ahead of its re-measure (`handoffReconfigure`).
                DispatchQueue.main.async { [self] in short = 0 }
            }
            return truth - short
        }
    }

    /// What a reader at the end sees through the finish: the offset at each layout the test drives and at each Core
    /// Animation commit (a runloop observer after UIKit's commit), never at an arbitrary return from the runloop.
    @MainActor private final class Frames {
        let collection: PinningCollectionView
        let before: CGFloat
        var lowest: CGFloat
        var lowestAt = "none"
        var tallest: CGFloat
        var log: [String] = []
        /// Every offset write: who (the reason; UIKit's own with the app's frames on the stack), from, to, and the last
        /// sample before it. The Mac's round 7 run could not name the writer of 32940.
        var writes: [String] = []
        /// The swap's first row build, for the times on the writes; and when the cells first reached `full`, which
        /// is the re-measure landing. Read at every layout, commit, size and offset write, so never earlier than it was.
        var opened: () -> CFTimeInterval? = { nil }
        var full = CGFloat.greatestFiniteMagnitude
        private(set) var landedAt: CFTimeInterval?
        private var lastLabel = "start"
        private var observer: CFRunLoopObserver?
        private var sizes: NSKeyValueObservation?

        init(_ collection: PinningCollectionView) {
            self.collection = collection
            before = collection.contentOffset.y
            lowest = before
            tallest = collection.contentSize.height
        }

        private func noteLanding() {
            if landedAt == nil, collection.cellsEnd >= full { landedAt = CACurrentMediaTime() }
        }

        /// Seconds after the swap's first row build.
        func since(_ time: CFTimeInterval?) -> String {
            guard let time, let start = opened() else { return "?" }
            return String(format: "%.3f", time - start)
        }

        func record(_ label: String) {
            noteLanding()
            let y = collection.contentOffset.y
            if log.count < 40 || y < lowest {
                log.append("\(label) off=\(Int(y)) cells=\(Int(collection.cellsEnd)) "
                    + "height=\(Int(collection.contentSize.height)) end=\(Int(collection.maxContentOffsetY))")
            }
            if y < lowest { lowest = y; lowestAt = label }
            lastLabel = label
        }

        private func wrote(_ why: String, from: CGFloat, to: CGFloat) {
            noteLanding()
            var line = "write after \(lastLabel): \(why) \(Int(from)) -> \(Int(to)) "
                + "end=\(Int(collection.maxContentOffsetY)) cells=\(Int(collection.cellsEnd))"
            if why.hasPrefix("other") {
                let ours = Thread.callStackSymbols.filter { $0.contains("teemoon") && !$0.contains("teemoonTests") }
                    .prefix(4).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).first ?? "" }
                line += " via " + ours.joined(separator: " < ")
            }
            writes.append(line + " t=+" + since(CACurrentMediaTime()))
        }

        func start() {
            collection.onOffsetWrite = { [weak self] why, from, to in
                MainActor.assumeIsolated { self?.wrote(why, from: from, to: to) }
            }
            // Every size UIKit or the trailing pass writes, between samples too: the swap's apply counts the reply's
            // first measure and the stream's ink together (the trace's 42453).
            sizes = collection.observe(\.contentSize, options: [.new]) { [weak self] cv, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.tallest = max(self.tallest, cv.contentSize.height)
                    self.noteLanding()
                }
            }
            var commit = 0
            // Order: Core Animation commits at 2_000_000, UIKit's after-commit handler is 2_001_000.
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                true, 2_001_001) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    commit += 1
                    self?.record("commit \(commit)")
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = observer
        }

        func stop() {
            if let observer { CFRunLoopObserverInvalidate(observer) }
            observer = nil
            sizes = nil
            collection.onOffsetWrite = nil
        }
    }

    /// Runs the runloop until every block queued on the main queue before this call has run: one hop of the hand-off's
    /// deferred work (the first measure clearing, the re-measure, the section refresh), with whatever commits the
    /// runloop makes on the way. Never a wall-clock slice: where a slice ends inside that chain is the variance.
    private func drainOneHop() {
        final class Flag { var done = false }
        let flag = Flag()
        DispatchQueue.main.async { flag.done = true }
        var turns = 0
        while !flag.done, turns < 1000 {
            _ = CFRunLoopRunInMode(.defaultMode, 0.002, true)
            turns += 1
        }
    }

    /// A CI trace (2026-12, a passing LongThread run, 40 paragraphs, no reasoning): at the swap the height
    /// went 42453 -> 33545 (the reply's cell at its first measure, the stream's ink still counted on the way in),
    /// UIKit clamped the offset 33202 -> 32837, the fold/above anchor wrote 32837 -> 33254 (the prompt re-estimated
    /// +51 above), and the follow's settle pin wrote 33254 -> 32837 straight back: the end of a pass whose reply was
    /// 452 pt short. The re-measure gave 33997 and the settle glided 32837 -> 33289. The reader saw 365 pt up, then
    /// 452 pt down. Here: one history row 24944, a 69 pt prompt (120 once it leaves `.latest`: +51), an 8908 pt stream,
    /// and a persisted reply of 8933 that measures 8481 until the re-measure, so 24944 + 120 + 8481 + 8908 = 42453 on
    /// the way in, 24944 + 120 + 8481 = 33545 at the swap and 24944 + 120 + 8933 = 33997 after. The viewport is the
    /// trace's: 719 pt above the composer. A following reader may only settle DOWN to the new end at the finish.
    ///
    /// DETERMINISTIC (round 7): the first version sampled after 1/120 s runloop slices and forced a layout after each,
    /// so where a slice ended inside the chain swap -> clear -> re-measure -> refresh decided which passes ran with
    /// which measure, and whether a short-lived state was sampled: 2/5 red on one build, 3/4 on the next, same numbers.
    /// Its "swap height" was read before SwiftUI had applied the swap. Here the swap is forced in one layout, each hop
    /// of deferred work is drained whole with a layout after it (the order a commit between two main-queue drains
    /// gives), and the verdict is over those layouts and every commit.
    ///
    /// THE PRECONDITION: the re-measure lands inside the settle window of the finish (`settleWindow`). A machine so slow that it
    /// lands later tests something else, so that run is thrown away and played again, three times at most; a run whose
    /// re-measure was in time is judged and never repeated.
    func testTheSwapsFirstMeasureNeverPullsAFollowingReaderUp() {
        for run in 1...3 where swapRun(run) { return }
        XCTFail("fixture precondition not met: in 3 runs the re-measure never landed within the \(Self.settleWindow) s "
            + "settle window, so this machine is too slow to judge the finish")
    }

    /// The settle window a finish really gets, in TranscriptViewController (TranscriptCollectionView.swift): the turn's
    /// end arms `armSettle(seconds: 1.0)` in `update(isGenerating:)`, then the raised `scrollToEndToken` calls
    /// `scrollToEnd(animated: false)` in the same swap, whose `armSettle(seconds: 0.5)` overwrites the later deadline.
    /// The deadline is private to the app, so the test counts from when the swap has returned: that is after the second
    /// call, so a run thrown away is late for certain. A landing just after the real deadline and within this bound is
    /// judged, and fails if the reader was left short.
    private static let settleWindow: CFTimeInterval = 0.5

    /// One replay. False: the re-measure landed after the settle window and nothing was judged. True: judged, or a
    /// fixture failure already recorded.
    private func swapRun(_ run: Int) -> Bool {
        let replyID = UUID(), historyID = UUID(), promptID = UUID()
        let history: TranscriptItem = .message(historyID), prompt: TranscriptItem = .message(promptID)
        let reply: TranscriptItem = .message(replyID)
        let stream = ReplayStream()
        let measure = FirstMeasure(short: 33997 - 33545)
        let streamInk: CGFloat = 8908, persisted: CGFloat = 8933

        func view(generating: Bool, endToken: Int) -> TranscriptView {
            TranscriptView(
                transcript: [history, prompt] + (generating ? [] : [reply]),
                tail: [],
                threadID: Self.thread,
                isGenerating: generating,
                interrupted: false,
                volatileItems: [],
                chrome: ChatChrome(bottom: ChatFadeBand(chipTop: 16, chipBottom: 60, insetHeight: 0)),
                streamingContent: generating ? AnyView(ReplayStreamView(stream: stream, hasThink: false)) : nil,
                tailCard: nil,
                tailCardKey: nil,
                anchorItem: prompt,
                scrollToEndToken: endToken,
                scrollToEndAnimated: false,
                onInterruptionChanged: { _ in },
                rowBuilder: { item in
                    switch item {
                    case reply: return AnyView(Color.clear.frame(height: measure.height(persisted)))
                    case prompt: return AnyView(Color.clear.frame(height: 69))
                    default: return AnyView(Color.clear.frame(height: 24944))
                    }
                })
        }

        let controller = UIHostingController(rootView: view(generating: true, endToken: 0))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 719))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        settle(window, nil)
        guard let collection = Self.firstCollectionView(in: window) as? PinningCollectionView,
              let transcript = collection.delegate as? TranscriptViewController else {
            XCTFail("no PinningCollectionView in the hosted transcript")
            return true
        }
        settle(window, collection, seconds: 1.7)
        for answer in Array(stride(from: CGFloat(440), through: streamInk, by: 440)) + [streamInk] {
            stream.answer = answer
            settle(window, collection)
        }
        settle(window, collection, seconds: 0.3)
        waitForGlide(collection, window)
        window.layoutIfNeeded()
        XCTAssertNil(collection.glide, "fixture: the follow is still gliding when the turn ends")
        XCTAssertLessThan(collection.distanceFromEnd, 1, "fixture: the reader is not following at the end")
        XCTAssertEqual(collection.contentSize.height, 24944 + 69 + streamInk, accuracy: 1,
                       "fixture: the cells and the stream going in (\(Int(collection.contentSize.height)))")

        let frames = Frames(collection)
        frames.opened = { measure.firstBuildAt }
        frames.full = 24944 + 120 + persisted - 60
        frames.start()
        defer { frames.stop() }

        // THE SWAP, in one layout: SwiftUI applies a new root view on its next update, which a forced layout of the
        // hosting view runs now. Never a runloop turn: the first measure's clear is already queued behind it.
        controller.rootView = view(generating: false, endToken: 1)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        var swapTurns = 0
        while transcript.isStreamingMounted, swapTurns < 50 {
            _ = CFRunLoopRunInMode(.defaultMode, 0, true)
            swapTurns += 1
        }
        guard !transcript.isStreamingMounted else {
            XCTFail("fixture: the swap never ran")
            return true
        }
        let swapReturned = CACurrentMediaTime()
        XCTAssertGreaterThan(measure.short, 0, "fixture: the first measure cleared before the swap's first pass "
            + "(\(swapTurns) runloop turns to the swap)")
        window.layoutIfNeeded()
        frames.record("swap pass")
        let swapCells = collection.cellsEnd
        let swapTallest = frames.tallest

        for hop in 1...6 {
            drainOneHop()
            window.layoutIfNeeded()
            frames.record("hop \(hop)")
        }
        // The settle's glide, frames by the display link, sampled at every commit.
        let until = Date().addingTimeInterval(1.6)
        while Date() < until { _ = CFRunLoopRunInMode(.defaultMode, 1.0 / 120, false) }
        if collection.glide != nil { waitForGlide(collection, window) }
        window.layoutIfNeeded()
        frames.record("settled")
        print("[swap] before off=\(Int(frames.before)) swap turns=\(swapTurns) tallest=\(Int(swapTallest)) "
            + "swap cells=\(Int(swapCells)) settled cells=\(Int(collection.cellsEnd)) "
            + "end=\(Int(collection.maxContentOffsetY)) lowest=\(Int(frames.lowest)) at \(frames.lowestAt)")
        print("[swap] offset writes:\n" + frames.writes.prefix(60).joined(separator: "\n"))
        let late = frames.landedAt.map { $0 - swapReturned > Self.settleWindow } ?? false
        print("[swap] run \(run): re-measure landed +\(frames.since(frames.landedAt)) s, swap returned "
            + "+\(frames.since(swapReturned)) s, settle window \(Self.settleWindow) s after it at most, judged at "
            + "+\(frames.since(CACurrentMediaTime())) s: \(late ? "too late, run not judged" : "in time")")
        // A re-measure that never landed is not "late": the assertions below say so.
        if late { return false }

        XCTAssertGreaterThan(measure.shortBuilds, 0, "fixture: the reply never measured short in the swap pass")
        XCTAssertEqual(swapTallest, 24944 + 120 + persisted - 452 + streamInk, accuracy: 60,
                       "fixture: the swap never counted the first measure with the stream's ink (trace: 42453)")
        XCTAssertEqual(swapCells, 24944 + 120 + persisted - 452, accuracy: 60,
                       "fixture: the swap pass did not lay the reply out at its first measure (trace: 33545)")
        XCTAssertEqual(collection.cellsEnd, 24944 + 120 + persisted, accuracy: 60,
                       "fixture: the re-measure never landed (trace: 33997)")
        XCTAssertGreaterThanOrEqual(frames.lowest, frames.before - 2,
            "offset moved up by \(Int(frames.before - frames.lowest)) pt at the finish (\(frames.lowestAt)): a "
            + "following reader may only settle down to the new end\n" + frames.log.joined(separator: "\n")
            + "\n" + frames.writes.prefix(30).joined(separator: "\n"))
        XCTAssertEqual(collection.contentOffset.y, collection.maxContentOffsetY, accuracy: 1,
                       "the finish did not settle on the new end")
        return true
    }

    // MARK: - The replay

    private static let thread = UUID()

    private struct Turn {
        let history: [TranscriptItem]
        let prompt: TranscriptItem
        let reply: TranscriptItem
        let replyID: UUID
        let stream: ReplayStream
        let script: Script
    }

    private func view(_ turn: Turn, generating: Bool, interrupted: Bool, card: (key: String, height: CGFloat)? = nil,
                      endToken: Int = 0, endAnimated: Bool = false) -> TranscriptView {
        let script = turn.script
        let items = turn.history + [turn.prompt] + (generating ? [] : [turn.reply])
        return TranscriptView(
            transcript: items,
            tail: [],
            threadID: Self.thread,
            isGenerating: generating,
            interrupted: interrupted,
            volatileItems: [],
            chrome: ChatChrome(bottom: ChatFadeBand(chipTop: 16, chipBottom: 60, insetHeight: 0)),
            streamingContent: generating ? AnyView(ReplayStreamView(stream: turn.stream, hasThink: script.hasThink)) : nil,
            tailCard: card.map { AnyView(Color.clear.frame(height: $0.height)) },
            tailCardKey: card?.key,
            anchorItem: turn.prompt,
            scrollToEndToken: endToken,
            scrollToEndAnimated: endAnimated,
            onInterruptionChanged: { _ in },
            rowBuilder: { [replyID = turn.replyID, prompt = turn.prompt] item in
                if item == .message(replyID) {
                    // MessageView's rule: the reasoning is drawn folded unless the reader holds it open.
                    let folded = !MessageView.DisclosureState.shared.isExpanded(replyID)
                    let last = script.last
                    var height = script.hasThink ? Size.label + (folded ? 0 : last.think) : 0
                    if last.answer > 0 { height += (script.hasThink ? Size.gap : 0) + last.answer }
                    return AnyView(Color.clear.frame(height: height + script.footer))
                }
                return AnyView(Color.clear.frame(height: item == prompt ? Size.prompt : Size.historyRow))
            })
    }

    private func replay(_ script: Script, following: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let replyID = UUID()
        let turn = Turn(history: (0..<12).map { _ in .message(UUID()) }, prompt: .message(UUID()),
                        reply: .message(replyID), replyID: replyID, stream: ReplayStream(), script: script)
        let mode = following ? "following" : "scrolled-up"
        var jumps: [String] = []

        let controller = UIHostingController(rootView: view(turn, generating: true, interrupted: false))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        settle(window, nil)
        guard let collection = Self.firstCollectionView(in: window) as? PinningCollectionView else {
            return XCTFail("no PinningCollectionView in the hosted transcript", file: file, line: line)
        }
        // Outlive the open's and the send's settle windows (1.5 s, 0.6 s): they pin `.immediate`, which outranks a
        // reader who has scrolled away.
        settle(window, collection, seconds: 1.7)

        func replyTop(streaming: Bool) -> CGFloat? {
            if streaming { return collection.cellsEnd }
            guard let path = transcriptLastMessageIndexPath(in: collection) else { return nil }
            return collection.layoutAttributesForItem(at: path)?.frame.minY
        }
        func screenY(_ point: Point, streaming: Bool, think: CGFloat, folded: Bool) -> CGFloat? {
            guard let top = replyTop(streaming: streaming),
                  let y = Self.y(point, hasThink: script.hasThink, think: think, folded: folded) else { return nil }
            return top + y - collection.contentOffset.y
        }
        func persistedFolded() -> Bool { !MessageView.DisclosureState.shared.isExpanded(replyID) }

        // The reader's eye when scrolled up: the line 600 pt below the viewport's top, parked 80 pt above the end three
        // chunks before the finish: a line of the answer, under the reasoning that folds at the hand-off. Never within `TranscriptViewport.interruptionThreshold` (50 pt) of the end: there
        // the transcript resumes the follow by design, and the Mac's first run (2026-12-16) parked readers there.
        let parkAt = max(0, script.chunks.count - 3)
        var eye: Point?
        var eyeY: CGFloat = 0

        for (index, chunk) in script.chunks.enumerated() {
            let previous = index > 0 ? script.chunks[index - 1] : Chunk(think: 0, answer: 0)
            let tracked = Self.lastLine(of: previous)
            let before = following ? screenY(tracked, streaming: true, think: previous.think, folded: false) : nil

            turn.stream.think = chunk.think
            turn.stream.answer = chunk.answer
            turn.stream.chip = chunk.chip
            settle(window, collection)

            if following, let before, let after = screenY(tracked, streaming: true, think: chunk.think, folded: false) {
                print("[replay] \(script.name) \(mode) chunk=\(index) y=\(Int(after)) off=\(Int(collection.contentOffset.y))")
                if after - before > 1 {
                    jumps.append("chunk \(index): text already drawn moved DOWN \(Int(after - before)) pt")
                }
            }
            if !following, index == parkAt {
                controller.rootView = view(turn, generating: true, interrupted: true)
                settle(window, collection)
                // Parked the way a finger parks, a distance from the band and not a fixed one: the drag cancels the
                // follow's glide, which writes where the glide was (inside the band, so the transcript clears its
                // interruption: "the reader is 0 pt from the end" on the CI simulator, 2026-12-17). The host then says the
                // reader is away again, as `llm.scrollInterrupted` does after a real drag.
                let band = TranscriptViewport.interruptionThreshold
                guard let top = replyTop(streaming: true) else {
                    return XCTFail("\(script.name): fixture: no reply to park in", file: file, line: line)
                }
                let answerTop = top + (script.hasThink ? Size.label + chunk.think + Size.gap : 0)
                // The answer's 40th point at 300 pt down, or further up if that is inside the band.
                let park = min(collection.maxContentOffsetY - (band + 150), answerTop + 40 - 300)
                guard park > -collection.adjustedContentInset.top else {
                    return XCTFail("\(script.name): fixture: too little content to park \(Int(band + 150)) pt above "
                        + "the end", file: file, line: line)
                }
                collection.delegate?.scrollViewWillBeginDragging?(collection)
                collection.contentOffset.y = park
                collection.delegate?.scrollViewDidEndDragging?(collection, willDecelerate: false)
                controller.rootView = view(turn, generating: true, interrupted: true)
                settle(window, collection)
                guard collection.distanceFromEnd > band else {
                    return XCTFail("\(script.name): fixture: the reader is \(Int(collection.distanceFromEnd)) pt from "
                        + "the end, inside the band that resumes the follow (parked at \(Int(park)), end "
                        + "\(Int(collection.maxContentOffsetY)))", file: file, line: line)
                }
                // A line of the answer on screen: 300 pt down, or the answer's first line if it starts lower.
                let eyeScreen = max(300, answerTop - collection.contentOffset.y + 40)
                guard eyeScreen < collection.bounds.height - 60 else {
                    return XCTFail("\(script.name): fixture: the answer is not on screen when parked",
                                   file: file, line: line)
                }
                let point = Point.answer(collection.contentOffset.y + eyeScreen - answerTop)
                eye = point
                eyeY = screenY(point, streaming: true, think: chunk.think, folded: false) ?? .nan
                print("[replay] \(script.name) \(mode) parked eye=\(point) at \(Int(eyeY)) "
                    + "fromEnd=\(Int(collection.distanceFromEnd))")
            } else if !following, let eye, let now = screenY(eye, streaming: true, think: chunk.think, folded: false) {
                print("[replay] \(script.name) \(mode) chunk=\(index) eye=\(Int(now)) off=\(Int(collection.contentOffset.y))")
                if abs(now - eyeY) > 1 { jumps.append("chunk \(index): the reader moved \(Int(now - eyeY)) pt") }
            }
        }

        // THE FINISH, in production's order: the hand-off, the end landing (`scrollToBottomToken`), then each card.
        let last = script.last
        let tracked = following ? Self.lastLine(of: last) : (eye ?? .above(0))
        let baseline: CGFloat? = following
            ? screenY(tracked, streaming: true, think: last.think, folded: false)
            : (eye == nil ? nil : eyeY)
        var token = 0
        var steps: [(label: String, card: (key: String, height: CGFloat)?, animated: Bool)] = [
            (label: "hand-off", card: nil, animated: false)]
        steps += script.cards.map { (label: "card \($0.key)", card: Optional($0), animated: true) }

        for (stepIndex, step) in steps.enumerated() {
            // ConversationView's landing: one end-scroll per turn, unanimated without the developer card, animated
            // once the card is in with it. A re-keyed card is followed by the card's own settle, not a new token.
            if following, (step.card == nil ? script.cards.isEmpty : step.card?.key == script.cards.first?.key) {
                token += 1
            }
            controller.rootView = view(turn, generating: false, interrupted: !following, card: step.card,
                                       endToken: token, endAnimated: step.animated)
            // NOTHING NEW BELOW, NOTHING TO RIDE: a following finish whose reply grew nothing under the answer (no
            // footer, no card) moves in the pass or not at all. A glide here is a jump with a tail (ThinkThenAnswer on
            // a 2026-12 CI run: the fold written twice, then a 615 pt glide back).
            if following, stepIndex == 0, script.footer == 0, script.cards.isEmpty {
                let until = Date().addingTimeInterval(0.5)
                while Date() < until {
                    if let glide = collection.glide {
                        jumps.append("hand-off: the finish glided \(Int(glide.from)) -> \(Int(glide.to)) "
                            + "with nothing new below the answer")
                        break
                    }
                    RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
                    window.layoutIfNeeded()
                }
            }
            // FRAME BY FRAME, with no runloop turn between frames (so the display link cannot interleave): a glide
            // that rides one way and never reverses. A second writer fighting it (a hold re-asserted on each layout
            // pass) reverses it every frame: the 0.7 s bounce between 2785 and 2911 in a 2026-12 CI trace.
            RunLoop.main.run(until: Date())
            window.layoutIfNeeded()
            if following, let first = collection.glide {
                let up = first.to >= first.from
                let clock = CACurrentMediaTime()
                var lastY = collection.contentOffset.y
                for frame in 1...180 {
                    guard collection.glide != nil else { break }
                    collection.stepGlide(at: clock + Double(frame) / 120)
                    window.layoutIfNeeded()
                    let y = collection.contentOffset.y
                    if up ? y < lastY - 0.5 : y > lastY + 0.5 {
                        jumps.append("\(step.label) frame \(frame): the glide reversed \(Int(lastY)) -> \(Int(y))")
                    }
                    lastY = y
                }
                if collection.glide != nil { jumps.append("\(step.label): still gliding after 1.5 s of frames") }
            }
            for pass in 0..<6 {
                settle(window, collection, passes: 1)
                guard let baseline else { continue }
                guard let now = screenY(tracked, streaming: false, think: last.think, folded: persistedFolded()) else {
                    jumps.append("\(step.label) pass \(pass): the line under the reader is no longer drawn")
                    continue
                }
                print("[replay] \(script.name) \(mode) \(step.label) pass=\(pass) y=\(Int(now)) "
                    + "off=\(Int(collection.contentOffset.y)) folded=\(persistedFolded())")
                let delta = now - baseline
                let allowedUp = following ? script.footer + (step.card?.height ?? 0) : 0
                if delta > 1 || delta < -allowedUp - 1 {
                    jumps.append("\(step.label) pass \(pass): the reader moved \(Int(delta)) pt")
                }
            }
            if stepIndex == 0, script.hasThink, !persistedFolded() {
                jumps.append("hand-off: the reasoning did not fold when the answer landed (Android folds it)")
            }
        }

        XCTAssertNotNil(baseline, "\(script.name) \(mode): the replay never placed the reader", file: file, line: line)
        XCTAssertTrue(jumps.isEmpty, "\(script.name) \(mode): \(jumps.count) jump(s)\n"
            + jumps.joined(separator: "\n"), file: file, line: line)
    }

    // MARK: - Driving the runloop

    /// Layout passes with real time between them: the throttled pin defers by up to 40 ms, and SwiftUI applies an
    /// observable change on the next turn of the runloop. A glide is left to the display link, which runs here (the
    /// window is key and visible): stepped by hand at the same time, the two alternate (a 2026-12 CI trace: a
    /// bounce, and a one-step snap at the end of every finish glide). If the link never fires, it is played out.
    private func settle(_ window: UIWindow, _ collection: PinningCollectionView?, passes: Int = 4,
                        seconds: TimeInterval? = nil) {
        let deadline = seconds.map { Date().addingTimeInterval($0) }
        var pass = 0
        while pass < passes || (deadline.map { Date() < $0 } ?? false) {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.045))
            if let collection { waitForGlide(collection, window) }
            pass += 1
        }
        window.layoutIfNeeded()
    }

    private func waitForGlide(_ collection: PinningCollectionView, _ window: UIWindow) {
        let deadline = Date().addingTimeInterval(1.5)
        while collection.glide != nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            window.layoutIfNeeded()
        }
        guard collection.glide != nil else { return }
        for _ in 0..<64 {
            guard let glide = collection.glide else { return }
            collection.stepGlide(at: max(glide.start, CACurrentMediaTime()) + 10)
            collection.layoutIfNeeded()
        }
    }

    private static func firstCollectionView(in view: UIView) -> UICollectionView? {
        if let collection = view as? UICollectionView { return collection }
        for sub in view.subviews {
            if let found = firstCollectionView(in: sub) { return found }
        }
        return nil
    }
}

#endif
