//
//  HardwareKeyClaimTests.swift
//  teemoonTests
//
//  2026-12-02 (the maintainer's feature notes, the audit's LOW and the maintainer's decision): with Intel's collateral
//  unreachable the hardware behind the key is unchecked, so no surface may say "verified hardware key" (A1), and the
//  binding is not intact (A2, android's e2eeBindingIntact excludes an unchecked quote). The ask stays a soft ask.
//  1.1.1 said "your message would still be sealed to the model's verified hardware key" in that state; the three
//  provenance asks that carried it were deleted in a dev commit, and these keep the phrase from coming back.
//

import Foundation
import Testing
@testable import teemoon

@Suite("No verified hardware key while the hardware is unchecked")
@MainActor
struct HardwareKeyClaimTests {

    static let phrase = "verified hardware key"

    /// PCS down (the real DCAP verifier on a fake collateral client) and GitHub down (image provenance unchecked).
    static func outageAndProvenanceUnchecked() async throws -> ConfidentialSession {
        let s = try await NoVerifiedClaimTests.pcsOutage()
        s.imageProvenance = nil
        s.provenanceInconclusive = true
        return s
    }

    /// Every user-visible string the ask, the ladder and the copied report show for this session.
    static func visibleStrings(_ s: ConfidentialSession) -> [String] {
        let surface = NoVerifiedClaimTests.surface("outage", s)
        var out = surface.strings + surface.verdict.everydayClaims.flatMap { [$0.title, $0.detail] }
        out += surface.verdict.everydayFoot.map { [$0.title, $0.detail] } ?? []
        out.append(surface.summary.shareText(verdictOk: surface.verdict.isOk, e2eeMessageCount: 1, verifiedResponseCount: 1,
                                             mismatchedResponseCount: 0))
        let live = ChatViewModel().e2eeAsk(session: s)
        out += [live.title, live.message]
        // The settle-timeout ask and the gave-up ask, as ChatViewModel asks them.
        for (pending, deadline) in [(true, false), (false, true), (false, false)] {
            let ask = E2EEAsk.make(hardFailure: s.degradeIsHardFailure, pendingAsk: pending ? .hardware : nil,
                                   softButSealed: s.softButSealed, cause: s.e2eeDegradedReason, deadlinePassed: deadline)
            out += [ask.title, ask.message]
        }
        if let reason = s.e2eeDegradedReason { out.append(reason) }
        return out
    }

    // MARK: - A1

    @Test func noAskLadderOrReportSaysVerifiedHardwareKeyInTheOutage() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = try await Self.outageAndProvenanceUnchecked()
            #expect(s.dcapVerification?.hasUnchecked == true, "precondition: Intel couldn't be asked")
            for state in [s, try await NoVerifiedClaimTests.pcsOutage()] {
                for text in Self.visibleStrings(state) {
                    #expect(!text.lowercased().contains(Self.phrase), "\(text)")
                }
            }
        }
    }

    /// Source-absent: the phrase is in no app source (behavior-ledger rule, android's ProvenanceAskClaimTest).
    @Test func thePhraseIsAbsentFromTheAppSources() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(component: "teemoon")
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            #expect(files.count > 100, "did not find the app sources at \(root.path)")
            var offenders: [String] = []
            for file in files {
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                for (i, line) in lines.enumerated() where line.lowercased().contains(Self.phrase) {
                    offenders.append("\(file.lastPathComponent):\(i + 1)")
                }
            }
            #expect(offenders.isEmpty, "\"\(Self.phrase)\" is back → \(offenders)")
        }
    }

    // MARK: - A2

    /// A quote Intel couldn't check binds nothing: the binding is not intact while DCAP is unchecked.
    @Test func anUncheckedQuoteIsNotAnIntactBinding() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let healthy = NoVerifiedClaimTests.healthy()
            #expect(healthy.e2eeBindingIntact, "precondition: the healthy baseline's binding is intact")
            let outage = try await NoVerifiedClaimTests.pcsOutage()
            #expect(outage.dcapVerification?.hasUnchecked == true)
            #expect(!outage.e2eeBindingIntact, "DCAP unchecked: the key isn't bound to verified hardware")
            let both = try await Self.outageAndProvenanceUnchecked()
            #expect(!both.e2eeBindingIntact)
        }
    }

    /// The outage still asks softly: sealed, "send sealed anyway" offered, never the red block.
    @Test func theOutageStaysASoftAsk() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for s in [try await NoVerifiedClaimTests.pcsOutage(), try await Self.outageAndProvenanceUnchecked()] {
                #expect(!s.degradeIsHardFailure)
                #expect(s.sendPolicy == .confirm)
                #expect(s.softButSealed)
                let ask = ChatViewModel().e2eeAsk(session: s)
                #expect(ask.choices.contains(.sendSealedUnconfirmed), "\(ask.title): \(ask.choices)")
                let verdict = NoVerifiedClaimTests.surface("outage", s).verdict
                #expect(verdict.sendPolicy == .confirm)
                #expect(verdict.chipMode == .softDegrade)
            }
        }
    }
}
