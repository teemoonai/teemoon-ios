import Foundation
import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
import Testing

@Suite struct SigstoreTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SIGSTORE_LIVE"] != nil)) func liveAnUpdateFromSigstore() async throws {
        let digest = "sha256:91fdff3cfa3543d72656b2368c7d8a0a83d95a0f1087378c897aa1537acdba56"
        let policy = ImageProvenancePolicy(repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml")
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bundle = try Data(contentsOf: root.appending(path: "test-fixtures/provenance/compose-manager-launcher.bundle.json"))
        struct File: SigstoreRootStore {
            let url: URL
            var name: String { url.path }
            func load() async throws -> Data? { FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil }
            func save(_ state: Data) async throws { try state.write(to: url, options: .atomic) }
        }
        let file = File(url: FileManager.default.temporaryDirectory.appendingPathComponent("sigstore-root-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: file.url) }
        let nobody = BlockingTransport()
        for transport in [URLSessionTransport(), nobody] as [any HTTPTransport] {
            let environment = SDKEnvironment(sigstoreRootUpdates: SigstoreRootUpdates(store: file, transport: transport))
            let verified = try await ImageProvenanceVerifier(environment: environment).verifyImageProvenance(bundles: [bundle], digest: digest, policy: policy)
            #expect(verified.trustedRootSource == .updated && !verified.isTrustedRootStale)
        }
        #expect(nobody.attempts.isEmpty)
    }
}
