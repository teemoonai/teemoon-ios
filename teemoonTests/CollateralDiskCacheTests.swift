//
//  CollateralDiskCacheTests.swift
//  teemoonTests
//
//  Backlog #52 part 2, docs/ATTEST_REUSE.md option C (pm 2026-12-12): Intel's per-FMSPC collateral is kept across
//  launches so a cold launch skips the PCS round trips (~0.6–1.2 s at PERF_REPORT.md's 0.57 s per request).
//  No trust change: dcap-qvl gets the same bytes from disk as from Intel and re-checks every signature on every use;
//  nothing past an item's nextUpdate is served; a clock set back can't extend use; a corrupt file is a fetch; a dcap-qvl
//  rejection removes the disk copy (fix/121-collateral-refetch #48) and a failed fetch stores nothing.
//

import Foundation
import Testing
@testable import teemoon

/// A clock tests can move: wall, monotonic and boot.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var reading: AttestationClock.Reading
    init(_ wall: Double, mono: Double = 1_000, boot: String? = "boot-1") {
        reading = .init(wall: wall, mono: mono, boot: boot)
    }
    func set(wall: Double? = nil, mono: Double? = nil, boot: String?? = nil) {
        lock.withLock {
            if let wall { reading.wall = wall }
            if let mono { reading.mono = mono }
            if let boot { reading.boot = boot }
        }
    }
    /// Real time passes: both clocks move together.
    func advance(_ seconds: Double) { lock.withLock { reading.wall += seconds; reading.mono += seconds } }
    var clock: AttestationClock { AttestationClock { [self] in lock.withLock { reading } } }
}

@Suite("Intel collateral kept across launches")
struct CollateralDiskCacheTests {
    typealias Snapshot = CollateralServiceTests.Snapshot

    /// 2026-07-11T22:36:22Z, the QE identity's issueDate: the latest issue date of the four items.
    static let notBefore: Double = 1_783_809_382
    /// 2026-08-10T22:07:05Z, the PCK CRL's nextUpdate: the earliest nextUpdate of the four items.
    static let notAfter: Double = 1_786_399_625

    let dir = FileManager.default.temporaryDirectory.appending(path: "c52-\(UUID().uuidString)", directoryHint: .isDirectory)
    var url: URL { dir.appending(path: "intel-pcs-collateral.json") }

    func disk(_ clock: AttestationClock) -> CollateralDiskCache {
        CollateralDiskCache(file: ProtectedFile(url: url), clock: clock)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }

    /// A provider as a fresh launch makes it: empty memory, the shared disk file, a request counter.
    func launch(_ snapshot: Snapshot, clock: AttestationClock,
                http: CollateralHTTPClient? = nil) -> (IntelPCSCollateralProvider, DCAPServiceTests.CountingHTTP) {
        let counting = DCAPServiceTests.CountingHTTP(http ?? CollateralServiceTests.StubHTTP(responses: snapshot.responses))
        return (IntelPCSCollateralProvider(http: counting, disk: disk(clock)), counting)
    }

    func storedEntries() throws -> [CollateralDiskCache.Entry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode(CollateralDiskCache.Stored.self, from: Data(contentsOf: url)).entries
    }

    /// The cold-launch answer: no disk at all.
    static func coldJSON(_ snapshot: Snapshot) async throws -> Data {
        try await CollateralServiceTests.provider(snapshot).collateralJSON(forQuote: Data(hexString: snapshot.quoteHex))
    }

    static func fields(_ json: Data) throws -> [String: String] {
        var object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: String])
        object["pck_certificate_chain"] = nil
        return object
    }

    // MARK: - The window comes from Intel's signed bytes

    @Test func theWindowIsReadFromTheSignedItems() async throws {
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let fields = try Self.fields(try await Self.coldJSON(snapshot))
        let window = try #require(CollateralWindow(fields: fields))
        #expect(window.notBefore == Self.notBefore)
        #expect(window.notAfter == Self.notAfter)
        let rootCRL = try Data(hexString: try #require(fields["root_ca_crl"]))
        let root = try #require(CollateralWindow.crlDates(rootCRL))
        #expect(root.next == 1_803_647_040, "IntelSGXRootCA.der nextUpdate 2027-02-26T13:04:00Z")
        var broken = fields
        broken["pck_crl"] = "3000"
        #expect(CollateralWindow(fields: broken) == nil, "a CRL without dates is never kept")
    }

    // MARK: - Warm from disk: no Intel request, the same bytes, the same verdict

    @Test func aWarmDiskSkipsEveryIntelRequestAndGivesIdenticalBytes() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Double(snapshot.nowSecs))

        let (first, firstHTTP) = launch(snapshot, clock: time.clock)
        let fetched = try await first.collateralJSON(forQuote: quote)
        #expect(await firstHTTP.count == 4)
        #expect(fetched == (try await Self.coldJSON(snapshot)), "a fetch with a disk cache gives the cold bytes")

        time.advance(3600)
        let (relaunch, relaunchHTTP) = launch(snapshot, clock: time.clock)
        let kept = try await relaunch.collateralJSON(forQuote: quote)
        #expect(await relaunchHTTP.count == 0, "a cold launch inside the window asks Intel nothing")
        #expect(kept == fetched, "dcap-qvl gets byte-identical collateral from disk")

        let cold = await DCAPVerifier(collateral: CollateralServiceTests.provider(snapshot))
            .verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        let warm = await DCAPVerifier(collateral: launch(snapshot, clock: time.clock).0)
            .verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        #expect(warm == cold)
        #expect(warm.isVerified)
    }

    // MARK: - Corrupt or partial: ignored, fetched, then warm again

    @Test func aCorruptOrPartialFileIsIgnoredAndFetched() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Double(snapshot.nowSecs))
        let cold = try await Self.coldJSON(snapshot)

        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)
        let good = try Data(contentsOf: url)
        var flipped = try JSONDecoder().decode(CollateralDiskCache.Stored.self, from: good)
        var fields = flipped.entries[0].fields
        fields["tcb_info_signature"] = String(fields["tcb_info_signature"]!.reversed())
        flipped.entries[0] = .init(key: flipped.entries[0].key, fetchedAt: flipped.entries[0].fetchedAt,
                                   fields: fields, digest: flipped.entries[0].digest)
        var otherVersion = try JSONDecoder().decode(CollateralDiskCache.Stored.self, from: good)
        otherVersion.version = 2
        let damaged: [(String, Data)] = [
            ("garbage", Data("not json at all".utf8)),
            ("empty", Data()),
            ("half a write", good.prefix(good.count / 2)),
            ("a bit flipped inside an entry", try JSONEncoder().encode(flipped)),
            ("another version", try JSONEncoder().encode(otherVersion)),
        ]
        for (what, bytes) in damaged {
            try bytes.write(to: url)
            let (provider, http) = launch(snapshot, clock: time.clock)
            let json = try await provider.collateralJSON(forQuote: quote)
            #expect(await http.count == 4, "\(what): fetched")
            #expect(json == cold, "\(what): the fetched bytes, not the damaged ones")
            let verdict = await DCAPVerifier(collateral: launch(snapshot, clock: time.clock).0)
                .verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
            #expect(verdict.isVerified, "\(what): \(verdict)")
            let (again, againHTTP) = launch(snapshot, clock: time.clock)
            _ = try await again.collateralJSON(forQuote: quote)
            #expect(await againHTTP.count == 0, "\(what): the fetch replaced the damaged file")
        }
    }

    // MARK: - Expiry and the clock

    @Test func nothingIsServedAtOrPastNextUpdate() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Double(snapshot.nowSecs))
        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)

        time.set(wall: Self.notAfter - 1, mono: 1_000 + Self.notAfter - 1 - Double(snapshot.nowSecs))
        let (before, beforeHTTP) = launch(snapshot, clock: time.clock)
        _ = try await before.collateralJSON(forQuote: quote)
        #expect(await beforeHTTP.count == 0, "one second before nextUpdate it is still Intel's answer")

        time.advance(1)
        let (at, atHTTP) = launch(snapshot, clock: time.clock)
        _ = try await at.collateralJSON(forQuote: quote)
        #expect(await atHTTP.count == 4, "at nextUpdate it is a fetch, as today")
    }

    /// Read from disk into one launch's memory, the copy still runs out at nextUpdate, even with the clock set back.
    @Test func aDiskCopyInMemoryRunsOutAtNextUpdateToo() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Self.notAfter - 120)
        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)

        time.advance(60)
        let (provider, http) = launch(snapshot, clock: time.clock)
        _ = try await provider.collateralJSON(forQuote: quote)
        #expect(await http.count == 0, "from disk")
        time.advance(30)
        time.set(wall: Double(snapshot.nowSecs))
        _ = try await provider.collateralJSON(forQuote: quote)
        #expect(await http.count == 0, "from memory, 30 s left")
        time.advance(30)
        _ = try await provider.collateralJSON(forQuote: quote)
        #expect(await http.count == 4, "nextUpdate passed by the monotonic clock: Intel again")
    }

    /// A clock set back inside one boot is caught by the monotonic clock.
    @Test func aClockSetBackDoesNotExtendUse() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Self.notAfter - 600)
        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)
        #expect(try storedEntries().count == 1)

        time.advance(60)
        time.set(wall: Double(snapshot.nowSecs))
        let (soon, soonHTTP) = launch(snapshot, clock: time.clock)
        _ = try await soon.collateralJSON(forQuote: quote)
        #expect(await soonHTTP.count == 0, "540 s of window left by the monotonic clock")

        time.advance(541)
        let (late, lateHTTP) = launch(snapshot, clock: time.clock)
        _ = try await late.collateralJSON(forQuote: quote)
        #expect(await lateHTTP.count == 4, "the wall clock says July, but nextUpdate passed: fetch")
    }

    /// After a reboot nothing carries elapsed time, so the floor is the last launch's time, and it runs from there.
    @Test func afterARebootTheFloorIsTheLastLaunch() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Double(snapshot.nowSecs))
        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)

        time.advance(Self.notAfter - 30 - Double(snapshot.nowSecs))
        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)

        time.set(wall: Double(snapshot.nowSecs), mono: 5, boot: "boot-2")
        let (rebooted, rebootedHTTP) = launch(snapshot, clock: time.clock)
        _ = try await rebooted.collateralJSON(forQuote: quote)
        #expect(await rebootedHTTP.count == 0, "the floor is 30 s before nextUpdate")

        time.advance(31)
        let (later, laterHTTP) = launch(snapshot, clock: time.clock)
        _ = try await later.collateralJSON(forQuote: quote)
        #expect(await laterHTTP.count == 4, "a clock set back to July across a reboot still runs out at nextUpdate")
    }

    // MARK: - #48: a rejection evicts the disk copy, a failed fetch stores nothing

    @Test func aDcapQvlRejectionRemovesTheDiskCopy() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        let time = TestClock(Double(snapshot.nowSecs))
        _ = try await launch(snapshot, clock: time.clock).0.collateralJSON(forQuote: quote)

        // Someone rewrote the entry and its digest: the integrity check passes, Intel's signature does not.
        var stored = try JSONDecoder().decode(CollateralDiskCache.Stored.self, from: Data(contentsOf: url))
        let entry = stored.entries[0]
        var fields = entry.fields
        let tcb = fields["tcb_info"]!
        fields["tcb_info"] = tcb.replacingOccurrences(of: "\"tcbType\":0", with: "\"tcbType\":1")
        #expect(fields["tcb_info"] != tcb)
        stored.entries[0] = .init(key: entry.key, fetchedAt: entry.fetchedAt, fields: fields,
                                  digest: CollateralDiskCache.digest(key: entry.key, fields: fields))
        try JSONEncoder().encode(stored).write(to: url)

        let rejected = await DCAPVerifier(collateral: launch(snapshot, clock: time.clock).0)
            .verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        #expect(!rejected.isVerified)
        #expect(try storedEntries().isEmpty, "the rejected collateral left the disk too")

        let (next, nextHTTP) = launch(snapshot, clock: time.clock)
        let reverify = await DCAPVerifier(collateral: next).verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        #expect(await nextHTTP.count == 4, "the next verify asks Intel")
        #expect(reverify.isVerified)
    }

    @Test func aRejectionOfFreshCollateralLeavesNothingOnDisk() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let time = TestClock(Double(snapshot.nowSecs))
        let result = await DCAPVerifier(collateral: launch(snapshot, clock: time.clock).0)
            .verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs + 2 * 365 * 86400)
        #expect(!result.isVerified)
        #expect(try storedEntries().isEmpty)
    }

    @Test func aFailedFetchStoresNothing() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        struct RootDown: CollateralHTTPClient {
            let ok: CollateralServiceTests.StubHTTP
            func get(_ url: URL) async throws -> (body: Data, headers: [String: String]) {
                if url.absoluteString.contains("RootCA.der") { throw URLError(.timedOut) }
                return try await ok.get(url)
            }
        }
        let time = TestClock(Double(snapshot.nowSecs))
        let (provider, _) = launch(snapshot, clock: time.clock, http: RootDown(ok: .init(responses: snapshot.responses)))
        let result = await DCAPVerifier(collateral: provider).verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        #expect(result.isUnchecked)
        #expect(!FileManager.default.fileExists(atPath: url.path), "three of four answers are not kept")
    }

    // MARK: - Size cap and clearing

    @Test func theFileKeepsTheNewest32Entries() async throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let fields = try Self.fields(try await Self.coldJSON(snapshot))
        for i in 0..<40 {
            disk(.fixed(Double(snapshot.nowSecs) + Double(i))).store(fields, for: "tdx|fmspc\(i)|platform")
        }
        let keys = try storedEntries().map(\.key)
        #expect(keys.count == CollateralDiskCache.maxEntries)
        #expect(keys.first == "tdx|fmspc8|platform" && keys.last == "tdx|fmspc39|platform", "oldest dropped first")
        #expect(try Data(contentsOf: url).count <= CollateralDiskCache.maxBytes)
        #expect(disk(.fixed(Double(snapshot.nowSecs) + 60)).fields(for: "tdx|fmspc39|platform")?.fields == fields)
        disk(.fixed(Double(snapshot.nowSecs))).clear()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test @MainActor func deletingTheLastNearAIProviderClearsBothFiles() throws {
        defer { cleanUp() }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let jwks = dir.appending(path: "nvidia-nras-jwks.json")
        let cache = PublicAttestationCache(collateral: disk(.fixed(Double(snapshot.nowSecs))),
                                           nrasKeys: NRASKeysDiskCache(file: ProtectedFile(url: jwks)))
        func seed() throws {
            try ProtectedFile(url: url).write(Data("{}".utf8))
            try ProtectedFile(url: jwks).write(Data("{}".utf8))
        }
        let store = ProviderStore(inMemory: true)
        store.sealedModels = SealedModels(defaults: UserDefaults(suiteName: "c52-\(UUID().uuidString)")!,
                                          file: ProtectedFile(url: dir.appending(path: "sealed.json")))
        store.publicAttestationCache = cache
        var direct = Provider.nearAI
        direct.id = UUID()
        direct.endpoint = "https://glm-5-3-flash.completions.near.ai/v1/chat/completions"
        store.addProvider(.nearAI)
        store.addProvider(direct)
        try seed()

        store.removeProvider(direct)
        #expect(FileManager.default.fileExists(atPath: url.path), "another near.ai provider is still there")
        #expect(FileManager.default.fileExists(atPath: jwks.path))

        store.removeProvider(.nearAI)
        #expect(!FileManager.default.fileExists(atPath: url.path), "the last near.ai provider took the collateral")
        #expect(!FileManager.default.fileExists(atPath: jwks.path), "and NVIDIA's key set")
    }
}

// MARK: - sendgate.json pcsStatus with the disk cold, corrupt and expired

@Suite("pcsStatus holds whatever the disk holds")
@MainActor
struct CollateralDiskPCSStatusTests {
    @Test func everyIntelStatusKeepsItsClassWithTheDiskColdCorruptOrExpired() async throws {
        guard let v = try SendGateRuleTests.vectors() else { return }
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let quote = try Data(hexString: snapshot.quoteHex)
        struct OneFails: CollateralHTTPClient {
            let ok: CollateralServiceTests.StubHTTP
            let mark: String
            let status: Int
            func get(_ url: URL) async throws -> (body: Data, headers: [String: String]) {
                guard url.absoluteString.contains(mark) else { return try await ok.get(url) }
                if status < 0 { throw URLError(.timedOut) }
                throw CollateralHTTPError(status: status, host: url.host ?? "", path: url.path)
            }
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: "c52p-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "intel-pcs-collateral.json")
        let now = Double(snapshot.nowSecs)

        // A warm file, written by a launch that fetched everything.
        _ = try await IntelPCSCollateralProvider(http: CollateralServiceTests.StubHTTP(responses: snapshot.responses),
                                                 disk: CollateralDiskCache(file: ProtectedFile(url: url), clock: .fixed(now)))
            .collateralJSON(forQuote: quote)
        let warm = try Data(contentsOf: url)

        enum State: CaseIterable { case cold, corrupt, expired, warm }
        for state in State.allCases {
            for row in v.pcsStatus {
                var clock = AttestationClock.fixed(now)
                switch state {
                case .cold: try? FileManager.default.removeItem(at: url)
                case .corrupt: try warm.prefix(warm.count / 3).write(to: url)
                case .expired: try warm.write(to: url); clock = .fixed(CollateralDiskCacheTests.notAfter)
                case .warm: try warm.write(to: url)
                }
                let http = OneFails(ok: .init(responses: snapshot.responses),
                                    mark: SendGateRuleTests.pcsURLMark[row.endpoint]!, status: row.status)
                let provider = IntelPCSCollateralProvider(http: http, disk: CollateralDiskCache(file: ProtectedFile(url: url),
                                                                                               clock: clock))
                let result = await DCAPVerifier(collateral: provider).verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
                let got = result.isUnchecked ? "unchecked" : result.isHardFailure ? "hard" : result.isVerified ? "verified" : "\(result)"
                // Warm: no request is made, so the outage never happens and the verdict is the all-answered one.
                #expect(got == (state == .warm ? "verified" : row.class), "\(state) \(row.endpoint) \(row.status): \(got)")
                if state != .warm {
                    let kept = try? JSONDecoder().decode(CollateralDiskCache.Stored.self, from: Data(contentsOf: url))
                    #expect(state == .expired ? kept?.entries.count == 1 : (kept?.entries ?? []).isEmpty,
                            "\(state) \(row.endpoint) \(row.status): a failed fetch stores nothing")
                }
            }
        }
    }
}
