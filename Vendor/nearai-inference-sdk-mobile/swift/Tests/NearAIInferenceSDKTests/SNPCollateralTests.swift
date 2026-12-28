import Foundation
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct AMDKDSDownloadTests {
    let world = KDSWorld()
    let url = Turin.kds + "/vcek/v1/Turin/chip?fmcSPL=1"
    func tooMany(_ headers: HTTPHeaders = [:]) -> FixtureTransport.Reply { .response(status: 429, headers: headers) }
    let ok = FixtureTransport.Reply.response(status: 200, body: Data("ok".utf8))

    @Test func a429WithoutAHintWaitsTenSecondsAndAsksOnceMore() async throws {
        let transport = FixtureTransport([.init("GET", url, tooMany(), ok, ok, ok)])
        let started = world.clock.monotonic()
        #expect(try await world.fetch(transport, url, verified: false) == Array("ok".utf8))
        #expect(transport.requests.count == 2)
        #expect(world.clock.sleeps == [.seconds(10)])
        #expect(started.duration(to: world.clock.monotonic()) == .seconds(10))
        #expect(await world.caches.amdKDS.peek(url) == nil)
        #expect(try await world.fetch(transport, url) == Array("ok".utf8))
        #expect(transport.requests.count == 3, "an unverified download was reused")
        world.clock.advance(by: .seconds(30) - .milliseconds(1))
        _ = try await world.fetch(transport, url)
        #expect(transport.requests.count == 3, "early cache miss")
        world.clock.advance(by: .milliseconds(1))
        _ = try await world.fetch(transport, url)
        #expect(transport.requests.count == 4, "an expired entry was reused")
        #expect(transport.requests.map(\.timeout) == [.seconds(15), .seconds(5), .seconds(15), .seconds(15)])
        #expect(transport.unexpected.isEmpty)
    }

    @Test func manyCallersForOneURLMakeOneRequestAndACancelledOneOnlyStopsWaiting() async throws {
        let gate = FixtureTransport.Gate()
        let transport = FixtureTransport([.init("GET", url, .wait(gate, ok))])
        let world = self.world, url = self.url
        let first = Task { try await world.fetch(transport, url, verified: false) }
        try await until { await world.caches.amdKDS.waiterCount(url) == 1 }
        let others = (0..<19).map { _ in Task { try await world.fetch(transport, url, verified: false) } }
        try await until { await world.caches.amdKDS.waiterCount(url) == 20 }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        gate.open()
        for other in others { #expect(try await other.value == Array("ok".utf8)) }
        #expect(transport.requests.count == 1)
    }

    @Test func aURLVerifiedDuringTheWaitIsUsedInsteadOfASecondRequest() async throws {
        let world = self.world, url = self.url
        let verified = await world.caches.amdKDS.entry(url, Array("ok".utf8))
        let transport = FixtureTransport([.init("GET", url, tooMany(["Retry-After": "10"]))])
        let remembering = RememberDuringSleep(clock: world.clock) { await world.caches.amdKDS.remember(verified) }
        let slow = KDSWorld.shared(world, clock: remembering)
        #expect(try await slow.fetch(transport, url, verified: false) == Array("ok".utf8))
        #expect(transport.requests.count == 1)
        #expect(world.caches.amdKDSHolds.hold(url) == nil)
    }

    @Test(arguments: [("0", 2), ("60", 1), ("invalid", 1)])
    func theOneRetryMustFitTheBudget(retryAfter: String, requests: Int) async throws {
        let transport = FixtureTransport([.init("GET", url, tooMany(["Retry-After": retryAfter]), tooMany(["Retry-After": retryAfter]))])
        let error = await nearAIError { try await AMDKDSDownloadTests.unwrapped { try await world.fetch(transport, url) } }
        #expect(error?.code == .quoteCollateralUnavailable && error?.isRetryable == true)
        #expect(transport.requests.count == requests)
    }

    static func unwrapped<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch { throw CollateralUnavailable.error(error) }
    }

    @Test func busyIsNotUnreachable() async throws {
        let busy = FixtureTransport([.init("GET", url, tooMany(), tooMany())])
        let a = await nearAIError { try await Self.unwrapped { try await world.fetch(busy, url) } }
        #expect(a?.code == .quoteCollateralUnavailable && a?.isRetryable == true)
        #expect(a?.details["reason"] == "busy" && a?.details["status"] == 429 && a?.details["service"] == "amd_kds")
        #expect(a?.details["retryAfterMs"] == 20_000)
        let other = KDSWorld()
        let down = FixtureTransport([.init("GET", url, .failure(URLError(.notConnectedToInternet)))])
        let b = await nearAIError { try await Self.unwrapped { try await other.fetch(down, url) } }
        #expect(b?.code == .quoteCollateralUnavailable && b?.isRetryable == true)
        #expect(b?.details["reason"] == "unreachable" && b?.details["status"] == nil && b?.details["retryAfterMs"] == nil)
        #expect(other.caches.amdKDSHolds.count == 0)
        let third = KDSWorld()
        let broken = FixtureTransport([.init("GET", url, .response(status: 503))])
        let c = await nearAIError { try await Self.unwrapped { try await third.fetch(broken, url) } }
        #expect(c?.details["reason"] == "http_status" && c?.details["status"] == 503)
        #expect(broken.requests.count == 1, "only a 429 is retried")
    }

    @Test func whileAURLIsOnHoldNoRequestLeaves() async throws {
        let transport = FixtureTransport([.init("GET", url, tooMany(), tooMany(), ok)])
        _ = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(transport.requests.count == 2)
        let sleeps = world.clock.sleeps.count
        let held = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(held?.details["reason"] == "busy" && held?.details["retryAfterMs"] == 20_000)
        #expect(transport.requests.count == 2 && world.clock.sleeps.count == sleeps)
        world.clock.advance(by: .seconds(10))
        #expect(try await world.fetch(transport, url) == Array("ok".utf8))
        #expect(transport.requests.count == 3)
        #expect(world.clock.sleeps.last == .seconds(10))
        #expect(world.caches.amdKDSHolds.hold(url) == nil)
    }

    @Test func aLongServiceDelayIsReportedAndKept() async throws {
        let transport = FixtureTransport([.init("GET", url, tooMany(["Retry-After": "600"]), ok)])
        let first = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(first?.details["reason"] == "busy" && first?.details["retryAfterMs"] == 600_000)
        world.clock.advance(by: .seconds(300))
        let second = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(second?.details["reason"] == "busy" && second?.details["retryAfterMs"] == 300_000)
        #expect(transport.requests.count == 1, "a request left five minutes into a ten-minute hold")
        world.clock.advance(by: .seconds(300))
        #expect(try await world.fetch(transport, url) == Array("ok".utf8))
    }

    @Test func settlingADownloadIsTheOnlyThingThatClearsItsHold() async throws {
        let transport = FixtureTransport([.init("GET", url, tooMany(["Retry-After": "60"]), .response(status: 500), tooMany(["Retry-After": "60"]), ok)])
        let holds = world.caches.amdKDSHolds
        _ = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(holds.hold(url)?.strikes == 1)
        world.clock.advance(by: .seconds(61))
        #expect(holds.remaining(url) == nil && holds.hold(url)?.strikes == 1, "time passing cleared the hold")
        _ = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(holds.hold(url)?.strikes == 1)
        let entry = await world.caches.amdKDS.entry(url, [1])
        await world.caches.amdKDS.remember(entry)
        await world.caches.amdKDS.evict(entry)
        #expect(holds.hold(url)?.strikes == 1)
        _ = await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } }
        #expect(holds.hold(url)?.strikes == 2)
        world.clock.advance(by: .seconds(61))
        _ = try await world.fetch(transport, url)
        #expect(holds.hold(url) == nil && holds.count == 0)
    }

    @Test func a429ThatLandsWithACancelStillCountsAndNoRequestFollows() async throws {
        let gate = FixtureTransport.Gate()
        let transport = FixtureTransport([.init("GET", url, .wait(gate, tooMany()), ok)])
        let entered = EnteredTransport(transport)
        let world = self.world, url = self.url
        let caller = Task { try await world.fetch(entered, url) }
        try await until { entered.entered == 1 }
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        gate.open()
        try await until { world.caches.amdKDSHolds.hold(url) != nil }
        #expect(world.caches.amdKDSHolds.hold(url)?.strikes == 1)
        try await until { await world.caches.amdKDS.waiterCount(url) == nil }
        #expect(transport.requests.count == 1, "a request left after the only caller was cancelled")
        #expect(world.clock.sleeps.isEmpty)
        #expect(try await world.fetch(transport, url) == Array("ok".utf8))
        #expect(world.clock.sleeps == [.seconds(10)] && transport.requests.count == 2)
    }

    @Test func noRequestLeavesAfterTheLastCallerIsCancelled() async throws {
        let transport = FixtureTransport([.init("GET", url, tooMany(["Retry-After": "1"]), ok)])
        let world = self.world, url = self.url
        let parked = ParkedSleep(clock: world.clock)
        let slow = KDSWorld.shared(world, clock: parked)
        let callers = (0..<3).map { _ in Task { try await slow.fetch(transport, url) } }
        try await until { parked.isParked }
        #expect(transport.requests.count == 1)
        for caller in callers { caller.cancel() }
        for caller in callers { await #expect(throws: CancellationError.self) { try await caller.value } }
        try await until { await world.caches.amdKDS.waiterCount(url) == nil }
        parked.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.requests.count == 1, "the retry left after every caller was cancelled")
        #expect(world.caches.amdKDSHolds.hold(url)?.strikes == 1)
    }

    @Test func aCallerThatArrivesAfterTheOthersLeftGetsItsOwnDownload() async throws {
        let gate = FixtureTransport.Gate()
        let transport = FixtureTransport([.init("GET", url, .wait(gate, .failure(CancellationError())), ok)])
        let world = self.world, url = self.url
        let entered = EnteredTransport(transport)
        let first = Task { try await world.fetch(entered, url) }
        try await until { entered.entered == 1 }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await world.fetch(entered, url) == Array("ok".utf8))
        #expect(entered.entered == 2)
        gate.open()
    }

    @Test func aRedirectIsNotFollowedAndABigBodyIsRefused() async throws {
        let redirect = FixtureTransport([.init("GET", url, .response(status: 302, headers: ["Location": "https://example.invalid/x"]))])
        let a = await nearAIError { try await Self.unwrapped { try await world.fetch(redirect, url) } }
        #expect(a?.details["reason"] == "http_status" && a?.details["status"] == 302)
        #expect(redirect.requests.count == 1 && redirect.unexpected.isEmpty)
        let big = OversizeTransport(bytes: SNPCollateralClient.maxBodyBytes + 1)
        let b = await nearAIError { try await Self.unwrapped { try await KDSWorld().fetch(big, url) } }
        #expect(b?.details["reason"] == "body_too_large")
        #expect(big.limits == [1 << 20], "the request did not carry upstream's 1 MiB bound")
    }

    @Test func aTransportThatNeverAnswersIsEndedByTheBudget() async throws {
        let never = FixtureTransport.Gate()
        let transport = FixtureTransport([.init("GET", url, .wait(never, ok))])
        let world = self.world, url = self.url
        let caller = Task { await nearAIError { try await Self.unwrapped { try await world.fetch(transport, url) } } }
        try await until { world.clock.pendingWaits == 1 }
        world.clock.advance(by: .seconds(15) - .milliseconds(1))
        try await Task.sleep(for: .milliseconds(20))
        #expect(await world.caches.amdKDS.waiterCount(url) == 1, "the budget ended early")
        world.clock.advance(by: .milliseconds(1))
        let error = await caller.value
        #expect(error?.code == .quoteCollateralUnavailable && error?.details["reason"] == "timeout")
        never.open()
    }

    @Test func crossCheckCasesGiveTheExpectedDownloads() async throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/amd-kds-download.json"))) as! [String: Any]
        let url = Turin.kds + "/vcek/v1/Turin/crl"
        var results: [[String: Any]] = []
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let replies = (c["replies"] as! [[String: Any]]).map { reply -> FixtureTransport.Reply in
                let status = reply["status"] as! Int
                let headers = HTTPHeaders((reply["headers"] as? [String: String] ?? [:]).map { ($0.key, $0.value) })
                return .response(status: status, headers: headers, body: status == 200 ? Data("ok".utf8) : Data())
            }
            let fresh = KDSWorld()
            let transport = FixtureTransport([.init("GET", URL(string: url)!, replies)])
            let started = fresh.clock.monotonic()
            var result: [String: Any] = ["id": id]
            do {
                result["value"] = hex(try await fresh.fetch(transport, url, verified: false))
                result["ok"] = true
            } catch let error as CollateralUnavailable {
                _ = error
                result["ok"] = false
            }
            result["requests"] = transport.requests.count
            let elapsed = started.duration(to: fresh.clock.monotonic()).components
            result["elapsed_ms"] = Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
            #expect(transport.unexpected.isEmpty, "\(id)")
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            #expect(try canonicalJSON(result) == canonicalJSON(expected), "\(id): \(result)")
            results.append(result)
        }
        try writeCrossCheck("amd-kds-download", results)
    }

    @Test func pathsFromAReportMustStayOnTheConfiguredService() throws {
        let client = SNPCollateralClient(environment: world.environment(BlockingTransport()))
        func urls(_ crl: String, _ vcek: String? = nil, _ chain: String? = nil) throws -> [String] {
            try client.requests(kdsURL: Turin.kds, paths: SNPCollateralPaths(crlPath: crl, vcekPath: vcek, chainPath: chain)).map(\.key)
        }
        #expect(try urls("/vcek/v1/Turin/crl") == [Turin.kds + "/vcek/v1/Turin/crl"])
        #expect(try urls("/a", "/b?x=1", "/c") == [Turin.kds + "/a", Turin.kds + "/b?x=1", Turin.kds + "/c"])
        for (crl, vcek, chain) in [("", nil, nil), ("/crl", "/v", nil), ("/crl", nil, "/c"), ("/crl", "", "/c")] as [(String, String?, String?)] {
            #expect(throws: CollateralUnavailable.self) { try urls(crl, vcek, chain) }
        }
        for hostile in ["//evil.example/crl", "@evil.example/crl", ".evil.example/crl", ":8443/crl", "/crl#frag", "/a b", "/a\\b", "/\u{7f}", "crl"] {
            #expect(throws: CollateralUnavailable.self, "\(hostile)") { try urls(hostile) }
            #expect(throws: CollateralUnavailable.self, "\(hostile)") { try urls("/crl", hostile, "/chain") }
        }
        for climbing in ["/..", "/../crl", "/vcek/../../crl", "/vcek/./crl", "/.", "/%2e%2e/crl", "/vcek/%2E%2e/crl", "/vcek/.%2e/crl", "/%2e/crl", "/vcek/..?x=1"] {
            #expect(throws: CollateralUnavailable.self, "\(climbing)") { try urls(climbing) }
            #expect(throws: CollateralUnavailable.self, "\(climbing)") { try urls("/crl", climbing, "/chain") }
        }
        #expect(try urls("/v1.2/..crl", "/a..b/c.?x=../y", "/...") == [Turin.kds + "/v1.2/..crl", Turin.kds + "/a..b/c.?x=../y", Turin.kds + "/..."])
    }
}

@Suite struct DownloadHoldsTests {
    let clock = FixedClock()

    @Test func theDefaultHoldDoublesWithEach429InARowUpToTwoMinutes() {
        let holds = DownloadHolds(clock: clock)
        var seen: [Duration] = []
        for _ in 0..<7 {
            let strike = holds.strike("u", [:])
            seen.append(strike.hold)
            #expect(strike.retryWait == strike.hold)
            #expect(holds.remaining("u") == strike.hold)
            clock.advance(by: strike.hold)
            #expect(holds.remaining("u") == nil)
        }
        #expect(seen == [10, 20, 40, 80, 120, 120, 120].map { Duration.seconds($0) })
        #expect(holds.hold("u")?.strikes == 7)
        holds.settle("u")
        #expect(holds.strike("u", [:]).hold == .seconds(10))
    }

    @Test func theServicesOwnDelayIsTheHold() {
        let holds = DownloadHolds(clock: clock)
        #expect(holds.strike("a", ["Retry-After": "3"]) == .init(hold: .seconds(3), retryWait: .seconds(3)))
        #expect(holds.strike("b", ["Retry-After-Ms": "250"]) == .init(hold: .milliseconds(250), retryWait: .milliseconds(250)))
        #expect(holds.strike("d", ["x-should-retry": "false"]) == .init(hold: .seconds(120), retryWait: nil))
        #expect(holds.strike("d2", ["x-should-retry": "false", "Retry-After": "5"]) == .init(hold: .seconds(120), retryWait: nil))
        #expect(holds.strike("e", ["Retry-After": "soon"]) == .init(hold: .seconds(10), retryWait: nil))
        _ = holds.strike("f", ["Retry-After": "100"])
        _ = holds.strike("f", ["Retry-After": "1"])
        #expect(holds.remaining("f") == .seconds(100))
    }

    @Test func aServiceDelayAboveTwoMinutesIsHonouredUpToAnHour() {
        let holds = DownloadHolds(clock: clock)
        #expect(holds.strike("a", ["Retry-After": "600"]) == .init(hold: .seconds(600), retryWait: nil))
        #expect(holds.remaining("a") == .seconds(600))
        clock.advance(by: .seconds(599))
        #expect(holds.remaining("a") == .seconds(1), "a request could leave before the time the service named")
        #expect(holds.strike("b", ["Retry-After-Ms": "121000"]) == .init(hold: .seconds(121), retryWait: nil))
        #expect(holds.strike("c", ["Retry-After": "3600"]) == .init(hold: .seconds(3600), retryWait: nil))
        #expect(holds.strike("d", ["Retry-After": "86400"]) == .init(hold: DownloadHolds.maxServiceHold, retryWait: nil))
        #expect(holds.strike("e", ["Retry-After": "999999999999999999999"]) == .init(hold: .seconds(3600), retryWait: nil))
        #expect(holds.strike("f", ["x-should-retry": "false", "Retry-After": "900"]) == .init(hold: .seconds(900), retryWait: nil))
        let date = "Sun, 20 Dec 2026 00:30:00 GMT"
        #expect(holds.strike("g", ["Retry-After": date]) == .init(hold: .seconds(1800 - 599), retryWait: nil))
        #expect(holds.strike("h", ["Retry-After": "120"]) == .init(hold: .seconds(120), retryWait: .seconds(120)))
        #expect(DownloadHolds.maxServiceHold == .seconds(3600))
    }

    @Test func atMostSixtyFourURLsAreHeld() {
        let holds = DownloadHolds(clock: clock)
        for i in 0..<64 { _ = holds.strike("u\(i)", ["Retry-After": "\(i + 1)"]) }
        #expect(holds.count == 64)
        _ = holds.strike("new", [:])
        #expect(holds.count == 64 && holds.hold("u0") == nil && holds.hold("new") != nil && holds.hold("u1") != nil)
        for _ in 0..<40 { _ = holds.strike("new", [:]) }
        #expect(holds.hold("new")?.strikes == DownloadHolds.maxStrikes)
    }
}

final class RememberDuringSleep: SDKClock {
    let clock: FixedClock
    let during: @Sendable () async -> Void

    init(clock: FixedClock, during: @escaping @Sendable () async -> Void) {
        self.clock = clock
        self.during = during
    }

    func now() -> Date { clock.now() }
    func monotonic() -> ContinuousClock.Instant { clock.monotonic() }
    func wait(until deadline: ContinuousClock.Instant) async throws { try await clock.wait(until: deadline) }

    func sleep(for duration: Duration) async throws {
        await during()
        try await clock.sleep(for: duration)
    }
}

final class ParkedSleep: SDKClock {
    let clock: FixedClock
    private let gate = FixtureTransport.Gate()
    private let parked = Mutex(false)
    init(clock: FixedClock) { self.clock = clock }
    var isParked: Bool { parked.withLock { $0 } }
    func release() { gate.open() }
    func now() -> Date { clock.now() }
    func monotonic() -> ContinuousClock.Instant { clock.monotonic() }
    func wait(until deadline: ContinuousClock.Instant) async throws { try await clock.wait(until: deadline) }

    func sleep(for duration: Duration) async throws {
        parked.withLock { $0 = true }
        await gate.wait()
        try await clock.sleep(for: duration)
    }
}

final class OversizeTransport: HTTPTransport {
    let bytes: Int
    private let seen = Mutex<[Int]>([])
    init(bytes: Int) { self.bytes = bytes }
    var limits: [Int] { seen.withLock { $0 } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        seen.withLock { $0.append(request.maxResponseBytes) }
        return TransportResponse(status: 200, body: Data(count: bytes))
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
}

final class EnteredTransport: HTTPTransport {
    let inner: any HTTPTransport
    private let count = Mutex(0)
    init(_ inner: any HTTPTransport) { self.inner = inner }
    var entered: Int { count.withLock { $0 } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        count.withLock { $0 += 1 }
        return try await inner.send(request)
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { try await inner.stream(request) }
}

@Suite struct AMDCPUVerifierTests {
    static func kds(crl: Int = 1, vcek: Int = 1, chain: Int = 1) -> FixtureTransport {
        FixtureTransport([Turin.ok(Turin.crlURL, Turin.crl, times: crl), Turin.ok(Turin.vcekURL, Turin.vcek, times: vcek), Turin.ok(Turin.chainURL, Turin.chain, times: chain)])
    }

    static func expectTurinClaims(_ claims: HardwareClaims, sourceLocation: SourceLocation = #_sourceLocation) {
        let report = Turin.detachedReport.report.report
        #expect(claims.kind == "sev-snp", sourceLocation: sourceLocation)
        #expect(claims.reportData == hex(report[0x50..<0x90]), sourceLocation: sourceLocation)
        #expect(claims.measurement == hex(report[0x90..<0xc0]), sourceLocation: sourceLocation)
        #expect(claims.hostData == hex(report[0xc0..<0xe0]), sourceLocation: sourceLocation)
    }

    @Test func downloadsVerifiesThenRemembers() async throws {
        let world = KDSWorld()
        let transport = Self.kds()
        Self.expectTurinClaims(try await world.verifier(transport).verify(report: Turin.detachedReport.report))
        #expect(transport.requests.count == 3 && transport.unexpected.isEmpty)
        #expect(transport.requests.allSatisfy { $0.method == "GET" && $0.purpose == .amdKDS && $0.maxResponseBytes == 1 << 20 && $0.pinnedSPKISHA256 == nil })
        #expect(await world.caches.amdKDS.peek(Turin.crlURL)?.value == Turin.crl)
        #expect(await world.caches.amdKDS.peek(Turin.vcekURL)?.value == Turin.vcek)
        #expect(await world.caches.amdKDS.peek(Turin.chainURL)?.value == Turin.chain)
        let blocked = BlockingTransport()
        Self.expectTurinClaims(try await world.verifier(blocked).verify(report: Turin.detachedReport.report))
        #expect(blocked.attempts.isEmpty)
    }

    @Test func anEmbeddedChainNeedsOnlyTheCRL() async throws {
        let world = KDSWorld()
        let transport = FixtureTransport([Turin.ok(Turin.crlURL, Turin.crl)])
        let claims = try await world.verifier(transport).verify(report: Turin.embeddedReport.report)
        #expect(claims.kind == "sev-snp")
        #expect(transport.requests.map(\.url.absoluteString) == [Turin.crlURL])
    }

    @Test func a429ForTheChipsCertificateIsWaitedOutAndTheReportVerifies() async throws {
        let world = KDSWorld()
        let transport = FixtureTransport([
            Turin.ok(Turin.crlURL, Turin.crl), Turin.ok(Turin.chainURL, Turin.chain),
            .init("GET", Turin.vcekURL, .response(status: 429), .response(status: 200, body: Data(Turin.vcek))),
        ])
        Self.expectTurinClaims(try await world.verifier(transport).verify(report: Turin.detachedReport.report))
        #expect(transport.count("GET", Turin.vcekURL) == 2 && transport.requests.count == 4)
        #expect(world.clock.sleeps == [.seconds(10)])
        #expect(world.caches.amdKDSHolds.count == 0)
    }

    @Test func aHeldCertificateStartsNoSiblingDownload() async throws {
        let world = KDSWorld()
        _ = world.caches.amdKDSHolds.strike(Turin.vcekURL, ["Retry-After": "60"])
        let transport = Self.kds()
        let error = await nearAIError { try await world.verifier(transport).verify(report: Turin.detachedReport.report) }
        #expect(error?.code == .quoteCollateralUnavailable && error?.isRetryable == true)
        #expect(error?.details["reason"] == "busy" && error?.details["collateral"] == "vcek" && error?.details["retryAfterMs"] == 60_000)
        #expect(transport.requests.isEmpty, "a sibling download started: \(transport.requests.map(\.url))")
        #expect(world.clock.sleeps.isEmpty)
        let crlOnly = FixtureTransport([Turin.ok(Turin.crlURL, Turin.crl)])
        #expect(try await world.verifier(crlOnly).verify(report: Turin.embeddedReport.report).kind == "sev-snp")
        world.clock.advance(by: .seconds(50))
        let rest = FixtureTransport([Turin.ok(Turin.vcekURL, Turin.vcek), Turin.ok(Turin.chainURL, Turin.chain), Turin.ok(Turin.crlURL, Turin.crl)])
        Self.expectTurinClaims(try await world.verifier(rest).verify(report: Turin.detachedReport.report))
        #expect(world.clock.sleeps == [.seconds(10)] && rest.count("GET", Turin.vcekURL) == 1)
    }

    @Test func aPersistent429IsReportedAsBusyAndKeepsNothing() async throws {
        let world = KDSWorld()
        let transport = FixtureTransport([
            Turin.ok(Turin.crlURL, Turin.crl), Turin.ok(Turin.chainURL, Turin.chain),
            .init("GET", Turin.vcekURL, .response(status: 429), .response(status: 429)),
        ])
        let error = await nearAIError { try await world.verifier(transport).verify(report: Turin.detachedReport.report) }
        #expect(error?.code == .quoteCollateralUnavailable && error?.isRetryable == true)
        #expect(error?.details["reason"] == "busy" && error?.details["collateral"] == "vcek" && error?.details["status"] == 429)
        #expect(error?.couldNotCheck == true, "a busy KDS decided nothing about the report")
        #expect(await world.caches.amdKDS.rememberedCount == 0)
    }

    @Test func aReportRefusedForItsOwnSignatureKeepsMemoryAndAsksNothing() async throws {
        let world = KDSWorld()
        _ = try await world.verifier(Self.kds()).verify(report: Turin.detachedReport.report)
        var bytes = Turin.detachedReport.report.report
        bytes[0x50] ^= 1
        let forged = SNPReport(report: bytes, certChain: Turin.detachedReport.report.certChain)
        let blocked = BlockingTransport()
        let error = try #require(await nearAIError { try await world.verifier(blocked).verify(report: forged) })
        #expect(error.code == .quoteVerificationFailed && !error.isRetryable, "\(error)")
        #expect(error.details["rejectionCode"] == .string("amd.report_signature_invalid"))
        #expect(!error.couldNotCheck)
        #expect(await world.caches.amdKDS.rememberedCount == 3)
        Self.expectTurinClaims(try await world.verifier(blocked).verify(report: Turin.detachedReport.report))
        #expect(blocked.attempts.isEmpty, "a refused report sent \(blocked.attempts.count) requests")
    }

    @Test func anExpiredCRLIsAskedForOnceAndNotRemembered() async throws {
        let world = KDSWorld(at: Turin.crlNextUpdate)
        let transport = FixtureTransport([Turin.ok(Turin.crlURL, Turin.crl, times: 3)])
        let error = await nearAIError { try await world.verifier(transport).verify(report: Turin.embeddedReport.report) }
        #expect(error?.code == .quoteVerificationFailed && error?.isRetryable == false)
        #expect(error?.details["rejectionCode"] == "amd.crl_outside_validity" && error?.couldNotCheck == false)
        #expect(transport.requests.count == 1)
        #expect(await world.caches.amdKDS.rememberedCount == 0)
    }

    @Test func aRememberedCRLThatExpiredIsEvictedFromMemory() async throws {
        let world = KDSWorld(at: Turin.crlNextUpdate.addingTimeInterval(-1))
        let transport = FixtureTransport([Turin.ok(Turin.crlURL, Turin.crl, times: 2)])
        _ = try await world.verifier(transport).verify(report: Turin.embeddedReport.report)
        #expect(await world.caches.amdKDS.peek(Turin.crlURL) != nil)
        world.clock.advance(by: .seconds(1))
        let error = await nearAIError { try await world.verifier(transport).verify(report: Turin.embeddedReport.report) }
        #expect(error?.details["rejectionCode"] == "amd.crl_outside_validity")
        #expect(await world.caches.amdKDS.peek(Turin.crlURL) == nil, "the expired CRL stayed in memory")
        #expect(transport.requests.count == 1, "a remembered entry is not refetched within the call")
    }

    @Test func refusalsBeforeAnythingIsFetched() async throws {
        let world = KDSWorld()
        let blocked = BlockingTransport()
        let policy = await nearAIError { try await world.verifier(blocked).verify(report: Turin.detachedReport.report, policy: TCBPolicy(acceptedStatuses: ["OutOfDate"])) }
        #expect(policy?.code == .policyTCBStatusNotAllowed && policy?.details["actual"] == "UpToDate")
        for bad in ["https://kds.example/?x=1", "https://kds.example/#f"] {
            let verifier = AMDCPUVerifier.default(kdsURL: URL(string: bad), environment: world.environment(blocked))
            let error = await nearAIError { try await verifier.verify(report: Turin.detachedReport.report) }
            #expect(error?.code == .inputInvalid && error?.details["field"] == "kdsURL" && error?.details["reason"] == "invalid_url")
        }
        let milan = try SNPTDXVerifier(limits: Turin.limits).prepare(attestation: hex(Repo.bytes(Turin.milan))).snpReport!
        let refused = await nearAIError { try await world.verifier(blocked).verify(report: milan) }
        #expect(refused?.code == .quoteVerificationFailed && refused?.couldNotCheck == false)
        #expect(blocked.attempts.isEmpty)
    }

    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let module = try SNPTDXVerifier(limits: Turin.limits)
        var results: [[String: Any]] = []
        for c in try Self.crossCheckCases() { results.append(try await Self.expectAnswer(c, module).result) }
        try writeCrossCheck("amd-cpu-verifier", results)
    }

    @Test func aFailedDownloadGivesTheSameAnswerWhetherItsSiblingsWereSentOrNot() async throws {
        let module = try SNPTDXVerifier(limits: Turin.limits)
        let cases = try Self.crossCheckCases().filter { !Self.mayNotAsk($0).isEmpty }
        #expect(!cases.isEmpty)
        for c in cases {
            let siblings = Self.mayNotAsk(c)
            let shut = TestGate()
            let guardian = Task { try await Task.sleep(for: .seconds(180)); shut.open() }
            defer { guardian.cancel() }
            let held = try await Self.expectAnswer(c, module) { inner in
                Staged(inner, Happenings(), name: { Self.piece($0) }) { piece in if siblings.contains(piece) { try await shut.wait() } }
            }
            #expect(siblings.allSatisfy { held.counts[$0] == 0 }, "\(held.counts)")
            let sent = try await Self.expectAnswer(c, module) { inner in
                Staged(inner, Happenings(), name: { Self.piece($0) }) { piece in
                    if !siblings.contains(piece) { try await until { Set(siblings).isSubset(of: inner.requests.map(Self.piece)) } }
                }
            }
            #expect(siblings.allSatisfy { sent.counts[$0] == 1 }, "\(sent.counts)")
        }
    }

    static func crossCheckCases() throws -> [[String: Any]] {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/amd-cpu-verifier.json"))) as! [String: Any]
        return doc["cases"] as! [[String: Any]]
    }

    static func mayNotAsk(_ c: [String: Any]) -> [String] { c["may_not_ask"] as? [String] ?? [] }

    static func piece(_ request: TransportRequest) -> String {
        let path = request.url.path
        return path.hasSuffix("/crl") ? "crl" : path.hasSuffix("/cert_chain") ? "chain" : "vcek"
    }

    static func expectAnswer(
        _ c: [String: Any], _ module: SNPTDXVerifier, transport wrapped: (FixtureTransport) -> any HTTPTransport = { $0 }
    ) async throws -> (result: [String: Any], counts: [String: Int]) {
        func file(_ reference: String) -> [UInt8] { Repo.bytes(String(reference.dropFirst())) }
        let id = c["id"] as! String
        let report = try #require(try module.prepare(attestation: hex(file(c["attestation"] as! String))).snpReport)
        var base = c["kds_url"] as? String ?? Turin.kds
        let custom = (c["kds_url"] as? String).flatMap { URL(string: $0) }
        while base.hasSuffix("/") { base.removeLast() }
        let paths = try? module.snpCollateralPaths(report: report)
        let scripted = c["http"] as! [String: [[String: Any]]]
        var exchanges: [FixtureTransport.Exchange] = []
        for (kind, path) in [("crl", paths?.crlPath), ("vcek", paths?.vcekPath), ("chain", paths?.chainPath)] {
            guard let path, let replies = scripted[kind], let url = URL(string: base + path) else { continue }
            exchanges.append(.init("GET", url, replies.map { reply in
                .response(
                    status: reply["status"] as! Int, headers: HTTPHeaders((reply["headers"] as? [String: String] ?? [:]).map { ($0.key, $0.value) }),
                    body: (reply["body"] as? String).map { Data(file($0)) } ?? Data())
            }))
        }
        let world = KDSWorld(at: Date(timeIntervalSince1970: TimeInterval(c["now"] as! Int)))
        let transport = FixtureTransport(exchanges)
        var result: [String: Any] = ["id": id]
        do {
            let claims = try await AMDCPUVerifier.default(kdsURL: custom, environment: world.environment(wrapped(transport))).verify(report: report)
            result["ok"] = true
            result["report_data"] = claims.reportData
            result["host_data"] = claims.hostData ?? ""
            result["measurement"] = claims.measurement ?? ""
        } catch let error as NearAIError {
            result["ok"] = false
            result["code"] = error.code.rawValue
            result["retryable"] = error.isRetryable
        }
        var counts = ["crl": 0, "vcek": 0, "chain": 0]
        for request in transport.requests { counts[Self.piece(request), default: 0] += 1 }
        result["requests"] = counts.filter { !Self.mayNotAsk(c).contains($0.key) }
        #expect(transport.unexpected.isEmpty, "\(id)")
        var expected = c["expect"] as! [String: Any]
        expected["id"] = id
        #expect(try canonicalJSON(result) == canonicalJSON(expected), "\(id): \(result)")
        return (result, counts)
    }

    @Test func aCustomKDSURLIsUsedWithItsTrailingSlashesRemoved() async throws {
        let world = KDSWorld()
        let base = "https://kds.example/mirror"
        let transport = FixtureTransport([.init("GET", base + Turin.embeddedReport.paths.crlPath, .response(status: 404))])
        let verifier = AMDCPUVerifier.default(kdsURL: URL(string: base + "//"), environment: world.environment(transport))
        let error = await nearAIError { try await verifier.verify(report: Turin.embeddedReport.report) }
        #expect(error?.details["status"] == 404 && transport.unexpected.isEmpty && transport.requests.count == 1)
    }
}

@Suite struct BudgetTests {
    @Test func theWorkWinsWhenItFinishesInTime() async throws {
        let clock = FixedClock()
        #expect(try await withBudget(clock: clock, until: clock.monotonic().advanced(by: .seconds(1))) { 7 } == 7)
        try await until { clock.pendingWaits == 0 }
    }

    @Test func workThatIgnoresCancellationIsStillLeftAtTheDeadline() async throws {
        let clock = FixedClock()
        let gate = FixtureTransport.Gate()
        let task = Task { try await withBudget(clock: clock, until: clock.monotonic().advanced(by: .seconds(5))) { await gate.wait(); return 1 } }
        try await until { clock.pendingWaits == 1 }
        clock.advance(by: .seconds(5))
        await #expect(throws: BudgetExceeded.self) { try await task.value }
        gate.open()
    }

    @Test func theCallersCancellationEndsTheWaitAtOnce() async throws {
        let clock = FixedClock()
        let gate = FixtureTransport.Gate()
        let task = Task { try await withBudget(clock: clock, until: clock.monotonic().advanced(by: .seconds(5))) { await gate.wait(); return 1 } }
        try await until { clock.pendingWaits == 1 }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await until { clock.pendingWaits == 0 }
        gate.open()
    }

    @Test func aBlockingVerifierCallIsLeftWhenItsCallerIsCancelled() async throws {
        let release = DispatchSemaphore(value: 0)
        let started = Counter()
        let task = Task { try await VerifierCall.run { started.increment(); release.wait(); return 1 } }
        try await until { started.value == 1 }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        release.signal()
        #expect(try await VerifierCall.run { 2 } == 2)
    }

    @Test func aClockWithoutAWatchdogOfItsOwnWaitsBySleeping() async throws {
        struct Plain: SDKClock {
            let inner = FixedClock()
            func now() -> Date { inner.now() }
            func monotonic() -> ContinuousClock.Instant { inner.monotonic() }
            func sleep(for duration: Duration) async throws { try await inner.sleep(for: duration) }
        }
        let clock = Plain()
        let start = clock.monotonic()
        try await clock.wait(until: start.advanced(by: .seconds(3)))
        #expect(clock.inner.sleeps == [.seconds(3)] && clock.monotonic() == start.advanced(by: .seconds(3)))
    }
}

@Suite struct ServiceDownloadsTests {
    let clock = FixedClock()
    let url = URL(string: "https://service.example/v1/thing?x=1")!
    var key: String { url.absoluteString }

    func downloads(
        _ transport: any HTTPTransport, holds: DownloadHolds, retry: ServiceDownloads.RetryRule = .never, budget: Duration = .seconds(20),
        maxBodyBytes: Int = 64
    ) -> ServiceDownloads {
        ServiceDownloads(
            service: "example", holds: holds, budget: budget, maxBodyBytes: maxBodyBytes, retry: retry, purpose: .nvidiaNRAS,
            accepts: { (200..<300).contains($0) }, transport: transport, clock: clock)
    }

    func failure(_ body: () async throws -> some Any) async -> CollateralUnavailable? {
        do {
            _ = try await body()
            Issue.record("expected a failure")
        } catch let error as CollateralUnavailable {
            return error
        } catch {
            Issue.record("expected CollateralUnavailable, got \(error)")
        }
        return nil
    }

    @Test func aServiceThatNeverRetriesSendsOneRequestAndHoldsTheURL() async throws {
        let holds = DownloadHolds(clock: clock)
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 429, headers: ["Retry-After": "1"]), .response(status: 200, body: Data("ok".utf8)))])
        let busy = await failure { try await downloads(transport, holds: holds).download(url, key: key, piece: "thing") }
        #expect(busy?.reason == .busy && busy?.status == 429 && busy?.retryAfter == .seconds(1) && busy?.service == "example" && busy?.collateral == "thing")
        #expect(transport.requests.count == 1 && clock.sleeps.isEmpty)
        #expect(holds.hold(key)?.strikes == 1)
        let response = try await downloads(transport, holds: holds).download(url, key: key, piece: "thing")
        #expect(response.body == Data("ok".utf8) && clock.sleeps == [.seconds(1)] && transport.requests.count == 2)
        #expect(holds.hold(key) == nil)
    }

    @Test func theRetryRuleIsAParameter() async throws {
        let holds = DownloadHolds(clock: clock)
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 429, headers: ["Retry-After": "1"]), .response(status: 204))])
        let response = try await downloads(transport, holds: holds, retry: .onceWithinBudget).download(url, key: key, piece: "thing")
        #expect(response.status == 204, "a status the service accepts is an answer")
        #expect(transport.requests.count == 2 && clock.sleeps == [.seconds(1)])
    }

    @Test func aHoldThatGrewDuringAWaitIsWaitedOutAgain() async throws {
        let holds = DownloadHolds(clock: clock)
        _ = holds.strike(key, ["Retry-After": "1"])
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 200, body: Data("ok".utf8)))])
        let waits = Waits()
        let outcome: ServiceDownloads.Outcome<String> = try await downloads(transport, holds: holds).download(url, key: key, piece: "thing") { [key] in
            if waits.next() == 0 { _ = holds.strike(key, ["Retry-After": "5"]) }
            return nil
        }
        guard case .response = outcome else { Issue.record("expected the service's answer"); return }
        #expect(clock.sleeps == [.seconds(1), .seconds(5)], "the request left while its URL was on hold")
        #expect(transport.requests.count == 1 && waits.count == 2)
    }

    @Test func aHoldThatGrewPastTheBudgetDuringAWaitSendsNothing() async throws {
        let holds = DownloadHolds(clock: clock)
        _ = holds.strike(key, ["Retry-After": "1"])
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 200))])
        let busy = await failure {
            let outcome: ServiceDownloads.Outcome<String> = try await downloads(transport, holds: holds).download(url, key: key, piece: "thing") { [key] in
                _ = holds.strike(key, ["Retry-After": "60"])
                return nil
            }
            return outcome
        }
        #expect(busy?.reason == .busy && busy?.retryAfter == .seconds(60))
        #expect(transport.requests.isEmpty && clock.sleeps == [.seconds(1)])
    }

    @Test func whatAnotherCallerVerifiedIsLookedAtBeforeGivingUpAsBusy() async throws {
        let second: HTTPHeaders = ["Retry-After": "1"], long: HTTPHeaders = ["Retry-After": "60"]
        for (name, replies, asked) in [
            ("the retry is refused too", [FixtureTransport.Reply.response(status: 429, headers: second), .response(status: 429, headers: second)], 2),
            ("the wait is too long for the budget", [.response(status: 429, headers: long)], 1),
        ] {
            let holds = DownloadHolds(clock: clock)
            let transport = FixtureTransport([.init("GET", url.absoluteString, replies[0], replies.count > 1 ? replies[1] : .response(status: 500))])
            let outcome: ServiceDownloads.Outcome<String> = try await downloads(transport, holds: holds, retry: .onceWithinBudget).download(url, key: key, piece: "thing") {
                transport.requests.count == asked ? "verified meanwhile" : nil
            }
            guard case .verified("verified meanwhile") = outcome else { Issue.record("\(name): \(outcome)"); continue }
            #expect(transport.requests.count == asked && holds.hold(key) != nil, "\(name): the service's wait still holds for the next request")
        }
        let holds = DownloadHolds(clock: clock)
        _ = holds.strike(key, long)
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 200))])
        let outcome: ServiceDownloads.Outcome<String> = try await downloads(transport, holds: holds).download(url, key: key, piece: "thing") { "verified meanwhile" }
        guard case .verified = outcome else { Issue.record("held: \(outcome)"); return }
        #expect(transport.requests.isEmpty)
    }

    @Test func theRetryDoesNotLeaveWhileItsURLIsStillHeld() async throws {
        let holds = DownloadHolds(clock: clock)
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 429, headers: ["Retry-After": "1"]), .response(status: 200, body: Data("ok".utf8)))])
        let waits = Waits()
        let _: ServiceDownloads.Outcome<String> = try await downloads(transport, holds: holds, retry: .onceWithinBudget).download(url, key: key, piece: "thing") { [key] in
            if waits.next() == 0 { _ = holds.strike(key, ["Retry-After": "4"]) }
            return nil
        }
        #expect(clock.sleeps == [.seconds(1), .seconds(4)], "the retry left while its URL was on hold")
        #expect(transport.requests.count == 2)
    }

    @Test func theBudgetTheBodyLimitTheMethodAndTheBodyAreTheCallers() async throws {
        let holds = DownloadHolds(clock: clock)
        let transport = FixtureTransport([.init("POST", url.absoluteString, .response(status: 200, body: Data(count: 64)), .response(status: 200, body: Data(count: 33)))])
        let service = downloads(transport, holds: holds, budget: .seconds(7))
        _ = try await service.download(method: "POST", url, key: key, piece: "verdict", headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        let sent = try #require(transport.requests.first)
        #expect(sent.method == "POST" && sent.body == Data("{}".utf8) && sent.headers["content-type"] == "application/json")
        #expect(sent.timeout == .seconds(7) && sent.maxResponseBytes == 64 && sent.purpose == .nvidiaNRAS && sent.pinnedSPKISHA256 == nil)
        let tooBig = await failure { try await service.download(method: "POST", url, key: key, piece: "verdict", maxBodyBytes: 32) }
        #expect(tooBig?.reason == .bodyTooLarge)
        #expect(transport.requests.last?.maxResponseBytes == 32)
        let raised = FixtureTransport([.init("GET", url.absoluteString, .response(status: 200))])
        _ = try await downloads(raised, holds: holds).download(url, key: key, piece: "thing", maxBodyBytes: 1 << 30)
        #expect(raised.requests.first?.maxResponseBytes == 64)
    }

    @Test func aStatusTheServiceDoesNotAcceptAndATransportFailureAreToldApart() async throws {
        let holds = DownloadHolds(clock: clock)
        let transport = FixtureTransport([.init("GET", url.absoluteString, .response(status: 302, headers: ["Location": "https://elsewhere.example/"]), .failure(URLError(.timedOut)))])
        let redirect = await failure { try await downloads(transport, holds: holds).download(url, key: key, piece: "thing") }
        #expect(redirect?.reason == .httpStatus && redirect?.status == 302)
        let down = await failure { try await downloads(transport, holds: holds).download(url, key: key, piece: "thing") }
        #expect(down?.reason == .unreachable && down?.status == nil && down?.cause is URLError)
        #expect(transport.requests.count == 2 && transport.unexpected.isEmpty && holds.count == 0)
    }

    @Test func preFlightSaysWhetherADownloadCouldStart() {
        let holds = DownloadHolds(clock: clock)
        let service = downloads(BlockingTransport(), holds: holds, budget: .seconds(15))
        #expect(service.heldPastBudget(key, piece: "thing") == nil)
        _ = holds.strike(key, ["Retry-After": "14"])
        #expect(service.heldPastBudget(key, piece: "thing") == nil)
        _ = holds.strike(key, ["Retry-After": "15"])
        let held = service.heldPastBudget(key, piece: "thing")
        #expect(held?.reason == .busy && held?.status == 429 && held?.retryAfter == .seconds(15) && held?.collateral == "thing")
        clock.advance(by: .seconds(1))
        #expect(service.heldPastBudget(key, piece: "thing") == nil)
    }
}

private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value - 1
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

extension RealNetworkTests {
@Suite struct VerifierCallTests {
    static let expected = 4

    @Test func onlySoManyRunAtOnceAndOneWhoseCallerLeftNeverBegins() async throws {
        #expect(VerifierCall.line.atOnce == Self.expected)
        let line = VerifierLine(atOnce: VerifierCall.atOnce)
        let gate = DispatchSemaphore(value: 0)
        let running = Mutex((now: 0, most: 0, begun: 0))
        let calls = (0..<12).map { _ in
            Task {
                try await line.run {
                    running.withLock { $0.now += 1; $0.begun += 1; $0.most = max($0.most, $0.now) }
                    gate.wait()
                    running.withLock { $0.now -= 1 }
                }
            }
        }
        for _ in 0..<1000 where running.withLock({ $0.now }) < Self.expected { try await Task.sleep(for: .milliseconds(10)) }
        let left = Mutex(false)
        let leaver = Task { try await line.run { left.withLock { $0 = true } } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(running.withLock { $0.begun } == Self.expected)
        leaver.cancel()
        await #expect(throws: CancellationError.self) { try await leaver.value }
        for _ in calls { gate.signal() }
        for call in calls { try await call.value }
        try await line.run {}
        #expect(running.withLock { $0.most == Self.expected && $0.begun == 12 })
        #expect(!left.withLock { $0 }, "a call nobody waits for was run")
    }
}
}
