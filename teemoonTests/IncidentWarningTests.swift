//
//  IncidentWarningTests.swift
//  teemoonTests
//
//  The incident warning beyond the kit (conformance/incidentwarning.json): the provider mapping, the session's
//  inputs (the loaded index, the active provider, the resolved path's images), and records the indexer never writes.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct IncidentWarningTests {

    static func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    static func liveAudit() throws -> AuditIndex {
        let index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        return AuditIndex(fixedIndex: index, loadedAt: date("2026-11-25T00:00:00Z"))
    }

    static func incident(_ status: String, _ scope: [(String, String)], _ from: String, _ to: String?) -> AuditIndex.Incident {
        .init(status: status, summary: nil, scope: scope.map { .init(kind: $0.0, id: $0.1) },
              window: .init(from: from, to: to), sources: nil)
    }

    @Test func theEverydayTailIsThirtyDays() {
        #expect(IncidentWarning.everydayAfterClose == 30 * 86400)
    }

    @Test func onlyANearAIChatAnswersToNearai() {
        #expect(IncidentWarning.providerID(of: .nearAI) == "nearai")
        #expect(IncidentWarning.providerID(of: .fireworks) == nil)
        #expect(IncidentWarning.providerID(of: nil) == nil)
    }

    @Test func theLiveIndexWarnsEveryNearAIChat() throws {
        let audit = try Self.liveAudit()
        let today = IncidentWarning.evaluate(audit: audit, provider: .nearAI, chatPath: nil, knownImages: nil, now: Self.date("2026-11-25T12:00:00Z"))
        #expect(today.level == .everyday)
        #expect(today.matching.map(\.incident.summary) == [audit.index?.incidents?.records.values.first?.summary])
        // seen while the window ran: its own 30 days (kit incidentwarning 0.4.0)
        let later = IncidentWarning.evaluate(audit: audit, provider: .nearAI, chatPath: .ambiguous("x"), knownImages: nil,
                                             now: Self.date("2026-12-10T00:00:00Z"), firstSeen: { _ in Self.date("2026-11-07T00:00:00Z") })
        #expect(later.level == .expertOnly)
        #expect(IncidentWarning.evaluate(audit: audit, provider: .fireworks, chatPath: nil, knownImages: nil, now: Self.date("2026-11-25T12:00:00Z")) == .none)
    }

    @Test func noIndexIsNoWarning() {
        #expect(IncidentWarning.evaluate(audit: AuditIndex(fixedIndex: nil, defaults: UserDefaults(suiteName: #function)!),
                                         provider: .nearAI, chatPath: nil, knownImages: nil, now: Date()) == .none)
    }

    /// The session reads the resolved path's hop images; an unresolved one falls to the known image set.
    @Test func theSessionInputIsThePathsHopImages() throws {
        let digest = String(repeating: "ab", count: 32), other = String(repeating: "ef", count: 32)
        var index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        index.incidents = .init(records: ["incidents/x.md": Self.incident(
            "open", [("provider", "nearai"), ("image", "docker.io/nearaidev/sglang@sha256:\(digest)")], "2026-11-20", nil)])
        let audit = AuditIndex(fixedIndex: index, loadedAt: Date())
        let source = ActionLogReading.Source(commit: "c", file: "prod/x.yaml", fileSHA256: "f")
        let hops = [ChatPath.Hop(service: "nginx", source: source, image: .init(image: "nginx", digest: other)),
                    ChatPath.Hop(service: "engine", source: source, image: .init(image: "docker.io/nearaidev/sglang", digest: digest))]
        let now = Self.date("2026-11-25T12:00:00Z")
        func run(_ path: ChatPath.Result?, _ known: IncidentWarning.KnownImages? = nil) -> IncidentWarning.Result {
            IncidentWarning.evaluate(audit: audit, provider: .nearAI, chatPath: path, knownImages: known, now: now)
        }
        // 1.1.2 (android leads): each match names its page
        #expect(run(.path(hops)) == .init(level: .everyday, matching: index.incidents!.records.values.map { .init(incident: $0, unplaced: false, page: "incidents/x.md") }))
        #expect(run(.path(Array(hops.prefix(1)))) == .none)
        #expect(run(.ambiguous("x")).level == .everyday && run(.ambiguous("x")).anyUnplaced)
        #expect(run(nil).anyUnplaced, "no path yet is unresolved too")
        #expect(run(.ambiguous("x"), .init(digests: [other])) == .none, "known absent")
        #expect(run(.ambiguous("x"), .init(digests: [digest.uppercased()])).anyUnplaced)
        let unread = [hops[0], ChatPath.Hop(service: "engine", source: source, image: nil)]
        #expect(IncidentWarning.pathImages(.path(unread)) == nil, "a hop whose image is unread leaves the path unplaced")
        #expect(run(.path(unread), .init(digests: [other])) == .none)
    }

    @Test func aRepositoryIsComparedWithoutRegistryLibraryOrTag() {
        #expect(IncidentWarning.repo("docker.io/nearaidev/sglang:v0.5.23") == "nearaidev/sglang")
        #expect(IncidentWarning.repo("nearaidev/sglang") == "nearaidev/sglang")
        #expect(IncidentWarning.repo("docker.io/library/alpine:3.20") == "alpine")
        #expect(IncidentWarning.repo("ghcr.io/org/x@sha256:00") == "org/x")
        #expect(IncidentWarning.repo("localhost:5000/x:1") == "x")
    }

    static let ref = ProvenanceService.ImageRef(image: "nearaidev/sglang", digest: String(repeating: "ab", count: 32))
    static let mgr = ProvenanceService.ImageRef(image: "nearaidev/compose-manager", digest: String(repeating: "12", count: 32))

    static func known(provenance: ProvenanceService.ManifestProvenance? = .allVerified(verified: [mgr], thirdParty: []),
                      named: Bool = false, layer: ModelLayerVerification? = nil, manifest: String? = nil,
                      readRunning: [ProvenanceService.ImageRef]? = nil, listed: Int? = nil, listFailed: Bool = false,
                      scopes: [TrustScope]? = nil) -> IncidentWarning.KnownImages? {
        IncidentWarning.knownImages(
            provenance: provenance, recordNamesModelLayer: named, modelLayer: layer, modelLayerManifest: manifest,
            readRunning: readRunning, listed: listed.map { n in ModelCandidates.Listed(enclaves: Array(repeating: enclave, count: n)) },
            listFailed: listFailed, listedScopes: scopes)
    }
    static let enclave = ModelCandidates.Enclave(instanceID: "i", composeHash: "c", appID: "a", keyProviderID: nil, mrKMS: nil, result: .clean)

    static func scope(_ images: [ProvenanceService.ImageRef]?) -> TrustScope {
        var s = TrustScope(binding: .notBound, boot: .absent)
        s.runningImages = images
        return s
    }

    @Test func theKnownImageSetIsCantTellUntilEveryPartIsIn() {
        #expect(Self.known(provenance: nil) == nil, "provenance not in")
        #expect(Self.known(listFailed: true) == nil, "the list failed")
        #expect(Self.known(named: true, layer: .fetchFailed) == nil, "the record names a model layer that didn't verify")
        #expect(Self.known(named: true, layer: nil) == nil)
        #expect(Self.known(listed: 2, scopes: [Self.scope([Self.ref])]) == nil, "a listed scope not in yet")
        #expect(Self.known(listed: 1, scopes: nil) == nil)
        #expect(Self.known(listed: 2, scopes: [Self.scope([Self.ref]), Self.scope(nil)]) == nil, "a listed scope's images unread")
    }

    @Test func theKnownImageSetUnitesTheReadRowsAndEveryListedEnclave() throws {
        let failed = ProvenanceService.Failure(ref: Self.ref, reason: .unverified(.fetchFailed("404")))
        let a = try #require(Self.known(provenance: .incomplete(verified: [Self.mgr], failures: [failed], thirdParty: [])))
        #expect(a.digests == [Self.mgr.digest, Self.ref.digest], "a failed row is still a row the enclave runs")
        let b = try #require(Self.known(named: true, layer: .verified, readRunning: [Self.ref],
                                        listed: 1, scopes: [Self.scope([.init(image: "x", digest: "CD")])]))
        #expect(b.digests == [Self.mgr.digest, Self.ref.digest, "cd"])
        #expect(!b.mayRun(repo: "nearaidev/other", digest: "ff"))
        let tagged = try #require(Self.known(manifest: "services:\n  engine:\n    image: docker.io/nearaidev/sglang:v0.5.23\n"))
        #expect(tagged.mayRun(repo: "nearaidev/sglang", digest: "ff"), "a tag-pinned row of the repository can't rule a digest out")
    }

    @Test func runningImagesNeedEveryServicesFile() {
        let src = ActionLogReading.Source(commit: "c", file: "prod/x.yaml", fileSHA256: "f")
        let d = String(repeating: "ab", count: 32)
        let text = "services:\n  engine:\n    image: nearaidev/sglang@sha256:\(d)\n  other:\n    image: alpine:3\n"
        let engine = ActionLogReading.RunningService(service: "engine", source: src, tag: nil, since: nil)
        let other = ActionLogReading.RunningService(service: "other", source: src, tag: nil, since: nil)
        #expect(TrustScope.runningImages([engine], texts: [src: text])?.map(\.digest) == [d])
        #expect(TrustScope.runningImages([engine], texts: [:]) == nil, "file unread")
        #expect(TrustScope.runningImages([engine, other], texts: [src: text]) == nil, "a tag-pinned service")
        #expect(TrustScope.runningImages([], texts: [:]) == nil, "no services read is not an empty set")
    }

    /// The state the trust screen reads, on the session: the active provider and the session's clock.
    @Test func theSessionExposesTheResult() throws {
        let store = ProviderStore(inMemory: true)
        store.addProvider(.fireworks)
        store.addProvider(.nearAI)
        store.currentProviderID = Provider.fireworks.id.uuidString
        let session = ConfidentialSession(providers: store)   // Fireworks: no attestation fetch
        session.now = { Self.date("2026-11-25T12:00:00Z") }
        session.incidentFirstSeen = { _ in Self.date("2026-11-07T00:00:00Z") }   // seen while the window ran
        let audit = try Self.liveAudit()
        #expect(session.incidentWarning(audit: audit) == .none)
        store.currentProviderID = Provider.nearAI.id.uuidString
        #expect(session.incidentWarning(audit: audit).level == .everyday)
        session.now = { Self.date("2026-12-10T00:00:00Z") }
        #expect(session.incidentWarning(audit: audit).level == .expertOnly)
    }

    // MARK: The month starts when this device first loads the incident (the maintainer 2026-12-08: "The incident screen should
    // stay for a month after launch, not dismiss tomorrow")

    @Test func aClosedIncidentFirstSeenTodayStaysEverydayForThirtyDaysThenEnds() {
        let closed = Self.incident("closed", [("provider", "nearai")], "2026-11-06", "2026-11-08")
        let seen = Self.date("2026-12-08T12:00:00Z")
        #expect(IncidentWarning.level(of: closed, now: seen, firstSeen: seen) == .everyday)
        #expect(IncidentWarning.level(of: closed, now: seen.addingTimeInterval(29 * 86400), firstSeen: seen) == .everyday)
        #expect(IncidentWarning.level(of: closed, now: seen.addingTimeInterval(30 * 86400 + 1), firstSeen: seen) == .expertOnly)
    }

    @Test func theWindowPlusThirtyDaysNoLongerEndsItEarly() {
        let closed = Self.incident("closed", [("provider", "nearai")], "2026-11-06", "2026-11-08")
        let now = Self.date("2026-12-12T00:00:00Z")   // the old rule ended it on 2026-12-09 12:00Z
        #expect(IncidentWarning.level(of: closed, now: now, firstSeen: Self.date("2026-12-08T00:00:00Z")) == .everyday)
        #expect(IncidentWarning.level(of: closed, now: now, firstSeen: nil) == .everyday, "no record yet reads as now")
        // seen while it was still running: the month still runs from the window's end, never ends before it
        #expect(IncidentWarning.level(of: closed, now: Self.date("2026-12-05T00:00:00Z"), firstSeen: Self.date("2026-11-07T00:00:00Z")) == .everyday)
    }

    @Test func theFirstLoadIsRecordedOnceAndNeverOverwritten() throws {
        let suite = "IncidentFirstSeen.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let closed = Self.incident("closed", [("provider", "nearai")], "2026-11-06", "2026-11-08")
        let first = Self.date("2026-12-08T12:00:00Z")
        IncidentFirstSeen.record([closed], now: first, in: store)
        IncidentFirstSeen.record([closed], now: first.addingTimeInterval(86400), in: store)
        #expect(IncidentFirstSeen.date(for: closed, in: store) == first)
    }

    /// Records the indexer refuses but the decode keeps: fail toward the warning.
    @Test func aClosedRecordWithoutAnEndStillWarns() {
        let now = Self.date("2026-11-25T12:00:00Z")
        let noEnd = Self.incident("closed", [("provider", "nearai")], "2026-11-06", nil)
        #expect(IncidentWarning.evaluate(incidents: [noEnd], provider: "nearai", model: nil, pathImages: nil, knownImages: nil, now: now).level == .everyday)
        let unknown = Self.incident("investigating", [("provider", "nearai")], "2026-09-01", "2026-09-02")
        #expect(IncidentWarning.evaluate(incidents: [unknown], provider: "nearai", model: nil, pathImages: nil, knownImages: nil, now: now).level == .everyday)
    }

    @Test func aRecordWithNoScopeMatchesNothing() {
        let bare = Self.incident("open", [], "2026-11-20", nil)
        #expect(IncidentWarning.evaluate(incidents: [bare], provider: "nearai", model: "m", pathImages: nil, knownImages: nil, now: Date()) == .none)
    }

    @Test func aDigestMatchesWhateverRepoTheHopNames() {
        let digest = String(repeating: "cd", count: 32)
        let rec = Self.incident("open", [("provider", "nearai"), ("image", "nearaidev/sglang@sha256:\(digest)")], "2026-11-20", nil)
        let hop = ProvenanceService.ImageRef(image: "docker.io/nearaidev/sglang", digest: digest)
        #expect(IncidentWarning.evaluate(incidents: [rec], provider: "nearai", model: nil, pathImages: [hop], knownImages: nil, now: Date()).level == .everyday)
    }
}
