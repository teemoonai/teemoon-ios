import Testing
import SwiftUI
@testable import teemoon

/// The maintainer 2026-12-01 (via review): "i thought it used to be the same" — the model chip read in mono while the rest of the
/// composer used the body face. The chip takes the web chip's face and size in every look; mono is for debug readouts.
struct WhereChipTypeTests {
    @Test(arguments: [false, true])
    func theModelChipUsesTheBodyFaceLikeTheWebChip(lift: Bool) {
        #expect(WhereChipType.design(lift: lift) == .default)
        #expect(WhereChipType.size(lift: lift) == 14)
        #expect(WhereChipType.nameWeight(lift: lift) == .semibold)
    }
}
