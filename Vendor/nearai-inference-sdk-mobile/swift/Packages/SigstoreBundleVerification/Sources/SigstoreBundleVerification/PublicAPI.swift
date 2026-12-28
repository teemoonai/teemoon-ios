import Foundation

/// Why a bundle or a trusted root was refused.
public enum BundleRefusal: String, Error, Sendable, CaseIterable {
    case bundleInvalid = "bundle_invalid"
    /// Another Sigstore verifier may accept this shape.
    case bundleUnsupported = "bundle_unsupported"
    case certificateInvalid = "certificate_invalid"
    case certificateUntrusted = "certificate_untrusted"
    case identityMismatch = "identity_mismatch"
    case logUnknown = "log_unknown"
    case logEntryInvalid = "log_entry_invalid"
    case inclusionProofInvalid = "inclusion_proof_invalid"
    case timestampInvalid = "timestamp_invalid"
    case sctInvalid = "sct_invalid"
    case signatureInvalid = "signature_invalid"
    case statementInvalid = "statement_invalid"
    case subjectMismatch = "subject_mismatch"
    case sourceMismatch = "source_mismatch"
    case trustedRootInvalid = "trusted_root_invalid"
}

/// The certificate authorities and logs a verification trusts.
public struct TrustedRoot: Sendable {
    let data: TrustedRootData

    public struct SkippedEntry: Hashable, Sendable {
        public enum Kind: String, Sendable, CaseIterable {
            case certificateAuthority = "certificate_authority"
            case log = "log"
            case certificateTransparencyLog = "certificate_transparency_log"
            case timestampAuthority = "timestamp_authority"
        }

        public let kind: Kind
        public let url: String
    }

    /// Entries this package cannot read. A bundle that needs one is refused.
    public var skippedEntries: [SkippedEntry] { data.skipped }

    public init(json: Data) throws(BundleRefusal) {
        guard let data = TrustedRootData(json: [UInt8](json)) else { throw .trustedRootInvalid }
        self.data = data
    }
}

/// A parsed bundle, unverified.
public struct SigstoreBundle: Sendable {
    let parsed: BundleVerifier.Parsed

    public init(json: Data) throws(BundleRefusal) { parsed = try BundleVerifier.parse([UInt8](json)) }
}

/// Names exactly one signer and one token issuer. There are no patterns.
public struct VerificationPolicy: Sendable {
    public static let gitHubActionsIssuer = "https://token.actions.githubusercontent.com"

    enum Rule: Sendable {
        case identity(String)
        case gitHubWorkflow(GitHubWorkflow)
    }

    let rule: Rule
    let issuer: String

    public init(identity: String, issuer: String) {
        rule = .identity(identity)
        self.issuer = issuer
    }

    /// Pass `signerIdentity` for a reusable workflow, and prefer `ref` or `commit` to exclude old builds.
    public static func gitHubWorkflow(
        repository: String, workflow: String, ref: String? = nil, commit: String? = nil, signerIdentity: String? = nil, issuer: String = gitHubActionsIssuer
    ) -> VerificationPolicy {
        VerificationPolicy(
            rule: .gitHubWorkflow(GitHubWorkflow(repository: repository, workflow: workflow, ref: ref, commit: commit, signerIdentity: signerIdentity)), issuer: issuer)
    }

    private init(rule: Rule, issuer: String) {
        self.rule = rule
        self.issuer = issuer
    }
}

/// What a verified bundle says. Only `Verifier` makes one.
public struct VerifiedBundle: Sendable {
    public enum Content: Sendable {
        /// The signed statement. Its claims are the caller's to judge.
        case statement(Data)
        case artifactSignature
    }

    /// The run the certificate was issued to. Not checked unless the policy is a GitHub workflow.
    public struct Source: Sendable {
        public let repository: String
        public let ref: String
        public let commit: String
    }

    public let certificateIdentity: String
    public let issuer: String
    public let source: Source?
    public let content: Content
}

/// Verifies bundles offline against one trusted root.
public struct Verifier: Sendable {
    public let trustedRoot: TrustedRoot
    /// Refuses bundles that only a timestamp authority dates.
    public let requiresLogTime: Bool

    public init(trustedRoot: TrustedRoot, requiresLogTime: Bool = false) {
        self.trustedRoot = trustedRoot
        self.requiresLogTime = requiresLogTime
    }

    public func verify(_ bundle: SigstoreBundle, artifact: Data, policy: VerificationPolicy) throws(BundleRefusal) -> VerifiedBundle {
        try verify(bundle, sha256Digest: Data(Bytes.sha256([UInt8](artifact))), policy: policy)
    }

    public func verify(_ bundle: SigstoreBundle, sha256Digest: Data, policy: VerificationPolicy) throws(BundleRefusal) -> VerifiedBundle {
        guard sha256Digest.count == 32 else { throw .subjectMismatch }
        if requiresLogTime, bundle.parsed.entry.signedEntryTimestamp == nil { throw .bundleUnsupported }
        let identity: String
        switch policy.rule {
        case .identity(let exact): identity = exact
        case .gitHubWorkflow(let asked): identity = try asked.signer(among: bundle.parsed.certificate.uris ?? [])
        }
        let certificate = bundle.parsed.certificate
        try BundleVerifier.verify(bundle.parsed, root: trustedRoot.data, digest: [UInt8](sha256Digest), identity: identity, issuer: policy.issuer)
        let source = VerifiedBundle.Source(
            repository: Fulcio.claim(certificate, modern: 12, legacy: 5, legacyPrefix: "https://github.com/"),
            ref: Fulcio.claim(certificate, modern: 14, legacy: 6, legacyPrefix: ""), commit: Fulcio.claim(certificate, modern: 13, legacy: 3, legacyPrefix: ""))
        if case .gitHubWorkflow(let asked) = policy.rule, !asked.isRun(source, signedBy: identity) { throw .sourceMismatch }
        let content: VerifiedBundle.Content =
            switch bundle.parsed.signed {
            case .statement(let payload): .statement(Data(payload))
            case .artifact: .artifactSignature
            }
        return VerifiedBundle(certificateIdentity: identity, issuer: policy.issuer, source: source, content: content)
    }
}

extension VerifiedBundle.Source {
    init?(repository: String?, ref: String?, commit: String?) {
        guard let repository, let ref, ref.utf8.starts(with: "refs/".utf8), let commit, commit.utf8.count == 40, Hex.decodePlain(commit) != nil else { return nil }
        self.init(repository: repository, ref: ref, commit: Hex.foldASCII(commit))
    }
}

struct GitHubWorkflow: Sendable {
    let repository: String
    let workflow: String
    let ref: String?
    let commit: String?
    let signerIdentity: String?

    func signer(among names: [String]) throws(BundleRefusal) -> String {
        let prefix = "https://github.com/\(repository)/\(workflow)@refs/"
        guard let name = names.first(where: { name in signerIdentity.map { sameBytes(name, $0) } ?? name.utf8.starts(with: prefix.utf8) }) else { throw .identityMismatch }
        return name
    }

    func isRun(_ source: VerifiedBundle.Source?, signedBy identity: String) -> Bool {
        guard let source, sameBytes(source.repository, "https://github.com/\(repository)") else { return false }
        return (ref.map { sameBytes($0, source.ref) } ?? true)
            && (commit.map { sameBytes(Hex.foldASCII($0), source.commit) } ?? true)
            && (signerIdentity != nil || sameBytes(identity, "https://github.com/\(repository)/\(workflow)@\(source.ref)"))
    }
}
