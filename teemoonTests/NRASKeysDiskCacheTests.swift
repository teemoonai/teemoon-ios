//
//  NRASKeysDiskCacheTests.swift
//  teemoonTests
//
//  Backlog #52 part 2 (docs/ATTEST_REUSE.md option C): NVIDIA's NRAS key set is kept across launches for the same
//  hour it is kept in memory, and only inside the boot it was fetched in. A key from disk still has to verify the NRAS
//  token's ES384 signature; an unknown kid still refetches; a damaged file is a fetch.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("NVIDIA's key set kept across launches")
struct NRASKeysDiskCacheTests {
    let dir = FileManager.default.temporaryDirectory.appending(path: "n52-\(UUID().uuidString)", directoryHint: .isDirectory)
    var url: URL { dir.appending(path: "nvidia-nras-jwks.json") }
    func cleanUp() { try? FileManager.default.removeItem(at: dir) }

    actor Fetches {
        var count = 0
        func note() { count += 1 }
    }

    /// A launch: a fresh LiveNRASKeys on the shared file, answering with `jwks` (nil: unreachable).
    func launch(_ jwks: Data?, clock: AttestationClock) -> (LiveNRASKeys, Fetches) {
        let fetches = Fetches()
        let keys = LiveNRASKeys(fetch: { url in
            await fetches.note()
            guard let jwks else { throw URLError(.notConnectedToInternet) }
            return (jwks, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, disk: NRASKeysDiskCache(file: ProtectedFile(url: url), clock: clock), clock: clock)
        return (keys, fetches)
    }

    func verify(_ fixture: NRASServiceTests.Fixture, keys: NRASKeySource) async -> NRASVerification {
        let when = Date(timeIntervalSince1970: fixture.verifiedAt)
        return await NRASService(http: NRASServiceTests.StubHTTP(response: fixture.responseData), keys: keys, now: { when })
            .verify(payloadJSON: fixture.nvidiaPayload, expectedNonceHex: fixture.requestNonce)
    }

    @Test func aWarmDiskSkipsTheKeyFetchAndStillChecksTheSignature() async throws {
        defer { cleanUp() }
        let fixture = try NRASServiceTests.loadFixture()
        // Encode once: each `jwksData` read re-encodes a dictionary, so two reads can differ in key order.
        let served = fixture.jwksData
        let time = TestClock(1_800_000_000)
        let (first, firstFetches) = launch(served, clock: time.clock)
        #expect(await verify(fixture, keys: first) == .verified)
        #expect(await firstFetches.count == 1)

        time.advance(1800)
        let (relaunch, relaunchFetches) = launch(nil, clock: time.clock)
        #expect(try await relaunch.jwks(refresh: false) == served, "the same bytes as the fetch")
        #expect(await verify(fixture, keys: relaunch) == .verified, "NVIDIA unreachable, the kept keys verify the token")
        #expect(await relaunchFetches.count == 0)

        // NVIDIA's own kid with a broken signature: the kept key is found and refuses it.
        let jwt = try #require(NRASService.overallJWT(fixture.responseData))
        var parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        var sig = Array(parts[2])
        sig[sig.count / 2] = sig[sig.count / 2] == "A" ? "B" : "A"
        parts[2] = String(sig)
        let tampered = Data(#"[["JWT","\#(parts.joined(separator: "."))"]]"#.utf8)
        let when = Date(timeIntervalSince1970: fixture.verifiedAt)
        let r = await NRASService(http: NRASServiceTests.StubHTTP(response: tampered), keys: relaunch, now: { when })
            .verify(payloadJSON: fixture.nvidiaPayload, expectedNonceHex: fixture.requestNonce)
        #expect(r == .failed("NRAS token signature invalid"), "\(r)")
        #expect(await relaunchFetches.count == 0)
    }

    @Test func theHourRuleHoldsOnDisk() async throws {
        defer { cleanUp() }
        let fixture = try NRASServiceTests.loadFixture()
        let time = TestClock(1_800_000_000)
        _ = try await launch(fixture.jwksData, clock: time.clock).0.jwks(refresh: false)

        time.advance(3599)
        let (inside, insideFetches) = launch(fixture.jwksData, clock: time.clock)
        _ = try await inside.jwks(refresh: false)
        #expect(await insideFetches.count == 0)

        time.advance(1)
        let (past, pastFetches) = launch(fixture.jwksData, clock: time.clock)
        _ = try await past.jwks(refresh: false)
        #expect(await pastFetches.count == 1, "an hour old is a fetch, as today")
    }

    @Test func aRebootOrAClockChangeEndsIt() async throws {
        let fixture = try NRASServiceTests.loadFixture()
        let cases: [(String, (TestClock) -> Void)] = [
            ("reboot", { $0.set(mono: 10, boot: "boot-2") }),
            ("clock set back", { $0.advance(60); $0.set(wall: 1_800_000_000 - 3_000) }),
            ("clock set forward past the hour", { $0.advance(60); $0.set(wall: 1_800_000_000 + 4_000) }),
            ("boot unknown", { $0.advance(60); $0.set(boot: .some(nil)) }),
            ("monotonic says the hour passed", { $0.set(mono: 1_000 + 3_600) }),
        ]
        for (what, change) in cases {
            defer { cleanUp() }
            let time = TestClock(1_800_000_000)
            _ = try await launch(fixture.jwksData, clock: time.clock).0.jwks(refresh: false)
            change(time)
            let (keys, fetches) = launch(fixture.jwksData, clock: time.clock)
            _ = try await keys.jwks(refresh: false)
            #expect(await fetches.count == 1, "\(what): fetched")
        }
    }

    @Test func aDamagedFileIsIgnoredAndFetched() async throws {
        defer { cleanUp() }
        let fixture = try NRASServiceTests.loadFixture()
        // Encode once: each `jwksData` read re-encodes a dictionary, so two reads can differ in key order.
        let served = fixture.jwksData
        let time = TestClock(1_800_000_000)
        _ = try await launch(served, clock: time.clock).0.jwks(refresh: false)
        let good = try Data(contentsOf: url)
        let stored = try JSONDecoder().decode(NRASKeysDiskCache.Stored.self, from: good)
        var flippedKeys = stored.jwks
        flippedKeys[flippedKeys.count / 2] ^= 0x01
        let notAKeySet = Data(#"{"nope":[]}"#.utf8)
        let damaged: [(String, Data)] = [
            ("garbage", Data("garbage".utf8)),
            ("empty", Data()),
            ("half a write", good.prefix(good.count / 2)),
            ("a bit flipped", try JSONEncoder().encode(NRASKeysDiskCache.Stored(fetched: stored.fetched, jwks: flippedKeys,
                                                                                digest: stored.digest))),
            ("not a key set", try JSONEncoder().encode(NRASKeysDiskCache.Stored(
                fetched: stored.fetched, jwks: notAKeySet, digest: Data(SHA256.hash(data: notAKeySet)).hexString))),
        ]
        for (what, bytes) in damaged {
            try bytes.write(to: url)
            let (keys, fetches) = launch(served, clock: time.clock)
            #expect(try await keys.jwks(refresh: false) == served, "\(what)")
            #expect(await fetches.count == 1, "\(what): fetched")
            let (again, againFetches) = launch(nil, clock: time.clock)
            #expect(await verify(fixture, keys: again) == .verified, "\(what): the fetch replaced the file")
            #expect(await againFetches.count == 0)
        }
    }

    /// sendgate.json nrasTlsCases "jwks-unreachable" and "signing-key-unknown-after-refetch" keep their class.
    @Test func theKeyCasesKeepTheirClassWithTheDiskColdCorruptOrStale() async throws {
        let fixture = try NRASServiceTests.loadFixture()
        let empty = Data(#"{"keys":[]}"#.utf8)
        for state in ["cold", "corrupt", "stale"] {
            defer { cleanUp() }
            let time = TestClock(1_800_000_000)
            switch state {
            case "corrupt":
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data("{".utf8).write(to: url)
            case "stale":
                _ = try await launch(fixture.jwksData, clock: time.clock).0.jwks(refresh: false)
                time.advance(3600)
            default: break
            }
            let unreachable = await verify(fixture, keys: launch(nil, clock: time.clock).0)
            #expect(unreachable == .inconclusive("NVIDIA signing keys unreachable"), "\(state): \(unreachable)")
            let (unknown, fetches) = launch(empty, clock: time.clock)
            let r = await verify(fixture, keys: unknown)
            #expect(!r.isVerified && !r.isHardFailure, "\(state): \(r)")
            #expect(await fetches.count >= 1)
        }
    }

    /// A kept key set without the token's kid is asked again, as with the in-memory copy.
    @Test func anUnknownKidStillRefetches() async throws {
        defer { cleanUp() }
        let fixture = try NRASServiceTests.loadFixture()
        let time = TestClock(1_800_000_000)
        _ = try await launch(Data(#"{"keys":[]}"#.utf8), clock: time.clock).0.jwks(refresh: false)
        time.advance(60)
        let (keys, fetches) = launch(fixture.jwksData, clock: time.clock)
        #expect(await verify(fixture, keys: keys) == .verified)
        #expect(await fetches.count == 1)
    }

    /// The in-memory hour follows the same clocks: a clock set back after a fetch doesn't stretch it.
    @Test func theMemoryCopyFollowsTheSameClocks() async throws {
        defer { cleanUp() }
        let fixture = try NRASServiceTests.loadFixture()
        let time = TestClock(1_800_000_000)
        let (keys, fetches) = launch(fixture.jwksData, clock: time.clock)
        _ = try await keys.jwks(refresh: false)
        time.advance(3_600)
        time.set(wall: 1_800_000_000 + 10)
        _ = try await keys.jwks(refresh: false)
        #expect(await fetches.count == 2)
    }
}
