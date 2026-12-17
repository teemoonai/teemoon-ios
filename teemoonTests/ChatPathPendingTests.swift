//
//  ChatPathPendingTests.swift
//  teemoonTests
//
//  the maintainer's dev iPhone, 2026-12-13, near.ai glm-5.3-flash: while the enclave and signature checks were still
//  spinning, the trust sheet showed AmbiguousPathCopy.finding and an orange title lock. The scope had been published
//  (ConfidentialSession+Verifiers: `trustScope = scope`) before the running walk set `chatPath`, so for a while
//  chatPath was nil, and `onPath`'s `case nil` kept the pack-small-models recipe page whose only LEAKS service is FLUX,
//  and `leaksQuote` read nil as `.ambiguous`. A trace still running is `PathTrace.pending`, never "traced and unresolved"
//  (a record that can never be traced is `.untraceable`: ChatPathUntraceableTests).
//
//  Inputs are the capture on evidence/121-glm-trace (c2a75819, live/audit-index.json, schema 1, updated 2026-12-09):
//  the page manifests/nearai/cvm-compose-files/prod/pack-small-models/sha256-a08263aa….md with its class and exposure
//  copied verbatim. The live walk resolved `.ambiguous("nginx serves glm-5-3-flash.completions.near.ai but the log
//  attributes no revision to it")` for both nodes behind that host.
//

import Foundation
import Testing
@testable import teemoon

@Suite("ChatPath pending is not ambiguous")
@MainActor
struct ChatPathPendingTests {
    static let file = "prod/pack-small-models.yaml"
    static let sha = "a08263aadb1e47efa5e4c9750f87a6c8369ae2096fa7a1e50141a0b7f2347111"
    static let page = "manifests/nearai/cvm-compose-files/prod/pack-small-models/sha256-\(sha).md"
    static let flux = "model-sg-flux2-klein-4b-tp1"
    /// The capture's exposure for a08263aa, verbatim.
    static let exposure = AuditIndex.Exposure(
        summary: "FLUX image generation only: each generated image, and each image sent in for editing, is also kept on the server's disk inside the confidential VM. Chat with the GLM and Qwen models, transcription, embeddings, reranking and the privacy filter are not affected.",
        scope_kind: "recipe", services: [flux])
    static let liveAmbiguous = ChatPath.Result.ambiguous(
        "nginx serves glm-5-3-flash.completions.near.ai but the log attributes no revision to it")

    static func audit() -> AuditIndex {
        let key = "\(ProvenanceService.modelComposeRepo)/\(file)"
        let index = AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                     manifests: [key: [sha]], measured: [], os: [], verdicts: nil,
                                     verdictClass: [page: "leaks"], exposure: [page: exposure])
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }

    /// The read enclave's rollup with the recipe card's page (the latest compose_up's file) as its base.
    static func rollup(_ trace: PathTrace) throws -> ModelNodeAudit.Rollup {
        let audit = audit()
        let recipe = try #require(audit.manifestAuditURL(path: file, fileSHA256: sha))
        return ModelNodeAudit.rollup([recipe], covered: true, trace: trace, runningSources: [], wholeHost: false,
                                     composeManager: nil, audit: audit)
    }

    @Test func aPathNotTracedYetIsPendingNotAFinding() throws {
        let r = try Self.rollup(.pending)
        #expect(r.state == .incomplete, "pending: the FLUX-only page must not colour the lock (got \(String(describing: r.state)))")
        #expect(r.leaksExposure != AmbiguousPathCopy.finding, "no ambiguous-path line before any trace has run")
        #expect(r.leaksExposure == nil)
        #expect(TrustVerdict.heroSeverity(.ok, auditState: r.state) == .ok, "the hero stays uncoloured while pending")
    }

    @Test func aRealAmbiguousPathStillCountsEveryServiceAndKeepsTheCopy() throws {
        let r = try Self.rollup(.traced(Self.liveAmbiguous))
        #expect(r.state == .leaks, "exposurescope decision 3: unresolved, every service on the node counts")
        #expect(r.leaksExposure == AmbiguousPathCopy.finding)
        #expect(TrustVerdict.heroSeverity(.ok, auditState: r.state) == .advisory)
    }

    @Test func aResolvedPathOffFluxIsNotOrange() throws {
        let source = ActionLogReading.Source(commit: "c2a75819", file: Self.file, fileSHA256: Self.sha)
        let hops = [ChatPath.Hop(service: "nginx", source: source, image: nil),
                    ChatPath.Hop(service: "vllm-proxy-glm-5-3-flash", source: source, image: nil)]
        let r = try Self.rollup(.traced(.path(hops)))
        #expect(r.state != .leaks, "FLUX is off this chat's path")
        #expect(!TrustVerdict.reviewWarns(r.state))
        #expect(r.leaksExposure == nil)
    }

    /// A firm (not path-scoped) LEAKS page is a finding whatever the path; pending never hides it.
    @Test func aFirmFindingStillShowsWhilePending() throws {
        let key = "\(ProvenanceService.modelComposeRepo)/\(Self.file)"
        let firm = AuditIndex.Exposure(summary: "every request is logged.", scope_kind: "recipe", services: nil)
        let index = AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                     manifests: [key: [Self.sha]], measured: [], os: [], verdicts: nil,
                                     verdictClass: [Self.page: "leaks"], exposure: [Self.page: firm])
        let audit = AuditIndex(fixedIndex: index, loadedAt: Date())
        let recipe = try #require(audit.manifestAuditURL(path: Self.file, fileSHA256: Self.sha))
        let r = ModelNodeAudit.rollup([recipe], covered: true, trace: .pending, runningSources: [], wholeHost: false,
                                      composeManager: nil, audit: audit)
        #expect(r.state == .leaks)
        #expect(r.leaksExposure == "every request is logged.")
    }
}
