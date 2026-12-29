//
//  ListedTrustScopeTests.swift
//  teemoonTests
//
//  Audit 1.1.1 A4: every enclave near.ai lists holds the sealed key, so each gets the read enclave's trust scope
//  (compose-manager action-log binding, boot-log replay, running pairs) through TrustScope.run, on its own entry, its
//  own quote and the list's nonce. A mismatch blocks like the read one's; a log teemoon couldn't check asks. Before
//  A4 a listed enclave with no boot event log passed as clean (BootLogReplay.check's `.absent` is not a mismatch).
//

import Foundation
import NearAITrust
import Synchronization
import Testing
@testable import teemoon

@Suite("Every listed enclave's trust scope (A4)", .serialized)
@MainActor
struct ListedTrustScopeTests {
    /// Models near.ai set up with its list loaded: see `NearAIModelCatalog.tierListSeen` (else the tier reads pending).
    init() { NearAIModelCatalog.seeTierListForTests() }


    static let ok = SendGateRuleTests.upToDate
    static let clean = TrustScope(binding: .bound, boot: .matches)

    /// Every DCAP question asked, with its label.
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(quote: String, label: String)] = []
        var all: [(quote: String, label: String)] { lock.withLock { seen } }
        func add(_ q: String, _ l: String) { lock.withLock { seen.append((q, l)) } }
    }

    static func offlinePairs() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ListedOffline.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "listed-scope-\(UUID().uuidString)")!)
    }

    static func listed(_ list: [[String: Any]], nonce: String, key: Data) throws -> ModelCandidates.Listed {
        let body = try JSONSerialization.data(withJSONObject: ["model_attestations": list])
        return try #require(ModelCandidates.enclaves(body: body, nonce: nonce, sealedKey: key))
    }

    static func scopes(_ listed: ModelCandidates.Listed, asked: Asked = Asked()) async -> [TrustScope] {
        await ModelCandidates.trustScopes(listed, dcap: { q, l in asked.add(q, l); return Self.ok })
    }

    /// The gate's baseline (everything verified, every listed enclave's own checks clean), with these listed scopes.
    static func session(_ scopes: [TrustScope]?) -> ConfidentialSession {
        let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .clean]))
        s.listedTrustScopes = scopes
        return s
    }

    // MARK: the run, on the live list

    @Test func theLiveListIsBoundAndReplaysOnEachEntrysOwnQuote() async throws {
        let c = try LiveCandidates.load()
        let asked = Asked()
        let scopes = await Self.scopes(try Self.listed(c.list, nonce: c.nonce, key: c.key), asked: asked)
        #expect(scopes.count == 3)
        for (i, scope) in scopes.enumerated() {
            #expect(scope.binding == .bound, "entry \(i): \(scope.binding)")
            #expect(scope.boot == .matches, "entry \(i): \(scope.boot)")
            #expect(!scope.hardBreak && !scope.listedEvidenceAbsent)
        }
        for entry in c.list {
            let quote = entry["intel_quote"] as! String
            #expect(asked.all.contains { $0.quote == quote }, "an entry's own quote never reached DCAP as its node quote")
            let cm = (entry["compose_manager_attestation"] as! [String: Any])["quote"] as! String
            #expect(asked.all.contains { $0.quote == cm }, "an entry's compose-manager quote never reached DCAP")
        }
    }

    @Test func theRunChecksTheListsNonce() async throws {
        let c = try LiveCandidates.load()
        var listed = try Self.listed(c.list, nonce: c.nonce, key: c.key)
        listed.nonce = String(repeating: "00", count: 32)
        let scopes = await Self.scopes(listed)
        #expect(scopes.allSatisfy { $0.binding == .mismatch(.nonce) && $0.hardBreak })
    }

    @Test func aListedActionLogThatIsNotItsQuotesIsAHardBreak() async throws {
        let c = try LiveCandidates.load()
        var bad = c.list[1]
        var cma = bad["compose_manager_attestation"] as! [String: Any]
        var actions = cma["actions"] as! [[String: Any]]
        actions.removeLast()
        cma["actions"] = actions
        bad["compose_manager_attestation"] = cma
        let listed = try Self.listed([c.list[0], bad, c.list[2]], nonce: c.nonce, key: c.key)
        #expect(listed.enclaves.allSatisfy { $0.result == .clean }, "the local checks never read the action log")
        let scopes = await Self.scopes(listed)
        #expect(scopes[1].binding == .mismatch(.actionsHash))
        #expect(!scopes[0].hardBreak && !scopes[2].hardBreak)
        let s = Self.session(scopes)
        #expect(s.sendPolicy == .block)
        #expect(s.degradeIsHardFailure)
    }

    /// 1.1.2 (the SDK's event_log.rs: no IMR3 events is an error): a listed entry with no boot log blocks.
    @Test func aListedEntryWithNoBootLogBlocks() async throws {
        let c = try LiveCandidates.load()
        var bare = LiveCandidates.editTcb(c.list[2]) { $0.removeValue(forKey: "event_log") }
        bare["event_log"] = nil
        let listed = try Self.listed([c.list[0], bare], nonce: c.nonce, key: c.key)
        let scopes = await Self.scopes(listed)
        #expect(scopes[1].boot == .absent)
        let s = Self.session(scopes)
        #expect(s.sendPolicy == .block, "no boot log read as clean or as couldn't-check")
        #expect(s.e2eeDegradedReason == ListedEnclaveReason.enclaveFailed)
    }

    /// 1.1.2: (a)(b) answer the gate while (c)'s GitHub fetches still run, so the running comparison never holds a
    /// send; its rows land on the same scopes afterwards.
    @Test func theRunningComparisonNeverHoldsTheSend() async throws {
        let c = try LiveCandidates.load()
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    runningPairCheck: Self.hangingPairs())
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = try Self.listed(c.list, nonce: c.nonce, key: c.key)
        s.verifyTrustScope(for: record)
        defer { s.listedTrustScopeTask?.cancel(); s.trustScopeTask?.cancel() }
        // The scopes answer while GitHub hangs; the comparison's first request can come just after, so wait for both.
        await waitFor(timeout: .seconds(20)) { s.listedTrustScopes != nil && HangingGitHub.started.value > 0 }
        #expect(s.listedTrustScopes?.count == 3, "the listed scopes answered without waiting on GitHub")
        #expect(s.listedTrustScopes?.allSatisfy { $0.binding != .notBound } == true)
        #expect(HangingGitHub.started.value > 0, "precondition: the running comparison asked GitHub")
    }

    /// 1.1.2: a running-file mismatch computed for record R that lands after record R2 arrived is dropped. A new record
    /// cancels R's runningComparisonTask, so R's rows never reach R2's scope or its gate.
    @Test func aLateRunningMismatchForAnOlderRecordIsDropped() async throws {
        guard let f = try ActionLogBindingTests.fixture() else { return }
        HeldGitHub.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HeldGitHub.self]
        let pairs = RunningPairCheck(session: URLSession(configuration: config),
                                     defaults: UserDefaults(suiteName: "listed-late-\(UUID().uuidString)")!, timeout: .seconds(120))
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline), runningPairCheck: pairs)
        s.attestationTask?.cancel()
        var r = AttestationRecord.preview
        r.modelCandidates = nil
        r.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: f.report)
        r.gpuIntelQuote = f.report["intel_quote"] as? String
        r.gpuNonce = f.expected["request_nonce_sent"] as? String
        s.verifyTrustScope(for: r)
        await waitFor(timeout: .seconds(20)) { HeldGitHub.started.value > 0 }
        #expect(HeldGitHub.started.value > 0, "precondition: R's running comparison asked GitHub")
        let rComparison = try #require(s.runningComparisonTask)
        // R2: the same enclave with no action log, so its own comparison adds no rows.
        var report2 = f.report
        report2.removeValue(forKey: "compose_manager_attestation")
        var r2 = r
        r2.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: report2)
        s.verifyTrustScope(for: r2)
        await s.trustScopeTask?.value
        await s.runningComparisonTask?.value
        #expect(s.trustScope?.running.isEmpty == true, "precondition: R2's scope, no running rows")
        // R's files answer now, none hashing to its pin: a mismatch, for R.
        HeldGitHub.release()
        await rComparison.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(s.trustScope?.running.isEmpty == true, "R's rows reached R2's scope: \(s.trustScope?.running.map(\.outcome) ?? [])")
        #expect(s.trustScope?.runningMismatch == false)
        s.clearDerivedState(resetCounts: true)
    }

    /// GitHub never answers.
    static func hangingPairs() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingGitHub.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "listed-hang-\(UUID().uuidString)")!, timeout: .seconds(120))
    }

    // MARK: the gate

    @Test func everyCleanListedScopeAllows() {
        #expect(Self.session([Self.clean, Self.clean]).sendPolicy == .allow)
    }

    @Test func aListedBindingMismatchBlocks() {
        let s = Self.session([Self.clean, TrustScope(binding: .mismatch(.actionsHash), boot: .matches)])
        #expect(s.attestationState == .degraded)
        #expect(s.degradeIsHardFailure)
        #expect(s.sendPolicy == .block)
        #expect(s.e2eeDegradedReason == "an enclave near.ai lists for this model failed verification.")
        s.trustScope = TrustScope(binding: .mismatch(.actionsHash), boot: .matches)
        #expect(s.e2eeDegradedReason == TrustScopeText.actionLogBanner, "the read enclave's own line is unchanged")
    }

    @Test func aListedBootLogMismatchBlocks() {
        let s = Self.session([Self.clean, TrustScope(binding: .bound, boot: .mismatch(.rtmr3))])
        #expect(s.degradeIsHardFailure)
        #expect(s.sendPolicy == .block)
        #expect(s.e2eeDegradedReason == "another enclave near.ai lists for this model runs code its boot log doesn't match.")
        s.trustScope = TrustScope(binding: .bound, boot: .mismatch(.rtmr3))
        #expect(s.e2eeDegradedReason == TrustScopeText.bootLogBanner, "the read enclave's own line is unchanged")
    }

    @Test func aListedBindingIntelCouldNotCheckAsks() {
        let s = Self.session([TrustScope(binding: .unchecked, boot: .matches), Self.clean])
        #expect(!s.degradeIsHardFailure)
        #expect(s.sendPolicy == .confirm)
        #expect(s.softButSealed)
    }

    /// 1.1.2: no boot log blocks (the SDK's rule); no compose-manager attestation passes (the SDK's rule).
    @Test func aListedEnclaveWithNoBootLogBlocksAndNoManagerQuotePasses() {
        let noBoot = Self.session([Self.clean, TrustScope(binding: .bound, boot: .absent)])
        #expect(noBoot.sendPolicy == .block)
        #expect(noBoot.e2eeDegradedReason == ListedEnclaveReason.enclaveFailed)
        let noManager = Self.session([Self.clean, TrustScope(binding: .notBound, boot: .matches)])
        #expect(noManager.sendPolicy == .allow)
        #expect(noManager.e2eeDegradedReason == nil)
    }

    @Test func listedScopesStillRunningHoldTheSend() {
        let s = Self.session(nil)
        #expect(!s.verdictsPending)
        s.listedTrustScopeTask = Task {}
        #expect(s.verdictsPending)
        s.listedTrustScopes = [Self.clean, Self.clean]
        #expect(!s.verdictsPending)
    }

    /// The session starts the listed scopes with the record's own verifiers.
    @Test func adoptingARecordWithAListStartsItsScopes() throws {
        let c = try LiveCandidates.load()
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    runningPairCheck: Self.offlinePairs())
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = try Self.listed(c.list, nonce: c.nonce, key: c.key)
        s.verifyTrustScope(for: record)
        #expect(s.listedTrustScopeTask != nil)
        #expect(s.verdictsPending)
        s.listedTrustScopeTask?.cancel()
    }

    /// Audit read of 1fe69e3d: the listed verdicts and the listed trust scopes ask about the same quote bytes, so one
    /// record's quotes each go to Intel once (listed nodes, compose managers, the record's own legs).
    @Test func eachQuoteOfARecordGoesToIntelOnce() async throws {
        let c = try LiveCandidates.load()
        let quotes = Mutex<[String]>([])
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(check: { quote in quotes.withLock { $0.append(quote.lowercased()) }; return .unchecked("intel is out of reach") }), runningPairCheck: Self.offlinePairs())
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = try Self.listed(c.list, nonce: c.nonce, key: c.key)
        s.verifyQuotes(for: record)
        await waitFor(timeout: .seconds(30)) { s.dcapVerification != nil && s.listedTrustScopes != nil }
        #expect(s.dcapVerification?.listed.count == 3)
        #expect(s.listedTrustScopes?.count == 3)
        let asked = quotes.withLock { $0 }
        for listed in c.list {
            let quote = (listed["intel_quote"] as! String).lowercased()
            #expect(asked.filter { $0 == quote }.count == 1, "a listed quote went to Intel \(asked.filter { $0 == quote }.count) times")
        }
        #expect(asked.count > 3, "the compose managers' quotes were never asked")
        #expect(Set(asked).count == asked.count, "\(asked.count - Set(asked).count) quote(s) went to Intel twice")
    }

    // MARK: the key-custody line

    @Test func theListedStateReadsTheListedScopes() {
        let r = KeyCustodyListedStatesTests.record([.clean, .clean])
        let d = KeyCustodyListedStatesTests.dcap([Self.ok, Self.ok])
        func state(_ scopes: [TrustScope]?) -> KeyCustodyCopy.Listed {
            KeyCustodyCopy.listed(record: r, dcap: d, gpu: .verified, scopes: scopes)
        }
        #expect(state([Self.clean, Self.clean]) == .checked)
        #expect(state(nil) == .checking)
        #expect(state([Self.clean]) == .checking)
        #expect(state([Self.clean, TrustScope(binding: .bound, boot: .absent)]) == .failed)
        #expect(state([Self.clean, TrustScope(binding: .unchecked, boot: .matches)]) == .unfinished)
        #expect(state([Self.clean, TrustScope(binding: .notBound, boot: .matches)]) == .checked)
        #expect(state([Self.clean, TrustScope(binding: .mismatch(.nonce), boot: .matches)]) == .failed)
        #expect(state([TrustScope(binding: .bound, boot: .mismatch(.composeHash)), Self.clean]) == .failed)
    }
}

private final class ListedOffline: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class HangingGitHub: URLProtocol, @unchecked Sendable {
    static let started = LockedBox(0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() { Self.started.value += 1 }
}

/// GitHub holds every request until `release()`, then answers 200 with a body that hashes to no pin.
private final class HeldGitHub: URLProtocol, @unchecked Sendable {
    static let started = LockedBox(0)
    private static let state = LockedBox<(released: Bool, held: [HeldGitHub])>((false, []))
    static func reset() { started.value = 0; state.value = (false, []) }
    static func release() {
        let held = state.withValue { s -> [HeldGitHub] in s.released = true; defer { s.held = [] }; return s.held }
        held.forEach { $0.answer() }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { Self.state.withValue { s in s.held.removeAll { $0 === self } } }
    override func startLoading() {
        Self.started.value += 1
        let now = Self.state.withValue { s -> Bool in
            if !s.released { s.held.append(self) }
            return s.released
        }
        if now { answer() }
    }
    private func answer() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("tampered".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
