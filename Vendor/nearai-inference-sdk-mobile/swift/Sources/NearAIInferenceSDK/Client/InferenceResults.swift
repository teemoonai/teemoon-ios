// Ported from nearai/inference-sdk go/types.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// What `verify` authenticated and requests for the model use until the attestation TTL ends.
public struct AttestationVerificationResult: Sendable {
    public let gateway: VerifiedAttestation
    public let models: [VerifiedAttestation]
    public let verifiedAt: Date

    init(gateway: VerifiedAttestation, models: [VerifiedAttestation], verifiedAt: Date) {
        self.gateway = gateway
        self.models = models
        self.verifiedAt = verifiedAt
    }
}

/// A receipt checked against the exact wire bytes and the signer selected for the request.
public struct VerifiedCompletionResult: Sendable {
    public let id: String
    public let signatureKind: CompletionSignature.Kind
    public let signature: CompletionSignature
    /// The report whose signer signed the receipt.
    public let attestation: VerifiedAttestation
    /// Every matching verified model deployment, for `provider_tee` receipts only.
    public let attestations: [VerifiedAttestation]

    init(id: String, signatureKind: CompletionSignature.Kind, signature: CompletionSignature, attestation: VerifiedAttestation, attestations: [VerifiedAttestation]) {
        self.id = id
        self.signatureKind = signatureKind
        self.signature = signature
        self.attestation = attestation
        self.attestations = attestations
    }
}
