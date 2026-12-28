import Foundation

@testable import SigstoreBundleVerification

enum Fixtures {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let made = "verifier-fixtures/derived/provenance/"
    static let dated = "verifier-fixtures/derived/sigstore-timestamps/"
    static let recorded = "test-fixtures/provenance/"

    static func data(_ path: String) -> Data {
        do {
            return try Data(contentsOf: folder.appendingPathComponent(path))
        } catch {
            fatalError("missing fixture \(path): \(error)")
        }
    }

    static func json(_ path: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data(path)) as! [String: Any] }

    static func verifier(_ root: String = made + "trusted-root.json") throws -> Verifier {
        Verifier(trustedRoot: try TrustedRoot(json: data(root)))
    }

    static let good = data(made + "good.bundle.json")
    static let digest = bytes("5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b")
    static let identity = "https://github.com/example/app/.github/workflows/release.yml@refs/tags/v1.2.3"
    static let policy = VerificationPolicy.gitHubWorkflow(repository: "example/app", workflow: ".github/workflows/release.yml")

    static func names(_ json: Data) throws -> [String] { try SigstoreBundle(json: json).parsed.certificate.uris ?? [] }

    static func bytes(_ hex: String) -> Data { Data(Hex.decodePlain(hex)!) }

    static func policy(_ p: [String: Any]) -> VerificationPolicy {
        func given(_ name: String) -> String? { (p[name] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return .gitHubWorkflow(
            repository: p["repository"] as? String ?? "", workflow: p["workflow"] as? String ?? "", ref: given("ref"), commit: given("commit"),
            signerIdentity: given("signer_identity"), issuer: given("issuer") ?? VerificationPolicy.gitHubActionsIssuer)
    }
}

extension VerifiedBundle {
    var statement: Data? { if case .statement(let statement) = content { statement } else { nil } }
}

extension Verifier {
    func verify(_ json: Data, sha256Digest: Data, policy: VerificationPolicy) throws(BundleRefusal) -> VerifiedBundle {
        try verify(SigstoreBundle(json: json), sha256Digest: sha256Digest, policy: policy)
    }
}

func refusal(_ check: () throws -> VerifiedBundle) -> BundleRefusal? {
    do {
        _ = try check()
        return nil
    } catch let refusal as BundleRefusal {
        return refusal
    } catch { fatalError("not a refusal: \(error)") }
}
