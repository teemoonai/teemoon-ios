import Foundation
import Testing
@testable import NearAITrust

/// What a bundle proves, with the package's answers told as the app tells them. The app's own rules are in ImageProvenanceTests.
@Suite struct BuildProofTests {
    private static func fixture(_ name: String) throws -> Data { try Repo.data("teemoonTests/Fixtures/" + name) }

    private func recorded(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let answer = try #require(JSONSerialization.jsonObject(with: Self.fixture("nearai_cloudapi_attestation.json")) as? [String: Any])
        var bundle = try #require((answer["attestations"] as? [[String: Any]])?.first?["bundle"] as? [String: Any])
        edit(&bundle)
        return try JSONSerialization.data(withJSONObject: bundle)
    }

    private func refusal(_ body: () throws(BuildProof.Refused) -> BuildProof) -> BuildProof.Refused? {
        do throws(BuildProof.Refused) { _ = try body(); return nil } catch { return error }
    }

    private static let image = unhex("ac8a539ce1ac9ae3ebd0dfcffdba18effaaedfa69685fce220e3b3a35357e326")
    private static let signer = "https://github.com/nearai/cloud-api/.github/workflows/build.yml@refs/heads/main"

    /// protects: a recorded proof holds under the root near.ai's SDK pins, for its image alone.
    @Test func aRecordedProofHolds() throws {
        let bundle = try recorded()
        let proof = try BuildProof(bundle: bundle, sha256Digest: Self.image)
        #expect(proof.signer == Self.signer && proof.repository == "https://github.com/nearai/cloud-api")
        let other = refusal { () throws(BuildProof.Refused) in try BuildProof(bundle: bundle, sha256Digest: Data(repeating: 0, count: 32)) }
        #expect(other == .init(kind: .subject, code: "subject_mismatch", signer: Self.signer))
        let none = refusal { () throws(BuildProof.Refused) in try BuildProof(bundle: Data("{}".utf8), sha256Digest: Self.image) }
        #expect(none?.kind == .malformed)
    }

    /// protects: a log entry that doesn't hold is a signature that doesn't, unless the time it states is one the certificate wasn't valid at.
    @Test(arguments: [("1", BuildProof.Refused.Kind.signature), ("99999999", .certificate)])
    func aRewrittenTimeIsRefused(later: String, kind: BuildProof.Refused.Kind) throws {
        let bundle = try recorded { bundle in
            var material = bundle["verificationMaterial"] as! [String: Any], entries = material["tlogEntries"] as! [[String: Any]]
            entries[0]["integratedTime"] = String(Int(entries[0]["integratedTime"] as! String)! + Int(later)!)
            material["tlogEntries"] = entries; bundle["verificationMaterial"] = material
        }
        #expect(refusal { () throws(BuildProof.Refused) in try BuildProof(bundle: bundle, sha256Digest: Self.image) }?.kind == kind)
    }

    /// protects: a workflow called from another repository is told by the caller's name: its own certificate names the workflow for every caller.
    @Test func aCalledWorkflowNamesItsCaller() throws {
        func made(_ name: String) throws -> Data { try Repo.data("Vendor/nearai-inference-sdk-mobile/verifier-fixtures/derived/provenance/" + name) }
        let image = unhex("5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b")
        let proof = try BuildProof(bundle: made("good-signer-identity.bundle.json"), sha256Digest: image, trustedRootJSON: made("trusted-root.json"))
        #expect(proof.signer == "https://github.com/example/shared/.github/workflows/attest.yml@refs/heads/main")
        #expect(proof.repository == "https://github.com/example/app")
    }

    /// protects: a timestamp authority of the root dates a proof, of a Rekor v2 entry or a v1 one without the log's signed time; any other doesn't.
    @Test(arguments: [("good", nil), ("good-v1", nil), ("good-v1-without-any-time-of-the-entry", nil),
                      ("timestamp-of-a-stranger", BuildProof.Refused.Kind.signature), ("timestamp-over-another-signature", .signature)])
    func onlyATrustedAuthorityDates(name: String, kind: BuildProof.Refused.Kind?) throws {
        let bundle = try Self.fixture("sigstore-timestamps_\(name).bundle.json"), root = try Self.fixture("sigstore-timestamps_trusted-root.json")
        let image = unhex("5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b")
        #expect(refusal { () throws(BuildProof.Refused) in try BuildProof(bundle: bundle, sha256Digest: image, trustedRootJSON: root) }?.kind == kind)
    }
}
