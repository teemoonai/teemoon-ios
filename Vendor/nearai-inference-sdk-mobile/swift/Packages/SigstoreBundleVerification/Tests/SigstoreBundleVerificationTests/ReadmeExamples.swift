import Foundation
import SigstoreBundleVerification
import Testing

/// README.md's examples, which the test compares with it.
private func verify(trustedRootJSON: Data, attestationJSON: Data, digest: Data, signatureJSON: Data, file: Data, print: (String) -> Void) throws {
    let verifier = Verifier(trustedRoot: try TrustedRoot(json: trustedRootJSON))
    do {
        // The digest of an artifact, and the GitHub workflow that must have built it.
        let build = VerificationPolicy.gitHubWorkflow(repository: "owner/name", workflow: ".github/workflows/release.yml")
        let attested = try verifier.verify(SigstoreBundle(json: attestationJSON), sha256Digest: digest, policy: build)
        if case .statement(let statement) = attested.content { print("\(attested.certificateIdentity) says \(statement.count) bytes") }

        // A file, and the exact signer.
        let signer = VerificationPolicy(
            identity: "https://github.com/owner/name/.github/workflows/publish.yml@refs/heads/main", issuer: VerificationPolicy.gitHubActionsIssuer)
        let signed = try verifier.verify(SigstoreBundle(json: signatureJSON), artifact: file, policy: signer)
        print("signed by \(signed.certificateIdentity)")
    } catch {
        print("refused: \(error.rawValue)")  // every step throws a BundleRefusal and nothing else
    }
}

private func check(
    transport: any TrustedRootTransport, store: any TrustedRootStore, bundle: SigstoreBundle, digest: Data, policy: VerificationPolicy, print: (String) -> Void
) async throws {
    let keeper = TrustedRootKeeper(transport: transport, store: store)  // one, for as long as the process lives
    let (verified, isStale) = try await keeper.withRoot(at: .now) { root in
        (try Verifier(trustedRoot: root.trustedRoot).verify(bundle, sha256Digest: digest, policy: policy), root.isStale)
    }
    print("built by \(verified.certificateIdentity)" + (isStale ? ", as far as the last keys Sigstore gave say" : ""))
}

private func update(transport: any TrustedRootTransport, store: any TrustedRootStore, rootInTheApp: TrustedRoot, print: (String) -> Void) async throws -> TrustedRoot? {
    let updater = TrustedRootUpdater(transport: transport, store: store)
    var root: TrustedRoot?
    do {
        root = try await updater.update(at: .now).trustedRoot
    } catch let error as TrustedRootUpdateError {
        print("\(error.reason.rawValue) at \(error.file)")
        if let last = try await updater.lastGood(at: .now) {
            if !last.isExpired { root = last.trustedRoot }
        } else if try await !updater.isLastGoodWithdrawn() {
            root = rootInTheApp  // there never was a newer one
        }
    }
    return root
}

@Suite struct ReadmeTests {
    @Test func theReadmesExamplesAreTheOnesThatCompile() async throws {
        let readme = String(decoding: Fixtures.data("../README.md"), as: UTF8.self), source = try String(contentsOfFile: #filePath, encoding: .utf8)
        let blocks = readme.components(separatedBy: "```swift\n").dropFirst().map { $0.components(separatedBy: "\n```")[0].replacingOccurrences(of: "import SigstoreBundleVerification\n\n", with: "") }
        #expect(blocks.count == 3)
        for block in blocks {
            #expect(source.contains(block.components(separatedBy: "\n").map { $0.isEmpty ? $0 : "    " + $0 }.joined(separator: "\n")), "README.md and this file differ")
        }
        var printed: [String] = []
        try verify(
            trustedRootJSON: Fixtures.data(Fixtures.made + "trusted-root.json"), attestationJSON: Fixtures.good, digest: Fixtures.digest, signatureJSON: Fixtures.good, file: Data()) { printed.append($0) }
        #expect(printed == ["refused: identity_mismatch"])  // the example names another repository
        struct Nothing: TrustedRootTransport, TrustedRootStore {
            func contents(of url: URL, limit: Int) async throws -> Data? { nil }
            var name: String { "nothing" }
            func load() async throws -> Data? { nil }
            func save(_ state: Data) async throws {}
        }
        let attested = Fixtures.data(Fixtures.recorded + "compose-manager-launcher.bundle.json"), digest = Fixtures.bytes("91fdff3cfa3543d72656b2368c7d8a0a83d95a0f1087378c897aa1537acdba56")
        let compose = VerificationPolicy.gitHubWorkflow(repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml")
        try await check(transport: Nothing(), store: Nothing(), bundle: SigstoreBundle(json: attested), digest: digest, policy: compose) { printed.append($0) }
        #expect(printed.last?.hasPrefix("built by https://github.com/nearai/compose-manager/") == true, "\(printed)")
        let inTheApp = try TrustedRoot(json: Fixtures.data(Fixtures.recorded + "trusted-root.json"))
        #expect(try await update(transport: Nothing(), store: Nothing(), rootInTheApp: inTheApp) { printed.append($0) } != nil)
        // which of the two depends on the day: Sigstore's root 16 is good until 2027-04-22
        #expect(["file_missing at timestamp.json", "metadata_expired at root.json"].contains(printed.last))
    }
}
