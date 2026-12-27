//
//  TrustPageErrorsTests.swift
//  teemoonTests
//
//  protects: the trust page says the error of near.ai's SDK behind a failed check in the words conformance/sdkerrors.json holds for
//  both apps, shows it under the row it belongs to, and shows none on a page whose checks all passed. The errors move no verdict
//  and no send. (The table over every code and detail runs in Packages/NearAITrust, NearFailureTests.)
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@MainActor
@Suite("The SDK's errors on the trust page", .serialized)
struct TrustPageErrorsTests {
    private struct Kit: Decodable {
        struct Words: Decodable { let text: String?, ios: String? }
        let sentences: [String: Words]
    }

    @Test func everySentenceSaysTheKitsWords() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let kit = try JSONDecoder().decode(Kit.self, from: Data(contentsOf: root.appendingPathComponent("conformance/sdkerrors.json")))
        #expect(Set(kit.sentences.keys) == Set(NearFailure.Sentence.allCases.map(\.rawValue)))
        for sentence in NearFailure.Sentence.allCases {
            let words = try #require(kit.sentences[sentence.rawValue])
            #expect(NearFailureCopy.text(sentence) == words.text ?? words.ios, "\(sentence)")
        }
    }

    private static func entry(_ sentence: NearFailure.Sentence, unfinished: Bool) -> NearFailureEntry {
        NearFailureEntry(NearFailure(teemoons: "x", sentence: sentence, isUnfinished: unfinished), place: "")
    }

    /// The everyday sentence is refined only where the error is what the gate's own line stands on, and where every such error agrees.
    @Test func theSentenceIsRefinedOnlyByTheErrorBehindIt() {
        let held = VerifyFailure(.checkUnfinished, IntelCopy.unreachable), busy = Self.entry(.intelBusy, unfinished: true)
        #expect(TrustPageErrors(intel: [busy]).said(held) == NearFailureCopy.intelBusy)
        #expect(TrustPageErrors(intel: [busy, Self.entry(.intelUnreachable, unfinished: true)]).said(held) == nil)
        #expect(TrustPageErrors(intel: [busy]).said(VerifyFailure(.notListed, ReadEnclaveReason.notListed)) == nil, "another check's failure keeps its words")
        let gateway = Self.entry(.gatewayQuote, unfinished: false)
        #expect(TrustPageErrors(intel: [gateway]).said(VerifyFailure(.readQuote, ReadEnclaveReason.dcap)) == NearFailureCopy.gatewayQuote)
        let own = ExpertErrors(.init(errors: .none, record: nil, failure: VerifyFailure(.noHost, "x"), evidence: false, rows: [:], scopeSays: false))
        #expect(own.sections.mapValues { $0.entries.map(\.pill) } == [.target: ["teemoon's own check"]], "a rule of teemoon's is marked, in its section")
    }

    @Test func anErrorIsUnderItsRowAndMovesNothingElse() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let log = NearAI.services.failures
            @MainActor func shown(_ s: ConfidentialSession) -> (errors: TrustPageErrors, sections: ExpertErrors, headerSeverity: AttestationSummary.HeaderSeverity) {
                let summary = TrustHero.summary(s, provider: nil, timedOut: false)
                return (s.trustPageErrors, s.expertErrors(summary, groupDrawn: true), summary.headerSeverity)
            }
            let s = NoVerifiedClaimTests.healthy()
            defer { s.clearDerivedState(resetCounts: true) }
            let clean = shown(s)
            #expect(clean.errors == .none && clean.sections.sections.isEmpty && clean.sections.raised.isEmpty, "a page whose checks passed has no errors")

            var record = try #require(s.attestation)
            record.gpuNodeHost = "node.example"
            s.attestation = record
            s.tlsAttestation = .failed("report_data nonce mismatch (possible replay)")
            log.note(.probe("node.example"), [])
            let before = (s.sendPolicy, s.e2eeDegradedReason, s.confirmationKey(pending: false), shown(s).headerSeverity)
            #expect(shown(s).errors.probe.map(\.pill) == ["teemoon's own check"])
            log.note(.probe("node.example"), [NearFailure(teemoons: "a **server's** [text](https://evil.example)\n\u{202e}", sentence: .nodeCertificate)])
            defer { log.note(.probe("node.example"), []) }
            #expect(shown(s).errors.probe.map(\.failure.words) == ["a **server's** [text](https://evil.example)"])
            #expect(shown(s).sections.sections.mapValues { $0.entries.count } == [.tls: 1], "once, in its section")
            #expect(before == (s.sendPolicy, s.e2eeDegradedReason, s.confirmationKey(pending: false), shown(s).headerSeverity))
        }
    }

    /// What the page says is decided in `ExpertChain` and `ExpertErrors`, which `SendGateLegsTests` runs over every code. The views draw it: a view
    /// that decides again is a page no test sees.
    @Test func theViewsDecideNothing() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("teemoon/Views/Chat")
        func source(_ name: String) throws -> String { try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8) }
        let hero = try source("TrustLadderView+Hero.swift"), sections = try source("TrustLadderView+Sections.swift"), card = try source("EnclaveGroupView.swift")
        for call in ["ChainRailView(nodes: everydayChain", "ChainRailView(nodes: expertChain", "{ ExpertChain.everyday(verdict) }", "{ session.expertChain(summary, verdict: verdict, errors: expertErrors) }"] {
            #expect(hero.contains(call), "the chain section has no \(call)")
        }
        for call in ["errors.knownCodeCaption(", "errors.withoutGroup(groups)", "mark: errors.card(", "proof: errors.proof(", "errors.hardwareLines(", "errors.hardwareSubtitle("] {
            #expect(sections.contains(call), "the sections have no \(call)")
        }
        #expect(card.contains("switch mark {") && card.contains("if proof.quote {") && card.contains("scope: scope, proof: proof)"))
        for (name, text, words) in [("Hero", hero, ["ChainNode(id:", "summary.e2eeKeyBound", ".dimmed", "keyStep", "NearFailureCopy"]),
                                    ("Sections", sections, ["knownCodeCaptionShows", "hardwarePassed", ".rows[.intel]", ".rows[.amd]", ".rows[.gpu]"]),
                                    ("EnclaveGroupView", card, ["quoteVerified", "error.state", "error?.state"])] {
            for word in words { #expect(!text.contains(word), "\(name) decides by \(word)") }
        }
    }
}
