//
//  RunningPairCheckTests.swift
//  teemoonTests
//
//  Trust scope (c), option A, against a scripted raw.githubusercontent.com and audit's mutation set: flip a
//  fetched row's file_sha256 → mismatch; repoint a row's commit → that pair is a new fetch; past the cap → not
//  fetched. 404 at the pinned commit is unpublished; a 429 is inconclusive and never cached.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("Trust scope — the running compose files", .serialized)
struct RunningPairCheckTests {
    static let body = Data("services:\n  proxy:\n    image: nearaidev/proxy@sha256:abc\n".utf8)
    static var sha: String { Data(SHA256.hash(data: body)).hexString }
    static let commit = "7ee4a4c741259d0c69a81e5cda22c3dfce21cbc2"
    static let zeros = String(repeating: "0", count: 40)

    /// Audit 1.1.1 B15: the log's commit and file are the operator's strings. Only a 40-hex commit and a plain
    /// relative path become a raw.githubusercontent.com URL; anything else is the unusable-source outcome.
    static let hostileCommits = ["main", "7ee4a4c", "7EE4A4C741259D0C69A81E5CDA22C3DFCE21CBC2", commit + "0",
                                 "../../../evil/repo/" + zeros, String(zeros.dropLast(2)) + "/x", String(zeros.dropLast()) + "?"]
    static let hostileFiles = ["../../evil/repo/main/x.yaml", "prod/../../x.yaml", "..", "/etc/passwd",
                               "https://evil.example/x.yaml", "javascript:alert(1)", "prod/a.yaml?x=1", "prod/a.yaml#f",
                               "prod/%2e%2e/a.yaml", "prod%2Fa.yaml", "prod\\a.yaml", "", "prod//a.yaml", "./a.yaml",
                               "prod/a .yaml", "prod/a.yaml\n"]

    @Test func aHostileCommitOrFileIsNeverFetched() async {
        #expect(RunningPairCheck.url(for: source())?.absoluteString
                == "https://raw.githubusercontent.com/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml")
        let hostile = Self.hostileCommits.map { source(commit: String($0)) } + Self.hostileFiles.map { source(file: $0) }
        let c = checker([:])
        for s in hostile {
            #expect(RunningPairCheck.url(for: s) == nil, "commit \(s.commit) file \(s.file)")
            #expect(await c.check(s) == .inconclusive, "commit \(s.commit) file \(s.file)")
            #expect(await c.serviceNames(s) == nil)
        }
        #expect(RawGitHub.requests.isEmpty, "\(RawGitHub.requests)")
    }

    private func checker(_ responses: [String: (Int, Data)], limits: HostLimits? = nil) -> RunningPairCheck {
        RawGitHub.responses = responses; RawGitHub.requests = []; RawGitHub.ranges = []; RawGitHub.headers = [:]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RawGitHub.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "pairs-\(UUID().uuidString)")!, limits: limits)
    }

    private func source(commit: String = Self.commit, file: String = "prod/a.yaml", sha: String? = nil) -> ActionLogReading.Source {
        .init(commit: commit, file: file, fileSHA256: sha ?? Self.sha)
    }

    @Test func aMatchingFileIsVerifiedAndCachedWithoutExpiry() async {
        let c = checker(["/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml": (200, Self.body)])
        #expect(await c.check(source()) == .verified)
        #expect(await c.check(source()) == .verified)
        #expect(RawGitHub.requests.count == 1, "fetched once")
        #expect(RawGitHub.requests.first?.host == "raw.githubusercontent.com")
    }

    @Test func aFlippedHashIsAMismatchA404IsUnpublishedARateLimitIsInconclusive() async {
        let clock = LockedBox(Date())
        var flipped = Self.sha; flipped.removeLast(); flipped += Self.sha.hasSuffix("0") ? "1" : "0"
        let c = checker(["/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml": (200, Self.body),
                         "/nearai/cvm-compose-files/\(Self.commit)/prod/gone.yaml": (404, Data()),
                         "/nearai/cvm-compose-files/\(Self.commit)/prod/busy.yaml": (429, Data())], limits: HostLimits { clock.value })
        #expect(await c.check(source(sha: flipped)) == .mismatch)
        #expect(await c.check(source(file: "prod/gone.yaml")) == .unpublished)
        #expect(await c.check(source(file: "prod/busy.yaml")) == .inconclusive)
        #expect(await c.check(source(file: "prod/busy.yaml")) == .inconclusive)
        #expect(RawGitHub.requests.filter { $0.path.hasSuffix("busy.yaml") }.count == 1, "a host that refused for its limit was asked again at once")
        clock.value = clock.value.addingTimeInterval(HostLimits.shortest)
        RawGitHub.responses["/nearai/cvm-compose-files/\(Self.commit)/prod/busy.yaml"] = (200, Self.body)
        #expect(await c.check(source(file: "prod/busy.yaml")) == .verified, "inconclusive is never cached, and a limit ends")
    }

    /// round 3 (audits L2, F11): the log names the files, so a body is capped and the cache is bounded.
    /// A body over 512 KB is not read: couldn't-check, never a pass, never a mismatch, never cached.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aBodyOverTheCapIsInconclusiveAndAsksForTheCappedRange() async {
        let big = Data(repeating: 0x20, count: RunningPairCheck.maxBodyBytes + 1)
        let c = checker(["/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml": (200, big)])
        #expect(await c.check(source()) == .inconclusive)
        #expect(await c.check(source()) == .inconclusive)
        #expect(RawGitHub.requests.count == 2, "an over-cap answer was cached")
        #expect(RawGitHub.ranges.allSatisfy { $0 == "bytes=0-\(RunningPairCheck.maxBodyBytes)" } && !RawGitHub.ranges.isEmpty,
                "\(RawGitHub.ranges)")
    }

    /// Round 3 audits (iOS F3, Android M2): a 206 is the file only when its Content-Range says so. A short 206 hashed
    /// as the file was a mismatch, cached for 30 days. 416 (an empty file) and anything else are couldn't-check.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func a206IsTheFileOnlyWhenItsContentRangeCoversIt() async {
        let path = "/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml"
        let n = Self.body.count
        var c = checker([path: (206, Self.body)])
        RawGitHub.headers = [path: ["Content-Range": "bytes 0-\(n - 1)/\(n)"]]
        #expect(await c.check(source()) == .verified, "a 206 whose range is the whole file is the file")

        c = checker([path: (206, Self.body.prefix(n - 4))])
        RawGitHub.headers = [path: ["Content-Range": "bytes 0-\(n - 5)/\(n)"]]
        #expect(await c.check(source()) == .inconclusive, "a short 206 was hashed as the file")
        #expect(await c.check(source()) == .inconclusive)
        #expect(RawGitHub.requests.count == 2, "a short 206 was cached")

        c = checker([path: (206, Self.body)])
        RawGitHub.headers = [:]
        #expect(await c.check(source()) == .inconclusive, "a 206 with no Content-Range was taken as the file")

        c = checker([path: (416, Data())])
        #expect(await c.check(source()) == .inconclusive)
        // GitHub answers a gzip Range request with a Content-Range in compressed bytes (measured 2026-12-16: 3774
        // against a 13066-byte file), which would never equal the decoded count. The request asks for identity.
        #expect(!RawGitHub.encodings.isEmpty && RawGitHub.encodings.allSatisfy { $0 == "identity" }, "\(RawGitHub.encodings)")
    }

    /// Android L6: a recipe over 512 KB is its own outcome, never a mismatch and never a fetch that "failed".
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aRecipeOverTheCapIsTooLargeToCheck() async {
        let path = "/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml"
        RawGitHub.requests = []; RawGitHub.ranges = []; RawGitHub.headers = [:]
        RawGitHub.responses = [path: (200, Data(repeating: 0x20, count: RunningPairCheck.maxBodyBytes + 1))]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RawGitHub.self]
        let service = ProvenanceService(session: URLSession(configuration: config),
                                        defaults: UserDefaults(suiteName: "recipe-cap-\(UUID().uuidString)")!)
        #expect(await service.fetchModelLayerManifest(path: "prod/a.yaml", commit: Self.commit, expectedSHA256: Self.sha) == .tooLarge)
        RawGitHub.responses = [path: (200, Self.body)]
        if case .verified = await service.fetchModelLayerManifest(path: "prod/a.yaml", commit: Self.commit, expectedSHA256: Self.sha) {} else {
            Issue.record("a recipe under the cap that hashes to its pin is verified")
        }
        #expect(RawGitHub.ranges.allSatisfy { $0 == "bytes=0-\(RunningPairCheck.maxBodyBytes)" } && RawGitHub.ranges.count == 2)
        RawGitHub.responses = [path: (416, Data())]
        #expect(await service.fetchModelLayerManifest(path: "prod/a.yaml", commit: Self.commit, expectedSHA256: Self.sha) == .fetchFailed)
    }

    /// protects: GitHub's 60 requests an hour aren't spent on a file this phone has checked, and a kept file is never believed unhashed.
    @Test func aRecipeThatMatchedIsNotAskedForAgain() async throws {
        let path = "/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml", other = String(repeating: "a", count: 40)
        RawGitHub.requests = []; RawGitHub.ranges = []; RawGitHub.headers = [:]
        RawGitHub.responses = [path: (200, Self.body)]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RawGitHub.self]
        let kept = KeptRecipes(folder: FileManager.default.temporaryDirectory.appending(path: "recipes-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: kept.folder) }
        func service() -> ProvenanceService {
            ProvenanceService(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: "recipe-kept-\(UUID().uuidString)")!, recipes: kept)
        }
        let text = ModelLayerFetch.verified(String(decoding: Self.body, as: UTF8.self))
        for _ in 0..<3 { #expect(await service().fetchModelLayerManifest(path: "prod/a.yaml", commit: Self.commit, expectedSHA256: Self.sha) == text) }
        #expect(RawGitHub.requests.count == 1, "asked for on every check")
        // Another commit or another pin is its own question.
        #expect(await service().fetchModelLayerManifest(path: "prod/a.yaml", commit: other, expectedSHA256: Self.sha) == .fetchFailed)
        if case .hashMismatch = await service().fetchModelLayerManifest(path: "prod/a.yaml", commit: Self.commit, expectedSHA256: String(repeating: "0", count: 64)) {} else {
            Issue.record("a kept recipe answered for another pin")
        }
        #expect(RawGitHub.requests.count == 3)
        // Changed on disk: hashed again when read, so it is asked for again.
        let file = try #require(FileManager.default.contentsOfDirectory(at: kept.folder, includingPropertiesForKeys: nil).first)
        try Data("services: {}".utf8).write(to: file)
        #expect(await service().fetchModelLayerManifest(path: "prod/a.yaml", commit: Self.commit, expectedSHA256: Self.sha) == text)
        #expect(RawGitHub.requests.count == 4)
        // Bounded.
        for i in 0..<(KeptRecipes.most * 2) { kept.keep(Self.body, commit: "\(i)", path: "x", sha256: Self.sha) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: kept.folder.path).count == KeptRecipes.most)
        #expect(kept.recipe(commit: "\(KeptRecipes.most * 2 - 1)", path: "x", sha256: Self.sha) == Self.body)
    }

    /// Round 3 audit F6: an expired mismatch is asked again, and the cache holds at most `maxCached` outcomes, oldest out.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func anExpiredMismatchIsAskedAgainAndTheCacheIsCapped() async {
        RawGitHub.responses = ["/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml": (200, Data("other bytes".utf8))]
        RawGitHub.requests = []; RawGitHub.ranges = []; RawGitHub.headers = [:]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RawGitHub.self]
        let clock = LockedBox(Date(timeIntervalSince1970: 1_800_000_000))
        let c = RunningPairCheck(session: URLSession(configuration: config),
                                 defaults: UserDefaults(suiteName: "pairs-cap-\(UUID().uuidString)")!, now: { clock.value })
        #expect(await c.check(source()) == .mismatch)
        #expect(await c.check(source()) == .mismatch)
        #expect(RawGitHub.requests.count == 1, "a mismatch inside the lifetime is read from the cache")
        clock.value = clock.value.addingTimeInterval(RunningPairCheck.cacheLifetime + 60)
        #expect(await c.check(source()) == .mismatch)
        #expect(RawGitHub.requests.count == 2, "an expired mismatch was not asked again")
        // Past the cap the oldest outcome leaves: every other file here is a 404 (unpublished, cached), each a second newer.
        for i in 0..<RunningPairCheck.maxCached {
            clock.value = clock.value.addingTimeInterval(1)
            #expect(await c.check(source(file: "prod/f\(i).yaml")) == .unpublished)
        }
        let before = RawGitHub.requests.count
        #expect(await c.check(source(file: "prod/f\(RunningPairCheck.maxCached - 1).yaml")) == .unpublished)
        #expect(RawGitHub.requests.count == before, "the newest entry is still cached")
        #expect(await c.check(source()) == .mismatch)
        #expect(RawGitHub.requests.count == before + 1, "the oldest entry was not evicted at the cap")
    }


    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aCachedOutcomeExpires() async {
        RawGitHub.responses = ["/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml": (200, Self.body)]
        RawGitHub.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RawGitHub.self]
        let clock = LockedBox(Date(timeIntervalSince1970: 1_800_000_000))
        let c = RunningPairCheck(session: URLSession(configuration: config),
                                 defaults: UserDefaults(suiteName: "pairs-expiry-\(UUID().uuidString)")!,
                                 now: { clock.value })
        #expect(await c.check(source()) == .verified)
        clock.value = clock.value.addingTimeInterval(RunningPairCheck.cacheLifetime - 60)
        #expect(await c.check(source()) == .verified)
        #expect(RawGitHub.requests.count == 1, "inside the lifetime it is read from the cache")
        clock.value = clock.value.addingTimeInterval(120)
        #expect(await c.check(source()) == .verified)
        #expect(RawGitHub.requests.count == 2, "past the lifetime it is asked again")
    }

    @Test func aRepointedCommitIsItsOwnFetchAndPastTheCapIsNotFetched() async {
        let c = checker(["/nearai/cvm-compose-files/\(Self.commit)/prod/a.yaml": (200, Self.body),
                         "/nearai/cvm-compose-files/\(Self.zeros)/prod/a.yaml": (404, Data())])
        let pairs = (check: [source(), source(commit: Self.zeros)], notFetched: [source(file: "prod/later.yaml")])
        let results = await c.check(pairs: pairs).map(\.1)
        #expect(results == [.verified, .unpublished, .notFetched])
        #expect(!RawGitHub.requests.contains { $0.path.hasSuffix("later.yaml") })
    }
}

@Suite("Trust scope — a silent GitHub can't hold the send gate")
@MainActor
struct RunningPairDeadlineTests {
    /// 2026-11-06: the pairs ran one by one at URLSession's 60 s default, so a black-holed GitHub kept
    /// trust scope pending — and every send refused — for minutes. Now they run at once under one deadline.
    @Test func aBlackHoledHostEndsInconclusiveWithinTheDeadline() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BlackHole.self]
        let c = RunningPairCheck(session: URLSession(configuration: config),
                                 defaults: UserDefaults(suiteName: "hole-\(UUID().uuidString)")!,
                                 timeout: .milliseconds(500))
        let pairs = (0..<10).map { ActionLogReading.Source(commit: String(repeating: "\($0)", count: 40), file: "f.yaml", fileSHA256: "s") }
        let started = ContinuousClock.now
        let results = await c.check(pairs: (check: pairs, notFetched: []))
        let took = ContinuousClock.now - started
        #expect(results.allSatisfy { $0.1 == .inconclusive })
        #expect(took < .seconds(3), "10 silent fetches took \(took): they must run at once under one deadline")
        #expect(ConfidentialSession.verifierSettleTimeout > .seconds(5), "the production deadline fits the settle window")
    }
}

private final class BlackHole: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}   // never answers
    override func stopLoading() {}
}

private final class RawGitHub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [String: (Int, Data)] = [:]
    nonisolated(unsafe) static var requests: [URL] = []
    nonisolated(unsafe) static var ranges: [String] = []
    nonisolated(unsafe) static var headers: [String: [String: String]] = [:]
    nonisolated(unsafe) static var encodings: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.requests.append(url)
        Self.ranges.append(request.value(forHTTPHeaderField: "Range") ?? "")
        Self.encodings.append(request.value(forHTTPHeaderField: "Accept-Encoding") ?? "")
        let (status, body) = Self.responses[url.path] ?? (404, Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                              headerFields: Self.headers[url.path])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Audit note on build 64: every running pair and whole-file source of a listed enclave's action log is a keyless fetch
/// from raw.githubusercontent.com, so N listed enclaves multiply them. One `TrustScope.run` (one log) gets
/// `RunningPairCheck.fetchBudget` fetches. How it was set: the 2026-11-20 capture's three logs (fixture
/// nearai_live_actionlogs_20261120.json) name 99, 8 and 21 compose files for the names fetch (whole-file + up
/// revisions, `ActionLogReading`); about twice the largest is 200. `theLiveCaptureLogsFit` prints what each cold run makes.
@Suite("Trust scope — one action log's GitHub budget", .serialized)
struct RunningPairBudgetTests {

    /// Serves `bodies[path]` (200) or `fallback`; counts every request.
    final class Stub: URLProtocol, @unchecked Sendable {
        static let bodies = LockedBox<[String: Data]>([:])
        static let fallback = LockedBox(404)
        static let paths = LockedBox<[String]>([])
        static func reset(_ bodies: [String: Data] = [:], fallback: Int = 404) {
            self.bodies.value = bodies; self.fallback.value = fallback; paths.value = []
        }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            Self.paths.withValue { $0.append(url.path) }
            let body = Self.bodies.value[url.path]
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: body == nil ? Self.fallback.value : 200,
                                                                  httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    func checker() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "budget-\(UUID().uuidString)")!)
    }

    static func path(commit: String, file: String) -> String { "/\(RunningPairCheck.repo)/\(commit)/\(file)" }
    static func body(_ path: String) -> Data { Data("# \(path)\nservices:\n  svc:\n    image: nearaidev/x@sha256:abc\n".utf8) }

    /// Every (commit, file) the log names served, its pinned hash rewritten to match: the healthy cold run.
    static func served(_ actions: [[String: Any]]) -> ([[String: Any]], [String: Data]) {
        var bodies: [String: Data] = [:]
        let rewritten = actions.map { a -> [String: Any] in
            guard let commit = a["commit"] as? String, let file = a["file"] as? String else { return a }
            let p = path(commit: commit, file: file)
            let body = bodies[p] ?? Self.body(p)
            bodies[p] = body
            var a = a
            if a["file_sha256"] != nil { a["file_sha256"] = Data(SHA256.hash(data: body)).hexString }
            return a
        }
        return (rewritten, bodies)
    }

    static func liveLogs() throws -> [[[String: Any]]] {
        let json = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_actionlogs_20261120.json")) as? [String: Any]
        return try #require(json?["logs"] as? [[[String: Any]]])
    }

    /// A log naming far more files than the budget: it stops at the budget, and nothing past it reads as checked.
    @Test func aRunawayLogStopsAtTheBudgetAsCouldntCheck() async throws {
        let runaway: [[String: Any]] = (0..<(RunningPairCheck.fetchBudget * 5)).map { i in
            ["action": "compose_up", "commit": "c" + String(format: "%039x", i), "file": "prod/f\(i).yaml", "file_sha256": "x",
             "timestamp": String(format: "2026-11-20T%05d", i)]
        }
        let (actions, bodies) = Self.served(runaway)
        Stub.reset(bodies)
        let pairs = checker()
        let budget = RunningPairCheck.Budget()
        let (rows, _, _, _) = await TrustScope.running(actions: actions, bound: true, model: nil, host: nil, pairs: pairs, budget: budget)
        let fetched = Set(Stub.paths.value)
        #expect(Stub.paths.value.count == RunningPairCheck.fetchBudget, "one log made \(Stub.paths.value.count) GitHub fetches")
        #expect(!rows.isEmpty)
        for row in rows where !fetched.contains(Self.path(commit: row.service.source.commit, file: row.service.source.file)) {
            #expect(row.outcome == .inconclusive || row.outcome == .notFetched, "an unread file read as \(row.outcome)")
        }
        // Past the budget a file is the existing couldn't-check, never cached, and nothing goes to the network.
        let unread = try #require(actions.compactMap { a -> ActionLogReading.Source? in
            let s = ActionLogReading.Source(commit: a["commit"] as! String, file: a["file"] as! String,
                                            fileSHA256: a["file_sha256"] as! String)
            return fetched.contains(Self.path(commit: s.commit, file: s.file)) ? nil : s
        }.first)
        #expect(await pairs.check(unread, budget: budget) == .inconclusive)
        #expect(await pairs.serviceNames(unread, budget: budget) == nil)
        #expect(Stub.paths.value.count == RunningPairCheck.fetchBudget)
        #expect(await pairs.check(unread) == .verified, "an over-budget answer was cached")
    }

    /// The chat path's body fetches draw on the same budget: a runaway list of running files stops there, and a file
    /// past it has no body (couldn't-check), never a checked one.
    @Test func aRunawayBodyListStopsAtTheBudget() async {
        let sources = (0..<(RunningPairCheck.fetchBudget * 5)).map { i -> ActionLogReading.Source in
            let commit = "b" + String(format: "%039x", i)   // a full commit: B15 never fetches a short one
            let p = Self.path(commit: commit, file: "prod/f\(i).yaml")
            return .init(commit: commit, file: "prod/f\(i).yaml", fileSHA256: Data(SHA256.hash(data: Self.body(p))).hexString)
        }
        Stub.reset(Dictionary(uniqueKeysWithValues: sources.map { s in
            let p = Self.path(commit: s.commit, file: s.file); return (p, Self.body(p)) }))
        let pairs = checker()
        let budget = RunningPairCheck.Budget()
        _ = await pairs.check(pairs: (check: Array(sources.prefix(10)), notFetched: []), budget: budget)
        let texts = await pairs.bodies(for: sources, budget: budget)
        #expect(Stub.paths.value.count == RunningPairCheck.fetchBudget, "pairs + bodies made \(Stub.paths.value.count) fetches")
        #expect(texts.count <= RunningPairCheck.fetchBudget)
        #expect(texts.count < sources.count, "every body was read past the budget")
    }

    /// The 2026-11-20 capture's three logs, cold, every file served and matching: each fits with room to spare.
    /// Also cold with nothing published (all 404) and with GitHub rate-limiting (all 429): the worst a real log costs.
    @Test(arguments: [200, 404, 429])
    func theLiveCaptureLogsFit(status: Int) async throws {
        for (i, log) in try Self.liveLogs().enumerated() {
            let (actions, bodies) = Self.served(log)
            Stub.reset(status == 200 ? bodies : [:], fallback: status)
            let budget = RunningPairCheck.Budget()
            let (rows, _, _, _) = await TrustScope.running(actions: actions, bound: true, model: "z-ai/glm-5.3-flash", host: nil,
                                                     pairs: checker(), budget: budget)
            let made = Stub.paths.value.count
            print("budget-measure status=\(status) log=\(i) actions=\(log.count) fetches=\(made) distinct=\(Set(Stub.paths.value).count) rows=\(rows.count)")
            #expect(made < RunningPairCheck.fetchBudget, "log \(i) made \(made) fetches at \(status)")
            if status == 200 {
                #expect(made * 2 <= RunningPairCheck.fetchBudget + 2, "the budget is about twice a healthy cold run")
                #expect(!rows.contains { $0.outcome == .inconclusive }, "a healthy live log ran out of budget")
            }
        }
    }
}

/// protects: near.ai's enclaves for one model run much the same files, and their logs are read at once. Mac, 2026-12-24: 117
/// requests to GitHub for 61 files, because two enclaves of three had the same log and each asked for all of it.
@Suite("Trust scope — one request for a file several logs name", .serialized)
struct SharedFileRequestTests {
    /// Answers each request 150 ms later, so askers at one moment do meet.
    final class Slow: URLProtocol, @unchecked Sendable {
        static let bodies = LockedBox<[String: Data]>([:])
        static let paths = LockedBox<[String]>([])
        private let stopped = LockedBox(false)
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() { stopped.value = true }
        override func startLoading() {
            let url = request.url!
            Self.paths.withValue { $0.append(url.path) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { [self] in
                guard !stopped.value else { return }
                let body = Self.bodies.value[url.path]
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!,
                                    cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body ?? Data())
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private func checker(_ bodies: [String: Data], recipes: KeptRecipes? = nil) -> RunningPairCheck {
        Slow.bodies.value = bodies; Slow.paths.value = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Slow.self]
        return RunningPairCheck(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: "shared-\(UUID().uuidString)")!, recipes: recipes)
    }

    /// One log's pass, as `TrustScope.running` makes it: the names, the pairs, the chat path's files.
    private func pass(_ actions: [[String: Any]], _ pairs: RunningPairCheck, _ budget: RunningPairCheck.Budget) async -> [RunningPairCheck.Outcome] {
        let sources = Set(ActionLogReading.wholeFileSources(actions: actions) + ActionLogReading.upRevisionSources(actions: actions))
        let names = await pairs.serviceNames(for: Array(sources), budget: budget)
        let services = ActionLogReading.runningServices(actions: actions) { names[$0] }
        let outcomes = await pairs.check(pairs: ActionLogReading.pairsToCheck(services), budget: budget)
        _ = await pairs.bodies(for: services.map(\.source), budget: budget)
        return outcomes.map(\.1)
    }

    @Test func enclavesWithOneLogAskForEachFileOnce() async throws {
        let small = try RunningPairBudgetTests.liveLogs()[1], big = try RunningPairBudgetTests.liveLogs()[0]
        let (read, a) = RunningPairBudgetTests.served(small), (other, b) = RunningPairBudgetTests.served(big)
        let pairs = checker(a.merging(b) { first, _ in first })
        // The read enclave first, then the listed ones at once: its own log again, and two that say the same.
        _ = await pass(read, pairs, .init())
        let logs = LockedBox([read, other, other])
        let outcomes = await withTaskGroup(of: [RunningPairCheck.Outcome].self) { group in
            for i in 0..<3 { group.addTask { await self.pass(logs.value[i], pairs, .init()) } }
            return await group.reduce(into: [[RunningPairCheck.Outcome]]()) { $0.append($1) }
        }
        #expect(Slow.paths.value.count == Set(Slow.paths.value).count, "\(Slow.paths.value.count) requests for \(Set(Slow.paths.value).count) files")
        #expect(Set(Slow.paths.value).count > 90)
        #expect(outcomes.allSatisfy { !$0.isEmpty && !$0.contains(.inconclusive) && !$0.contains(.mismatch) }, "whoever waited has the answer too")
    }

    /// One pass given up on leaves the others their answer, and the next asker is not handed the one that was cancelled.
    @Test func onePassGivingUpEndsNobodyElsesRequest() async {
        let source = ActionLogReading.Source(commit: RunningPairCheckTests.commit, file: "prod/a.yaml", fileSHA256: RunningPairCheckTests.sha)
        let pairs = checker([RunningPairBudgetTests.path(commit: source.commit, file: source.file): RunningPairCheckTests.body])
        let first = Task { await pairs.check(source) }, second = Task { await pairs.check(source) }
        while Slow.paths.value.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
        try? await Task.sleep(for: .milliseconds(40))   // the second has joined by now
        first.cancel()
        #expect(await second.value == .verified && Slow.paths.value.count == 1)

        let again = ActionLogReading.Source(commit: source.commit, file: "prod/b.yaml", fileSHA256: source.fileSHA256)
        Slow.bodies.value[RunningPairBudgetTests.path(commit: again.commit, file: again.file)] = RunningPairCheckTests.body
        let alone = Task { await pairs.check(again) }
        while Slow.paths.value.count < 2 { try? await Task.sleep(for: .milliseconds(2)) }
        alone.cancel()
        #expect(await alone.value == .inconclusive)
        #expect(await pairs.check(again) == .verified)
    }

    /// The model's recipe, read and kept by the provenance check, is one of the running files: not asked for again.
    @Test func aRecipeAlreadyKeptIsNotAskedForAgain() async {
        let kept = KeptRecipes(folder: FileManager.default.temporaryDirectory.appending(path: "shared-recipe-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: kept.folder) }
        let source = ActionLogReading.Source(commit: RunningPairCheckTests.commit, file: "prod/a.yaml", fileSHA256: RunningPairCheckTests.sha)
        kept.keep(RunningPairCheckTests.body, commit: source.commit, path: source.file, sha256: source.fileSHA256)
        let pairs = checker([:], recipes: kept)
        #expect(await pairs.check(source) == .verified && Slow.paths.value.isEmpty)
        #expect(await pairs.check(.init(commit: source.commit, file: source.file, fileSHA256: String(repeating: "0", count: 64))) == .unpublished, "another pin is asked for")
    }
}
