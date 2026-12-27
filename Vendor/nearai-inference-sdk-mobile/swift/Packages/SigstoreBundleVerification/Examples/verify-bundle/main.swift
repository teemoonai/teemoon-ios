// verify-bundle BUNDLE TRUSTED_ROOT SHA256 OWNER/NAME WORKFLOW    a GitHub artifact attestation, for an artifact's digest
// verify-bundle BUNDLE TRUSTED_ROOT FILE --signer IDENTITY         a file a GitHub workflow signed under IDENTITY
// Verifies one bundle, from files, and prints who signed it and what was signed.
import Foundation
import SigstoreBundleVerification

func file(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

/// The bytes 64 hex digits are, or nil.
func digest(_ text: String) -> Data? {
    let hex = Array(text.utf8)
    guard hex.count == 64 else { return nil }
    let bytes = stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(decoding: hex[$0...($0 + 1)], as: UTF8.self), radix: 16) }
    return bytes.count == 32 ? Data(bytes) : nil
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 5 else {
    print("usage: verify-bundle BUNDLE TRUSTED_ROOT SHA256 OWNER/NAME WORKFLOW\n       verify-bundle BUNDLE TRUSTED_ROOT FILE --signer IDENTITY")
    exit(2)
}
let verifier = Verifier(trustedRoot: try TrustedRoot(json: file(arguments[1])))
do {
    let bundle = try SigstoreBundle(json: file(arguments[0])), verified: VerifiedBundle
    if arguments[3] == "--signer" {
        let signer = VerificationPolicy(identity: arguments[4], issuer: VerificationPolicy.gitHubActionsIssuer)
        verified = try verifier.verify(bundle, artifact: file(arguments[2]), policy: signer)
    } else {
        guard let digest = digest(arguments[2]) else {
            print("not a SHA-256: \(arguments[2])")
            exit(2)
        }
        verified = try verifier.verify(bundle, sha256Digest: digest, policy: .gitHubWorkflow(repository: arguments[3], workflow: arguments[4]))
    }
    print("signed by \(verified.certificateIdentity)")
    if let source = verified.source { print("for \(source.repository) at \(source.ref), \(source.commit)") }
    switch verified.content {
    case .statement(let statement): print(String(decoding: statement, as: UTF8.self))
    case .artifactSignature: print("the file itself is signed")
    }
} catch let refusal as BundleRefusal {
    print("refused: \(refusal.rawValue)")
    exit(1)
}
