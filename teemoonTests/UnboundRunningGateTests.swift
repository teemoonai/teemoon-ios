//
//  UnboundRunningGateTests.swift
//  teemoonTests
//
//   (the maintainer's call, 2026-12-16), kit sendgate 0.9.9 `unboundRunningRule`, docs/UNBOUND_RUNNING.md.
//
//  History (trace 2026-12-16): iOS ran the running comparison whatever the action log's binding
//  (`TrustScope.running` calls `pairs.check` for an unbound log too), so a file that didn't hash to an unbound
//  log's pin blocked the send, under the red "verification failed — sending blocked" ask and its "this could mean
//  the enclave was tampered with" body. Android never fetched running files for an unbound log, so the same
//  record sent there. The kit had no vector combining the binding with the running comparison, and Android's gate
//  test injected its mismatches past `from()`, so neither side saw the difference.
//
//  The maintainer's rule: the mismatch blocks on both platforms (a forged unbound log can at worst cause a refusal, never a
//  send to an enclave nobody confirmed), and it says the evidence is unconfirmed, not that verification failed.
//
//  Nothing here injects a mismatch: each vector's binding and bytes go through `TrustScope.run` (checkBound, then
//  running) on the live GPU-node report in conformance/nearai-trust, with a scripted raw.githubusercontent.com.
//

import CryptoKit
import Foundation
import NearAITrust
import Testing
@testable import teemoon

@Suite("An unbound log's running mismatch blocks as unconfirmed", .serialized)
@MainActor
struct UnboundRunningGateTests {
    static let commit = String(repeating: "a1", count: 20)
    static let body = Data("services:\n  proxy:\n    image: nearaidev/proxy@sha256:abc\n".utf8)
    static let junk = Data("services:\n  proxy:\n    image: nearaidev/other@sha256:def\n".utf8)
    static let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
    static let boundLine = "the running recipe doesn't match the signed action log, so the launched configuration is unverified."
    static let failedTitle = "check failed, sending blocked"

    static func pairs() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UnboundGitHub.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "unbound-running-\(UUID().uuidString)")!)
    }

    /// `files` compose_up entries, each pinning `body`'s hash. No quote signs this log.
    static func unsignedActions(files: Int) -> [[String: Any]] {
        let sha = Data(SHA256.hash(data: body)).hexString
        return (0..<files).map { i in
            ["action": "compose_up", "commit": commit, "file": "prod/unbound\(i).yaml", "file_sha256": sha,
             "timestamp": String(format: "2026-12-16T00:00:%02dZ", i)]
        }
    }

    /// What GitHub answers for the kit's `running` value.
    static func served(_ running: String?) -> (Int, Data) {
        switch running {
        case "mismatch": (200, junk)
        case "inconclusive": (503, Data())
        // notFetched is the 10-pair cap, not the bytes: eleven unread whole files are eleven rows, one past the cap.
        case "unpublished", "notFetched": (404, Data())
        default: (200, body)   // verified, and no running rows at all
        }
    }

    /// The live report through (a)(b) and (c). `binding`: notBound drops the compose manager's quote and puts an
    /// unsigned log in its place; unchecked keeps the live log and quote with Intel unreachable; bound keeps both.
    static func scope(binding: String, running: String?) async throws -> TrustScope? {
        guard let f = try ActionLogBindingTests.fixture() else { return nil }
        var report = f.report
        let cmDCAP: DCAPVerification? = binding == "unchecked" ? .unchecked("collateral: pcs unreachable") : ok
        switch binding {
        case "notBound":
            // Over the 10-pair cap for notFetched; no entries when the vector names no running row.
            let files = running == nil ? 0 : running == "notFetched" ? 11 : 1
            let unsigned: [String: Any] = ["actions": unsignedActions(files: files)]
            report["compose_manager_attestation"] = unsigned
        case "unchecked", "bound": break
        default: Issue.record("unknown binding \(binding)")
        }
        let answer = served(running)
        UnboundGitHub.answer.value = answer
        UnboundGitHub.hosts.value = []
        let bytes = try JSONSerialization.data(withJSONObject: report)
        let scope = try #require(await TrustScope.run(
            reportJSON: bytes, nodeQuoteHex: report["intel_quote"] as? String,
            nonceHex: f.expected["request_nonce_sent"] as? String,
            dcap: { _ in cmDCAP }, nodeDCAP: ok, pairs: pairs()))
        #expect(UnboundGitHub.hosts.value.allSatisfy { $0 == "raw.githubusercontent.com" }, "\(UnboundGitHub.hosts.value)")
        return scope
    }

    static func policy(_ s: ConfidentialSession) -> String {
        switch s.sendPolicy { case .allow: "allow"; case .confirm: "confirm"; case .block: "block" }
    }

    /// Every kit `unbound/*` vector: the scope the real builder gives for its binding and bytes, then the gate.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func everyUnboundVectorGoesThroughTheRealScope() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try SendGateRuleTests.vectors() else { return }
            let unbound = v.vectors.filter { $0.name.hasPrefix("unbound/") }
            #expect(unbound.count >= 7, "kit 0.9.9 carries the unbound vectors")
            #expect(unbound.contains { $0.change["running"] == "mismatch" && $0.policy == "block" })
            for vector in unbound {
                let binding = try #require(vector.change["binding"], "\(vector.name)")
                let running = vector.change["running"]
                guard let scope = try await Self.scope(binding: binding, running: running) else { return }
                // Preconditions: the builder itself found what the vector names.
                let wantBinding: ActionLogBinding.Result = binding == "notBound" ? .notBound : .unchecked
                #expect(scope.binding == wantBinding, "\(vector.name): \(scope.binding)")
                #expect(scope.boot == .matches, "\(vector.name): the boot log is the live one")
                if let running, let want = RunningPairCheck.Outcome(rawValue: running) {
                    #expect(scope.running.contains { $0.outcome == want }, "\(vector.name): \(scope.running.map(\.outcome))")
                    #expect(scope.runningMismatch == (want == .mismatch), "\(vector.name)")
                } else {
                    #expect(scope.running.isEmpty, "\(vector.name): \(scope.running.map(\.outcome))")
                }

                let s = SendGateRuleTests().session([:])
                s.trustScope = scope
                #expect(Self.policy(s) == vector.policy, "\(vector.name): \(Self.policy(s))")
                #expect(s.degradeIsHardFailure == (vector.alert == "blocked"), "\(vector.name)")
                if let line = vector.reasonLine {
                    #expect(s.e2eeDegradedReason == line, "\(vector.name): \(s.e2eeDegradedReason ?? "nil")")
                }
                let ask = ChatViewModel().e2eeAsk(session: s)
                if let want = vector.choices {
                    #expect(ask.choices.map(SendGateRuleTests.id) == want, "\(vector.name): \(ask.choices.map(\.label))")
                }
                if vector.ask == "unconfirmed" {
                    #expect(!ask.title.contains("check failed"), "\(vector.name): \(ask.title)")
                    #expect(!ask.message.contains("tampered") && !ask.message.contains("intercepted"), "\(vector.name): \(ask.message)")
                    #expect(ask.message.hasPrefix(vector.reasonLine ?? "no reason line"), "\(vector.name): \(ask.message)")
                    #expect(!ask.choices.contains(.sendAnyway) && !ask.choices.contains(.sendSealedUnconfirmed),
                            "\(vector.name): an unconfirmed block never offers a send")
                }
            }
        }
    }

    /// The same bytes against a log the compose manager's quote signs: the signed-log line and the failed ask stay.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aBoundLogsMismatchStillReadsVerificationFailed() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let scope = try await Self.scope(binding: "bound", running: "mismatch") else { return }
            #expect(scope.binding == .bound && scope.runningMismatch, "precondition: \(scope.binding)")
            let s = SendGateRuleTests().session([:])
            s.trustScope = scope
            #expect(s.sendPolicy == .block && s.degradeIsHardFailure)
            #expect(s.e2eeDegradedReason == Self.boundLine)
            let ask = ChatViewModel().e2eeAsk(session: s)
            #expect(ask.title == Self.failedTitle, "\(ask.title)")
            #expect(ask.message.contains("tampered"), "\(ask.message)")
        }
    }

    // MARK: 0.9.10 unboundCases: the rule cell by cell

    /// One `unboundCases` row as a session at the gate: the baseline, the condition beside it, then the scope, the
    /// recipe and the listed scopes the row names. (`everyUnboundVectorGoesThroughTheRealScope` is where the scope's
    /// own outcomes come from the real builder; a row here combines cells no single report gives.)
    /// Rows whose state a session can't be handed: each has its own test, which reads the row's expectations.
    static let ownTests: Set<String> = ["tierDowngraded", "tierDowngradedNeverSealed", "switchedAwayAndBack"]

    static func session(for c: SendGateRuleTests.Vectors.UnboundCase) -> ConfidentialSession {
        var change: [String: String] = [:]
        switch c.beside {
        case "tlsFailed": change["tls"] = "failed"
        case "nrasFailed": change["nras"] = "failed"
        case "listedEntryFailed": change["candidates"] = "mismatch"
        case "staleRefetchFailed": change["refetch"] = "failedStale"
        case "listFailed": change["candidates"] = "listFailed"
        default: break
        }
        if c.recipe == "mismatch" { change["recipe"] = "mismatch" }
        let s = SendGateRuleTests().session(change)
        let source = ActionLogReading.Source(commit: commit, file: "prod/unbound0.yaml", fileSHA256: "s")
        let service = ActionLogReading.RunningService(service: "proxy", source: source, tag: nil, since: nil)
        // `logConfirmed` as `TrustScope.running` sets it: the log that pins the row is bound.
        func row(_ file: String, _ outcome: RunningPairCheck.Outcome, bound: Bool) -> TrustScope.RunningRow {
            let named = ActionLogReading.RunningService(
                service: "proxy", source: .init(commit: commit, file: file, fileSHA256: "s"), tag: nil, since: nil)
            var row = TrustScope.RunningRow(service: file == source.file ? service : named, outcome: outcome)
            row.logConfirmed = bound
            return row
        }
        func rows(_ outcome: String?, bound: Bool) -> [TrustScope.RunningRow] {
            guard let outcome, let o = RunningPairCheck.Outcome(rawValue: outcome) else { return [] }
            return [row(source.file, o, bound: bound)]
        }
        let logBound = c.binding == "bound"
        let boot: BootLogReplay.Result = c.boot == "absent" ? .absent : c.boot == "mismatch" ? .mismatch(.rtmr3) : .matches
        switch c.binding {
        case "inFlight":
            s.trustScope = nil
            s.trustScopeTask = Task { try? await Task.sleep(for: .seconds(30)) }
        case "none":
            s.trustScope = nil
        default:
            let binding: ActionLogBinding.Result
            switch c.binding {
            case "bound": binding = .bound
            case "unchecked": binding = .unchecked
            case "mismatch": binding = .mismatch(.actionsHash)
            default: binding = .notBound
            }
            s.trustScope = TrustScope(binding: binding, boot: boot, running: rows(c.running, bound: logBound))
        }
        if c.recipe == "tooLarge" { s.modelLayerVerification = .tooLarge }
        if let listed = c.listed {
            let clean = TrustScope(binding: .bound, boot: .matches)
            let bad = TrustScope(binding: listed == "otherBoundMismatch" ? .bound : .notBound, boot: .matches,
                                 running: rows("mismatch", bound: listed == "otherBoundMismatch"))
            // The read enclave is the second listed entry.
            s.attestation = SendGateRuleTests.readListedSecond([.clean, .clean])
            s.listedTrustScopes = listed == "readCopyUnboundMismatch" ? [clean, bad] : [bad, clean]
        }
        if c.beside == "nonce", var record = s.attestation {
            record.gatewayNonce = String(repeating: "f", count: 64)
            s.attestation = record
        }
        if c.beside == "sentPlain" { s.lastRequestUsedE2EE = false }
        // A mismatch known from before this record (0.9.10 refresh rows, 0.9.11), then what the fresh check says.
        if c.known == "running" {
            s.knownMismatches.note([row(source.file, .mismatch, bound: (c.foundUnder ?? c.binding) == "bound")])
            let others = (0..<10).map { row("prod/other\($0).yaml", .verified, bound: logBound) }
            var fresh: [TrustScope.RunningRow]? = nil
            switch c.after {
            case "inconclusive": fresh = [row(source.file, .inconclusive, bound: logBound)]
            case "mismatch": fresh = [row(source.file, .mismatch, bound: logBound)]
            case "verified": fresh = [row(source.file, .verified, bound: logBound)]
            case "notNamed": fresh = Array(others.prefix(1))
            case "notNamedPastCap": fresh = others + [row("prod/past-cap.yaml", .notFetched, bound: logBound)]
            case "notFetched": fresh = others + [row(source.file, .notFetched, bound: logBound)]
            default: break   // pending: the fresh comparison has not answered
            }
            if let fresh { s.trustScope?.running = fresh }
        }
        if c.known == "recipe" {
            s.knownMismatches.settleRecipe(.hashMismatch)
            var fresh: ModelLayerVerification? = nil
            if c.after == "fetchFailed" { fresh = .fetchFailed }
            if c.after == "tooLarge" { fresh = .tooLarge }
            if c.after == "verified" { fresh = .verified }
            s.modelLayerVerification = fresh
            s.knownMismatches.settleRecipe(fresh)
        }
        // What the comparison task does when its rows land: the gate never sees rows the known set has not.
        let landed = (s.trustScope?.running ?? []) + (s.listedTrustScopes ?? []).flatMap(\.running)
        if !landed.isEmpty { s.knownMismatches.settle(landed, everyLogSeen: c.beside != "listFailed" && c.beside != "logAbsent") }
        // M2: the record never came (the fetch failed, as after a relaunch on a dead network).
        if c.beside == "noRecord" {
            s.attestation = nil
            s.attestationFetchFailed = true
            s.trustScope = nil
        }
        return s
    }

    /// What the kit's `ask` means on the ask ChatView shows, and that the reason is the row's own line.
    static func expect(_ c: SendGateRuleTests.Vectors.UnboundCase, _ s: ConfidentialSession, lines: [String: String]) {
        #expect(policy(s) == c.policy, "\(c.name): \(policy(s))")
        let reason = s.e2eeDegradedReason
        if let key = c.reason {
            #expect(reason == lines[key], "\(c.name): \(reason ?? "nil")")
        }
        let ask = ChatViewModel().e2eeAsk(session: s)
        switch c.ask {
        case "failed":
            #expect(ask.title == failedTitle && ask.message.contains("tampered"), "\(c.name): \(ask.title) / \(ask.message)")
            #expect(reason != lines["unconfirmed"] && reason != lines["checking"], "\(c.name): a failed block named \(reason ?? "nil")")
        case "unconfirmed":
            #expect(!ask.title.contains("check failed") && ask.title != E2EESendChoice.stillCheckingTitle, "\(c.name): \(ask.title)")
            #expect(!ask.message.contains("tampered") && !ask.message.contains("intercepted"), "\(c.name): \(ask.message)")
            #expect(ask.message.hasPrefix(lines["unconfirmed"] ?? "no line"), "\(c.name): \(ask.message)")
            #expect(ask.choices == [.retryVerification, .dontSend], "\(c.name): \(ask.choices.map(\.label))")
        case "checking":
            #expect(ask.title == E2EESendChoice.stillCheckingTitle, "\(c.name): \(ask.title)")
            #expect(ask.message.hasPrefix(lines["checking"] ?? "no line"), "\(c.name): \(ask.message)")
            #expect(ask.choices == [.retryVerification, .dontSend], "\(c.name): a block never offers a send")
        default:
            #expect(!s.degradeIsHardFailure, "\(c.name): no block")
        }
    }

    /// Every `unboundCases` row that is a state at the gate (the refresh rows run below, through the session's tasks).
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func everyUnboundCaseGivesItsPolicyAskAndReason() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try SendGateRuleTests.vectors() else { return }
            // The tier-downgrade row is TierDowngradeTests'; the session's own tasks run the refresh below as well.
            let cases = v.unboundCases.filter { !Self.ownTests.contains($0.beside ?? "") }
            #expect(cases.count >= 40, "kit 0.9.11 carries the cases")
            for c in cases {
                let s = Self.session(for: c)
                defer { s.trustScopeTask?.cancel() }
                if c.beside == "nonce" { #expect(s.attestation?.nonceEchoed == false, "precondition: the nonce is not echoed") }
                Self.expect(c, s, lines: v.unboundReasonLines)
            }
        }
    }

    /// 2(e): one wording on every surface. The title chip, the hero's line, the refusal after prepare and the trust
    /// sheet's row say unconfirmed (or still checking) when the ask does, and "verification failed" only when it does.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func everySurfaceWordsTheBlockAsTheAskDoes() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try SendGateRuleTests.vectors() else { return }
            for c in v.unboundCases where !Self.ownTests.contains(c.beside ?? "") && c.policy == "block" {
                let s = Self.session(for: c)
                defer { s.trustScopeTask?.cancel() }
                let want: BlockFraming = c.ask == "unconfirmed" ? .unconfirmed : c.ask == "checking" ? .checking
                    : c.ask == "cannotRecheck" ? .cannotRecheck : .failed
                #expect(s.blockFraming == want, "\(c.name): \(String(describing: s.blockFraming))")
                let chip = TrustVerdict.chipCaption(mode: .hardBlock, state: s.attestationState, blockFraming: s.blockFraming)
                let refusal = ChatViewModel.postPrepareRefusal(policy: s.sendPolicy, acceptedDegrade: true, verdictsPending: false,
                                                                framing: s.blockFraming) ?? ""
                #expect(chip.contains("check failed") == (want == .failed), "\(c.name): chip \(chip)")
                #expect(refusal.contains("verification failed") == (want == .failed), "\(c.name): refusal \(refusal)")
                #expect(!refusal.isEmpty, "\(c.name): a block always refuses")
                #expect(chip == ChatViewModel().e2eeAsk(session: s).title, "\(c.name): the chip and the ask's title are one line")
                // A hero still reading "verifying…" is the pending chip's business, not this wording's.
                guard s.attestationState == .degraded || s.attestationState == .none else { continue }
                let summary = TrustHero.summary(s, provider: nil, timedOut: false)
                let hero = s.trustVerdict(summary: summary, audit: (nil, nil), providerDisplayName: "near.ai",
                                          isLocal: false, isSelfHosted: false)
                #expect(hero.heroTitle == "sending blocked", "\(c.name): hero \(hero.heroTitle)")
                #expect(hero.heroSubtitle.hasPrefix("sending is blocked. ") && hero.heroSubtitle.components(separatedBy: "sending is blocked").count == 2,
                        "\(c.name): hero line \(hero.heroSubtitle)")
                #expect(summary.headerSeverity == .failed, "\(c.name): the lock is never calmer than the block")
            }
            #expect(BlockFraming.unconfirmed != .failed)
        }
    }

    /// The trust sheet's row for a mismatching file: "do not trust" only under a log hardware confirms.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func theTrustSheetRowSaysUnconfirmedUnderAnUnboundLog() async throws {
        guard let unbound = try await Self.scope(binding: "notBound", running: "mismatch"),
              let bound = try await Self.scope(binding: "bound", running: "mismatch") else { return }
        let unboundRow = try #require(unbound.running.first { $0.outcome == .mismatch })
        let boundRow = try #require(bound.running.first { $0.outcome == .mismatch })
        #expect(TrustScopeText.runningRow(unboundRow).state.text == TrustScopeText.fileMismatchUnconfirmed)
        #expect(TrustScopeText.runningRow(boundRow).state.text == TrustScopeText.fileMismatch)
        #expect(TrustScopeText.runningRow(unboundRow).state.tone == .broken, "still a broken row: it blocks")
    }

    // MARK: round 4: the known mismatch is stored, and ends only by evidence as strong as the finding

    static func knownRow(bound: Bool) -> TrustScope.RunningRow {
        var row = TrustScope.RunningRow(
            service: .init(service: "proxy", source: .init(commit: commit, file: "prod/unbound0.yaml", fileSHA256: "s"), tag: nil, since: nil),
            outcome: .mismatch)
        row.logConfirmed = bound
        return row
    }

    /// Round 3 audit F1 / Android M1, the one fail-open path: blocked on a recipe mismatch, the user quits and reopens
    /// the app where GitHub doesn't answer. Memory-only, the block was gone and the send went out with no ask.
    /// Kit refresh/relaunch-recipe-unreachable, refresh/relaunch-running-pending.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aRelaunchWithGitHubUnreachableIsStillBlockedWithTheSameAsk() {
        let store = KnownMismatchStore(defaults: UserDefaults(suiteName: "known-relaunch-\(UUID().uuidString)")!)
        let providers = ConfidentialSessionTests.storeMatchingPreviewRecord()
        func launch() -> ConfidentialSession {
            let s = ConfidentialSession(providers: providers, knownMismatchStore: store)
            s.attestationTask?.cancel()
            s.attestation = .preview
            s.lastRequestUsedE2EE = true
            s.trustScope = TrustScope(binding: .notBound, boot: .matches)
            return s
        }
        let first = launch()
        #expect(first.sendPolicy != .block, "precondition: nothing blocks yet")
        first.knownMismatches.settleRecipe(.hashMismatch)
        first.knownMismatches.note([Self.knownRow(bound: false)])
        let ask = ChatViewModel().e2eeAsk(session: first)
        #expect(first.sendPolicy == .block && first.blockFraming == .unconfirmed)

        let second = launch()
        #expect(second.knownMismatches == first.knownMismatches, "the relaunch forgot the known mismatch")
        second.modelLayerVerification = .fetchFailed   // GitHub doesn't answer the recipe check
        #expect(second.sendPolicy == .block && second.degradeIsHardFailure, "the relaunch dropped the block")
        #expect(ChatViewModel().e2eeAsk(session: second) == ask, "not the same ask")
    }

    /// Round 4 audit M1: a switch deleted the stored mismatch, so model A to B and back let a send out before the
    /// comparison re-found the file (every send, with GitHub unreachable). A switch keeps the entry; coming back
    /// restores the block. Kit switch/away-and-back-restores.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aSwitchKeepsTheEntryAndSwitchingBackRestoresTheBlock() throws {
        let row = try #require(try SendGateRuleTests.vectors()?.unboundCases.first { $0.beside == "switchedAwayAndBack" },
                               "kit row switch/away-and-back-restores")
        let store = KnownMismatchStore(defaults: UserDefaults(suiteName: "known-switch-\(UUID().uuidString)")!)
        let providers = ConfidentialSessionTests.storeMatchingPreviewRecord()
        let s = ConfidentialSession(providers: providers, knownMismatchStore: store)
        s.attestationTask?.cancel()
        let context = try #require(s.attestedContext)
        s.knownMismatches.note([Self.knownRow(bound: false)])
        s.refreshAttestation()
        s.attestationTask?.cancel()
        #expect(s.knownMismatches.hasRunning, "a same-context refresh dropped it")

        var other = try #require(providers.activeProvider)
        let original = other.model
        other.model = "z-ai/another-\(UUID().uuidString.prefix(8).lowercased())"
        providers.updateProvider(other)
        s.refreshAttestation()
        s.attestationTask?.cancel()
        #expect(s.knownMismatches.isEmpty, "the other model wears this model's mismatch")
        #expect(store.load(context).hasRunning, "the switch deleted the stored entry")

        other.model = original
        providers.updateProvider(other)
        s.refreshAttestation()
        s.attestationTask?.cancel()
        #expect(s.knownMismatches.hasRunning, "switching back did not restore the known mismatch")
        // No record yet, GitHub not asked: the gate is already blocked, as the kit row says.
        #expect(Self.policy(s) == row.policy, "\(Self.policy(s))")
        #expect(!ChatViewModel().e2eeAsk(session: s).choices.contains(.sendSealedUnconfirmed))
    }

    /// Round 4 audit L1: a stored entry this build can't decode (a later build's shape, a damaged value) read as no
    /// entries, and the next save overwrote it. The raw value is kept under a backup key instead.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func anEntryThatDoesNotDecodeIsKeptNotOverwritten() {
        let defaults = UserDefaults(suiteName: "known-corrupt-\(UUID().uuidString)")!
        let raw = Data("{\"some-context\":{\"known\":{\"shape\":\"of a later build\"},\"savedAt\":1}}".utf8)
        defaults.set(raw, forKey: "trust.knownMismatches")
        let store = KnownMismatchStore(defaults: defaults)
        var known = KnownMismatches()
        known.settleRecipe(.hashMismatch)
        store.save(known, for: "current")
        #expect(store.load("current").recipe, "the new entry was not saved")
        #expect(defaults.data(forKey: "trust.knownMismatches.undecodable") == raw, "the undecodable value was overwritten, not kept")
    }

    /// Round 4 audit L2: the log supplies the keys, so the files kept per context are bounded. Past the bound nothing
    /// is dropped (that would end a block): the context stays blocked until a whole clean comparison of every log.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func theFilesKeptPerContextAreBoundedWithoutDroppingABlock() {
        func row(_ i: Int, _ outcome: RunningPairCheck.Outcome) -> TrustScope.RunningRow {
            var row = TrustScope.RunningRow(
                service: .init(service: "proxy", source: .init(commit: Self.commit, file: "prod/f\(i).yaml", fileSHA256: "s"), tag: nil, since: nil),
                outcome: outcome)
            row.logConfirmed = false
            return row
        }
        var known = KnownMismatches()
        let many = (0..<(KnownMismatches.maxRunning + 20)).map { row($0, .mismatch) }
        known.note(many)
        #expect(known.running.count == KnownMismatches.maxRunning && known.hasRunning)
        // Every listed file now matches: the files past the bound were never listed, so the block stays.
        known.settle((0..<KnownMismatches.maxRunning).map { row($0, .verified) } + [row(KnownMismatches.maxRunning + 1, .inconclusive)],
                     everyLogSeen: true)
        #expect(known.running.isEmpty && known.hasRunning, "the files past the bound were forgotten")
        // A comparison that skipped a log does not end it either; a whole clean one does.
        known.settle([row(0, .verified)], everyLogSeen: false)
        #expect(known.hasRunning)
        known.settle((0..<(KnownMismatches.maxRunning + 20)).map { row($0, .verified) }, everyLogSeen: true)
        #expect(!known.hasRunning, "a whole clean comparison of every log ends it")
    }

    /// The store's cap: past it the oldest OTHER context goes; the one being saved never does.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func theStoreEvictsTheOldestOtherContextNeverTheCurrentOne() {
        let store = KnownMismatchStore(defaults: UserDefaults(suiteName: "known-cap-\(UUID().uuidString)")!)
        var known = KnownMismatches()
        known.settleRecipe(.hashMismatch)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        store.save(known, for: "current", now: start)
        for i in 0..<KnownMismatchStore.maxContexts {
            store.save(known, for: "other-\(i)", now: start.addingTimeInterval(Double(i + 1)))
        }
        #expect(store.load("current").isEmpty, "precondition: the oldest entry went when another context was saved past the cap")
        #expect(store.load("other-0").recipe && store.load("other-\(KnownMismatchStore.maxContexts - 1)").recipe)
        // Saving the current context past the cap evicts another, even though the current one is not the newest.
        store.save(known, for: "other-0", now: start.addingTimeInterval(-10))
        store.save(known, for: "current", now: start.addingTimeInterval(-20))
        #expect(store.load("current").recipe, "the context being saved was evicted")
        #expect(store.load("other-0").isEmpty, "the oldest other context should have gone")
        // An empty set removes the entry.
        store.save(KnownMismatches(), for: "current")
        #expect(store.load("current").isEmpty)
    }

    /// Round 3 audit F2: another listed enclave's unbound mismatch under a bound, clean read log. The comparison
    /// task hands the gate the listed rows and the known set in one turn; with the binding kept per file, a file
    /// pinned by an unbound log is unconfirmed, and failed only once a bound log pins it.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aKnownFileIsFailedOnlyWhenABoundLogPinnedIt() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let s = SendGateRuleTests().session([:])
            #expect(s.trustScope?.binding == .bound, "precondition: the read log is bound and clean")
            s.knownMismatches.settle([Self.knownRow(bound: false)], everyLogSeen: true)
            #expect(s.sendPolicy == .block && s.blockFraming == .unconfirmed, "\(String(describing: s.blockFraming))")
            #expect(s.e2eeDegradedReason == TrustScopeText.runningMismatchUnsignedBanner)
            s.knownMismatches.note([Self.knownRow(bound: true)])
            #expect(s.blockFraming == .failed && s.e2eeDegradedReason == TrustScopeText.runningMismatchSignedBanner)
        }
    }

    /// Round 3 audit F2 and F6, through the session's own tasks: the live list of three enclaves, the second given an
    /// unsigned log whose one file doesn't hash to its pin; GitHub doesn't answer for the others' files. The listed
    /// half of the comparison task is what hands the known set its rows, each with its own log's binding.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aListedEnclavesUnboundMismatchIsKnownAsUnconfirmedThroughTheTask() async throws {
        let c = try LiveCandidates.load()
        var list = c.list
        let unsigned: [String: Any] = ["actions": Self.unsignedActions(files: 1)]
        list[1]["compose_manager_attestation"] = unsigned
        UnboundGitHub.answer.value = Self.served("inconclusive")
        UnboundGitHub.byPath.value = ["/nearai/cvm-compose-files/\(Self.commit)/prod/unbound0.yaml": Self.served("mismatch")]
        defer { UnboundGitHub.byPath.value = [:] }
        // Intel answers for every listed quote: otherwise the others' logs are `.unchecked`, not bound, and the
        // final check could not tell an unsigned log's file from a bound one's.
        let intel = try await Self.intelVerifies(Self.quotes(in: list))
        let s = Self.listedSession(dcap: intel)
        var record = AttestationRecord.preview
        record.modelCandidates = try ListedTrustScopeTests.listed(list, nonce: c.nonce, key: c.key)
        s.verifyTrustScope(for: record)
        defer { s.listedTrustScopeTask?.cancel(); s.trustScopeTask?.cancel(); s.runningComparisonTask?.cancel() }
        await s.listedTrustScopeTask?.value
        await s.runningComparisonTask?.value
        let scopes = try #require(s.listedTrustScopes, "precondition: the listed scopes answered")
        try #require(scopes.count == 3, "precondition: three listed enclaves, got \(scopes.count)")
        #expect(scopes[1].binding == .notBound, "precondition: the second enclave's log is unsigned: \(scopes[1].binding)")
        #expect(scopes[0].binding == .bound && scopes[2].binding == .bound,
                "precondition: the others' logs are bound: \(scopes[0].binding), \(scopes[2].binding)")
        #expect(scopes[1].unconfirmedBreak, "precondition: its file mismatched: \(scopes[1].running.map(\.outcome))")
        #expect(!scopes[0].runningMismatch && !scopes[2].runningMismatch, "precondition: the bound logs' files were unread")
        #expect(s.knownMismatches.hasRunning, "the listed rows never reached the known set")
        #expect(!s.knownMismatches.hasConfirmedRunning, "a file pinned by an unsigned log was recorded as a bound log's")
    }

    /// A 2026-12 simulator probe (round 3): a mismatch known from another listed enclave, then a
    /// refresh on which near.ai's enclave list fails to load. The no-list branch of the comparison task settled the
    /// known set on the read enclave's rows alone, which no longer name that file, so the block was dropped and the
    /// next refresh allowed the send. A list that didn't load is not every log seen (Android's everyLogSeen).
    /// Kit refresh/list-failed-does-not-end.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aFailedListNeverEndsAMismatchKnownFromAListedEnclave() async throws {
        let f = try #require(try ActionLogBindingTests.fixture(), "the live report fixture is missing: this test must not pass without it")
        let c = try LiveCandidates.load()
        var list = c.list
        let unsigned: [String: Any] = ["actions": Self.unsignedActions(files: 1)]
        list[1]["compose_manager_attestation"] = unsigned
        UnboundGitHub.answer.value = Self.served("inconclusive")
        UnboundGitHub.byPath.value = ["/nearai/cvm-compose-files/\(Self.commit)/prod/unbound0.yaml": Self.served("mismatch")]
        defer { UnboundGitHub.byPath.value = [:] }
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    runningPairCheck: Self.pairs())
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = try ListedTrustScopeTests.listed(list, nonce: c.nonce, key: c.key)
        s.verifyTrustScope(for: record)
        defer { s.listedTrustScopeTask?.cancel(); s.trustScopeTask?.cancel(); s.runningComparisonTask?.cancel() }
        await s.listedTrustScopeTask?.value
        await s.runningComparisonTask?.value
        #expect(s.knownMismatches.hasRunning, "precondition: the listed enclave's mismatch is known")

        // The refresh: the list fails to load; the read enclave answers with its own (live, bound) log, whose files
        // GitHub doesn't serve. Nothing here names the known file, and nothing mismatches.
        var refreshed = AttestationRecord.preview
        refreshed.modelCandidates = nil
        refreshed.modelCandidatesListFailed = true
        refreshed.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: f.report)
        refreshed.gpuIntelQuote = f.report["intel_quote"] as? String
        refreshed.gpuNonce = f.expected["request_nonce_sent"] as? String
        s.verifyTrustScope(for: refreshed)
        await s.trustScopeTask?.value
        await s.runningComparisonTask?.value
        #expect(s.trustScope?.running.isEmpty == false && s.trustScope?.runningMismatch == false,
                "precondition: the read log's rows landed, none mismatching: \(String(describing: s.trustScope?.running.map(\.outcome)))")
        #expect(s.knownMismatches.hasRunning, "a refresh whose list failed to load dropped a listed enclave's known mismatch")
    }

    /// The live list with each entry's compose-manager attestation set by `edit` (nil: removed), as listed enclaves.
    static func liveList(_ edit: (Int) -> [String: Any]??) throws -> ModelCandidates.Listed {
        let c = try LiveCandidates.load()
        var list = c.list
        for i in list.indices {
            guard let change = edit(i) else { continue }
            if let log = change { list[i]["compose_manager_attestation"] = log } else { list[i].removeValue(forKey: "compose_manager_attestation") }
        }
        return try ListedTrustScopeTests.listed(list, nonce: c.nonce, key: c.key)
    }

    /// A session over the live list, its fetches scripted, with the live read report (a bound log) unless `readLog` is given.
    static func listedSession(dcap: DCAPService? = nil) -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: dcap ?? DCAPService(services: .offline),
                                    runningPairCheck: pairs())
        s.attestationTask?.cancel()
        return s
    }

    /// Every TDX quote (`intel_quote`, a compose manager's `quote`) anywhere in these reports.
    static func quotes(in reports: [Any]) -> [String] {
        func walk(_ v: Any) -> [String] {
            if let d = v as? [String: Any] {
                return d.flatMap { entry -> [String] in
                    entry.key == "intel_quote" || entry.key == "quote" ? [entry.value as? String].compactMap { $0 } : walk(entry.value)
                }
            }
            return (v as? [Any])?.flatMap(walk) ?? []
        }
        return reports.flatMap(walk).filter { !$0.isEmpty }
    }

    /// Intel answers every one of these quotes verified and up to date; collateral is never fetched for them. A
    /// bound log needs this: under the collateral stub alone every live log reads `.unchecked`, which (rightly) is
    /// never a confirmed log. Each quote still goes through teemoon's own local checks first.
    static func intelVerifies(_ quotes: [String]) async throws -> DCAPService {
        let verified = ok
        return DCAPService(services: .offline)
            .forOneRecord(answering: Dictionary(quotes.map { ($0, verified) }, uniquingKeysWith: { a, _ in a }))
    }

    static func record(listed: ModelCandidates.Listed, readLog: [String: Any]? = nil) throws -> AttestationRecord {
        let f = try #require(try ActionLogBindingTests.fixture(), "the live report fixture is missing")
        var report = f.report
        if let readLog { report["compose_manager_attestation"] = readLog }
        var record = AttestationRecord.preview
        record.modelCandidates = listed
        record.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: report)
        record.gpuIntelQuote = report["intel_quote"] as? String
        record.gpuNonce = f.expected["request_nonce_sent"] as? String
        return record
    }

    static func compare(_ s: ConfidentialSession, _ record: AttestationRecord) async {
        s.verifyTrustScope(for: record)
        await s.trustScopeTask?.value
        await s.listedTrustScopeTask?.value
        await s.runningComparisonTask?.value
    }

    /// Round 4 audit H1: enclave X's log pins a file that mismatches. On the next refresh near.ai serves X's report
    /// with no compose_manager_attestation: X adds no rows and was not counted as skipped, the others' rows don't name
    /// the file, and the block ended with X still listed and holding the key. A listed enclave that serves no log is
    /// not every log seen. Kit refresh/log-absent-does-not-end.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func anEnclaveThatStopsServingItsLogNeverEndsItsKnownMismatch() async throws {
        let unsigned: [String: Any] = ["actions": Self.unsignedActions(files: 1)]
        UnboundGitHub.answer.value = Self.served("inconclusive")
        UnboundGitHub.byPath.value = ["/nearai/cvm-compose-files/\(Self.commit)/prod/unbound0.yaml": Self.served("mismatch")]
        defer { UnboundGitHub.byPath.value = [:] }
        let s = Self.listedSession()
        defer { s.listedTrustScopeTask?.cancel(); s.trustScopeTask?.cancel(); s.runningComparisonTask?.cancel() }
        let first = try Self.record(listed: try Self.liveList { $0 == 1 ? .some(unsigned) : nil })
        await Self.compare(s, first)
        #expect(s.knownMismatches.hasRunning, "precondition: enclave 1's mismatch is known")

        // The refresh: enclave 1 serves no compose_manager_attestation at all. The read log and the other two listed
        // logs are read (their files unread, none mismatching) and none names the file.
        let refreshed = try Self.record(listed: try Self.liveList { $0 == 1 ? .some(nil) : nil })
        await Self.compare(s, refreshed)
        let scopes = try #require(s.listedTrustScopes, "precondition: the listed scopes answered")
        try #require(scopes.count == 3)
        #expect(scopes[1].running.isEmpty && !scopes[1].hardBreak, "precondition: enclave 1 gave no rows and nothing else blocks: \(scopes[1].binding)")
        #expect(scopes[0].running.isEmpty == false && s.trustScope?.running.isEmpty == false, "precondition: the other logs were read")
        #expect(!scopes.contains(where: \.runningMismatch) && s.trustScope?.runningMismatch == false, "precondition: nothing mismatches now")
        #expect(s.knownMismatches.hasRunning, "an enclave that stopped serving its log ended its own known mismatch")
    }

    /// Round 4 audit L6: "a weaker log never ends it", through the session's task rather than the type. A bound log's
    /// file mismatches; on the refresh every enclave serves an unsigned log that names another file, which matches.
    /// Every log is seen, nothing mismatches, the file is no longer named: only the bindings are weaker.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aRefreshOfWeakerLogsNeverEndsABoundLogsMismatchThroughTheTask() async throws {
        UnboundGitHub.answer.value = Self.served("mismatch")   // every file of the live bound logs: other bytes
        let f = try #require(try ActionLogBindingTests.fixture(), "the live report fixture is missing")
        // Intel answers for the read and every listed quote: under the collateral stub alone the logs are `.unchecked`.
        let live = try LiveCandidates.load().list
        let intel = try await Self.intelVerifies(Self.quotes(in: [live, f.report]))
        let s = Self.listedSession(dcap: intel)
        defer { s.listedTrustScopeTask?.cancel(); s.trustScopeTask?.cancel(); s.runningComparisonTask?.cancel() }
        let first = try Self.record(listed: try Self.liveList { _ in nil })
        await Self.compare(s, first)
        let bound = (s.listedTrustScopes ?? []).map(\.binding) + [s.trustScope?.binding].compactMap { $0 }
        try #require(bound.count == 4 && bound.allSatisfy { $0 == .bound }, "precondition: every first log is bound: \(bound)")
        #expect(s.knownMismatches.hasConfirmedRunning, "precondition: a bound log's mismatch is known")

        let unsigned: [String: Any] = ["actions": Self.unsignedActions(files: 1)]
        UnboundGitHub.answer.value = Self.served("verified")
        let refreshed = try Self.record(listed: try Self.liveList { _ in .some(unsigned) }, readLog: unsigned)
        await Self.compare(s, refreshed)
        let scopes = try #require(s.listedTrustScopes)
        #expect(scopes.allSatisfy { $0.binding == .notBound } && s.trustScope?.binding == .notBound, "precondition: every log is unsigned now")
        #expect(scopes.allSatisfy { $0.running.contains { $0.outcome == .verified } } && !scopes.contains(where: \.runningMismatch),
                "precondition: each names one file, and it matches")
        #expect(s.knownMismatches.hasConfirmedRunning, "weaker logs that no longer name the file ended a bound log's mismatch")
    }

    /// The recipe's row on the trust sheet and in the re-check run follows the block's wording; a known mismatch is its
    /// own row; nothing says "isn't confirmed by hardware" while the scope is still out (round 3 F4, Android L1).
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func theRecipeRowIsWordedAsTheBlockIs() {
        #expect(TrustScopeText.recipeMismatch(.init(framing: .failed)) == TrustScopeText.fileMismatch)
        #expect(TrustScopeText.recipeMismatch(.init(framing: nil)) == TrustScopeText.fileMismatch)
        #expect(TrustScopeText.recipeMismatch(.init(framing: .unconfirmed)) == TrustScopeText.fileMismatchUnconfirmed)
        let checking = TrustScopeText.recipeMismatch(.init(framing: .checking))
        #expect(!checking.contains("confirmed by hardware") && !checking.contains("do not trust"), "\(checking)")
        #expect(!TrustScopeText.runningMismatchCheckingBanner.contains("isn't confirmed by hardware"))

        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        s.attestationTask?.cancel()
        s.attestation = .preview
        s.lastRequestUsedE2EE = true
        s.trustScope = TrustScope(binding: .notBound, boot: .matches)
        s.modelLayerVerification = .hashMismatch
        #expect(s.recipeWording == RecipeWording(framing: .unconfirmed, known: false))
        s.knownMismatches.settleRecipe(.hashMismatch)
        s.modelLayerVerification = .fetchFailed
        #expect(s.recipeWording == RecipeWording(framing: .unconfirmed, known: true), "a known mismatch is its own row")
        s.modelLayerVerification = .tooLarge
        #expect(s.sendPolicy == .block, "too large to check never ends a known mismatch")
        s.knownMismatches.settleRecipe(.verified)
        #expect(s.sendPolicy != .block && s.blockFraming == nil)
    }

    // MARK: F1: a known mismatch stays a block across a record refresh

    /// A session whose record carries an unsigned one-file log, its fetches scripted.
    static let clock = LockedBox(Date(timeIntervalSince1970: 1_800_000_000))

    static func refreshable() throws -> (session: ConfidentialSession, record: AttestationRecord)? {
        guard let f = try ActionLogBindingTests.fixture() else { return nil }
        var report = f.report
        let unsigned: [String: Any] = ["actions": unsignedActions(files: 1)]
        report["compose_manager_attestation"] = unsigned
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UnboundGitHub.self]
        let defaults = UserDefaults(suiteName: "unbound-refresh-\(UUID().uuidString)")!
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    provenanceService: ProvenanceService(session: URLSession(configuration: config), defaults: defaults),
                                    dcapService: DCAPService(services: .offline),
                                    runningPairCheck: RunningPairCheck(session: URLSession(configuration: config), defaults: defaults,
                                                                       now: { clock.value }))
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = nil
        record.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: report)
        record.gpuIntelQuote = report["intel_quote"] as? String
        record.gpuNonce = f.expected["request_nonce_sent"] as? String
        s.attestation = record
        s.lastRequestUsedE2EE = true
        return (s, record)
    }

    static func settle(_ s: ConfidentialSession) async {
        await s.trustScopeTask?.value
        await s.runningComparisonTask?.value
    }

    /// Audit F1: blocked on an unbound mismatch, the record is refreshed (retry check, or a record past its
    /// age). Before the fresh comparison answers, and when GitHub doesn't answer at all, the send stays blocked; only
    /// a fresh comparison that matches ends it.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aKnownRunningMismatchStaysABlockAcrossARefresh() async throws {
        guard let (s, record) = try Self.refreshable(), let v = try SendGateRuleTests.vectors() else { return }
        let lines = v.unboundReasonLines
        defer { s.trustScopeTask?.cancel(); s.runningComparisonTask?.cancel() }
        UnboundGitHub.answer.value = Self.served("mismatch")
        s.verifyTrustScope(for: record)
        await Self.settle(s)
        #expect(s.trustScope?.runningMismatch == true && s.sendPolicy == .block, "precondition: blocked on the mismatch")

        // The refresh itself: the scope is gone and nothing has answered. Kit refresh/running-scope-in-flight.
        // The cached outcome is past its lifetime, so the fresh comparison has to ask GitHub, which doesn't answer.
        Self.clock.value = Self.clock.value.addingTimeInterval(RunningPairCheck.cacheLifetime + 60)
        UnboundGitHub.answer.value = Self.served("inconclusive")
        s.verifyTrustScope(for: record)
        #expect(s.trustScope == nil, "precondition: the refresh dropped the scope")
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure, "the refresh dropped the block before anything was re-read")
        #expect(s.e2eeDegradedReason == lines["checking"], "\(s.e2eeDegradedReason ?? "nil")")
        #expect(ChatViewModel().e2eeAsk(session: s).title == E2EESendChoice.stillCheckingTitle)

        // GitHub doesn't answer the fresh comparison. Kit refresh/running-unreachable.
        await Self.settle(s)
        #expect(s.trustScope?.binding == .notBound && s.trustScope?.runningMismatch == false,
                "precondition: the scope landed and its fresh rows are unread, not mismatching: \(String(describing: s.trustScope?.running.map(\.outcome)))")
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure, "a fetch failure cleared a known mismatch")
        #expect(s.e2eeDegradedReason == lines["unconfirmed"], "\(s.e2eeDegradedReason ?? "nil")")

        // The fresh comparison of the same file matches. Kit refresh/running-matches.
        UnboundGitHub.answer.value = Self.served("verified")
        s.verifyTrustScope(for: record)
        await Self.settle(s)
        #expect(s.trustScope?.running.contains { $0.outcome == .verified } == true && s.trustScope?.runningMismatch == false,
                "precondition: \(String(describing: s.trustScope?.running.map(\.outcome)))")
        #expect(!s.degradeIsHardFailure, "a matching fresh comparison ends the block")
    }

    /// Audit F1, the recipe: a `.fetchFailed` after a refresh must not forget a recipe mismatch.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aKnownRecipeMismatchStaysABlockAcrossARefresh() async throws {
        guard let (s, base) = try Self.refreshable(), let v = try SendGateRuleTests.vectors() else { return }
        let lines = v.unboundReasonLines
        // The preview record's own recipe pin: no scripted body hashes to it, so any 200 is a mismatch.
        var record = base
        record.modelComposePath = "prod/unbound0.yaml"
        record.modelComposeCommit = Self.commit
        s.attestation = record
        #expect(record.modelComposePath != nil && record.modelComposeCommit != nil && record.modelFileHash != nil,
                "precondition: the record pins a recipe")
        s.trustScope = TrustScope(binding: .notBound, boot: .matches)
        defer { s.provenanceTask?.cancel() }

        UnboundGitHub.answer.value = Self.served("mismatch")
        s.verifyImageProvenance(for: record)
        await s.provenanceTask?.value
        #expect(s.modelLayerVerification == .hashMismatch && s.sendPolicy == .block, "precondition: blocked on the recipe")

        // Kit refresh/recipe-fetch-failed.
        UnboundGitHub.answer.value = Self.served("inconclusive")
        s.verifyImageProvenance(for: record)
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure, "the refresh dropped the recipe block")
        await s.provenanceTask?.value
        #expect(s.modelLayerVerification == .fetchFailed, "precondition: \(String(describing: s.modelLayerVerification))")
        #expect(s.sendPolicy == .block && s.degradeIsHardFailure, "a fetch failure forgot the recipe mismatch")
        #expect(s.e2eeDegradedReason == lines["unconfirmed"], "\(s.e2eeDegradedReason ?? "nil")")

        // refresh/recipe-matches needs bytes that hash to the pin: KnownMismatchesTests covers the clearing.
    }

    /// The session's own comparison task (`verifyTrustScope`), not a scope handed in: the mismatch lands after (a)(b)
    /// answered and blocks the next send with the unconfirmed line.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func theSessionsOwnComparisonBlocksOnAnUnboundMismatch() async throws {
        guard let f = try ActionLogBindingTests.fixture(), let v = try SendGateRuleTests.vectors() else { return }
        let line = try #require(v.vectors.first { $0.name == "unbound/running-mismatch" }?.reasonLine)
        var report = f.report
        let unsigned: [String: Any] = ["actions": Self.unsignedActions(files: 1)]
        report["compose_manager_attestation"] = unsigned
        UnboundGitHub.answer.value = Self.served("mismatch")
        UnboundGitHub.hosts.value = []
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    runningPairCheck: Self.pairs())
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = nil
        record.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: report)
        record.gpuIntelQuote = report["intel_quote"] as? String
        record.gpuNonce = f.expected["request_nonce_sent"] as? String
        s.attestation = record
        s.lastRequestUsedE2EE = true
        s.verifyTrustScope(for: record)
        defer { s.trustScopeTask?.cancel(); s.runningComparisonTask?.cancel() }
        await s.trustScopeTask?.value
        await s.runningComparisonTask?.value
        #expect(s.trustScope?.binding == .notBound && s.trustScope?.boot == .matches, "precondition: unbound, boot log present")
        #expect(s.trustScope?.runningMismatch == true, "the comparison ran for an unbound log: \(String(describing: s.trustScope?.running.map(\.outcome)))")
        #expect(s.degradeIsHardFailure && s.sendPolicy == .block)
        #expect(s.e2eeDegradedReason == line, "\(s.e2eeDegradedReason ?? "nil")")
        #expect(UnboundGitHub.hosts.value.allSatisfy { $0 == "raw.githubusercontent.com" }, "\(UnboundGitHub.hosts.value)")
    }
}

/// raw.githubusercontent.com, scripted: one answer for every path. Nothing reaches the network.
private final class UnboundGitHub: URLProtocol, @unchecked Sendable {
    static let answer = LockedBox<(Int, Data)>((503, Data()))
    /// Answers for single paths, before `answer`.
    static let byPath = LockedBox<[String: (Int, Data)]>([:])
    static let hosts = LockedBox<[String]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let host = url.host ?? ""
        Self.hosts.withValue { $0.append(host) }
        let (status, body) = Self.byPath.value[url.path] ?? Self.answer.value
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
