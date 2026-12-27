import Foundation
import Synchronization
import Testing

@testable import SigstoreBundleVerification

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

@Suite struct TrustedRootUpdaterTests {
    static let now = Date(timeIntervalSince1970: 1_798_000_000)

    @Test func sigstoresRepositoryGivesItsTrustedRoot() async throws {
        let folder = "verifier-fixtures/sigstore-root-signing/"
        #expect(StartingRoot.json == Fixtures.data(folder + "16.root.json"))
        #expect(Hex.encode(Bytes.sha256([UInt8](StartingRoot.json))) == StartingRoot.sha256)
        let target = "targets/6494e21ea73fa7ee769f85f57d5a3e6a08725eae1e38c755fc3517c9e6bc0b66.trusted_root.json"
        let names = ["13.root.json", "14.root.json", "15.root.json", "16.root.json", "timestamp.json", "166.snapshot.json", "14.targets.json", target]
        let files = Dictionary(uniqueKeysWithValues: names.map { ($0, Fixtures.data(folder + $0)) })
        let now = Date(timeIntervalSince1970: 1_798_110_000)
        for (repository, first) in [(TrustedRootRepository.sigstore, 17), (TrustedRootRepository(url: TrustedRootRepository.sigstore.url, startingRoot: files["13.root.json"]!), 14)] {
            let server = Server(files), store = Memory(), updater = TrustedRootUpdater(repository: repository, transport: server, store: store)
            let updated = try await updater.update(at: now)
            #expect(updated.json == files[target] && !updated.isExpired)
            #expect(updated.expiration == Date(timeIntervalSince1970: 1_798_615_264))
            let base = "https://tuf-repo-cdn.sigstore.dev/"
            #expect(await server.asked == ((first...17).map { "\($0).root.json" } + ["timestamp.json", "166.snapshot.json", "14.targets.json", target]).map { base + $0 })
            let policy = VerificationPolicy.gitHubWorkflow(repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml")
            let bundle = Fixtures.data(Fixtures.recorded + "compose-manager-launcher.bundle.json"), digest = Fixtures.bytes("91fdff3cfa3543d72656b2368c7d8a0a83d95a0f1087378c897aa1537acdba56")
            _ = try Verifier(trustedRoot: updated.trustedRoot).verify(bundle, sha256Digest: digest, policy: policy)
            await server.forget()
            _ = try await updater.update(at: now)
            #expect(await server.asked == ["17.root.json", "timestamp.json"].map { base + $0 })
            let later = now.addingTimeInterval(8 * 86400)
            await expect(.metadataExpired, "timestamp.json") { try await updater.update(at: later) }
            let last = try #require(try await updater.lastGood(at: later))
            #expect(last.json == updated.json && last.isExpired && last.expiration == updated.expiration)
        }
    }

    @Test func sharedHistoriesGetTheSharedAnswers() async throws {
        let shared = try Fixtures.json("verifier-fixtures/derived/sigstore-updates/cases.json")
        let now = Date(timeIntervalSince1970: shared["now"] as! Double), sequences = shared["sequences"] as! [[String: Any]]
        #expect(sequences.count == 17)
        for sequence in sequences {
            let store = Memory(), repository = TrustedRootRepository(url: URL(string: "https://histories.example.test")!, startingRoot: Data((sequence["starting_root"] as! String).utf8))
            var files: [String: Data] = [:], given: [String] = []
            for (i, step) in (sequence["steps"] as! [[String: Any]]).enumerated() {
                let id = "\(sequence["id"]!)#\(i)"
                for (name, body) in step["files"] as! [String: Any] { files[name] = (body as? String).map { Data($0.utf8) } }
                let served = files
                let updater = TrustedRootUpdater(repository: repository, transport: Server(served), store: store)
                var answer: String, json = ""
                do {
                    let updated = try await updater.update(at: now)
                    (answer, json) = ("accepted", String(decoding: updated.json, as: UTF8.self))
                    #expect(updated.trustedRoot.skippedEntries.map { "\($0.kind.rawValue) \($0.url)" } == step["skipped"] as! [String], "\(id)")
                } catch let error as TrustedRootUpdateError { answer = "\(error.reason.rawValue) \(error.file)" }
                given.append(json)
                #expect(answer == step["answer"] as! String, "\(id)")
                let last = try await updater.lastGood(at: now), wanted = step["last_good"] as! Int
                #expect(last.map { String(decoding: $0.json, as: UTF8.self) } == (wanted < 0 ? nil : given[wanted]), "\(id): the last good root")
                #expect(try await updater.isLastGoodWithdrawn() == step["last_good_withdrawn"] as! Bool, "\(id): withdrawn")
            }
        }
    }

    @Test func anUpdateFollowsTheRepository() async throws {
        for consistent in [true, false] {
            for hashes in [true, false] {
                let repo = Repo()
                (repo.consistent, repo.hashes) = (consistent, hashes)
                repo.start()
                let client = Client(repo)
                #expect(try await client.updater.lastGood(at: Self.now) == nil)
                #expect(try await client.update().json == repo.trustedRoot)
                repo.trustedRoot += Data(" ".utf8)
                for role in ["targets", "snapshot", "timestamp"] { repo.version[role]! += 1 }
                repo.publish()
                let updated = try await client.update()
                #expect(updated.json == repo.trustedRoot && updated.expiration == repo.expires["timestamp"])
                #expect(try await client.updater.lastGood(at: Self.now)?.json == repo.trustedRoot)
            }
        }
    }

    @Test func everyRootIsSignedByTheOneBeforeAndByItself() async throws {
        for (reason, change) in [
            (nil, { _ in }),
            (.signaturesInsufficient, { $0.signers["root"] = $0.keys["root"] }),
            (.signaturesInsufficient, { $0.signers["root"] = [$0.oldRootKey!] }),
            (.versionInvalid, { $0.version["root"]! += 1 }), (.versionInvalid, { $0.version["root"]! -= 1 }),
        ] as [(TrustedRootUpdateError.Reason?, (Repo) -> Void)] {
            let repo = Repo()
            repo.start()
            let client = Client(repo)
            _ = try await client.update()
            repo.oldRootKey = repo.keys["root"]![0]
            repo.keys["root"] = [Key()]
            repo.signers["root"] = repo.keys["root"]! + [repo.oldRootKey!]
            repo.version["root"] = 2
            change(repo)
            repo.files["2.root.json"] = repo.root()
            if let reason {
                await expect(reason, "2.root.json") { try await client.update() }
                #expect(try await client.updater.lastGood(at: Self.now)?.json == repo.trustedRoot, "\(reason)")
            } else {
                _ = try await client.update()
                repo.version["root"] = 3
                repo.signers["root"] = nil
                repo.files["3.root.json"] = repo.root()
                _ = try await client.update()
            }
        }
    }

    @Test func aFilePastItsTimeIsRefused() async throws {
        for role in ["root", "timestamp", "snapshot", "targets"] {
            for (seconds, refused) in [(0.0, false), (-1.0, true)] {
                let repo = Repo()
                repo.expires[role] = Self.now.addingTimeInterval(seconds)
                repo.start()
                let name = role == "root" || role == "timestamp" ? "\(role).json" : "1.\(role).json"
                if refused { await expect(.metadataExpired, name) { try await Client(repo).update() } } else { _ = try await Client(repo).update() }
            }
        }
        let repo = Repo()
        repo.expires["root"] = Self.now.addingTimeInterval(-1)
        repo.start()
        repo.expires["root"] = Self.now.addingTimeInterval(1)
        repo.version["root"] = 2
        repo.files["2.root.json"] = repo.root()
        _ = try await Client(repo).update()
    }

    @Test func nothingGoesBack() async throws {
        func after(_ first: (Repo) -> Void, _ change: (Repo) -> Void) async throws -> Client {
            let repo = Repo()
            for role in ["targets", "snapshot", "timestamp"] { repo.version[role] = 5 }
            first(repo)
            repo.start()
            let client = Client(repo)
            _ = try await client.update()
            change(repo)
            repo.publish()
            return client
        }
        await expect(.versionInvalid, "timestamp.json") { try await after({ _ in }) { $0.version["timestamp"] = 4 }.update() }
        await expect(.versionInvalid, "timestamp.json") { try await after({ _ in }) { $0.version["timestamp"] = 6; $0.version["snapshot"] = 4 }.update() }
        await expect(.versionInvalid, "6.snapshot.json") { try await after({ _ in }) { $0.version["timestamp"] = 6; $0.version["snapshot"] = 6; $0.version["targets"] = 4 }.update() }
        let extra: (Repo) -> Void = { $0.extraMeta = ["other.json": ["version": 3]] }
        await expect(.versionInvalid, "6.snapshot.json") {
            try await after(extra) { $0.version["timestamp"] = 6; $0.version["snapshot"] = 6; $0.extraMeta = ["other.json": ["version": 2]] }.update()
        }
        await expect(.versionInvalid, "6.snapshot.json") { try await after(extra) { $0.version["timestamp"] = 6; $0.version["snapshot"] = 6; $0.extraMeta = [:] }.update() }
        await expect(.contentMismatch, "snapshot.json") { try await after({ $0.hashes = true }) { $0.version["timestamp"] = 6; $0.extraMeta = ["other.json": ["version": 3]] }.update() }
        let client = try await after({ $0.expires["timestamp"] = Self.now.addingTimeInterval(10) }) { $0.version["timestamp"] = 4; $0.expires["timestamp"] = Self.now.addingTimeInterval(1000) }
        await expect(.versionInvalid, "timestamp.json") { try await client.updater.update(at: Self.now.addingTimeInterval(20)) }
        let recovered = try await after({ _ in }) { repo in
            for role in ["targets", "snapshot", "timestamp"] { repo.version[role] = 1 }
            for role in ["snapshot", "timestamp"] { repo.keys[role] = [Key()] }
            repo.version["root"] = 2
            repo.files["2.root.json"] = repo.root()
        }
        _ = try await recovered.update()
    }

    @Test func aFileIsTheOneNamed() async throws {
        func broken(_ change: (Repo) -> Void) async throws { let repo = Repo(); repo.hashes = true; repo.start(); change(repo); _ = try await Client(repo).update() }
        let target = "targets/\(Repo().targetHash).trusted_root.json"
        for (name, file) in [("1.snapshot.json", "1.snapshot.json"), ("1.targets.json", "1.targets.json"), (target, "trusted_root.json")] {
            await expect(.contentMismatch, file) { try await broken { $0.files[name]![0] ^= 1 } }
            await expect(.fileTooLarge, name) { try await broken { $0.files[name]!.append(0x20) } }
            await expect(.fileMissing, name) { try await broken { $0.files[name] = nil } }
        }
        await expect(.fileMissing, "timestamp.json") { try await broken { $0.files["timestamp.json"] = nil } }
        for role in ["snapshot", "targets"] {
            await expect(.versionInvalid, "2.\(role).json") {
                try await broken { repo in
                    repo.hashes = false
                    repo.named[role] = 2
                    repo.publish()
                    repo.files["2.\(role).json"] = repo.files["1.\(role).json"]
                }
            }
        }
        for (description, reason, file) in [
            (["length": 3, "hashes": ["sha256": Repo().targetHash]], .fileTooLarge, target),
            (["length": Repo().trustedRoot.count + 1, "hashes": ["sha256": Repo().targetHash]], .contentMismatch, "trusted_root.json"),
            (["length": Repo().trustedRoot.count, "hashes": ["sha256": Repo().targetHash, "md5": "00"]], .contentMismatch, "trusted_root.json"),
            (["length": Repo().trustedRoot.count, "hashes": [:]], .metadataInvalid, "1.targets.json"), (["hashes": ["sha256": Repo().targetHash]], .metadataInvalid, "1.targets.json"),
            (["length": (1 << 20) + 1, "hashes": ["sha256": Repo().targetHash]], .fileTooLarge, "trusted_root.json"),
        ] as [([String: Any], TrustedRootUpdateError.Reason, String)] {
            await expect(reason, file) { try await broken { $0.target = description; $0.publish() } }
        }
        await expect(.fileMissing, "trusted_root.json") { try await broken { $0.targetName = "another.json"; $0.publish() } }
        await expect(.trustedRootInvalid, "trusted_root.json") { try await broken { $0.trustedRoot = Data("{}".utf8); $0.publish() } }
    }

    @Test func aFileHasAsManySignersAsItsRootDemands() async throws {
        let a = Key(), b = Key(), stranger = Key()
        for (signers, enough) in [([a, b], true), ([a], false), ([a, stranger], false), ([], false)] {
            let repo = Repo()
            (repo.keys["timestamp"], repo.threshold["timestamp"], repo.signers["timestamp"]) = ([a, b], 2, signers)
            repo.start()
            if enough { _ = try await Client(repo).update() } else { await expect(.signaturesInsufficient, "timestamp.json") { try await Client(repo).update() } }
        }
        let repo = Repo(), twice = Key(a, id: "another name")
        (repo.keys["timestamp"], repo.threshold["timestamp"]) = ([a, twice], 2)
        repo.start()
        await expect(.signaturesInsufficient, "timestamp.json") { try await Client(repo).update() }
        for (reason, change) in [
            (.signaturesInsufficient, { $0[0]["sig"] = a.sign([1, 2, 3]) }), (.signaturesInsufficient, { $0[0]["sig"] = "" }), (.metadataInvalid, { $0.append($0[0]) }), (.metadataInvalid, { $0[0]["sig"] = "xy" }),
        ] as [(TrustedRootUpdateError.Reason, (inout [[String: String]]) -> Void)] {
            let repo = Repo()
            repo.keys["timestamp"] = [a]
            repo.changeSignatures = { role, all in if role == "timestamp" { change(&all) } }
            repo.start()
            await expect(reason, "timestamp.json") { try await Client(repo).update() }
        }
        for (type, scheme) in [("rsa", "rsassa-pss-sha256"), ("ecdsa", "ecdsa-sha2-nistp384"), ("ecdsa", "ecdsa-sha2-nistp224"), ("ed25519", "ed25519")] {
            let repo = Repo()
            repo.keys["timestamp"] = [Key(a, type: type, scheme: scheme)]
            repo.start()
            await expect(.metadataInvalid, "timestamp.json") { try await Client(repo).update() }
        }
        let zero = Repo()
        zero.threshold["timestamp"] = 0
        zero.start()
        await expect(.metadataInvalid, "timestamp.json") { try await Client(zero).update() }
    }

    @Test func metadataIsReadStrictly() async throws {
        for (role, change) in [
            ("timestamp", { $0["_type"] = "snapshot" }), ("timestamp", { $0["spec_version"] = "2.0" }), ("timestamp", { $0["spec_version"] = "1" }), ("timestamp", { $0["spec_version"] = "1.x" }), ("timestamp", { $0["spec_version"] = "10.0" }), ("timestamp", { $0["version"] = 0 }), ("timestamp", { $0["version"] = "1" }),
            ("timestamp", { $0["expires"] = "2099-01-01" }), ("timestamp", { $0["expires"] = "2099-01-01T00:00:00.5Z" }), ("timestamp", { $0["expires"] = nil }), ("timestamp", { $0["meta"] = [:] }), ("timestamp", { $0["odd"] = 1.5 }),
            ("timestamp", { $0["meta"] = ["snapshot.json": ["version": 1], "other.json": 1] }), ("1.snapshot", { $0["meta"] = ["targets.json": ["version": 1], "other.json": ["version": "1"]] }),
            ("1.snapshot", { $0["meta"] = ["targets.json": ["version": 1], "other.json": [:]] }), ("1.snapshot", { $0["meta"] = ["targets.json": ["version": 1, "length": 0]] }),
            ("1.snapshot", { $0["meta"] = ["targets.json": ["version": 1, "hashes": [:]]] }), ("1.snapshot", { $0["meta"] = ["targets.json": ["version": 1, "hashes": ["sha256": "AB"]]] }),
            ("1.targets", { $0["targets"] = nil }), ("1.targets", { var targets = $0["targets"] as! [String: Any]; targets["other"] = 1; $0["targets"] = targets }),
            ("1.targets", { $0["delegations"] = 1 }), ("1.targets", { $0["delegations"] = ["keys": [:], "roles": [["name": "a", "keyids": []]]] }), ("1.targets", { $0["delegations"] = ["keys": ["a": 1], "roles": []] }),
            ("1.targets", { $0["delegations"] = ["keys": [:], "roles": [["keyids": [], "threshold": 1]]] }), ("2.root", { var roles = $0["roles"] as! [String: Any]; roles["targets"] = nil; $0["roles"] = roles }),
            ("2.root", { $0["consistent_snapshot"] = nil }), ("2.root", { var roles = $0["roles"] as! [String: Any]; roles["other"] = 1; $0["roles"] = roles }),
            ("2.root", { var keys = $0["keys"] as! [String: Any]; keys["other"] = 1; $0["keys"] = keys }),
        ] as [(String, (inout [String: Any]) -> Void)] {
            let repo = Repo()
            repo.start()
            repo.changeSigned = { at, signed in if role.hasSuffix(at) { change(&signed) } }
            repo.version["root"] = 2
            repo.files["2.root.json"] = repo.root()
            repo.publish()
            await expect(.metadataInvalid, role + ".json") { try await Client(repo).update() }
        }
        for (from, to) in [(#""signatures""#, #""signatures":[],"signatures""#), (#""signed""#, #""signed":{},"signed""#)] {
            let repo = Repo()
            repo.start()
            repo.files["timestamp.json"] = Data(String(decoding: repo.files["timestamp.json"]!, as: UTF8.self).replacingOccurrences(of: from, with: to).utf8)
            await expect(.metadataInvalid, "timestamp.json") { try await Client(repo).update() }
        }
        let repo = Repo()
        repo.start()
        repo.files["timestamp.json"]!.append(UInt8(ascii: "x"))
        await expect(.metadataInvalid, "timestamp.json") { try await Client(repo).update() }
    }

    @Test func canonicalJSONIsTheOneThatIsSigned() throws {
        func canonical(_ text: String) -> String? { StrictJSON.parse(Array(text.utf8)).flatMap(CanonicalJSON.encode).map { String(decoding: $0, as: UTF8.self) } }
        #expect(canonical(" { \"b\" : [ 1 , -2, null ,true], \"a\\\"\\\\\\n\\u00e9\\u2028/\" : \"\\u0001\\\"\" , \"B\":{} } ") == "{\"B\":{},\"a\\\"\\\\\né\u{2028}/\":\"\u{1}\\\"\",\"b\":[1,-2,null,true]}")
        #expect(canonical("{\"\\ud83d\\ude00\":1,\"\\ufffd\":2}") == "{\"\u{FFFD}\":2,\"\u{1F600}\":1}")
        for text in ["1.5", "1e2", "1.0", "-0", "9223372036854775808"] { #expect(canonical("[\(text)]") == nil, "\(text)") }
        #expect(canonical("[9223372036854775807,-9223372036854775808]") == "[9223372036854775807,-9223372036854775808]")
    }

    @Test func aFailureKeepsTheLastGoodRootAndSaysWhatFailed() async throws {
        struct Offline: Error {}
        let repo = Repo()
        repo.start()
        let client = Client(repo)
        let good = try await client.update()
        await client.server.fail(with: Offline())
        let error = await expect(.transportFailed, "2.root.json") { try await client.update() }
        #expect(error?.underlyingError is Offline)
        #expect(try await client.updater.lastGood(at: Self.now)?.json == good.json)
        await client.server.fail(with: CancellationError())
        await #expect(throws: CancellationError.self) { try await client.update() }
        await client.server.fail(with: nil)
        repo.oldRootKey = repo.keys["root"]![0]
        repo.keys["root"] = [Key()]
        repo.signers["root"] = repo.keys["root"]! + [repo.oldRootKey!]
        repo.version["root"] = 2
        repo.files["2.root.json"] = repo.root()
        repo.files["timestamp.json"] = nil
        await expect(.fileMissing, "timestamp.json") { try await client.update() }
        #expect(try await client.updater.lastGood(at: Self.now)?.json == good.json)
        await client.server.forget()
        repo.publish()
        _ = try await client.update()
        #expect(await client.server.asked.first?.hasSuffix("/3.root.json") == true)
    }

    @Test func updatesOfOneStoreRunOneAtATime() async throws {
        let repo = Repo()
        repo.start()
        let store = Memory(), gate = Gate(repo.files)
        let starting = repo.files["1.root.json"]!
        let updater = { @Sendable (url: String) in TrustedRootUpdater(repository: TrustedRootRepository(url: URL(string: url)!, startingRoot: starting), transport: gate, store: store) }
        async let older = updater("https://turns.example.test").update(at: Self.now)
        await gate.holds()
        for role in ["targets", "snapshot", "timestamp"] { repo.version[role] = 2 }
        repo.trustedRoot += Data(" ".utf8)
        repo.publish()
        await gate.serve(repo.files)
        let newer = Task { try await updater("https://TURNS.example.test:443/").update(at: Self.now) }
        let given = Task { try await updater("https://TURNS.example.test:443/").update(at: Self.now) }
        try await Task.sleep(for: .milliseconds(200))
        given.cancel()
        let opening = Task {
            try await Task.sleep(for: .seconds(5))
            await gate.open()
        }
        await #expect(throws: CancellationError.self) { try await given.value }
        #expect(await !gate.isOpen, "the one given up waited for its turn all the same")
        opening.cancel()
        await gate.open()
        _ = try await older
        #expect(try await newer.value.json == repo.trustedRoot)
        #expect(TrustedRootUpdater.State(await store.state).timestamp.map { Data($0) } == repo.files["timestamp.json"])
        #expect(try await updater("https://turns.example.test").lastGood(at: Self.now)?.json == repo.trustedRoot)
    }

    @Test func aStoreIsNotBelieved() async throws {
        struct Full: Error {}
        let repo = Repo(), other = Repo()
        repo.start()
        other.trustedRoot += Data(" ".utf8)
        other.start()
        let client = Client(repo), stranger = Client(other)
        let good = try await client.update()
        _ = try await stranger.update()
        let saved = await client.store.state!
        for state in [await stranger.store.state!, Data("{}".utf8), Data("not a state".utf8), Data(), saved.prefix(saved.count / 2)] {
            await client.store.set(state)
            #expect(try await client.updater.lastGood(at: Self.now) == nil)
            #expect(try await client.update().json == good.json)
        }
        var state = TrustedRootUpdater.State(saved)
        state.good!.trustedRoot.append(0x20)
        await client.store.set(try state.encoded)
        #expect(try await client.updater.lastGood(at: Self.now) == nil)
        await client.store.set(saved)
        repo.trustedRoot = Data(#"{"mediaType":"application/vnd.dev.sigstore.trustedroot+json;version=0.1"}"#.utf8)
        for role in ["targets", "snapshot", "timestamp"] { repo.version[role] = 2 }
        repo.publish()
        await expect(.trustedRootInvalid, "trusted_root.json") { try await client.update() }
        #expect(try await client.updater.lastGood(at: Self.now)?.json == good.json)
        state = TrustedRootUpdater.State(await client.store.state)
        state.good = .init(timestamp: state.timestamp!, snapshot: state.snapshot!, targets: state.targets!, trustedRoot: [UInt8](repo.trustedRoot))
        await client.store.set(try state.encoded)
        #expect(try await client.updater.lastGood(at: Self.now) == nil)
        await client.store.set(saved)
        repo.keys["targets"] = [Key()]
        repo.version["root"] = 2
        repo.files["2.root.json"] = repo.root()
        repo.files["timestamp.json"] = nil
        await expect(.fileMissing, "timestamp.json") { try await client.update() }
        #expect(try await client.updater.isLastGoodWithdrawn())
        state = TrustedRootUpdater.State(await client.store.state)
        state.good!.trustedRoot.append(0x20)
        await client.store.set(try state.encoded)
        #expect(try await !client.updater.isLastGoodWithdrawn())
        await client.store.fail(with: Full())
        for step in [{ _ = try await client.update() }, { _ = try await client.updater.lastGood(at: Self.now) }] as [() async throws -> Void] {
            #expect(await expect(.storeFailed, "", step)?.underlyingError is Full)
        }
    }

    @Test func aBodyLongerThanItMayBeIsRefused() async throws {
        for (name, limit) in [("2.root.json", 512_000), ("timestamp.json", 16_384), ("1.snapshot.json", 2_000_000), ("1.targets.json", 5_000_000)] {
            let repo = Repo()
            repo.start()
            repo.files[name] = Data(count: limit + 1)
            let client = Client(repo)
            await expect(.fileTooLarge, name) { try await client.update() }
            #expect(await client.server.limits[name] == limit)
        }
        let repo = Repo()
        repo.hashes = true
        repo.start()
        let client = Client(repo)
        _ = try await client.update()
        #expect(await client.server.limits["1.snapshot.json"] == repo.files["1.snapshot.json"]!.count)
    }
}

@discardableResult
private func expect(_ reason: TrustedRootUpdateError.Reason, _ file: String, sourceLocation: SourceLocation = #_sourceLocation, _ step: () async throws -> some Any) async -> TrustedRootUpdateError? {
    do {
        _ = try await step()
        Issue.record("nothing was refused, and \(reason) at \(file) should be", sourceLocation: sourceLocation)
    } catch let error as TrustedRootUpdateError {
        #expect(error.reason == reason && error.file == file, "\(error.reason) at \(error.file), not \(reason) at \(file)", sourceLocation: sourceLocation)
        return error
    } catch { Issue.record(error, sourceLocation: sourceLocation) }
    return nil
}

private actor Server: TrustedRootTransport {
    private let files: @Sendable () -> [String: Data]
    private var failure: (any Error)?
    private(set) var asked: [String] = [], limits: [String: Int] = [:]
    init(_ files: @escaping @autoclosure @Sendable () -> [String: Data]) { self.files = files }
    func fail(with failure: (any Error)?) { self.failure = failure }
    func forget() { asked = [] }

    func contents(of url: URL, limit: Int) async throws -> Data? {
        asked.append(url.absoluteString)
        let name = String(url.path.dropFirst())
        limits[name] = limit
        if let failure { throw failure }
        return files()[name]
    }
}

private actor Gate: TrustedRootTransport {
    private var files: [String: Data]
    private var held: CheckedContinuation<Void, Never>?, waiting: CheckedContinuation<Void, Never>?
    private(set) var isOpen = false
    init(_ files: [String: Data]) { self.files = files }
    func serve(_ files: [String: Data]) { self.files = files }
    func holds() async { if held == nil { await withCheckedContinuation { waiting = $0 } } }

    func open() {
        if !isOpen { held?.resume() }
        isOpen = true
    }

    func contents(of url: URL, limit: Int) async throws -> Data? {
        let name = String(url.path.dropFirst())
        if name == "1.snapshot.json", !isOpen, held == nil {
            await withCheckedContinuation {
                held = $0
                waiting?.resume()
            }
        }
        return files[name]
    }
}

private actor Memory: TrustedRootStore {
    let name = UUID().uuidString
    private(set) var state: Data?
    private var failure: (any Error)?
    func set(_ state: Data?) { self.state = state }
    func fail(with failure: (any Error)?) { self.failure = failure }
    func load() async throws -> Data? { if let failure { throw failure } else { state } }
    func save(_ state: Data) async throws { if let failure { throw failure } else { self.state = state } }
}

private struct Client {
    let server: Server, store = Memory(), updater: TrustedRootUpdater

    init(_ repo: Repo) {
        server = Server(repo.files)
        updater = TrustedRootUpdater(repository: TrustedRootRepository(url: URL(string: "https://tuf.example.test")!, startingRoot: repo.files["1.root.json"]!), transport: server, store: store)
    }

    func update() async throws -> UpdatedTrustedRoot { try await updater.update(at: TrustedRootUpdaterTests.now) }
}

private struct Key {
    let id: String, type: String, scheme: String
    private let key: P256.Signing.PrivateKey
    init() { (key, id, type, scheme) = (P256.Signing.PrivateKey(), UUID().uuidString, "ecdsa", "ecdsa-sha2-nistp256") }
    init(_ other: Key, id: String? = nil, type: String? = nil, scheme: String? = nil) { (key, self.id, self.type, self.scheme) = (other.key, id ?? other.id, type ?? other.type, scheme ?? other.scheme) }
    var json: [String: Any] { ["keytype": type, "scheme": scheme, "keyval": ["public": key.publicKey.pemRepresentation + "\n"]] }
    func sign(_ bytes: [UInt8]) -> String { Hex.encode(try! key.signature(for: Data(bytes)).derRepresentation) }
}

private final class Repo: @unchecked Sendable {
    var keys = ["root": [Key()], "timestamp": [Key()], "snapshot": [Key()], "targets": [Key()]], threshold = ["root": 1, "timestamp": 1, "snapshot": 1, "targets": 1]
    var signers: [String: [Key]] = [:], oldRootKey: Key?
    var version = ["root": 1, "timestamp": 1, "snapshot": 1, "targets": 1]
    var named: [String: Int] = [:]
    var expires = ["root": 300.0, "timestamp": 3, "snapshot": 200, "targets": 100].mapValues { TrustedRootUpdaterTests.now.addingTimeInterval($0 * 86400) }
    var consistent = true, hashes = false
    var trustedRoot = Fixtures.data(Fixtures.made + "trusted-root.json"), targetName = "trusted_root.json", target: [String: Any]?
    var extraMeta: [String: Any] = [:]
    var files: [String: Data] = [:]
    var changeSigned: (String, inout [String: Any]) -> Void = { _, _ in }, changeSignatures: (String, inout [[String: String]]) -> Void = { _, _ in }
    var targetHash: String { Hex.encode(Bytes.sha256([UInt8](trustedRoot))) }

    func start() {
        files["1.root.json"] = root()
        publish()
    }

    func root() -> Data {
        var all: [String: Any] = [:]
        for key in keys.values.joined() { all[key.id] = key.json }
        return file("root", ["keys": all, "roles": keys.mapValues { $0.map(\.id) }.reduce(into: [String: Any]()) { $0[$1.key] = ["keyids": $1.value, "threshold": threshold[$1.key]!] }, "consistent_snapshot": consistent])
    }

    func publish() {
        func name(_ role: String) -> String { consistent ? "\(version[role]!).\(role).json" : "\(role).json" }
        files["targets/" + (consistent ? targetHash + "." : "") + "trusted_root.json"] = trustedRoot
        let targets = file("targets", ["targets": [targetName: target ?? ["length": trustedRoot.count, "hashes": ["sha256": targetHash]]]])
        let snapshot = file("snapshot", ["meta": ["targets.json": describe("targets", targets)].merging(extraMeta) { a, _ in a }])
        (files[name("targets")], files[name("snapshot")]) = (targets, snapshot)
        files["timestamp.json"] = file("timestamp", ["meta": ["snapshot.json": describe("snapshot", snapshot)]])
    }

    private func describe(_ role: String, _ file: Data) -> [String: Any] {
        ["version": named[role] ?? version[role]!].merging(hashes ? ["length": file.count, "hashes": ["sha512": Hex.encode(SHA512.hash(data: file)), "sha256": Hex.encode(Bytes.sha256([UInt8](file)))]] : [:]) { a, _ in a }
    }

    private func file(_ role: String, _ content: [String: Any]) -> Data {
        var signed = content.merging(["_type": role, "spec_version": "1.0.31", "version": version[role]!, "expires": expires[role]!.formatted(.iso8601)]) { a, _ in a }
        changeSigned(role, &signed)
        let text = try! JSONSerialization.data(withJSONObject: signed, options: .sortedKeys)
        let payload = CanonicalJSON.encode(StrictJSON.parse([UInt8](text))!) ?? []
        var signatures = (signers[role] ?? keys[role]!).map { ["keyid": $0.id, "sig": $0.sign(payload)] }
        changeSignatures(role, &signatures)
        return Data("{\"signatures\":".utf8) + (try! JSONSerialization.data(withJSONObject: signatures)) + Data(",\"signed\":".utf8) + text + Data("}".utf8)
    }
}

extension UpdatedTrustedRoot: Equatable {
    public static func == (a: Self, b: Self) -> Bool { a.json == b.json && a.expiration == b.expiration && a.isExpired == b.isExpired }
}

@Suite struct TrustedRootKeeperTests {
    nonisolated(unsafe) static let shared = try! Fixtures.json("verifier-fixtures/derived/sigstore-updates/keeper-cases.json")
    static let now = Date(timeIntervalSince1970: shared["now"] as! Double)

    @Test func theBuiltInRootIsTheOneItsVersionsName() async throws {
        let recorded = "verifier-fixtures/sigstore-root-signing/"
        #expect(Hex.encode(Bytes.sha256([UInt8](TrustedRoot.builtInJSON))) == BuiltInRoot.sha256)
        #expect(TrustedRoot.builtInJSON == Fixtures.data(recorded + "targets/\(BuiltInRoot.sha256).trusted_root.json"))
        #expect(TrustedRoot.builtInJSON == Fixtures.data(Fixtures.recorded + "trusted-root.json"))
        let trusted = try TrustedMetadata(starting: [UInt8](StartingRoot.json), now: 0)
        #expect(trusted.root.version == BuiltInRoot.version.root)
        var files: [String: Data] = [:]
        for name in ["16.root.json", "timestamp.json", "166.snapshot.json", "14.targets.json", "targets/\(BuiltInRoot.sha256).trusted_root.json"] { files[name] = Fixtures.data(recorded + name) }
        let repository = Repository(files), store = Store(), keeper = TrustedRootKeeper(repository: .sigstore, transport: repository, store: store, builtIn: .sigstore, limits: Self.patient)
        let used = try await keeper.withRoot(at: Date(timeIntervalSince1970: 1_798_110_000)) { $0 }
        #expect(used.version == BuiltInRoot.version && used.source == .updated && !used.isStale)
        #expect(await repository.asked.count == 5)
    }

    @Test func sharedHistoriesGetTheSharedAnswers() async throws {
        let histories = Self.shared["histories"] as! [[String: Any]]
        #expect(histories.count == 23)
        for history in histories {
            let store = Store(), repository = Repository([:]), steps = history["steps"] as! [[String: Any]]
            let hangs = steps.contains { ["hangs", "stuck"].contains($0["store"] as! String) }
            let limits = hangs ? TrustedRootKeeper.Limits(wait: .seconds(120), store: .seconds(120), storeInUpdate: .seconds(3)) : Self.patient
            var starting = Data(), builtIn = TrustedRootVersion(root: 0, targets: 0), keeper: TrustedRootKeeper?
            for (i, step) in steps.enumerated() {
                let id = "\(history["id"]!)#\(i)"
                for (name, body) in step["files"] as! [String: Any] { await repository.set(name, (body as? String).map { Data($0.utf8) }) }
                await repository.behave(step["is_offline"] as! Bool ? .offline : .answers)
                await store.behave(Store.Mode(rawValue: step["store"] as! String)!)
                if let text = step["starting"] as? String, !text.isEmpty { starting = Data(text.utf8) }
                if let version = step["built_in"] as? [Int64] { builtIn = TrustedRootVersion(root: version[0], targets: version[1]) }
                if step["launch"] as! Bool { keeper = try Self.keeper(repository, store, starting, builtIn, limits: limits) }
                let needs = step["needs"] as! String, refusal = BundleRefusal(rawValue: step["refusal"] as! String), log = Mutex<[CurrentTrustedRoot]>([])
                var verified = true
                do {
                    try await keeper!.withRoot(at: Self.now.addingTimeInterval((step["hours"] as! Double) * 3600)) { root in
                        log.withLock { $0.append(root) }
                        if !needs.isEmpty, needs != Self.name(root) { throw refusal! }
                    }
                } catch let error as BundleRefusal {
                    #expect(error == refusal, "\(id)")
                    verified = false
                }
                let used = log.withLock { $0 }
                #expect(await repository.takeAsked() == step["asked"] as! [String], "\(id): asked")
                #expect(Self.name(used.last!) == step["used"] as! String, "\(id): used")
                #expect(used.last!.isStale == step["is_stale"] as! Bool, "\(id): stale")
                #expect(used.last!.isStoreFailing == step["is_store_failing"] as! Bool, "\(id): store")
                #expect(used.count == step["checks"] as! Int, "\(id): checks")
                #expect(verified == step["verified"] as! Bool, "\(id): verified")
            }
        }
    }

    @Test func aCheckDoesNotWaitForASlowUpdateWhichServesTheNext() async throws {
        let repository = Repository(Self.files), keeper = try Self.keeper(repository, Store(), limits: .init(wait: .seconds(4), store: .seconds(15)))
        await repository.behave(.holds)
        let first = try await Self.timed { try await Self.used(keeper) }
        #expect(first.value == "built_in 1.0" && first.took >= .milliseconds(3900) && first.took < .seconds(15), "\(first)")
        let second = try await Self.timed { try await Self.used(keeper) }
        #expect(second.value == "built_in 1.0" && second.took < .milliseconds(3500), "\(second)")
        #expect(await repository.asked == ["2.root.json"])
        await repository.release()
        for _ in 0..<1000 where try await Self.used(keeper) != "updated 1.1" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await Self.used(keeper) == "updated 1.1")
    }

    @Test func aCheckThatIsCancelledLeavesTheUpdateRunning() async throws {
        let repository = Repository(Self.files), keeper = try Self.keeper(repository, Store(), limits: .init(wait: .seconds(30)))
        await repository.behave(.holds)
        let check = Task { try await Self.used(keeper) }
        await repository.untilAsked()
        check.cancel()
        let given = await Self.timed { await check.result }
        #expect(throws: CancellationError.self) { try given.value.get() }
        #expect(given.took < .seconds(15))
        await repository.release()
        #expect(try await Self.used(keeper) == "updated 1.1")
        #expect(await repository.asked.count == 5)
    }

    @Test func checksAtOnceAskOnce() async throws {
        let repository = Repository(Self.files), keeper = try Self.keeper(repository, Store())
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<20 { group.addTask { try await Self.used(keeper) } }
            for try await used in group { #expect(used == "updated 1.1") }
        }
        #expect(await repository.asked.count == 5)
    }

    @Test func aStoreThatHangsCostsOneCheckItsLimitAndTheNextNothing() async throws {
        let store = Store(), repository = Repository(Self.files), keeper = try Self.keeper(repository, store, limits: .init(wait: .seconds(120), store: .seconds(120), storeInUpdate: .seconds(4)))
        await store.behave(.hangs)
        let first = try await Self.timed { try await keeper.withRoot(at: Self.now) { $0 } }
        #expect(Self.name(first.value) == "built_in 1.0" && first.value.isStoreFailing && first.took >= .milliseconds(3900) && first.took < .seconds(15), "\(first)")
        let second = try await Self.timed { try await keeper.withRoot(at: Self.now) { $0 } }
        #expect(second.value.isStoreFailing && second.took < .milliseconds(3500), "\(second)")
        await store.behave(.works)
        #expect(try await Self.used(try Self.keeper(repository, store)) == "updated 1.1")
        let later = try await keeper.withRoot(at: Self.now.addingTimeInterval(60)) { $0 }
        #expect(Self.name(later) == "updated 1.1" && !later.isStoreFailing)
        await store.release()
    }

    @Test func aStoreThatHangsAfterTheUpdateLeavesTheLastRoot() async throws {
        let store = Store(), keeper = try Self.keeper(Repository(Self.files), store, limits: .init(wait: .seconds(120), store: .seconds(2), storeInUpdate: .seconds(120)))
        #expect(try await Self.used(keeper) == "updated 1.1")
        await store.hang(afterLoads: 1)
        let root = try await Self.timed { try await keeper.withRoot(at: Self.now) { $0 } }
        #expect(Self.name(root.value) == "updated 1.1" && root.value.isStoreFailing && root.took < .seconds(15), "\(root)")
        await store.release()
    }

    @Test func aTransportThatHangsEndsWithTheTimeLimitAndGivesTheTurnBack() async throws {
        let store = Store(), hanging = Repository(Self.files), repository = TrustedRootRepository(url: URL(string: "https://histories.example.test")!, startingRoot: Self.files["1.root.json"]!)
        await hanging.behave(.holds)
        let updater = TrustedRootUpdater(repository: repository, transport: hanging, store: store, timeLimit: .milliseconds(300))
        let failed = await Self.timed { await #expect(throws: TrustedRootUpdateError.self) { try await updater.update(at: Self.now) } }
        #expect(failed.value?.reason == .transportFailed && failed.value?.file == "2.root.json")
        #expect(failed.took < .seconds(15))
        #expect(try await TrustedRootUpdater(repository: repository, transport: Repository(Self.files), store: store).update(at: Self.now).json == TrustedRootKeeperTests.trustedRoot)
        await hanging.release()
    }

    private static let patient = TrustedRootKeeper.Limits(wait: .seconds(120), store: .seconds(120), storeInUpdate: .seconds(120))

    private static let files: [String: Data] = {
        let step = ((shared["histories"] as! [[String: Any]])[0]["steps"] as! [[String: Any]])[0]
        return (step["files"] as! [String: String]).mapValues { Data($0.utf8) }
    }()

    private static let trustedRoot = files.first { $0.key.hasPrefix("targets/") }!.value

    private static func keeper(
        _ repository: Repository, _ store: Store, _ starting: Data = files["1.root.json"]!, _ builtIn: TrustedRootVersion = TrustedRootVersion(root: 1, targets: 0), limits: TrustedRootKeeper.Limits = patient
    ) throws -> TrustedRootKeeper {
        TrustedRootKeeper(
            repository: TrustedRootRepository(url: URL(string: "https://histories.example.test")!, startingRoot: starting), transport: repository, store: store,
            builtIn: BuiltInTrustedRoot(trustedRoot: BuiltInTrustedRoot.sigstore.trustedRoot, version: builtIn), limits: limits)
    }

    private static func name(_ root: CurrentTrustedRoot) -> String { "\(root.source.rawValue) \(root.version.root).\(root.version.targets)" }
    private static func used(_ keeper: TrustedRootKeeper) async throws -> String { try await keeper.withRoot(at: now) { name($0) } }

    private static func timed<T>(_ step: () async throws -> T) async rethrows -> (value: T, took: Duration) {
        let began = ContinuousClock.now, value = try await step()
        return (value, ContinuousClock.now - began)
    }
}

private actor Repository: TrustedRootTransport {
    enum Mode { case answers, offline, holds }
    private var files: [String: Data], mode = Mode.answers, held: [CheckedContinuation<Void, Never>] = []
    private(set) var asked: [String] = []
    init(_ files: [String: Data]) { self.files = files }
    func set(_ name: String, _ body: Data?) { files[name] = body }
    func behave(_ mode: Mode) { self.mode = mode }

    func takeAsked() -> [String] {
        defer { asked = [] }
        return asked
    }

    func untilAsked() async { while asked.isEmpty { try? await Task.sleep(for: .milliseconds(5)) } }

    func release() {
        mode = .answers
        for one in held { one.resume() }
        held = []
    }

    func contents(of url: URL, limit: Int) async throws -> Data? {
        let name = String(url.path.dropFirst())
        asked.append(name.hasPrefix("targets/") ? String(name.dropFirst("targets/".count + 65)) : name)
        if mode == .offline { throw URLError(.notConnectedToInternet) }
        if mode == .holds { await withCheckedContinuation { held.append($0) } }
        return files[name]
    }
}

private actor Store: TrustedRootStore {
    enum Mode: String { case works, loses, full, locked, hangs, stuck }
    struct Refused: Error {}
    let name = UUID().uuidString
    private var state: Data?, mode = Mode.works, loadsLeft = Int.max, held: [CheckedContinuation<Void, Never>] = []
    func behave(_ mode: Mode) { self.mode = mode }
    func hang(afterLoads loads: Int) { loadsLeft = loads }

    func release() {
        (mode, loadsLeft) = (.works, .max)
        for one in held { one.resume() }
        held = []
    }

    func load() async throws -> Data? {
        if mode == .locked { throw Refused() }
        loadsLeft -= 1
        if mode == .hangs || loadsLeft < 0 { await withCheckedContinuation { held.append($0) } }
        return state
    }

    func save(_ state: Data) async throws {
        switch mode {
        case .full, .locked: throw Refused()
        case .loses: break
        case .works: self.state = state
        case .hangs, .stuck: await withCheckedContinuation { held.append($0) }
        }
    }
}
