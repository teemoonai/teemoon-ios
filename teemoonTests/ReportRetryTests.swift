//
//  ReportRetryTests.swift
//  teemoonTests
//
//  protects: a throttled near.ai report is asked for once more, never in a loop, and never past near.ai's own word.
//

import Foundation
import Testing
@testable import teemoon

/// near.ai's report fetches: 408, 425 and 429 are asked once more, after the server's own wait when it fits.
@Suite("near.ai report retries on 408/425/429")
struct ReportRetryTests {
    static func answer(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://cloud-api.near.ai/v1/attestation/report")!, statusCode: status, httpVersion: nil,
                        headerFields: headers)!
    }

    @Test func onlyOnceAndOnlyForThrottlingStatuses() {
        for status in [408, 425, 429] {
            var retry = ReportRetry()
            let took0 = retry.takes(Self.answer(status, ["Retry-After": "2"]))
            #expect(took0, "\(status)")
            #expect(retry.wait(orBackoff: .seconds(1)) == .seconds(2))
            let took1 = retry.takes(Self.answer(status, ["Retry-After": "2"]))
            #expect(!took1, "never a second time")
        }
        for status in [400, 401, 403, 404, 500, 200] {
            var retry = ReportRetry()
            let took2 = retry.takes(Self.answer(status))
            #expect(!took2, "\(status)")
        }
    }

    @Test func theWaitIsTheServersOwnWhenItFits() {
        var ms = ReportRetry()
        let took3 = ms.takes(Self.answer(429, ["Retry-After-Ms": "1500", "Retry-After": "9"]))
        #expect(took3)
        #expect(ms.wait(orBackoff: .seconds(1)) == .milliseconds(1500))
        var none = ReportRetry()
        let took4 = none.takes(Self.answer(429))
        #expect(took4)
        #expect(none.wait(orBackoff: .seconds(2)) == .seconds(2), "no header: the leg's own backoff")
        var long = ReportRetry()
        let took5 = long.takes(Self.answer(429, ["Retry-After": "30"]))
        #expect(!took5, "past 10 s it stays final")
        var refused = ReportRetry()
        let took6 = refused.takes(Self.answer(429, ["x-should-retry": "false"]))
        #expect(!took6)
    }
}
