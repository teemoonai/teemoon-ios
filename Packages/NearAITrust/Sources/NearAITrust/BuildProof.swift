import Foundation
import NearAIInferenceSDK
internal import SigstoreBundleVerification
internal import SwiftASN1
import Synchronization

/// What a Sigstore bundle proves about one image, checked on the phone by the SDK's Sigstore package, under the trusted root the SDK
/// carries or a newer one of Sigstore's (`SigstoreKeys`). Which repository,
/// workflow and image count is the app's to say (`ProvenanceVerifier`): nothing here knows near.ai.
public struct BuildProof: Sendable, Equatable {
    /// The GitHub workflow whose certificate signed, `https://github.com/owner/name/.github/workflows/file@refs/…`.
    public let signer: String
    /// The repository whose run it was, `https://github.com/owner/name`, as the certificate names it. Another than the signer's own when that
    /// workflow was called from elsewhere: a reusable workflow signs under one name for every caller. nil: the certificate names none.
    public let repository: String?
    /// The signed in-toto statement, byte for byte. The digest asked about is one of its subjects, not always the first.
    public let statement: Data

    /// Why a bundle was not accepted, as far as the app tells its reasons apart.
    public struct Refused: Error, Equatable {
        public enum Kind: Sendable { case malformed, certificate, signature, signer, subject }
        public let kind: Kind
        /// The package's own word, for the log.
        public let code: String
        /// Whom the certificate names, for the reader: a claim, which nothing may count on.
        public let signer: String?
    }

    /// The proof `bundle` (JSON) is that a GitHub Actions workflow signed a statement about the image with `sha256Digest`. The time of signing is the
    /// transparency log's or a timestamp authority's of the root: a Rekor v2 log signs none.
    public init(bundle: Data, sha256Digest: Data) throws(Refused) {
        try self.init(bundle: bundle, sha256Digest: sha256Digest, trustedRootJSON: SigstoreTrustedRoot.pinned.json)
    }

    /// Tests stand in the root.
    init(bundle: Data, sha256Digest: Data, trustedRootJSON: Data) throws(Refused) {
        let (claim, claimed) = try Self.claim(bundle)
        do throws(BundleRefusal) {
            self = try Self.verified(SigstoreBundle(json: bundle), sha256Digest, claimed, under: TrustedRoot(json: trustedRootJSON))
        } catch {
            throw Refused(error, claim, claimed)
        }
    }

    /// The same under Sigstore's current keys, and whether those are known to be behind: `usedOlderKeys` is no failure, the reader is told. `usedUpdate`: they
    /// came from Sigstore, not with the app; a refusal under the app's own takes nothing back that held under later ones. `storeIsFailing`: the keys' file can't be read or written, so newer ones aren't asked for; for the log alone. Asks Sigstore
    /// when that is due (`SigstoreKeys`), and only for a bundle that can be read. Throws only when the caller was cancelled.
    public static func check(bundle: Data, sha256Digest: Data, keys: SigstoreKeys, at now: Date = Date()) async throws
        -> (result: Result<BuildProof, Refused>, usedOlderKeys: Bool, usedUpdate: Bool, storeIsFailing: Bool) {
        let claim: Claim, claimed: String, parsed: SigstoreBundle
        do throws(Refused) { (claim, claimed) = try self.claim(bundle) } catch { return (.failure(error), false, false, false) }
        do throws(BundleRefusal) { parsed = try SigstoreBundle(json: bundle) } catch { return (.failure(Refused(error, claim, claimed)), false, false, false) }
        // The last root it was checked under: a refusal may come from the second look.
        let last = Mutex((older: false, update: false, storeFails: false))
        do {
            let proof = try await keys.keeper.withRoot(at: now) { root in
                last.withLock { $0 = (root.isStale, root.source == .updated, root.isStoreFailing) }
                return try verified(parsed, sha256Digest, claimed, under: root.trustedRoot)
            }
            let used = last.withLock { $0 }
            return (.success(proof), used.older, used.update, used.storeFails)
        } catch let refusal as BundleRefusal {
            let used = last.withLock { $0 }
            return (.failure(Refused(refusal, claim, claimed)), used.older, used.update, used.storeFails)
        }
    }

    /// The package wants to be told whose signature to expect and never says who signed a bundle it refuses. So the certificate's own word is
    /// what is asked for; it holds once the package has accepted it, and the app then judges who that is.
    private static func claim(_ bundle: Data) throws(Refused) -> (Claim, String) {
        guard let claim = Claim(bundle), let claimed = claim.signer else { throw Refused(kind: .malformed, code: "no-signer", signer: nil) }
        return (claim, claimed)
    }

    private static func verified(_ bundle: SigstoreBundle, _ digest: Data, _ claimed: String, under root: TrustedRoot) throws(BundleRefusal) -> BuildProof {
        let verified = try Verifier(trustedRoot: root, requiresLogTime: false).verify(
            bundle, sha256Digest: digest, policy: VerificationPolicy(identity: claimed, issuer: VerificationPolicy.gitHubActionsIssuer))
        // A signature over a file says nothing of how it was built.
        guard case .statement(let statement) = verified.content else { throw .bundleUnsupported }
        return BuildProof(signer: verified.certificateIdentity, repository: verified.source?.repository, statement: statement)
    }

    /// This proof as another repository's run of the same workflow, for tests: the SDK has one such bundle, and only within one organization.
    func called(from repository: String?) -> BuildProof { BuildProof(signer: signer, repository: repository, statement: statement) }

    private init(signer: String, repository: String?, statement: Data) {
        self.signer = signer
        self.repository = repository
        self.statement = statement
    }

    /// Total: a word added to the package doesn't compile until it has a kind. A log's or a timestamp's fault is a signature that doesn't hold, except
    /// where the stated time is one the certificate wasn't valid at: that has always been told as the certificate's.
    fileprivate static func kind(_ refusal: BundleRefusal, isOutOfTime: Bool) -> Refused.Kind {
        switch refusal {
        case .bundleInvalid, .certificateInvalid, .statementInvalid: .malformed
        case .bundleUnsupported: isOutOfTime ? .certificate : .malformed
        case .certificateUntrusted, .sctInvalid, .trustedRootInvalid: .certificate
        case .logUnknown, .logEntryInvalid, .inclusionProofInvalid, .timestampInvalid: isOutOfTime ? .certificate : .signature
        case .signatureInvalid: .signature
        case .identityMismatch, .sourceMismatch: .signer
        case .subjectMismatch: .subject
        }
    }
}

private extension BuildProof.Refused {
    init(_ refusal: BundleRefusal, _ claim: Claim, _ claimed: String) {
        self.init(kind: BuildProof.kind(refusal, isOutOfTime: claim.isOutOfTime), code: refusal.rawValue, signer: claimed)
    }
}

/// What a bundle's certificate and log entry say of themselves, unverified: whom to ask the package about, and which reason to tell. Read with
/// swift-asn1, as the package reads it; the package keeps its own reading to itself, and iOS has no call for a certificate's names.
private struct Claim {
    /// The first URI among the certificate's alternative names.
    let signer: String?
    /// The log entry states a time outside the certificate's.
    let isOutOfTime: Bool

    private struct Bundle: Decodable {
        struct Material: Decodable {
            struct Certificate: Decodable { let rawBytes: Data }
            let certificate: Certificate
        }
        let verificationMaterial: Material
    }

    init?(_ json: Data) {
        guard let bundle = try? JSONDecoder().decode(Bundle.self, from: json),
              let certificate = try? DER.parse(Array(bundle.verificationMaterial.certificate.rawBytes)), let signed = certificate.inside.first?.inside,
              // version, serial number, algorithm, issuer, validity
              signed.count > 4 else { return nil }
        let names = signed.last { $0.identifier == .init(tagWithNumber: 3, tagClass: .contextSpecific) }?.inside.first?.inside.lazy.map(\.inside)
            .first { $0.first.flatMap { try? ASN1ObjectIdentifier(derEncoded: $0) } == [2, 5, 29, 17] }?.last
            .flatMap { try? DER.parse(ASN1OctetString(derEncoded: $0).bytes) }?.inside
        signer = names?.first { $0.identifier == .init(tagWithNumber: 6, tagClass: .contextSpecific) }.flatMap {
            if case .primitive(let bytes) = $0.content { String(bytes: bytes, encoding: .utf8) } else { nil }
        }
        let validity = signed[4].inside.compactMap(Self.seconds)
        let entry = ((try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["verificationMaterial"] as? [String: Any])?["tlogEntries"] as? [[String: Any]]
        isOutOfTime = (entry?.first?["integratedTime"] as? String).flatMap(Double.init).map { stated in
            validity.count == 2 && !(validity[0]...max(validity[0], validity[1])).contains(stated)
        } ?? false
    }

    private static func seconds(_ node: ASN1Node) -> Double? {
        guard let t = try? UTCTime(derEncoded: node) else { return nil }
        return DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt, year: t.year, month: t.month, day: t.day,
                              hour: t.hours, minute: t.minutes, second: t.seconds).date?.timeIntervalSince1970
    }
}

private extension ASN1Node {
    var inside: [ASN1Node] { if case .constructed(let nodes) = content { Array(nodes) } else { [] } }
}
