//
//  TranscriptReflowAnchorTests.swift
//  teemoonTests
//
//  The theme change's bottom anchor and its pass-counted hold (the hosted checks: JumpCharacterChatTests,
//  testHoveringAThemeWithAnotherFontKeepsTheTranscriptsBottom).
//

#if os(iOS)

import XCTest
@testable import teemoon

final class TranscriptReflowAnchorTests: XCTestCase {
    private let a = TranscriptItem.message(UUID()), b = TranscriptItem.message(UUID())

    func testAtTheEndTheContentsEndIsKept() {
        let anchor = TranscriptReflowAnchor.capture(contentHeight: 4000, offset: 3300, distanceFromEnd: 0.4,
                                                    viewportBottom: 4000, rows: [(a, 3900)])
        XCTAssertEqual(anchor, .end(fromEnd: 700))
        XCTAssertEqual(anchor?.offset(contentHeight: 4250, rowMaxY: { _ in nil }), 3550)
    }

    func testScrolledUpTheRowNearestTheBottomIsKept() {
        let anchor = TranscriptReflowAnchor.capture(contentHeight: 5000, offset: 2000, distanceFromEnd: 2300,
                                                    viewportBottom: 2700, rows: [(a, 2100), (b, 2650)])
        XCTAssertEqual(anchor, .row(b, bottomFromOffset: 650))
        XCTAssertEqual(anchor?.offset(contentHeight: 5400, rowMaxY: { $0 == self.b ? 2780 : nil }), 2130)
        XCTAssertNil(anchor?.offset(contentHeight: 5400, rowMaxY: { _ in nil }), "a row that is gone moves nothing")
    }

    /// The first pass after a reconfigure still has the old height; the hold outlives it, the change, and lets go two
    /// steady passes after.
    func testTheHoldEndsTwoSteadyPassesAfterTheHeightChanges() {
        var hold = TranscriptReflowHold(anchor: .end(fromEnd: 700))
        XCTAssertEqual([4000, 4000, 4000, 4250, 4250, 4250].map { hold.pass(contentHeight: $0) },
                       [true, true, true, true, true, false])
    }

    func testAHeightThatNeverChangesLetsGoAfterTheQuietPasses() {
        var hold = TranscriptReflowHold(anchor: .end(fromEnd: 700))
        XCTAssertEqual((0..<5).map { _ in hold.pass(contentHeight: 4000) }, [true, true, true, true, false])
    }

    func testASecondChangeStartsTheCountOver() {
        var hold = TranscriptReflowHold(anchor: .end(fromEnd: 700))
        _ = hold.pass(contentHeight: 4000); _ = hold.pass(contentHeight: 4250); _ = hold.pass(contentHeight: 4250)
        hold.rearm()
        XCTAssertEqual([4250, 4250, 4000, 4000, 4000].map { hold.pass(contentHeight: $0) }, [true, true, true, true, false])
        XCTAssertEqual(hold.anchor, .end(fromEnd: 700), "the first capture stays")
    }
}

#endif
