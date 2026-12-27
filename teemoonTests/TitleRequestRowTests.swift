import Foundation
import Testing
@testable import teemoon

/// The maintainer 2026-12-01 (via review): the developer card showed the "title request" row on later turns too — "i dont think
/// this should be the case". The card read the thread's title request; the row belongs to the turn that fired it.
struct TitleRequestRowTests {
    @Test func aThreeTurnChatShowsTheTitleRowOnTurnOnesCardOnly() {
        let thread = UUID()
        let replies = [UUID(), UUID(), UUID()]
        let info = LastRequestDebugInfo(providerName: "fake", url: nil, requestHeaders: nil, requestBodyJSON: nil,
                                        responseBody: "louvre visit", toolCalls: [], threadID: thread,
                                        totalDuration: nil, timeToFirstToken: nil, outputTokens: nil,
                                        isE2EEActive: false, teeVerification: nil)
        let title = TitleRequestDebug(replyID: replies[0], info: info)
        #expect(title.row(forTurnEndingWith: replies[0])?.responseBody == "louvre visit")
        #expect(title.row(forTurnEndingWith: replies[1]) == nil, "turn 2's card")
        #expect(title.row(forTurnEndingWith: replies[2]) == nil, "turn 3's card")
        #expect(title.row(forTurnEndingWith: nil) == nil)
    }
}
