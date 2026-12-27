//
//  TranscriptStreamInkTests.swift
//  teemoonTests
//
//  protects: : the reader doesn't move while a reply streams or finishes. The policies under the fix; the
//  transcript-level proof is StreamJumpReplayTests.
//

#if os(iOS)

import Foundation
import Testing
@testable import teemoon

@Suite("The live reply's counted ink")
struct TranscriptStreamInkTests {
    @Test func theChipLeavingIsHeldUntilTextFillsItsSlot() {
        var ink = TranscriptStreamInk()
        ink.beginTurn()
        let counted = ([528, 561, 550, 572] as [CGFloat]).map { ink.measure($0) }
        // The chip mounts (new ink, followed); text replaces it (held: the follow does not go back); text passes it.
        #expect(counted == [528, 561, 561, 572])
    }

    @Test func aLargeShrinkIsRealContentAndPasses() {
        var ink = TranscriptStreamInk()
        ink.beginTurn()
        _ = ink.measure(1_400)
        let folded = ink.measure(700)
        #expect(folded == 700, "the reader folded the reasoning")
    }

    @Test func theHandoffReservesOnlyASmallShortfall() {
        var ink = TranscriptStreamInk()
        ink.beginTurn()
        _ = ink.measure(993)
        ink.endTurn()
        #expect(ink.reserve(inkBelowReplyTop: 978) == 15, "the chip that waited for [DONE], less the footer")
        #expect(ink.reserve(inkBelowReplyTop: 1_278) == 0, "the card is in: nothing to reserve")
        #expect(ink.reserve(inkBelowReplyTop: 400) == 0, "a fold is content, not slack")
        ink.fold = 132
        #expect(ink.reserve(inkBelowReplyTop: 846) == 15, "the fold is taken off before the shortfall")
        ink.beginTurn()
        #expect(ink.reserve(inkBelowReplyTop: 978) == 0, "the next send ends it")
    }
}

@Suite("The hand-off hold's anchor")
struct TranscriptHandoffAnchorTests {
    private let prompt = TranscriptItem.message(UUID())
    private let reply = TranscriptItem.message(UUID())
    private let history = TranscriptItem.message(UUID())

    @Test func aReaderInTheStreamFollowsTheReplysTopWhenARowAboveReEstimates() {
        let anchor = TranscriptHandoffAnchor.capture(offset: 3_000, viewport: 852, eyeY: 3_400, cellsEnd: 2_675, latest: prompt,
                                                     rows: [(prompt, 2_600, 2_675)])
        // Before the apply the stream still starts at the cells' end.
        #expect(anchor.offset(cellsEnd: 2_675, latest: (prompt, 2_600), rowMinY: { _ in nil }) == 3_000)
        // The prompt left `.latest` and came back at the 120 pt estimate: the reply starts 45 pt lower.
        #expect(anchor.offset(cellsEnd: 4_000, latest: (reply, 2_720), rowMinY: { _ in nil }) == 3_045)
    }

    @Test func theFoldComesOffAboveAReaderInTheAnswer() {
        // The viewport starts 325 pt into the reply and reaches 1,177 pt into it: the answer is on screen.
        let inAnswer = TranscriptHandoffAnchor.capture(offset: 3_000, viewport: 852, eyeY: 3_400, cellsEnd: 2_675,
                                                       latest: prompt, rows: [])
        #expect(inAnswer.offset(cellsEnd: 4_000, latest: (reply, 2_675), fold: 660, rowMinY: { _ in nil }) == 2_340)
        // Only the reasoning was on screen (it all folds): the reply's top comes to the viewport's top.
        #expect(TranscriptHandoffAnchor.shift(fold: 2_000, topInReply: 325, bottomInReply: 1_177,
                                                   eyeInReply: 751) == 325)
        // The viewport began above the reply and the eye is in the reasoning: the reply's top stays.
        #expect(TranscriptHandoffAnchor.shift(fold: 660, topInReply: -100, bottomInReply: 752, eyeInReply: 326) == 0)
        // The same viewport with the eye in the answer: the fold comes off above it.
        #expect(TranscriptHandoffAnchor.shift(fold: 132, topInReply: -92, bottomInReply: 760, eyeInReply: 334) == 132)
    }

    @Test func theFoldComesOffAboveAnEyeInTheAnswerWhenThePromptIsStillOnScreen() {
        // StreamJumpReplayTests' scrolled-up FinishExtras (a 2026-12 CI run, 18 jumps of -132 pt): parked 92 pt
        // above the reply, so the prompt is on screen; the hold's eye (the viewport's middle) is 334 pt into the reply,
        // under a 132 pt reasoning. The reasoning folds above the eye: the eye's line stays, the prompt goes up.
        let anchor = TranscriptHandoffAnchor.capture(offset: 2_383, viewport: 852, eyeY: 2_809, cellsEnd: 2_475,
                                                     latest: prompt, rows: [])
        #expect(anchor.offset(cellsEnd: 3_400, latest: (reply, 2_475), fold: 132, rowMinY: { _ in nil }) == 2_251)
        // The same viewport with the eye still in the reasoning keeps the reply's top: that line is gone either way.
        let inReasoning = TranscriptHandoffAnchor.capture(offset: 2_383, viewport: 852, eyeY: 2_809, cellsEnd: 2_475,
                                                          latest: prompt, rows: [])
        #expect(inReasoning.offset(cellsEnd: 3_400, latest: (reply, 2_475), fold: 660, rowMinY: { _ in nil }) == 2_383)
    }

    @Test func aReaderInHistoryKeepsTheirRow() {
        let anchor = TranscriptHandoffAnchor.capture(offset: 800, viewport: 852, eyeY: 1_226, cellsEnd: 2_675, latest: prompt,
                                                     rows: [(history, 1_200, 1_400)])
        #expect(anchor == .row(history, topFromOffset: 400))
        #expect(anchor.offset(cellsEnd: 4_000, latest: (reply, 2_720), rowMinY: { $0 == history ? 1_240 : nil }) == 840)
        #expect(anchor.offset(cellsEnd: 4_000, latest: nil, rowMinY: { _ in nil }) == nil, "row gone: absolute hold")
    }
}

@Suite("UIKit's copy of the content size")
struct TranscriptCachedInkTests {
    /// The end a short copy gives, for a viewport whose true end is `end` with `truth` of content.
    private func endOf(_ copy: CGFloat, truth: CGFloat, end: CGFloat) -> CGFloat { copy + end - truth }

    @Test func aSizeUIKitReAppliesKeepsTheInkStreamedSinceItsLastRead() {
        // A CI trace (2026-12, item 7): the layout last read at turn start, the stream the bare label (20 pt).
        var copy = TranscriptCachedInk()
        copy.read(height: 2_495, ink: 20)
        #expect(copy.height(uikit: 2_495, ink: 700) == 3_175, "the copy's cells plus the ink now")
        #expect(copy.shortCopies(ink: 700).map { endOf($0, truth: 3_175, end: 2_437) } == [1_757],
                "the end UIKit clamped to")
        copy.read(height: 3_175, ink: 700)
        #expect(copy.height(uikit: 3_175, ink: 700) == 3_175, "a fresh read is left alone")
        #expect(!copy.shortCopies(ink: 700).contains(3_175), "and its end is never refused")
    }

    @Test func aReadUIKitDidNotApplyLeavesTheCopyItDidApplyCorrected() {
        // A 2026-12 hosted run: told 2915 with 440 pt of stream, then UIKit read 3355 with 880 pt, then the
        // 2915 copy was applied. Keyed on the latest read, the swap gave 2915 back (440 pt short).
        var copy = TranscriptCachedInk()
        copy.read(height: 2_495, ink: 20)
        copy.read(height: 2_915, ink: 440)
        copy.read(height: 3_355, ink: 880)
        #expect(copy.height(uikit: 2_915, ink: 880) == 3_355)
        #expect(copy.height(uikit: 2_495, ink: 880) == 3_355, "the turn start's copy too")
        #expect(copy.shortCopies(ink: 880).map { endOf($0, truth: 3_355, end: 2_617) } == [1_757, 2_177])
    }

    @Test func aHeightNoReadGaveSwapsTheLatestReadsInk() {
        var copy = TranscriptCachedInk()
        copy.read(height: 2_495, ink: 20)
        #expect(copy.height(uikit: 2_600, ink: 700) == 3_280)
        #expect(TranscriptCachedInk().height(uikit: 2_600, ink: 0) == 2_600, "no read: UIKit's own")
    }

    @Test func aCopyLongerThanTheInkRefusesNothing() {
        // At the hand-off the layout last read the stream (993 pt) and the ink is the card's (0): UIKit's end is past
        // ours, and a clamp to the true end is UIKit's to make.
        var copy = TranscriptCachedInk()
        copy.read(height: 4_359, ink: 993)
        #expect(copy.shortCopies(ink: 0).isEmpty)
        #expect(copy.height(uikit: 4_359, ink: 0) == 3_366)
    }

    @Test func theTurnStartsCopyOutlivesAStreamOfReads() {
        var copy = TranscriptCachedInk()
        copy.read(height: 2_495, ink: 20)
        for step in 1..<TranscriptCachedInk.kept { copy.read(height: 2_495 + CGFloat(step), ink: 20 + CGFloat(step)) }
        #expect(copy.height(uikit: 2_495, ink: 700) == 3_175)
        copy.read(height: 9_999, ink: 1)
        #expect(copy.reads.count == TranscriptCachedInk.kept, "bounded")
    }
}

@Suite("A touch leaving the end")
struct TranscriptScrollAwayTests {
    @Test func aTapNeverLatchesWhateverMovedTheOffsetUnderIt() {
        #expect(!TranscriptScrollAway.finger(travel: 0).latches)
        #expect(!TranscriptScrollAway.still.latches)
    }

    @Test func aNudgeUnderTheThresholdNeverLatches() {
        // LongThreadStreamingUITests' nudge: about 30 pt, held, released at rest.
        #expect(!TranscriptScrollAway.finger(travel: 30).latches)
        #expect(!TranscriptScrollAway.finger(travel: 50).latches)
        #expect(!TranscriptScrollAway.momentum(towardHistory: false, travel: 700).latches,
                "a bounce or a clamp after a release at rest is not the reader leaving")
    }

    @Test func aDragOrAFlingIntoTheHistoryLatches() {
        #expect(TranscriptScrollAway.finger(travel: 51).latches)
        #expect(TranscriptScrollAway.momentum(towardHistory: true, travel: 51).latches)
        #expect(!TranscriptScrollAway.momentum(towardHistory: true, travel: 50).latches)
    }
}

@Suite("Transcript signposts")
struct TranscriptSignpostsTests {
    @Test func negativeNumbersPrintSigned() {
        #expect(TranscriptSignposts.number(-87) == "-87")
        #expect(TranscriptSignposts.number(-87.9) == "-87")
        #expect(TranscriptSignposts.number(2_643) == "2643")
        #expect(TranscriptSignposts.number(.nan) == "nan")
    }
}

@Suite("The reply's reasoning disclosure")
@MainActor struct ReplyDisclosureTests {
    @Test func aFinishedReplyStartsFoldedUnlessTheReaderOpenedIt() {
        let id = UUID()
        #expect(ReplyDisclosure.startsCollapsed(id, isLLMRunning: false), "folded when the answer lands")
        let open = ReplyDisclosure.whileOpen(id) { ReplyDisclosure.startsCollapsed(id, isLLMRunning: false) }
        #expect(!open, "measured open for the fold's height")
        #expect(ReplyDisclosure.startsCollapsed(id, isLLMRunning: false), "and the reader's disclosure back")
        MessageView.DisclosureState.shared.setExpanded(id, true)
        #expect(!ReplyDisclosure.startsCollapsed(id, isLLMRunning: false), "the reader opened it")
        ReplyDisclosure.whileOpen(id) {}
        #expect(!ReplyDisclosure.startsCollapsed(id, isLLMRunning: false), "still open after the measure")
    }

    @Test func theReplyBeingWrittenStartsOpen() {
        #expect(!ReplyDisclosure.startsCollapsed(UUID(), isLLMRunning: true))
    }
}

#endif
