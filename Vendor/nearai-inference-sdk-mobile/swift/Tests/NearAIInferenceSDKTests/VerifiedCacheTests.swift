import Foundation
import NearAIInferenceSDKTestSupport
import Testing

@testable import NearAIInferenceSDK

@Suite struct VerifiedCacheTests {
    let clock = FixedClock()
    func cache(capacity: Int = 64) -> VerifiedCache<String, String> { VerifiedCache(capacity: capacity, clock: clock) }

    @Test func aDownloadNobodyWaitsForIsCancelled() async throws {
        let c = cache()
        let cancelled = Counter()
        let started = Counter()
        let caller = Task {
            try await c.get("k") {
                started.increment()
                do { try await Task.sleep(for: .seconds(600)) } catch { cancelled.increment(); throw error }
                return "v"
            }
        }
        try await until { started.value == 1 }
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        try await until { cancelled.value == 1 }
        try await until { await c.waiterCount("k") == nil }
    }

    @Test func aDownloadSomebodyStillWaitsForIsNotCancelled() async throws {
        let c = cache()
        let gate = FixtureTransport.Gate()
        let load: @Sendable () async throws -> String = { await gate.wait(); try Task.checkCancellation(); return "v" }
        let first = Task { try await c.get("k", load: load) }
        try await until { await c.waiterCount("k") == 1 }
        let second = Task { try await c.get("k", load: load) }
        try await until { await c.waiterCount("k") == 2 }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        gate.open()
        #expect(try await second.value.value == "v")
    }

    @Test func aCallerThatJoinsAnAbandonedDownloadStartsItsOwnWhenThatOneFails() async throws {
        let c = cache()
        let gate = FixtureTransport.Gate()
        let loads = Counter()
        let first = Task { try await c.get("k") { loads.increment(); await gate.wait(); throw CancellationError() } }
        try await until { await c.waiterCount("k") == 1 }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let late = Task { try await c.get("k") { loads.increment(); return "mine" } }
        try await until { await c.waiterCount("k") == 1 }
        #expect(loads.value == 1, "a second download started while the first was still ending")
        gate.open()
        #expect(try await late.value.value == "mine")
        #expect(loads.value == 2)
    }

    @Test func defaultsAreUpstreams() async {
        let c = cache()
        #expect(c.ttl == .seconds(30))
        #expect(c.capacity == 64)
    }

    @Test func aDownloadIsNotKeptUntilRemembered() async throws {
        let c = cache()
        let loads = Counter()
        let first = try await c.get("k") { "v\(loads.increment())" }
        #expect(first.value == "v1")
        #expect(await c.peek("k") == nil)
        let second = try await c.get("k") { "v\(loads.increment())" }
        #expect(second.value == "v2", "an unverified download was reused")
        await c.remember(second)
        #expect(await c.peek("k") == second)
        #expect(try await c.get("k") { Issue.record("a remembered entry was downloaded again"); return "x" } == second)
        #expect(loads.value == 2)
    }

    @Test func oneSharedDownloadPerKey() async throws {
        let c = cache()
        let gate = FixtureTransport.Gate()
        let loads = Counter()
        let results = try await withThrowingTaskGroup(of: Download<String, String>.self) { group in
            for _ in 0..<20 {
                group.addTask { try await c.get("k") { loads.increment(); await gate.wait(); return "v" } }
            }
            try await until { await c.waiterCount("k") == 20 }
            gate.open()
            var all: [Download<String, String>] = []
            for try await r in group { all.append(r) }
            return all
        }
        #expect(loads.value == 1)
        #expect(results.count == 20)
        #expect(Set(results.map(\.serial)).count == 1)
    }

    @Test func differentKeysDownloadSeparately() async throws {
        let c = cache()
        let loads = Counter()
        _ = try await c.get("a") { loads.increment(); return "a" }
        _ = try await c.get("b") { loads.increment(); return "b" }
        #expect(loads.value == 2)
    }

    @Test func aCancelledCallerStopsWaitingAndTheDownloadCarriesOnForOthers() async throws {
        let c = cache()
        let gate = FixtureTransport.Gate()
        let finished = Counter()
        let loads = Counter()
        let load: @Sendable () async throws -> String = { loads.increment(); await gate.wait(); finished.increment(); return "v" }
        let starter = Task { try await c.get("k", load: load) }
        try await until { loads.value > 0 }
        let other = Task { try await c.get("k", load: load) }
        try await until { await c.waiterCount("k") == 2 }
        starter.cancel()
        let starterResult = await starter.result
        #expect(throws: CancellationError.self) { try starterResult.get() }
        gate.open()
        #expect(try await other.value.value == "v")
        try await until { finished.value == 1 }
        #expect(loads.value == 1)
    }

    @Test func waitersStartANewDownloadWhenTheStartersCancellationEndedTheFirst() async throws {
        let c = cache()
        let gate = FixtureTransport.Gate()
        let loads = Counter()
        let starter = Task { try await c.get("k") { loads.increment(); await gate.wait(); throw CancellationError() } }
        try await until { loads.value > 0 }
        let waiter = Task { try await c.get("k") { loads.increment(); return "second" } }
        try await until { await c.waiterCount("k") == 2 }
        starter.cancel()
        _ = await starter.result
        gate.open()
        #expect(try await waiter.value.value == "second")
        #expect(loads.value == 2)
    }

    @Test func aCancellationInsideTheSharedLoadIsCollateralUnavailableForEveryCaller() async throws {
        let c = cache()
        let gate = FixtureTransport.Gate()
        let loads = Counter()
        let codes = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    do {
                        _ = try await c.get("k") { loads.increment(); await gate.wait(); throw CancellationError() }
                        return "success"
                    } catch let error as NearAIError {
                        return "\(error.code.rawValue) retryable=\(error.isRetryable)"
                    } catch {
                        return "\(type(of: error))"
                    }
                }
            }
            try await until { await c.waiterCount("k") == 3 }
            gate.open()
            var all: [String] = []
            for try await code in group { all.append(code) }
            return all
        }
        #expect(codes == Array(repeating: "quote.collateral_unavailable retryable=true", count: 3))
        #expect(loads.value == 1)
    }

    @Test func aFailedDownloadFailsEveryWaiterAndIsNotKept() async throws {
        struct TooMany: Error {}
        let c = cache()
        let gate = FixtureTransport.Gate()
        let loads = Counter()
        let failures = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    do {
                        _ = try await c.get("k") { loads.increment(); await gate.wait(); throw TooMany() }
                        return false
                    } catch is TooMany {
                        return true
                    }
                }
            }
            try await until { await c.waiterCount("k") == 5 }
            gate.open()
            var n = 0
            for try await failed in group where failed { n += 1 }
            return n
        }
        #expect(failures == 5)
        #expect(loads.value == 1)
        #expect(try await c.get("k") { loads.increment(); return "v" }.value == "v")
        #expect(loads.value == 2)
    }

    @Test func entriesExpireAfterTheTtlOnTheMonotonicClock() async throws {
        let c = cache()
        let e = try await c.get("k") { "v" }
        await c.remember(e)
        clock.advance(by: .seconds(29))
        #expect(await c.peek("k") == e)
        clock.setWallClock(Date(timeIntervalSince1970: 1_577_836_800))
        clock.advance(by: .seconds(1))
        #expect(await c.peek("k") == nil)
        #expect(await c.rememberedCount == 0, "an expired entry is dropped on lookup")
    }

    @Test func anExpiredDownloadIsNotRemembered() async throws {
        let c = cache()
        let e = try await c.get("k") { "v" }
        clock.advance(by: .seconds(30))
        await c.remember(e)
        #expect(await c.peek("k") == nil)
    }

    @Test func aLiveRememberedEntryIsKeptOverANewerOne() async throws {
        let c = cache()
        let first = try await c.get("k") { "first" }
        await c.remember(first)
        clock.advance(by: .seconds(1))
        await c.remember(await c.entry("k", "second"))
        #expect(await c.peek("k") == first)
    }

    @Test func rememberedValuesAreBoundedByWeightToo() async {
        let c = VerifiedCache<String, [UInt8]>(maxCost: 10, cost: { $0.count }, clock: clock)
        func kept(_ keys: String...) async -> [Bool] {
            var out: [Bool] = []
            for key in keys { out.append(await c.peek(key) != nil) }
            return out
        }
        var entries: [Download<String, [UInt8]>] = []
        for (key, size) in [("a", 4), ("b", 4), ("c", 4)] {
            entries.append(await c.entry(key, [UInt8](repeating: 0, count: size)))
            clock.advance(by: .seconds(1))
        }
        for entry in entries { await c.remember(entry) }
        #expect(await kept("a", "b", "c") == [false, true, true], "twelve bytes were kept under a bound of ten")
        let big = await c.entry("big", [UInt8](repeating: 0, count: 11))
        await c.remember(big)
        #expect(await kept("big", "b", "c") == [false, true, true])
        let ten = await c.entry("ten", [UInt8](repeating: 0, count: 10))
        await c.remember(ten)
        #expect(await kept("ten", "b", "c") == [true, false, false])
        let caches = VerifiedCaches(clock: clock)
        #expect(caches.intelCollateral.maxCost == 16 << 20 && caches.amdKDS.maxCost == nil && caches.nvidiaJWKS.maxCost == nil)
    }

    @Test func atCapacityTheEntryClosestToExpiryIsDropped() async {
        let c = cache(capacity: 3)
        var entries: [Download<String, String>] = []
        for key in ["a", "b", "c"] {
            entries.append(await c.entry(key, key))
            clock.advance(by: .seconds(1))
        }
        await c.remember(entries[1])
        await c.remember(entries[0])
        await c.remember(entries[2])
        let d = await c.entry("d", "d")
        await c.remember(d)
        #expect(await c.peek("a") == nil, "the oldest expiry was kept")
        #expect(await c.peek("b") == entries[1])
        #expect(await c.peek("c") == entries[2])
        #expect(await c.peek("d") == d)
        #expect(await c.rememberedCount == 3)
    }

    @Test func evictRemovesOnlyTheStoredEntry() async {
        let c = cache()
        let stored = await c.entry("k", "v")
        await c.remember(stored)
        let other = await c.entry("k", "v")
        await c.evict(other)
        #expect(await c.peek("k") == stored)
        await c.evict(stored)
        #expect(await c.peek("k") == nil)
    }

    @Test func peekNeverStartsADownload() async {
        #expect(await cache().peek("k") == nil)
    }

    @Test func cachesAreSharedByDefaultAndIsolatedOnRequest() async {
        #expect(VerifiedCaches.shared === VerifiedCaches.shared)
        let a = VerifiedCaches(clock: clock)
        let b = VerifiedCaches(clock: clock)
        #expect(a.amdKDS !== b.amdKDS)
        #expect(a.amdKDS !== a.intelCollateral)
        #expect(a.intelCollateral !== a.nvidiaJWKS)
        await a.amdKDS.remember(await a.amdKDS.entry("https://kdsintf.amd.com/x", [1]))
        #expect(await b.amdKDS.peek("https://kdsintf.amd.com/x") == nil)
        #expect(await a.intelCollateral.peek("https://kdsintf.amd.com/x") == nil)
    }

    @Test func anEntryLivesThirtySecondsFromWhenItArrived() async {
        let c = cache()
        #expect(await c.entry("k", "v").expires == clock.monotonic().advanced(by: .seconds(30)))
        #expect(await c.entry("k", "v", since: clock.monotonic().advanced(by: .seconds(-5))).expires == clock.monotonic().advanced(by: .seconds(25)))
    }

    @Test func crossCheckCasesGiveTheExpectedSteps() async throws {
        let url = Repo.root.appendingPathComponent("verifier-fixtures/high-level/cases/verified-cache.json")
        let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var results: [[String: Any]] = []
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let clock = FixedClock()
            let cache = VerifiedCache<String, String>(clock: clock)
            let loads = Counter()
            var returned: [Int: Download<String, String>] = [:]
            var steps: [[String: Any]] = []
            for (i, step) in (c["steps"] as! [[String: Any]]).enumerated() {
                let key = step["key"] as? String
                switch step["op"] as! String {
                case "get":
                    let fail = step["fail"] as? Bool ?? false
                    do {
                        let entry = try await cache.get(key!) {
                            loads.increment()
                            if fail { throw CrossCheckFailure() }
                            return "v\(loads.value)"
                        }
                        returned[i] = entry
                        steps.append(["value": entry.value, "loads": loads.value])
                    } catch is CrossCheckFailure {
                        steps.append(["error": true, "loads": loads.value])
                    }
                case "peek":
                    steps.append(["value": await cache.peek(key!)?.value ?? NSNull()])
                case "remember":
                    await cache.remember(returned[step["entry"] as! Int]!)
                    steps.append([:])
                case "evict":
                    await cache.evict(returned[step["entry"] as! Int]!)
                    steps.append([:])
                case "advance":
                    clock.advance(by: .milliseconds(step["ms"] as! Int))
                    steps.append([:])
                default:
                    Issue.record("\(id): unknown step")
                }
            }
            let expected = (c["expect"] as! [String: Any])["steps"] as! [[String: Any]]
            #expect(NSArray(array: steps).isEqual(to: expected), "\(id)")
            results.append(["id": id, "steps": steps])
        }
        if let out = ProcessInfo.processInfo.environment["CROSS_CHECK_HIGH_LEVEL_OUT"] {
            let dir = URL(fileURLWithPath: out).appendingPathComponent("swift")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: ["name": "verified-cache", "results": results], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: dir.appendingPathComponent("verified-cache.json"))
        }
    }
}

struct CrossCheckFailure: Error {}
