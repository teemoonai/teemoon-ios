//
//  UnattributedServicesRollupTests.swift
//  teemoonTests
//
//  protects: the everyday review claim never covers services no retained log entry attributes (Android led, the audit
//  round of 2026-12-22). near.ai prunes its signed action log: on the DeepSeek-V4.1-Flash-1017 machines of that day the
//  retained entries attribute 5 of the 19 services the newest recipe revision names (the two proxies, nginx, the GPU
//  exporter, the registrar). The eight engines and the router, which read every message in the clear, have no entry:
//  nothing ties what runs there to a revision anyone reviewed. The rollup took its rows from the log alone, so once
//  every page it asked for existed the node read "reviewed". Rule: a service the newest running revision of a file names
//  and no retained entry attributes is a gap, "fable miniaudit incomplete" (`.incomplete`): never a
//  finding, never a block, and the send gate does not read it.
//
//  Inputs: the gateway's recorded list for that model and the two recipe revisions its first machine's log names, as
//  GitHub served them (LiveFleet20261222.swift). The index is built here: a passing page for the measured config, the
//  guest OS, the running compose manager and every running revision, which is the state the audit warned of, not
//  today's index.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@Suite("Services no log entry attributes are a gap, not a review", .serialized)
@MainActor
struct UnattributedServicesRollupTests {
    typealias Fleet = LiveFleet20261222

    static let model = "deepseek-ai/DeepSeek-V4.1-Flash-1017"
    static let attributed: Set<String> = ["proxy-dsv41", "proxy-dsv41-abliterated", "nginx", "dcgm-dsv41", "model-proxy-registrar"]

    /// The model's list with each entry's scope, (c) included, through the app's own fetch-and-walk; GitHub is the
    /// recording. Only the first machine's two revisions were kept whole, so only entry 0 is complete.
    static func listedWithScopes() async throws -> (listed: ModelCandidates.Listed, scopes: [TrustScope]) {
        let listed = try Fleet.list(for: model).listed()
        let bound = await LiveFleet20261222Tests.scopes(listed)
        return (listed, await ModelCandidates.runningRows(listed, scopes: bound, pairs: Fleet.recordedPairs()))
    }

    /// A passing page for everything the rollup asks about these enclaves: each measured config and guest OS, the compose
    /// manager each log names as running, and every running revision.
    static func everythingPaged(_ enclaves: [ModelCandidates.Enclave], _ scopes: [TrustScope]) throws -> AuditIndex {
        let manager = AuditIndex.normalizedRef("nearaidev/compose-manager")
        let managers = Set(scopes.compactMap { $0.composeManager.map { $0.running ?? $0.declared } })
        var manifests: [String: [String]] = [:]
        for source in Set(scopes.flatMap { $0.running.map(\.service.source) }) {
            manifests["\(ProvenanceService.modelComposeRepo)/\(source.file)", default: []].append(source.fileSHA256)
        }
        var index = AuditIndex.Index(schema: 1, images: [manager: Array(managers)], sources: nil, projects: nil, tagAudits: nil,
                                     manifests: manifests, measured: enclaves.map(\.composeHash),
                                     os: enclaves.compactMap(\.osImageHash), verdicts: nil)
        let bare = AuditIndex(fixedIndex: index)
        var pages: [URL] = []
        for digest in managers { pages.append(try #require(bare.imageAuditURL(image: "nearaidev/compose-manager", digest: "sha256:\(digest)"))) }
        for enclave in enclaves {
            pages.append(try #require(bare.measuredAuditURL(composeHash: enclave.composeHash)))
            let osHash = try #require(enclave.osImageHash)
            pages.append(try #require(bare.osAuditURL(osImageHash: osHash)))
        }
        for scope in scopes {
            for source in scope.running.map(\.service.source) {
                pages.append(try #require(bare.manifestAuditURL(path: source.file, fileSHA256: source.fileSHA256)))
            }
        }
        index.verdictClass = Dictionary(pages.map { (ListedReviewedRowTests.page($0), "qualified-pass") }, uniquingKeysWith: { a, _ in a })
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }

    /// What the test stands on: the recorded log is bound and clean, every file it names hashes to its pin, it
    /// attributes 5 of the newest revision's 19 services, and every page the rollup asks for exists and passes.
    @Test func theRecordedLogAttributesFiveOfNineteenServices() async throws {
        let (listed, scopes) = try await Self.listedWithScopes()
        let enclave = listed.enclaves[0], scope = scopes[0]
        #expect(enclave.instanceID.hasPrefix("a7b85a92") && enclave.result == .clean)
        #expect(scope.binding == .bound && scope.boot == .matches && !scope.hardBreak && !scope.listedEvidenceAbsent)
        #expect(Set(scope.running.map(\.service.service)) == Self.attributed)
        #expect(scope.running.allSatisfy { $0.outcome == .verified && !$0.undecidable }, "\(scope.running.map(\.outcome))")
        let newest = try #require(String(data: try Fleet.recipeBody("e1a3d558"), encoding: .utf8))
        #expect(ActionLogReading.serviceNames(inCompose: newest).count == 19)
        let audit = try Self.everythingPaged([enclave], [scope])
        #expect(audit.isFreshForEveryday)
        #expect(!TrustScope.runningManagerUnreviewed(scope.composeManager) { audit.imageAuditURL(image: "nearaidev/compose-manager", digest: "sha256:\($0)") })
        #expect(scope.running.allSatisfy { audit.manifestAuditURL(path: $0.service.source.file, fileSHA256: $0.service.source.fileSHA256) != nil })
    }

    /// The finding: with a page for everything the log names, the machine must still read "not everything here has been
    /// reviewed yet".
    @Test func aListedMachineWhoseEnginesNoLogEntryAttributesIsNotReviewed() async throws {
        let (listed, scopes) = try await Self.listedWithScopes()
        let audit = try Self.everythingPaged([listed.enclaves[0]], [scopes[0]])
        let rollup = ModelNodeAudit.listedState(listed.enclaves[0], scope: scopes[0], host: nil, audit: audit)
        #expect(rollup.state == .incomplete, "14 of 19 services have no log entry: a gap, not a review")
        #expect(rollup.leaksExposure == nil)
    }

    // MARK: the walk

    /// What one listed entry's retained log leaves unattributed, by the app's own walk over the recorded fetches.
    static func unattributed(_ entry: [String: Any]) -> [String] {
        guard let actions = Fleet.actions(entry) else { return [] }
        let running = Fleet.running(entry)
        return TrustScope.unattributed(actions: actions, names: running.names, rows: running.rows)
    }

    /// Each listed scope as the app fills it, (c) from the recorded fetches: rows and what the log leaves unattributed.
    static func replayedScopes(_ answer: Fleet.Answer, _ listed: ModelCandidates.Listed) async -> [TrustScope] {
        var scopes = await LiveFleet20261222Tests.scopes(listed)
        for i in scopes.indices where i < answer.list.count {
            scopes[i].running = Fleet.running(answer.list[i]).rows
            scopes[i].unattributedServices = unattributed(answer.list[i])
        }
        return scopes
    }

    /// The audit round's count: on the DeepSeek 1017 machines 14 and 12 of the newest revision's 19 services, the eight
    /// engines and the router among them; on the shared machine 26; on GLM's own machine and Qwen3.8's nothing; an
    /// SEV-SNP guest has no log to prune.
    @Test func theRetainedLogsLeaveTheseServicesUnattributed() throws {
        var seen: [String: Set<String>] = [:]
        for answer in Fleet.lists {
            let listed = try answer.listed()
            for (entry, enclave) in zip(answer.list, listed.enclaves) {
                seen[String(enclave.instanceID.prefix(8)), default: []].formUnion(Self.unattributed(entry))
            }
        }
        let engines = (0...3).flatMap { ["model-vllm-dsv41-p\($0)", "model-vllm-dsv41-d\($0)"] } + ["pd-router-dsv41"]
        // on the second, two of the first's names (the downloader, the collector) still have an entry, from an older file
        for (machine, count) in [("a7b85a92", 14), ("7bb9af0a", 12)] {
            let gone = try #require(seen[machine])
            #expect(gone.count == count, "\(machine): \(gone.sorted())")
            #expect(gone.isSuperset(of: engines), "\(machine): \(gone.sorted())")
            #expect(gone.isDisjoint(with: Self.attributed), "\(machine)")
        }
        #expect(seen["19aea169"] == [])
        #expect(seen["0e37e762"] == [])
        // the shared machine: among them the five that sit on a request's path
        let shared = try #require(seen["a8a25faa"])
        #expect(shared.count == 26, "\(shared.sorted())")
        #expect(shared.isSuperset(of: ["model-vllm-qwen3-embedding-0.6b-tp1", "model-vllm-qwen3-reranker-0.6b-tp1",
                                       "model-privacy-filter", "sidecar-glm53-netns-a", "sage-dstack"]), "\(shared.sorted())")
        for snp in ["1ca6cfae", "1c610454", "13cd2e59", "ed386204"] { #expect(seen[snp] == [], "\(snp)") }
    }

    /// The scope carries the walk's answer through the app's own fetches, the same as the offline replay's.
    @Test func theScopeCarriesWhatItsLogLeavesUnattributed() async throws {
        let (_, scopes) = try await Self.listedWithScopes()
        let answer = try Fleet.list(for: Self.model)
        #expect(scopes[0].unattributedServices.count == 14, "\(scopes[0].unattributedServices)")
        #expect(Set(scopes[0].unattributedServices) == Set(Self.unattributed(answer.list[0])))
    }

    /// A file whose only rows the log can't vouch for is left out, a revision that can't be read names nothing, and a
    /// name some entry decided (up or down) is never unattributed.
    @Test func onlyAVouchedFilesUndecidedNamesCount() {
        let sha = String(repeating: "ab", count: 32)
        let up: [String: Any] = ["action": "compose_up", "commit": String(repeating: "c", count: 40), "file": "prod/a.yaml",
                                 "file_sha256": sha, "services": ["proxy"]]
        let down: [String: Any] = ["action": "compose_down", "commit": String(repeating: "d", count: 40), "file": "prod/a.yaml",
                                   "services": ["old"]]
        let actions = [down, up]
        let names = ["proxy", "engine", "old"]
        let rows = ActionLogReading.runningServices(actions: actions) { _ in names }
        #expect(rows.map(\.service) == ["proxy"])
        #expect(ActionLogReading.unattributedServices(actions: actions, servicesIn: { _ in names }, vouched: rows) == ["engine"])
        #expect(ActionLogReading.unattributedServices(actions: actions, servicesIn: { _ in names }, vouched: []) == [],
                "no row the log vouches for: nothing says the file still runs")
        #expect(ActionLogReading.unattributedServices(actions: actions, servicesIn: { _ in nil }, vouched: rows) == [],
                "an unread revision names nothing")
    }

    // MARK: both rollup places

    /// The read enclave's place: reviewed on its own pages, a gap once its log leaves a running service unattributed.
    @Test func theReadEnclavesRollupCountsAnUnattributedServiceAsNotCovered() throws {
        let audit = try ListedReviewedRowTests.audit()
        func read(unattributed: Bool) throws -> EverydayAuditState? {
            ModelNodeAudit.state(groups: [try ListedReviewedRowTests.readGroup(audit)], hasAttestation: true, trace: .pending,
                                 host: nil, audit: audit, unattributed: unattributed).state
        }
        #expect(try read(unattributed: false) == .reviewed, "precondition")
        #expect(try read(unattributed: true) == .incomplete)
    }

    /// A listed enclave's place, and the control: the same machine and pages with every service attributed is reviewed.
    @Test func aListedMachineWithEveryServiceAttributedStaysReviewed() async throws {
        let (listed, scopes) = try await Self.listedWithScopes()
        let audit = try Self.everythingPaged([listed.enclaves[0]], [scopes[0]])
        var attributed = scopes[0]
        attributed.unattributedServices = []
        #expect(ModelNodeAudit.listedState(listed.enclaves[0], scope: attributed, host: nil, audit: audit).state == .reviewed)
        #expect(ModelNodeAudit.listedState(listed.enclaves[0], scope: scopes[0], host: nil, audit: audit).state == .incomplete)
    }

    /// The session keeps what the walk found on each listed scope: the comparison's rows land field by field.
    @Test func theSessionKeepsEachListedScopesUnattributedServices() async throws {
        let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                          dcapService: DCAPService(services: .offline),
                                          runningPairCheck: Fleet.recordedPairs())
        session.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = try Fleet.list(for: Self.model).listed()
        session.verifyTrustScope(for: record)
        defer { session.listedTrustScopeTask?.cancel(); session.trustScopeTask?.cancel(); session.runningComparisonTask?.cancel() }
        await waitFor(timeout: .seconds(30)) { session.listedTrustScopes?.first?.running.isEmpty == false }
        #expect(Set(session.listedTrustScopes?.first?.running.map(\.service.service) ?? []) == Self.attributed)
        #expect(session.listedTrustScopes?.first?.unattributedServices.count == 14)
    }

    // MARK: display only

    /// A gap only: the hero stays green and the gate is untouched, on the read scope and on a listed one.
    @Test func unattributedServicesNeverReachTheGateOrTheHero() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .clean]))
            s.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches), TrustScope(binding: .bound, boot: .matches)]
            let before = (s.sendPolicy, s.attestationState, s.e2eeDegradedReason, s.degradeIsHardFailure, s.e2eeBindingIntact)
            #expect(before.0 == .allow)
            s.trustScope?.unattributedServices = ["model-vllm-dsv41-p0", "pd-router-dsv41"]
            s.listedTrustScopes?[1].unattributedServices = ["model-vllm-dsv41-d0"]
            #expect(s.sendPolicy == .allow)
            #expect(s.attestationState == before.1 && s.e2eeDegradedReason == nil)
            #expect(s.degradeIsHardFailure == before.3 && s.e2eeBindingIntact == before.4)
            #expect(s.trustScope?.hardBreak == false && s.listedScopeBroken == false)
            #expect(TrustVerdict.heroSeverity(.ok, auditState: .incomplete, provenanceUnchecked: false) == .ok)
        }
    }

    /// The files that decide a send never name the field: only the rollup reads it.
    @Test func theGateNeverReadsUnattributedServices() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["teemoon/Confidential/ConfidentialSession+Verdict.swift", "teemoon/Chat/ChatViewModel.swift",
                     "teemoon/Presentation/SendChoices.swift", "teemoon/Confidential/TrustScopeText.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            #expect(!source.contains("unattributed"), "\(path) reads the unattributed services")
        }
    }

    // MARK: every model of the recording

    /// Where each model ends, with a passing page for everything its machines' logs name: each listed machine's place in
    /// the rollup and the model's row (the worst of them). A machine whose log attributes every service is
    /// reviewed; one with unattributed services, or an SEV-SNP guest (no log at all), is "not everything here has been
    /// reviewed yet".
    @Test func everyModelEndsWhereItsMachinesLogsLeaveIt() async throws {
        let machine: [String: EverydayAuditState] = [
            "a7b85a92": .incomplete, "7bb9af0a": .incomplete,    // DeepSeek 1017: 14 and 12 unattributed
            "19aea169": .reviewed,                                // GLM's own machine: every service attributed
            "a8a25faa": .incomplete,                              // the shared machine: 26 unattributed
            "0e37e762": .reviewed,                                // Qwen3.8's machine: every service attributed
            "1ca6cfae": .incomplete, "1c610454": .incomplete,    // 1214, AMD SEV-SNP: no log
            "13cd2e59": .incomplete, "ed386204": .incomplete,    // Kimi K3.1 Pro, AMD SEV-SNP: no log
        ]
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for answer in Fleet.lists {
                let amd = try await LiveFleet20261222Tests.amdVerdicts(try answer.listed(), at: answer.at)
                let listed = ModelCandidates.adopting(amd, in: try answer.listed())
                let scopes = await Self.replayedScopes(answer, listed)
                let audit = try Self.everythingPaged(listed.enclaves, scopes)
                var states: [EverydayAuditState] = []
                for (enclave, scope) in zip(listed.enclaves, scopes) {
                    let state = ModelNodeAudit.listedState(enclave, scope: scope, host: nil, audit: audit).state
                    #expect(state == machine[String(enclave.instanceID.prefix(8))], "\(answer.model) on \(enclave.instanceID.prefix(8)): \(state)")
                    states.append(state)
                }
                // each model lists at least one machine with a gap, so its row is the gap
                let rollups: [ModelNodeAudit.Rollup] = states.map { (state: $0, leaksExposure: nil) }
                #expect(ModelNodeAudit.worst(rollups).state == .incomplete, "\(answer.model)")
                // an AMD guest is shown as a guest with no log: not bound, its launch matching, nothing unattributed
                for (enclave, scope) in zip(listed.enclaves, scopes) where enclave.snpLeg != nil {
                    #expect(scope == TrustScope(binding: .notBound, boot: .matches), "\(answer.model)")
                    #expect(scope.listedEvidenceAbsent && !scope.hardBreak)
                }
            }
        }
    }

    /// The send, for every model: sealed, with no question, whatever the rollup says. The read legs were not recorded,
    /// so the session is the gate's baseline (everything on the read side verified) with the recorded list, AMD's
    /// verdicts on it and its scopes.
    @Test func everyModelSendsSealedWhateverItsLogsLeaveUnattributed() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for answer in Fleet.lists {
                let amd = try await LiveFleet20261222Tests.amdVerdicts(try answer.listed(), at: answer.at)
                let listed = ModelCandidates.adopting(amd, in: try answer.listed())
                let s = ModelCandidatesGateTests.session(listed)
                s.dcapVerification?.listed = listed.enclaves.map(NoIntelQuoteEnclaveTests.listedSlot)
                s.listedTrustScopes = await Self.replayedScopes(answer, listed)
                #expect(s.e2eeDegradedReason == nil, "\(answer.model): \(s.e2eeDegradedReason ?? "")")
                #expect(s.sendPolicy == .allow, "\(answer.model)")
                #expect(!s.degradeIsHardFailure && !s.listedScopeBroken, "\(answer.model)")
            }
        }
    }
}
