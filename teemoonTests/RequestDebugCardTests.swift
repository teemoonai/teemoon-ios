//
//  RequestDebugCardTests.swift
//  teemoonTests
//
//  the maintainer's iPhone (pm 2026-11-30 13:28, evidence/1.2.0-ui/ios/maintainer-phone/2026-11-30_1328_debug-twice.png): "Bug debug
//  shows twice". The title request drew a second full card under the turn's, and it claimed "gen 0.0s · 11tok ·
//  4114tok/s": all 11 tokens came in one chunk, and 10 tokens over a few milliseconds is no rate. The title request is
//  now one collapsed row at the bottom of the turn's card, and no rate is printed over a window under 0.1 s.
//

import Foundation
import Testing
@testable import teemoon

@Suite("The request card")
struct RequestDebugCardTests {
    private func info(total: TimeInterval?, ttft: TimeInterval?, tokens: Int?) -> LastRequestDebugInfo {
        LastRequestDebugInfo(providerName: "fireworks", url: nil, requestHeaders: nil, requestBodyJSON: nil,
                             responseBody: nil, toolCalls: [], threadID: UUID(), totalDuration: total,
                             timeToFirstToken: ttft, outputTokens: tokens, isE2EEActive: false, teeVerification: nil)
    }

    /// The title request on the maintainer's phone: 0.5 s, first token at 0.497 s, 11 tokens in one chunk.
    @Test func oneChunkPrintsNoRate() {
        let title = info(total: 0.5, ttft: 0.4973, tokens: 11)
        #expect(title.tokensPerSecond == nil)
        #expect(title.timingLine?.contains("tok/s") == false)
        #expect(title.timingLine?.contains("11tok") == true)
    }

    @Test func aShortButRealWindowStillHasARate() {
        let short = info(total: 0.7, ttft: 0.5, tokens: 11)
        #expect(short.tokensPerSecond.map { abs($0 - 50) < 0.01 } == true)
    }

    @Test func theTurnsRateIsUnchanged() {
        #expect(info(total: 3.5, ttft: 0.6, tokens: 462).timingLine?.hasSuffix("tok/s") == true)
    }

    /// The row's closed face: the existing words "title request", its time and its tokens.
    @Test func theTitleRowSaysWhatItIs() {
        #expect(TitleRequestDebugRow.summary(info(total: 0.5, ttft: 0.4973, tokens: 11)) == "title request · 0.5s · 11tok")
        #expect(TitleRequestDebugRow.summary(info(total: nil, ttft: nil, tokens: nil)) == "title request")
    }
}
