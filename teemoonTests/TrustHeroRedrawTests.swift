//
//  TrustHeroRedrawTests.swift
//  teemoonTests
//
//  protects:, the send lagging on near.ai on every turn, worse on the first (the maintainer's report, 2026-12-23):
//  near.ai's title block re-scanned the attested compose YAML at every chat redraw, about 45 ms a pass on the
//  simulator, and a send redraws the chat two or three times. Counts, not times: the same attested documents are
//  scanned once, and a changed document is scanned again.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Trust hero — one compose scan per attested document")
struct TrustHeroRedrawTests {

    private static func compose() throws -> String {
        String(decoding: try TestFixture.data("glm53flash_canary_compose.yaml"), as: UTF8.self) + "\n# \(UUID())\n"
    }

    @Test func aPureAnswerIsComputedOncePerInputAndAgainForAnother() {
        let answers = LastAnswers<String, Int>(capacity: 2)
        var runs = 0
        for _ in 0..<30 { #expect(answers.answer(for: "a") { runs += 1; return 1 } == 1) }
        #expect(runs == 1)
        #expect(answers.answer(for: "b") { runs += 1; return 2 } == 2)
        #expect(runs == 2)
        _ = answers.answer(for: "c") { runs += 1; return 3 }
        #expect(answers.kept(for: "a") == nil, "kept more than its capacity")
        #expect(answers.answer(for: "a") { runs += 1; return 1 } == 1)
        #expect(runs == 4)
    }

    @Test func theTitleBlocksScanIsKeptForTheSameDocuments() throws {
        let inner = try Self.compose()
        let first = PlaintextExposure.analyze(innerComposeYAML: inner, outerComposeYAML: nil)
        // The key: the two documents, and whether the first is only its beginning.
        #expect(PlaintextExposure.lastAnalyses.kept(for: [ExactText(inner), ExactText(nil), ExactText(nil)]) == first)
        #expect(!first.touchers.isEmpty)
        #expect(PlaintextExposure.lastAnalyses.kept(for: [ExactText(inner + " "), ExactText(nil), ExactText(nil)]) == nil, "kept for other bytes")
        #expect(PlaintextExposure.lastAnalyses.kept(for: [ExactText(inner), ExactText(nil), ExactText("cut")]) == nil, "a whole file's scan kept for a cut one")
    }

    /// protects: the review of 2026-12-23 (the kept scan's key). Keyed by String, two documents that differ only in
    /// how an accented letter is encoded shared one kept scan: Swift's `==` calls them equal. The key is the bytes.
    @Test func aDocumentWithOtherBytesNeverGetsAnothersKeptScan() {
        let composed = "# caf\u{E9}\nservices: {}\n", decomposed = "# cafe\u{301}\nservices: {}\n"
        #expect(composed == decomposed, "the control: Swift compares these equal")
        #expect(ExactText(composed) != ExactText(decomposed))
        #expect(ExactText(composed) == ExactText("# caf\u{E9}\nservices: {}\n"))
        #expect(ExactText(nil) == ExactText(nil))
        #expect(ExactText(nil) != ExactText(""))
        let answers = LastAnswers<[ExactText], Int>()
        var runs = 0
        _ = answers.answer(for: [ExactText(composed), ExactText(nil)]) { runs += 1; return 1 }
        #expect(answers.answer(for: [ExactText(decomposed), ExactText(nil)]) { runs += 1; return 2 } == 2)
        #expect(runs == 2, "the second document was answered with the first one's scan")
    }

    @Test func theEngineBuildCheckIsKeptPerManifest() throws {
        let inner = try Self.compose()
        let first = ProvenanceService.hasInEnclaveEngineBuild(inManifest: inner)
        #expect(ProvenanceService.lastEngineBuildAnswers.kept(for: ExactText(inner)) == first)
    }
}
