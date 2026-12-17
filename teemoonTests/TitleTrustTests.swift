//
//  TitleTrustTests.swift
//  teemoonTests
//
//  The chat title's verdict comes from the title block's own inputs and never reads greener than the session: a
//  degraded or hard-failed session never reads verified, a reply-signature mismatch reads as one.
//

import Foundation
import Testing
@testable import teemoon

struct TitleTrustTests {
    @Test func theTitleReadsTheSessionsVerdict() {
        #expect(TitleTrust.chipMode(state: .degraded, provider: nil, isHardFailure: false, hardwareUnconfirmedButSealed: false,
                                    mismatchCount: 0) != .verified)
        #expect(TitleTrust.chipMode(state: .degraded, provider: nil, isHardFailure: true, hardwareUnconfirmedButSealed: false,
                                    mismatchCount: 0) == .hardBlock)
        #expect(TitleTrust.chipMode(state: .ok, provider: nil, isHardFailure: false, hardwareUnconfirmedButSealed: false,
                                    mismatchCount: 1) == .mismatch)
        #expect(TitleTrust.chipMode(state: .verifying, provider: nil, isHardFailure: false, hardwareUnconfirmedButSealed: false,
                                    mismatchCount: 0) == .verifying)
    }
}
