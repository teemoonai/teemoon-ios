import Foundation
@testable import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing
@testable import NearAITrust

/// Sigstore's current keys, over its own repository as it was on 2026-12-24: who is asked, when, and what a check says when nobody answers. When a question is due and which
/// root counts is the SDK's own, with its own tests.
@Suite struct SigstoreKeysTests {
    private static let host = "https://tuf-repo-cdn.sigstore.dev/", now = Date(timeIntervalSince1970: 1_798_110_000)
    private static let image = unhex("ac8a539ce1ac9ae3ebd0dfcffdba18effaaedfa69685fce220e3b3a35357e326")

    /// A file in memory, and what was written to it.
    private final class Memory: Sendable {
        let name = UUID().uuidString
        let kept = Mutex<Data?>(nil)
        var file: SigstoreKeys.File { SigstoreKeys.File(name: name, read: { self.kept.withLock { $0 } }, write: { data in self.kept.withLock { $0 = data } }) }
    }

    private static func bundle() throws -> Data {
        let answer = try #require(JSONSerialization.jsonObject(with: Repo.data("teemoonTests/Fixtures/nearai_cloudapi_attestation.json")) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: try #require((answer["attestations"] as? [[String: Any]])?.first?["bundle"]))
    }

    private static func sigstore(isOnline: @escaping @Sendable () -> Bool = { true }) -> Scripted {
        Scripted { request, _ in
            guard isOnline() else { throw URLError(.notConnectedToInternet) }
            let path = Repo.sdk + "verifier-fixtures/sigstore-root-signing/" + request.url.absoluteString.dropFirst(host.count)
            guard let body = try? Repo.data(path) else { return TransportResponse(status: 404) }
            return TransportResponse(status: 200, body: body)
        }
    }

    private static func check(_ keys: SigstoreKeys, at now: Date = now) async throws -> (holds: Bool, usedOlderKeys: Bool) {
        let checked = try await BuildProof.check(bundle: bundle(), sha256Digest: image, keys: keys, at: now)
        return ((try? checked.result.get()) != nil, checked.usedOlderKeys)
    }

    /// protects: nobody is asked before a proof is about to be checked, and then Sigstore's one host, with nothing that names the app or a user. The answer is
    /// kept: the next check, a new process over the same file and the SDK's own check of an image ask nothing.
    @Test func onlyAProofAsksAndOnlySigstore() async throws {
        let sigstore = Self.sigstore(), memory = Memory(), keys = SigstoreKeys(file: memory.file, transport: sigstore)
        let services = NearServices(transport: Scripted { _, _ in throw URLError(.badURL) }, folder: nil, sigstore: keys)
        #expect(services.environment.sigstoreRootUpdates != nil && sigstore.requests.isEmpty)
        for unread in [Data("{}".utf8), Data()] { _ = try await BuildProof.check(bundle: unread, sha256Digest: Self.image, keys: keys, at: Self.now) }
        #expect(sigstore.requests.isEmpty, "asked for a bundle nobody can read")

        #expect(try await Self.check(keys) == (true, false))
        try await Self.until { memory.kept.withLock { $0?.count ?? 0 > 10_000 } }
        let asked = sigstore.requests
        #expect(asked.count == 5 && asked.allSatisfy { $0.url.absoluteString.hasPrefix(Self.host) && $0.method == "GET" && $0.body == nil })
        #expect(asked.allSatisfy { $0.headers == ["User-Agent": "tuf", "Accept": "*/*", "Accept-Language": "*", "Accept-Encoding": "identity"] })

        #expect(try await Self.check(keys) == (true, false))
        #expect(try await Self.check(SigstoreKeys(file: memory.file, transport: sigstore)) == (true, false))
        let digest = "sha256:91fdff3cfa3543d72656b2368c7d8a0a83d95a0f1087378c897aa1537acdba56"
        let sdk = SDKEnvironment(transport: Scripted { _, _ in throw URLError(.badURL) }, clock: FixedClock(start: Self.now), sigstoreRootUpdates: keys.updates)
        let image = try await ImageProvenanceVerifier(environment: sdk).verifyImageProvenance(
            bundles: [Repo.data(Repo.sdk + "test-fixtures/provenance/compose-manager-launcher.bundle.json")], digest: digest,
            policy: ImageProvenancePolicy(repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml"))
        #expect(image.trustedRootSource == .updated, "the SDK and the app keep one file")
        #expect(sigstore.requests.count == 5, "asked again within the week")
    }

    /// protects: Sigstore never answers: the check still ends, in under the SDK's eight seconds, with the root the app carries; the next one doesn't wait at all.
    @Test func aSilentSigstoreHoldsNoCheck() async throws {
        let silent = Scripted { _, _ in try await Task.sleep(for: .seconds(3600)); throw URLError(.timedOut) }
        let keys = SigstoreKeys(file: Memory().file, transport: silent), clock = ContinuousClock()
        let first = try await clock.measure { let one = try await Self.check(keys); #expect(one == (true, false)) }
        #expect(first < .seconds(9), "\(first)")
        let second = try await clock.measure { let one = try await Self.check(keys); #expect(one == (true, false)) }
        #expect(second < .seconds(2), "\(second)")
        #expect(silent.requests.count == 1)
    }

    /// protects: out of reach for more than a week after an update, the proof still holds and says that newer keys couldn't be had. A refused one says so too.
    @Test func olderKeysAreSaidAndAreNoFailure() async throws {
        let isOnline = Mutex(true), sigstore = Self.sigstore { isOnline.withLock { $0 } }, memory = Memory(), keys = SigstoreKeys(file: memory.file, transport: sigstore)
        _ = try await Self.check(keys)
        try await Self.until { memory.kept.withLock { $0?.count ?? 0 > 10_000 } }
        isOnline.withLock { $0 = false }
        let later = Self.now.addingTimeInterval(8 * 86400)
        #expect(try await Self.check(keys, at: later) == (true, true))
        let other = try await BuildProof.check(bundle: Self.bundle(), sha256Digest: Data(repeating: 0, count: 32), keys: keys, at: later)
        guard case .failure(let refused) = other.result else { Issue.record("another image's proof held"); return }
        #expect(refused.kind == .subject && other.usedOlderKeys)
        isOnline.withLock { $0 = true }
    }

    /// protects: a check says whether Sigstore's own keys judged it, also when it refuses: the app takes nothing back on the word of the keys it carries.
    @Test func aCheckSaysWhereItsKeysCameFrom() async throws {
        for (isOnline, digest) in [(true, Self.image), (true, Data(repeating: 0, count: 32)), (false, Self.image), (false, Data(repeating: 0, count: 32))] {
            let keys = SigstoreKeys(file: Memory().file, transport: Self.sigstore { isOnline })
            _ = try await Self.check(keys)
            let checked = try await BuildProof.check(bundle: Self.bundle(), sha256Digest: digest, keys: keys, at: Self.now)
            #expect(((try? checked.result.get()) != nil) == (digest == Self.image) && checked.usedUpdate == isOnline)
        }
    }

    /// protects: a file that can't be written means that Sigstore isn't asked, and the check says so without failing: what holds holds, what doesn't doesn't.
    @Test func aFileThatCantBeWrittenIsSaidAndFailsNoCheck() async throws {
        let sigstore = Self.sigstore(), file = SigstoreKeys.File(name: UUID().uuidString, read: { nil }, write: { _ in throw CocoaError(.fileWriteNoPermission) })
        let keys = SigstoreKeys(file: file, transport: sigstore)
        for digest in [Self.image, Data(repeating: 0, count: 32)] {
            let checked = try await BuildProof.check(bundle: Self.bundle(), sha256Digest: digest, keys: keys, at: Self.now)
            #expect(checked.storeIsFailing && !checked.usedOlderKeys && !checked.usedUpdate && ((try? checked.result.get()) != nil) == (digest == Self.image))
        }
        #expect(sigstore.requests.isEmpty)
        let fine = SigstoreKeys(file: Memory().file, transport: sigstore)
        #expect(try await !BuildProof.check(bundle: Self.bundle(), sha256Digest: Self.image, keys: fine, at: Self.now).storeIsFailing)
    }

    /// protects: under the updated root each made and recorded bundle is judged as `init` judges it: the two ways in are one check.
    @Test func bothWaysInRefuseAlike() async throws {
        let keys = SigstoreKeys(file: Memory().file, transport: Scripted { _, _ in TransportResponse(status: 404) })
        let bundle = try #require(JSONSerialization.jsonObject(with: Self.bundle()) as? [String: Any])
        var changed = bundle
        changed["dsseEnvelope"] = (bundle["dsseEnvelope"] as? [String: Any])?.merging(["payload": "e30="]) { $1 }
        var odd = bundle
        odd["mediaType"] = "x"
        for one in [bundle, changed, odd] {
            let json = try JSONSerialization.data(withJSONObject: one)
            let plain: Result<BuildProof, BuildProof.Refused>
            do throws(BuildProof.Refused) { plain = .success(try BuildProof(bundle: json, sha256Digest: Self.image)) } catch { plain = .failure(error) }
            let checked = try await BuildProof.check(bundle: json, sha256Digest: Self.image, keys: keys, at: Self.now)
            #expect(checked.result == plain)
        }
    }

    /// The update goes on after a check that didn't wait for its end.
    private static func until(_ holds: @escaping @Sendable () -> Bool) async throws {
        for _ in 0..<1200 where !holds() { try await Task.sleep(for: .milliseconds(50)) }
        try #require(holds(), "the update didn't end")
    }
}
