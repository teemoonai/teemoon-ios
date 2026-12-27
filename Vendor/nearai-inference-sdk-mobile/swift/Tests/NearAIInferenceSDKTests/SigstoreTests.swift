import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK
@testable import SigstoreBundleVerification

@Suite struct SigstorePackageTests {
    static let package = "swift/Packages/SigstoreBundleVerification/"
    static let sources = package + "Sources/SigstoreBundleVerification/"

    @Test(arguments: ["GoJSON.swift", "RawJSON.swift"]) func theJSONReaderIsTheSDKs(_ file: String) {
        #expect(Repo.bytes(Self.sources + "Shared/" + file) == Repo.bytes("swift/Sources/NearAIInferenceSDK/JSON/" + file))
    }

    @Test func theExcerptsAreTheSDKs() {
        let sdk = ["Crypto/Bytes.swift"].map { Repo.text("swift/Sources/NearAIInferenceSDK/" + $0) }
        var pieces: [[Substring]] = [[]]
        for line in Repo.text(Self.sources + "Shared/Excerpts.swift").split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("    ") { pieces[pieces.count - 1].append(line) } else { pieces.append([]) }
        }
        pieces.removeAll(where: \.isEmpty)
        #expect(pieces.count >= 6)
        for piece in pieces { #expect(sdk.contains { $0.contains(piece.joined(separator: "\n") + "\n") }, "\(piece[0])") }
    }

    @Test func thePackageStandsAlone() throws {
        let own = Repo.text(Self.package + "Package.swift"), root = Repo.text("Package.swift")
        func lines(_ text: String, _ start: String) -> [String] {
            text.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,")) }.filter { $0.hasPrefix(start) }
        }
        #expect(lines(own, ".package(").count == 2 && Set(lines(own, ".package(")).isSubset(of: lines(root, ".package(")))
        #expect(lines(own, "platforms:") == lines(root, "platforms:"))
        #expect(root.contains(".library(name: \"SigstoreBundleVerification\", targets: [\"SigstoreBundleVerification\"])"))
        let target = try #require(root.range(of: ".target(\n            name: \"SigstoreBundleVerification\",\n"))
        #expect(lines(String(root[target.upperBound...]), "dependencies:").first == lines(String(own[try #require(own.range(of: "    targets: [")).upperBound...]), "dependencies:").first)
        var imported: Set<String> = []
        let files = try #require(FileManager.default.enumerator(at: Repo.root.appendingPathComponent(Self.sources), includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count >= 7)
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where line.hasPrefix("import ") || line.contains(" import ") && !line.contains("//") {
                imported.insert(String(line.split(separator: " ").last!))
            }
        }
        #expect(imported == ["Foundation", "CryptoKit", "Crypto", "SwiftASN1"])
        #expect(Repo.bytes(Self.package + "LICENSE") == Repo.bytes("LICENSE"))
        for file in ["nearai-inference-sdk.LICENSE", "sigstore-root-signing.LICENSE", "sigstore-browser.LICENSE", "swift-asn1.LICENSE", "swift-asn1.NOTICE"] { #expect(Repo.bytes(Self.package + "licenses/" + file) == Repo.bytes("licenses/" + file)) }
    }

    @Test func thePinnedRootsUsableEntriesAreRead() {
        let root = SigstoreTrustedRoot.pinned.data.data
        #expect(root.authorities.count == 2 && root.logs.count == 2)
    }
}

@Suite struct SigstoreRootUpdatesTests {
    private static let folder = "verifier-fixtures/sigstore-root-signing/"
    private static let host = "https://tuf-repo-cdn.sigstore.dev/"
    private static let names = ["17.root.json", "timestamp.json", "166.snapshot.json", "14.targets.json", "targets/\(BuiltInRoot.sha256).trusted_root.json"]
    private static let digest = "sha256:91fdff3cfa3543d72656b2368c7d8a0a83d95a0f1087378c897aa1537acdba56"
    private static let policy = ImageProvenancePolicy(repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml")
    private static let bundle = Data(Repo.bytes("test-fixtures/provenance/compose-manager-launcher.bundle.json"))

    private actor Store: SigstoreRootStore {
        let name = UUID().uuidString
        private var state: Data?
        func load() async throws -> Data? { state }
        func save(_ state: Data) async throws { self.state = state }
    }

    private static func sigstore() -> ScriptedTransport {
        ScriptedTransport { _, request in
            let name = String(request.url.absoluteString.dropFirst(host.count)), url = Repo.root.appendingPathComponent(folder + name)
            return FileManager.default.fileExists(atPath: url.path) ? TransportResponse(status: 200, body: try Data(contentsOf: url)) : TransportResponse(status: 404)
        }
    }

    private final class Switch: HTTPTransport {
        let inner = SigstoreRootUpdatesTests.sigstore()
        let isOnline = Mutex(true)
        func send(_ request: TransportRequest) async throws -> TransportResponse {
            guard isOnline.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
            return try await inner.send(request)
        }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { fatalError("not used") }
    }

    private static func eventually<T>(_ clock: FixedClock, _ wanted: (T) -> Bool, _ check: () async throws -> T) async rethrows -> T {
        for _ in 0..<60 {
            let answer = try await check()
            if wanted(answer) { return answer }
            clock.advance(by: .seconds(60))
        }
        return try await check()
    }

    @Test func nothingIsAskedWithoutTheSetting() async throws {
        #expect(SDKEnvironment.default.sigstoreRootUpdates == nil)
        #expect(!NearAIHosts.hostNames.contains(SigstoreRootDownload.host))
        let transport = ScriptedTransport { _, _ in throw URLError(.badURL) }
        let verified = try await ImageProvenanceVerifier(environment: SDKEnvironment(transport: transport)).verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: Self.policy)
        #expect(verified.trustedRootSource == .builtIn && !verified.isTrustedRootStale && transport.requests.isEmpty)
    }

    @Test func aProofIsCheckedUnderTheUpdatedRoot() async throws {
        let transport = Switch(), clock = FixedClock(start: Date(timeIntervalSince1970: 1_798_110_000)), own = ScriptedTransport { _, _ in throw URLError(.badURL) }
        var environment = SDKEnvironment(transport: own, clock: clock)
        let store = Store()
        environment.sigstoreRootUpdates = SigstoreRootUpdates(store: store, transport: transport)
        let verifier = ImageProvenanceVerifier(environment: environment)
        var refused = await ProvenanceTests.failure { try await verifier.verifyImageProvenance(bundles: [Data("{}".utf8)], digest: Self.digest, policy: Self.policy) }
        #expect(refused?.details["sigstore"] == .string("bundle_invalid") && refused?.details["trusted_root"] == nil && transport.inner.requests.isEmpty)
        var verified = try await Self.eventually(clock, { $0.trustedRootSource == .updated }) {
            try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: Self.policy)
        }
        #expect(verified.trustedRootSource == .updated && !verified.isTrustedRootStale && !verified.isTrustedRootStoreFailing)
        #expect(transport.inner.requests.map(\.url.absoluteString) == Self.names.map { Self.host + $0 })
        for request in transport.inner.requests {
            #expect(request.method == "GET" && request.body == nil && request.purpose == .provenance)
            #expect(request.headers == ["User-Agent": "tuf", "Accept": "*/*", "Accept-Language": "*", "Accept-Encoding": "identity"])
        }
        var other = Self.policy
        other.repository = "nearai/another"
        refused = await Self.eventually(clock, { $0?.details["trusted_root"] == .string("updated") }) {
            await ProvenanceTests.failure { [other] in try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: other) }
        }
        #expect(refused?.details["sigstore"] == .string("identity_mismatch") && refused?.details["trusted_root"] == .string("updated"))
        transport.isOnline.withLock { $0 = false }
        clock.advance(by: .seconds(8 * 86400))
        verified = try await Self.eventually(clock, { $0.isTrustedRootStale }) {
            try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: Self.policy)
        }
        #expect(verified.trustedRootSource == .updated && verified.isTrustedRootStale)
        refused = await Self.eventually(clock, { $0?.details["trusted_root"] == .string("stale") }) {
            await ProvenanceTests.failure { [other] in try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: other) }
        }
        #expect(refused?.details["trusted_root"] == .string("stale"))
        let given = ImageProvenanceVerifier(options: ProvenanceOptions(trustedRoot: .pinned), environment: environment)
        verified = try await given.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: Self.policy)
        #expect(verified.trustedRootSource == .given && !verified.isTrustedRootStale)
        #expect(transport.inner.requests.count == 5 && own.requests.isEmpty)
    }

    @Test func aStoreThatFailsIsToldAndIsNoError() async throws {
        struct Full: SigstoreRootStore {
            struct Refused: Error {}
            let name = UUID().uuidString
            func load() async throws -> Data? { nil }
            func save(_ state: Data) async throws { throw Refused() }
        }
        let transport = Self.sigstore(), clock = FixedClock(start: Date(timeIntervalSince1970: 1_798_110_000))
        var environment = SDKEnvironment(transport: transport, clock: clock)
        environment.sigstoreRootUpdates = SigstoreRootUpdates(store: Full(), transport: transport)
        let verifier = ImageProvenanceVerifier(environment: environment)
        let verified = try await Self.eventually(clock, { $0.isTrustedRootStoreFailing }) {
            try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: Self.policy)
        }
        #expect(verified.trustedRootSource == .builtIn && !verified.isTrustedRootStale && verified.isTrustedRootStoreFailing)
        let other = ImageProvenancePolicy(repository: "nearai/another", workflow: Self.policy.workflow)
        let refused = await ProvenanceTests.failure { try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: other) }
        #expect(refused?.details["trusted_root"] == .string("built_in") && refused?.details["trusted_root_store"] == .string("failing"))
        #expect(transport.requests.isEmpty)
    }

    @Test func theAppsKeeperAndTheSDKsAskAsOne() async throws {
        struct Connection: TrustedRootTransport {
            let download: SigstoreRootDownload
            func contents(of url: URL, limit: Int) async throws -> Data? { try await download.contents(of: url, limit: limit) }
        }
        struct Shared: TrustedRootStore {
            let store: Store
            var name: String { store.name }
            func load() async throws -> Data? { try await store.load() }
            func save(_ state: Data) async throws { try await store.save(state) }
        }
        let transport = Self.sigstore(), store = Store(), clock = FixedClock(start: Date(timeIntervalSince1970: 1_798_110_000))
        let keeper = TrustedRootKeeper(transport: Connection(download: SigstoreRootDownload(transport: transport)), store: Shared(store: store))
        #expect(try await Self.eventually(clock, { $0 == .updated }) { try await keeper.withRoot(at: clock.now()) { $0.source } } == .updated)
        var environment = SDKEnvironment(transport: transport, clock: clock)
        environment.sigstoreRootUpdates = SigstoreRootUpdates(store: store, transport: transport)
        let verifier = ImageProvenanceVerifier(environment: environment)
        let verified = try await Self.eventually(clock, { $0.trustedRootSource == .updated }) {
            try await verifier.verifyImageProvenance(bundles: [Self.bundle], digest: Self.digest, policy: Self.policy)
        }
        #expect(verified.trustedRootSource == .updated && transport.requests.count == 5)
    }

    @Test func onlySigstoresHostIsAskedAndNoRedirectFollowed() async throws {
        let transport = ScriptedTransport { _, request in
            switch request.url.lastPathComponent {
            case "gone": TransportResponse(status: 404)
            case "elsewhere": TransportResponse(status: 302, headers: ["Location": "https://elsewhere.example.test/"])
            case "busy": TransportResponse(status: 503)
            default: TransportResponse(status: 200, body: Data("12345678".utf8))
            }
        }
        let download = SigstoreRootDownload(transport: transport)
        for url in [
            "http://tuf-repo-cdn.sigstore.dev/a", "https://tuf-repo-cdn.sigstore.dev.example.test/a", "https://elsewhere.example.test/a", "https://tuf-repo-cdn.sigstore.dev:8443/a",
            "https://user@tuf-repo-cdn.sigstore.dev/a", "https://tuf-repo-cdn.sigstore.dev@elsewhere.example.test/a", "https://tuf-repo-cdn.sigstore.dev/a?b", "https://tuf-repo-cdn.sigstore.dev/a#b",
        ] {
            #expect(await ProvenanceTests.failure { try await download.contents(of: URL(string: url)!, limit: 10) as Any }?.code == .apiInvalidInput, "\(url)")
        }
        #expect(transport.requests.isEmpty)
        func answer(_ name: String, _ limit: Int = 8) async throws -> Data? { try await download.contents(of: URL(string: Self.host + name)!, limit: limit) }
        #expect(try await answer("a") == Data("12345678".utf8))
        #expect(try await answer("gone") == nil)
        #expect(await ProvenanceTests.failure { try await answer("elsewhere") as Any }?.details["status"] == .int(302))
        #expect(await ProvenanceTests.failure { try await answer("busy") as Any }?.isRetryable == true)
        #expect(await ProvenanceTests.failure { try await answer("a", 7) as Any }?.code == .apiBodyTooLarge)
        #expect(transport.requests.count == 5 && transport.requests.allSatisfy { $0.maxResponseBytes <= 8 })
    }
}
