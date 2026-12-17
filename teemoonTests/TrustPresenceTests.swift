//
//  TrustPresenceTests.swift
//  teemoonTests
//
//  The jump character hides while any trust surface is up (the trust sheet, the incident sheet) and comes back when
//  the last one closes, and only then. SwiftUI does not pair onAppear/onDisappear one to one: a sheet presented from
//  inside a sheet re-fires the presenter's onAppear when it closes, and a swipe-down can deliver onDisappear twice.
//  The old bookkeeping (`count += 1` on appear, `count = max(0, count - 1)` on disappear, no identity) then left the
//  count wrong both ways: stuck above zero (character hidden on a bare chat), or taken to zero by a surface that was
//  already gone (character drawn over a trust screen still up). Each test is one such sequence.
//

import XCTest
@testable import teemoon

final class TrustPresenceTests: XCTestCase {
    /// The trust ladder opens a sheet of its own (encrypted-model picker, near.ai key form); closing it re-fires the
    /// ladder's onAppear. One ladder, one hold: closing the ladder brings the character back.
    func testNestedSheetReFiringTheLaddersAppearDoesNotStrandTheCharacter() {
        let presence = TrustPresence()
        var ladder = TrustSurfaceSlot()
        ladder.appeared(in: presence)
        ladder.appeared(in: presence)  // the nested picker closed
        XCTAssertEqual(presence.count, 1, "one ladder up counts once")
        ladder.disappeared(in: presence)
        XCTAssertEqual(presence.count, 0, "the ladder closed and the character stayed hidden")
    }

    /// The incident sheet over the trust ladder: the ladder holds until it closes itself, whatever order they go in.
    func testNestedSurfacesHoldUntilTheLastCloses() {
        let presence = TrustPresence()
        var ladder = TrustSurfaceSlot(), incident = TrustSurfaceSlot()
        ladder.appeared(in: presence)
        incident.appeared(in: presence)
        ladder.disappeared(in: presence)
        XCTAssertEqual(presence.count, 1, "the incident sheet is still up")
        incident.disappeared(in: presence)
        XCTAssertEqual(presence.count, 0)
    }

    /// A swipe-down on the ladder delivers its onDisappear twice while the incident sheet is still up: the second must
    /// not take the incident sheet's hold.
    func testSwipeDismissFiringDisappearTwiceKeepsTheOtherSurfaceUp() {
        let presence = TrustPresence()
        var ladder = TrustSurfaceSlot(), incident = TrustSurfaceSlot()
        ladder.appeared(in: presence)
        incident.appeared(in: presence)
        ladder.disappeared(in: presence)  // the swipe
        ladder.disappeared(in: presence)  // the teardown
        XCTAssertEqual(presence.count, 1, "the character came back over the incident sheet")
        incident.disappeared(in: presence)
        XCTAssertEqual(presence.count, 0)
    }

    /// A swipe-down started and let go: disappear then appear again. Still up; the real close then brings it back.
    func testCancelledSwipeReholdsAndTheRealCloseReleases() {
        let presence = TrustPresence()
        var ladder = TrustSurfaceSlot()
        ladder.appeared(in: presence)
        ladder.disappeared(in: presence)
        ladder.appeared(in: presence)
        XCTAssertEqual(presence.count, 1)
        ladder.disappeared(in: presence)
        XCTAssertEqual(presence.count, 0)
    }

    /// Dismissing one token twice is a no-op the second time.
    func testDismissingATokenTwiceIsANoOp() {
        let presence = TrustPresence()
        let ladder = presence.present(), incident = presence.present()
        presence.dismiss(ladder)
        presence.dismiss(ladder)
        XCTAssertEqual(presence.count, 1, "the second dismiss took the incident sheet's hold")
        presence.dismiss(incident)
        XCTAssertEqual(presence.count, 0)
    }

    /// An onDisappear with no onAppear before it (or a nil token) releases nothing.
    func testDismissWithoutPresentIsANoOp() {
        let presence = TrustPresence()
        let incident = presence.present()
        var stray = TrustSurfaceSlot()
        stray.disappeared(in: presence)
        presence.dismiss(nil)
        XCTAssertEqual(presence.count, 1, "a dismiss with no present took another surface's hold")
        presence.dismiss(incident)
        XCTAssertEqual(presence.count, 0)
    }
}
