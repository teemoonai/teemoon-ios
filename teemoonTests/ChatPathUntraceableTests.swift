//
//  ChatPathUntraceableTests.swift
//  teemoonTests
//
//  1.2.1 audit FIX 2 (2026-12-16). an earlier commit made the rollup read every nil `chatPath` as "not traced yet", so a
//  path-scoped LEAKS or COMPROMISABLE page became a gap (`.incomplete`), which never demotes the hero or the lock. But
//  nil is often permanent: the action log isn't bound (TrustScope.running walks only a bound log), the report has no
//  `compose_manager_attestation.actions`, the record has no `gpuNodeHost`, or a listed enclave has no `reportJSON`.
//  The audit's scenario: a near.ai node whose recipe page is LEAKS and service-scoped, its log unbound, its boot log
//  present (no hard break), showed a green hero and lock with the not-reviewed text; 1.2.0 showed orange and the
//  finding. Rule: only a path this attempt will still trace is pending (`PathTrace.pending`); one this record can't
//  be traced from (`PathTrace.untraceable`) counts the path-scoped finding, as 1.2.0 did.
//  formal/TeemoonTrust.tla UntraceableShowsFinding (variant p_untraceableAsPending must violate it).
//
//  Inputs: ChatPathPendingTests' capture of the pack-small-models recipe page (LEAKS, scoped to FLUX) and the live
//  glm-5.3-flash GPU-node report in conformance/nearai-trust. Every fetch goes to an offline stub.
//

import Foundation
import Testing
@testable import teemoon

@Suite("A chat path this record can't trace counts a path-scoped finding", .serialized)
@MainActor
struct ChatPathUntraceableTests {
    static let host = "glm-5-3-flash.completions.near.ai"
    static let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")

    static func offline() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UntraceableOffline.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "untraceable-\(UUID().uuidString)")!)
    }

    /// The read enclave's rollup over the FLUX-scoped recipe page, as ChatPathPendingTests builds it.
    static func rollup(_ trace: PathTrace) throws -> ModelNodeAudit.Rollup {
        let audit = ChatPathPendingTests.audit()
        let recipe = try #require(audit.manifestAuditURL(path: ChatPathPendingTests.file, fileSHA256: ChatPathPendingTests.sha))
        return ModelNodeAudit.rollup([recipe], covered: true, trace: trace, runningSources: [], wholeHost: false,
                                     composeManager: nil, audit: audit)
    }

    /// Orange plus the finding, never green: the hero, the title lock over a verified chip, and the everyday sentence.
    static func expectWarning(_ r: ModelNodeAudit.Rollup, _ why: String) {
        #expect(r.state == .leaks, "\(why): the path-scoped LEAKS page applies (got \(String(describing: r.state)))")
        #expect(r.leaksExposure == AmbiguousPathCopy.finding, "\(why): the honest line, never a sibling's sentence")
        let hero = TrustVerdict.heroSeverity(.ok, auditState: r.state)
        #expect(hero == .advisory, "\(why): the hero is orange")
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: hero) == .warningMark, "\(why): the lock is orange")
    }

    /// The live report with `edit` applied to its compose_manager_attestation, through (a)(b) and (c) offline.
    static func scope(host: String?, edit: (inout [String: Any]) -> Void = { _ in }) async throws -> TrustScope? {
        guard let f = try ActionLogBindingTests.fixture() else { return nil }
        var report = f.report
        var cma = f.cma
        edit(&cma)
        report["compose_manager_attestation"] = cma
        let bytes = try JSONSerialization.data(withJSONObject: report)
        return try #require(await TrustScope.run(
            reportJSON: bytes, nodeQuoteHex: report["intel_quote"] as? String,
            nonceHex: f.expected["request_nonce_sent"] as? String,
            dcap: { _ in Self.ok }, nodeDCAP: Self.ok, pairs: offline(), host: host))
    }

    // MARK: the audit's scenario

    /// Unbound log, boot present, a LEAKS service-scoped recipe page: the warning hero and lock, not green.
    @Test func anUnboundLogWithItsBootLogPresentShowsTheFinding() async throws {
        guard let scope = try await Self.scope(host: Self.host, edit: { $0.removeValue(forKey: "quote") }) else { return }
        #expect(scope.binding == .notBound && scope.boot == .matches, "precondition: unbound log, boot log present")
        #expect(!scope.hardBreak, "precondition: nothing blocks, so only the audit row can colour the hero")
        #expect(scope.chatPath == nil, "TrustScope.running walks only a bound log")
        let trace = scope.pathTrace(host: Self.host)
        #expect(trace == .untraceable, "an unbound log is never walked in this attempt")
        Self.expectWarning(try Self.rollup(trace), "unbound log")
    }

    // MARK: which pages reach the rollup

    /// An unbound log still names what runs (`TrustScope.running` reads names and hashes; only the walk needs the bind).
    static func unboundScopeRunningTheFluxRevision() -> TrustScope {
        let source = ActionLogReading.Source(commit: "c2a75819", file: ChatPathPendingTests.file, fileSHA256: ChatPathPendingTests.sha)
        let rows = ["nginx", "vllm-proxy-glm-5-3-flash", ChatPathPendingTests.flux].map {
            TrustScope.RunningRow(service: .init(service: $0, source: source, tag: nil, since: nil), outcome: .notFetched)
        }
        return TrustScope(binding: .notBound, boot: .matches, running: rows)
    }

    /// The read enclave's rollup as TrustHero feeds it: the scope's running sources, and none of the enclave's own
    /// pages is the finding (its recipe card can name another revision, or none).
    static func rollupFromRunning(_ scope: TrustScope, trace: PathTrace) -> ModelNodeAudit.Rollup {
        ModelNodeAudit.rollup([], covered: true, trace: trace, runningSources: scope.running.map(\.service.source),
                              wholeHost: false, composeManager: nil, audit: ChatPathPendingTests.audit())
    }

    /// Kit sendgate 0.9.7 untraceable-path vectors: an untraceable path is walked as an ambiguous one, so every
    /// running revision's page counts. `rollup` above hands the page in itself and so never asked this.
    @Test func aRunningRevisionsLeaksPageCountsOnAPathThisRecordCantTrace() {
        let scope = Self.unboundScopeRunningTheFluxRevision()
        let trace = scope.pathTrace(host: Self.host)
        #expect(trace == .untraceable && !scope.hardBreak, "precondition: unbound, nothing blocks")
        Self.expectWarning(Self.rollupFromRunning(scope, trace: trace), "unbound log, the finding on a running revision")
        let ambiguous = Self.rollupFromRunning(scope, trace: .traced(ChatPathPendingTests.liveAmbiguous))
        #expect(ambiguous.state == .leaks && ambiguous.leaksExposure == AmbiguousPathCopy.finding, "as an ambiguous path reads")
    }

    /// Pending adds no running revision's page: the walk this attempt still runs decides which apply.
    @Test func aPendingPathAddsNoRunningRevisionsPage() {
        var scope = Self.unboundScopeRunningTheFluxRevision()
        scope.binding = .bound
        #expect(scope.pathTrace(host: Self.host) == .pending)
        let r = Self.rollupFromRunning(scope, trace: .pending)
        #expect(r.state != .leaks && r.leaksExposure == nil, "pending: no finding yet (got \(String(describing: r.state)))")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: r.state) == .ok)
    }

    // MARK: one per permanent-nil cause

    /// TrustScope.swift: `host: bound ? host : nil`.
    @Test func theUnboundLogCause() throws {
        let scope = TrustScope(binding: .notBound, boot: .matches)
        #expect(scope.pathTrace(host: Self.host) == .untraceable)
        Self.expectWarning(try Self.rollup(scope.pathTrace(host: Self.host)), "notBound")
        let unchecked = TrustScope(binding: .unchecked, boot: .matches)
        #expect(unchecked.pathTrace(host: Self.host) == .untraceable, "Intel unreachable: (c) reads no file bodies either")
    }

    /// TrustScope.withRunning returns at once when the report has no `compose_manager_attestation.actions`.
    @Test func noActionsInTheReportCause() async throws {
        guard let scope = try await Self.scope(host: Self.host, edit: { $0.removeValue(forKey: "actions") }) else { return }
        #expect(scope.chatPath == nil && scope.running.isEmpty, "no log: nothing to walk")
        #expect(!scope.hardBreak, "precondition")
        let trace = scope.pathTrace(host: Self.host)
        #expect(trace == .untraceable)
        Self.expectWarning(try Self.rollup(trace), "no actions")
    }

    /// ConfidentialSession+Verifiers: `let host = record.gpuNodeHost`; no host, no walk, even on a bound log.
    @Test func noGPUNodeHostCause() async throws {
        guard let scope = try await Self.scope(host: nil) else { return }
        #expect(scope.binding == .bound, "precondition: the live report binds its log")
        #expect(scope.chatPath == nil, "no host to start the walk from")
        let trace = scope.pathTrace(host: nil)
        #expect(trace == .untraceable)
        Self.expectWarning(try Self.rollup(trace), "no gpuNodeHost")
    }

    /// ModelCandidates.trustScopes: a listed enclave with no `reportJSON` gets an unread scope that (c) never walks.
    @Test func aListedEnclaveWithNoReportCause() async throws {
        let compose = ListedReviewedRowTests.composeA
        let enclave = ModelCandidates.Enclave(instanceID: "i-a1", composeHash: compose, appID: "app", keyProviderID: nil,
                                              mrKMS: nil, result: .clean, osImageHash: ListedReviewedRowTests.os)
        let listed = ModelCandidates.Listed(enclaves: [enclave])
        let bound = await ModelCandidates.trustScopes(listed, dcap: { _, _ in Self.ok })
        let scopes = await ModelCandidates.runningRows(listed, scopes: bound, pairs: Self.offline(), host: Self.host)
        let scope = try #require(scopes.first)
        #expect(scope.chatPath == nil)
        #expect(scope.pathTrace(host: Self.host) == .untraceable)

        // Its measured compose's page is LEAKS and scoped to FLUX: it counts on a host that can't be traced.
        var index = AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil, manifests: [:],
                                     measured: [compose], os: [ListedReviewedRowTests.os], verdicts: nil)
        let bare = AuditIndex(fixedIndex: index)
        let measured = ListedReviewedRowTests.page(try #require(bare.measuredAuditURL(composeHash: compose)))
        let os = ListedReviewedRowTests.page(try #require(bare.osAuditURL(osImageHash: ListedReviewedRowTests.os)))
        index.verdictClass = [measured: "leaks", os: "qualified-pass"]
        index.exposure = [measured: .init(summary: "the FLUX service logs every prompt.", scope_kind: "recipe",
                                          services: ["model-flux"])]
        let audit = AuditIndex(fixedIndex: index, loadedAt: Date())
        let r = ModelNodeAudit.listedState(enclave, scope: scope, host: Self.host, audit: audit)
        #expect(r.state == .leaks, "the unread listed enclave hides no finding (got \(String(describing: r.state)))")
        #expect(r.leaksExposure == AmbiguousPathCopy.finding)
        #expect(TrustVerdict.heroSeverity(.ok, auditState: r.state) == .advisory)
    }

    /// No GPU-node report or quote: the session never starts the read trust scope, so it is never traced.
    @Test func aRecordWithNoNodeReportNeverTraces() {
        let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        session.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.gpuNodeHost = Self.host
        session.attestation = record
        session.trustScopeTask = nil
        session.trustScope = nil
        #expect(session.chatPathTrace == .untraceable)
    }

    // MARK: pending stays pending

    /// A bound log with a host, (c) not back yet: this attempt walks it, so it is pending (today's behaviour).
    @Test func aBoundLogWithAHostIsPendingUntilTheWalkAnswers() throws {
        var scope = TrustScope(binding: .bound, boot: .matches)
        #expect(scope.pathTrace(host: Self.host) == .pending)
        let r = try Self.rollup(.pending)
        #expect(r.state == .incomplete && r.leaksExposure == nil, "pending: a gap, not a finding")
        #expect(TrustVerdict.heroSeverity(.ok, auditState: r.state) == .ok)
        scope.chatPath = ChatPathPendingTests.liveAmbiguous
        #expect(scope.pathTrace(host: Self.host) == .traced(ChatPathPendingTests.liveAmbiguous))
        scope.chatPath = .path([])
        #expect(scope.pathTrace(host: nil) == .traced(.path([])), "a traced path stays traced")
    }

    /// The session: a scope still being fetched is pending; once it answers, its own trace.
    @Test func theSessionsTraceFollowsItsScope() {
        let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        session.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.gpuNodeHost = Self.host
        session.attestation = record
        session.trustScope = nil
        session.trustScopeTask = Task {}
        #expect(session.chatPathTrace == .pending, "(a)(b) in flight: this attempt will still walk it")
        session.trustScope = TrustScope(binding: .bound, boot: .matches)
        #expect(session.chatPathTrace == .pending, "bound with a host, (c) in flight")
        session.trustScope = TrustScope(binding: .notBound, boot: .matches)
        #expect(session.chatPathTrace == .untraceable, "unbound: never walked")
        session.trustScope?.chatPath = ChatPathPendingTests.liveAmbiguous
        #expect(session.chatPathTrace == .traced(ChatPathPendingTests.liveAmbiguous))
        session.trustScopeTask = nil
    }
}

private final class UntraceableOffline: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
