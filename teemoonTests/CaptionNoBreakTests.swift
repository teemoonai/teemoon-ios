import Testing
@testable import teemoon

/// "end-to-end" never breaks across the pill's two caption lines (pm 2026-12-05: U+2011, same visible text).
@MainActor
struct CaptionNoBreakTests {
    @Test func theDrawnCaptionKeepsEndToEndWhole() {
        let drawn = TrustVerdict.drawn("not end-to-end encrypted")
        #expect(drawn == "not end\u{2011}to\u{2011}end encrypted")
        #expect(!drawn.contains("end-to"))
    }

    @Test func everyChipCaptionKeepsEndToEndWhole() {
        for mode in TrustChipMode.allCases {
            for state in [AttestationState.ok, .degraded, .verifying, .none] {
                for sealed in [false, true] {
                    let drawn = TrustVerdict.drawn(TrustVerdict.chipCaption(mode: mode, state: state,
                                                                            hardwareUnconfirmedButSealed: sealed))
                    #expect(!drawn.contains("-to-") && !drawn.contains("end-to") && !drawn.contains("to-end"), "\(drawn)")
                }
            }
        }
    }
}
