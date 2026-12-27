//
//  ImageProvenance.swift
//  teemoon
//
//  Verifies that a container image running inside the enclave was built and
//  signed by near.ai's published GitHub workflow — the "running code traces
//  to published source" guarantee that Phase 1's manifest↔quote binding does
//  not itself provide.
//
//  Input is a GitHub Artifact Attestation (a Sigstore bundle) fetched for an
//  image digest. The SDK's Sigstore package, reached through NearAITrust's
//  `BuildProof`, says whether the bundle holds: the signature, the certificate
//  and its authority at the time of signing, the certificate's own log, the
//  transparency log's entry and its proof, and the digest among what was
//  signed. What is teemoon's own is here: whose signature counts, for which
//  digest, and what the reader is told.
//

import Foundation
import NearAITrust
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "provenance")

// MARK: - Policy

/// A trusted build identity: the signing certificate's SAN workflow URI must
/// name a workflow of a repository directly under `organizationURL`.
///
/// The org is pinned (not per-repo, and not per-digest) because it is the
/// stable trust anchor: near.ai adds build repositories and rotates images
/// freely (a pinned repo list fail-closed the day `dstack-vpc-client`
/// appeared in the live compose), while forging an accepted identity still
/// requires a Fulcio-issued certificate for a workflow inside near.ai's
/// GitHub organization.
struct BuildIdentityPolicy: Sendable, Equatable {
    /// e.g. "https://github.com/nearai"
    let organizationURL: String

    /// The repository URL this identity belongs to, when it is a workflow of
    /// a repo directly under the pinned org (…/<repo>/.github/workflows/…);
    /// nil otherwise.
    func repository(forIdentity identity: String) -> String? {
        let orgPrefix = organizationURL + "/"
        guard identity.hasPrefix(orgPrefix) else { return nil }
        let rest = identity.dropFirst(orgPrefix.count)
        guard let workflows = rest.range(of: "/.github/workflows/") else { return nil }
        let repo = rest[..<workflows.lowerBound]
        guard !repo.isEmpty, !repo.contains("/") else { return nil }
        return orgPrefix + repo
    }

    static let nearAI: [BuildIdentityPolicy] = [
        BuildIdentityPolicy(organizationURL: "https://github.com/nearai"),
    ]
}

// MARK: - Result

enum ImageProvenance: Sendable, Equatable {
    /// The image digest was signed by a pinned near.ai workflow.
    /// `sourceRef` (e.g. "refs/tags/v0.5.1") and `sourceCommit` come from the
    /// signed SLSA payload — attested build claims, surfaced so the user can
    /// open the exact source; the digest match remains the hard guarantee.
    case verified(repositoryURL: String, workflowIdentity: String,
                  sourceRef: String?, sourceCommit: String?)
    case unverified(Reason)

    enum Reason: Sendable, Equatable {
        case malformedBundle(String)
        case signatureInvalid
        case certificateChainInvalid(String)
        case identityNotTrusted(got: String)
        /// Inside near.ai's org but not the image's own build (wrong repo, workflow or branch, or another repository's run of that workflow). Definitive, like identityNotTrusted.
        case identityNotThisBuild(got: String)
        /// Not an image: the Compose file that names them isn't read, so one may be missing (`ComposeText`). No evidence
        /// either way: couldn't check (`ManifestProvenance.isOnlyUnread`).
        case composeFileUnread(String)
        case digestMismatch(expected: String, got: String)
        /// Definitive: the attestation was fetched and is absent/wrong (e.g.
        /// HTTP 404 — no attestation exists for this digest). Fail-closed.
        case fetchFailed(String)
        /// Transient: rate limit, network error, server error — no evidence
        /// either way. Callers should treat the check as inconclusive rather
        /// than failed.
        case fetchTransient(String, from: TransientSource = .gitHub)
    }

    /// Only the wording follows the source; every source is equally inconclusive (T2b).
    enum TransientSource: Sendable, Equatable { case gitHub, dockerHub }

    var isVerified: Bool { if case .verified = self { return true }; return false }

    /// A short, plain-language reason this image is not verified — so the UI
    /// can say *why* a specific image failed rather than only counting it.
    /// nil when verified.
    var failureReason: String? {
        guard case .unverified(let reason) = self else { return nil }
        switch reason {
        case .fetchFailed:
            return "no published attestation (GitHub 404)"
        case .fetchTransient(_, .gitHub):
            return "couldn\u{2019}t reach GitHub (rate-limited or offline)"
        case .fetchTransient(_, .dockerHub):
            return "couldn\u{2019}t reach Docker Hub (rate-limited or offline)"
        case .signatureInvalid:
            return "signature didn\u{2019}t verify"
        case .certificateChainInvalid:
            return "certificate didn\u{2019}t chain to Sigstore\u{2019}s roots"
        case .identityNotTrusted:
            return "signed by an identity outside near.ai\u{2019}s org"
        case .identityNotThisBuild:
            return "signed inside near.ai, but not by this image\u{2019}s build"
        case .composeFileUnread:
            // DRAFT (1.2.2; final wording is the maintainer's), Android's line.
            return "written in a form teemoon doesn\u{2019}t parse, so an image could be missing from this list"
        case .digestMismatch:
            return "signed digest doesn\u{2019}t match the running image"
        case .malformedBundle:
            return "attestation bundle was malformed"
        }
    }
}

// MARK: - Verifier

struct ProvenanceVerifier: Sendable {
    let policies: [BuildIdentityPolicy]
    /// What the bundle proves of the image with a digest. Only tests put in another: one that trusts their own keys.
    private let prove: @Sendable (Data, Data) throws(BuildProof.Refused) -> BuildProof

    init(policies: [BuildIdentityPolicy] = BuildIdentityPolicy.nearAI,
         prove: @escaping @Sendable (Data, Data) throws(BuildProof.Refused) -> BuildProof = { bundle, digest throws(BuildProof.Refused) in
             try BuildProof(bundle: bundle, sha256Digest: digest)
         }) {
        self.policies = policies
        self.prove = prove
    }

    /// Verifies a GitHub Artifact Attestation bundle against `expectedDigest`
    /// (hex sha256, no prefix). Pure/offline — the caller fetches the bundle.
    func verify(attestationJSON: Data, expectedDigest: String) -> ImageProvenance {
        guard let (bundle, json) = Self.bundle(attestationJSON) else { return .unverified(.malformedBundle("no attestation bundle")) }
        let proof: Result<BuildProof, BuildProof.Refused>
        do throws(BuildProof.Refused) { proof = .success(try prove(json, Self.bytes(expectedDigest))) } catch { proof = .failure(error) }
        return judged(proof, bundle: bundle, expectedDigest: expectedDigest)
    }

    /// `verify` under Sigstore's current keys. `usedOlderKeys`: those at hand are known to be behind and newer ones couldn't be fetched; no failure, but told.
    /// `usedUpdate`: they came from Sigstore, not with the app. Throws only when the caller was cancelled.
    func check(attestationJSON: Data, expectedDigest: String, keys: SigstoreKeys?) async throws -> (outcome: ImageProvenance, usedOlderKeys: Bool, usedUpdate: Bool) {
        guard let keys else { return (verify(attestationJSON: attestationJSON, expectedDigest: expectedDigest), false, false) }
        guard let (bundle, json) = Self.bundle(attestationJSON) else { return (.unverified(.malformedBundle("no attestation bundle")), false, false) }
        let checked = try await BuildProof.check(bundle: json, sha256Digest: Self.bytes(expectedDigest), keys: keys)
        // No verdict, colour or word changes with it: newer keys just aren't asked for.
        if checked.storeIsFailing { logger.debug("[provenance] the file of Sigstore's keys can't be read or written, so newer keys aren't asked for") }
        return (judged(checked.result, bundle: bundle, expectedDigest: expectedDigest), checked.usedOlderKeys, checked.usedUpdate)
    }

    private static func bytes(_ digest: String) -> Data { (try? Data(hexString: digest)) ?? Data() }

    /// GitHub's answer: a list, of which the first is read. A name twice in it is refused, as on Android: the package gets it written anew.
    private static func bundle(_ attestationJSON: Data) -> (bundle: [String: Any], json: Data)? {
        guard let text = String(data: attestationJSON, encoding: .utf8), (try? StrictJSON(text)) != nil,
              let answer = try? JSONSerialization.jsonObject(with: attestationJSON) as? [String: Any],
              let bundle = (answer["attestations"] as? [[String: Any]])?.first?["bundle"] as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: bundle) else { return nil }
        return (bundle, json)
    }

    /// teemoon's own rules over what the package proved.
    private func judged(_ result: Result<BuildProof, BuildProof.Refused>, bundle: [String: Any], expectedDigest: String) -> ImageProvenance {
        let proof: BuildProof
        switch result {
        case .success(let held): proof = held
        case .failure(let refused): return .unverified(Self.reason(refused, bundle: bundle, expectedDigest: expectedDigest))
        }
        guard let repositoryURL = policies.lazy.compactMap({ $0.repository(forIdentity: proof.signer) }).first else { return .unverified(.identityNotTrusted(got: proof.signer)) }
        // Whose build it was. A reusable workflow signs under its own name for every repository that calls it, so near.ai's name on the signature says
        // nothing of a caller outside near.ai. No repository named counts as another's.
        guard proof.repository == repositoryURL else {
            let ours = proof.repository.map { caller in policies.contains { $0.repository(forIdentity: caller + "/.github/workflows/") != nil } } ?? true
            let got = proof.repository ?? proof.signer
            return .unverified(ours ? .identityNotThisBuild(got: got) : .identityNotTrusted(got: got))
        }
        // GitHub's build attestations are about one image each. The package looks for the digest among all a statement names; teemoon asks for the first.
        let statement = InTotoStatement(proof.statement)
        guard statement?.firstDigest?.lowercased() == expectedDigest.lowercased() else {
            return .unverified(Self.digestReason(statement, expectedDigest))
        }
        return .verified(repositoryURL: repositoryURL, workflowIdentity: proof.signer,
                         sourceRef: statement?.workflowRef, sourceCommit: statement?.sourceCommit)
    }

    /// What the reader is told of a refusal; of several faults, the one the package names. The verdict stands by then: nothing read here, unverified, can turn it.
    private static func reason(_ refused: BuildProof.Refused, bundle: [String: Any], expectedDigest: String) -> ImageProvenance.Reason {
        switch refused.kind {
        case .malformed: return .malformedBundle(refused.code)
        case .certificate: return .certificateChainInvalid(refused.code)
        case .signature: return .signatureInvalid
        case .signer: return .identityNotTrusted(got: refused.signer ?? "")
        case .subject:
            let payload = ((bundle["dsseEnvelope"] as? [String: Any])?["payload"] as? String).flatMap { Data(base64Encoded: $0) }
            return digestReason(payload.flatMap(InTotoStatement.init), expectedDigest)
        }
    }

    private static func digestReason(_ statement: InTotoStatement?, _ expected: String) -> ImageProvenance.Reason {
        statement?.firstDigest.map { .digestMismatch(expected: expected, got: $0) } ?? .malformedBundle("no subject digest in statement")
    }
}

// MARK: - The signed statement

private struct InTotoStatement: Decodable {
    init?(_ json: Data) {
        guard let read = try? JSONDecoder().decode(Self.self, from: json) else { return nil }
        self = read
    }

    let subject: [Subject]
    /// SLSA v1 provenance predicate (GitHub Artifact Attestations). Optional
    /// at every level: a payload without it still verifies — the digest match
    /// is the requirement; ref/commit are extra attested claims.
    let predicate: Predicate?

    struct Subject: Decodable {
        let name: String
        let digest: Digest
        struct Digest: Decodable { let sha256: String }
    }

    struct Predicate: Decodable {
        let buildDefinition: BuildDefinition?
        struct BuildDefinition: Decodable {
            let externalParameters: ExternalParameters?
            let resolvedDependencies: [ResolvedDependency]?
            struct ExternalParameters: Decodable {
                let workflow: Workflow?
                struct Workflow: Decodable { let ref: String? }
            }
            struct ResolvedDependency: Decodable {
                let digest: Digest?
                struct Digest: Decodable { let gitCommit: String? }
            }
        }
    }

    /// The first subject's digest: the image the build made.
    var firstDigest: String? { subject.first?.digest.sha256 }

    /// The git ref the workflow ran on (e.g. "refs/tags/v0.5.1").
    var workflowRef: String? {
        predicate?.buildDefinition?.externalParameters?.workflow?.ref
    }

    /// The exact source commit the build resolved.
    var sourceCommit: String? {
        predicate?.buildDefinition?.resolvedDependencies?
            .compactMap { $0.digest?.gitCommit }.first
    }
}
