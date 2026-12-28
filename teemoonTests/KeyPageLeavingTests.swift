//
//  KeyPageLeavingTests.swift
//  teemoonTests
//
//  protects: what `ReadsKeyScreen` takes as "the app was left". The four screens that draw a key are walked by
//  KeyPageMaskingUITests: a hosted window's accessibility tree has no SwiftUI elements, so they can't be here.
//

#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import teemoon

@MainActor
final class KeyPageLeavingTests: XCTestCase {
    /// `.inactive` is the app switcher's picture.
    func testOnlyActiveIsInFront() {
        XCTAssertTrue(ReadsKeyScreen.isActive(.active))
        XCTAssertFalse(ReadsKeyScreen.isActive(.inactive))
        XCTAssertFalse(ReadsKeyScreen.isActive(.background))
    }

    func testAScenesDepartureIsHeard() {
        let center = NotificationCenter(), departures = KeyDepartures(center: center)
        center.post(name: UIScene.willDeactivateNotification, object: nil)
        XCTAssertEqual(departures.count, 1)
    }
}
#endif
