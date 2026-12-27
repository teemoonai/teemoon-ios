// Ported from nearai/inference-sdk go/verification.go and go/api.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

extension VerifiedAttestation {
    /// Checks a `provider_tee` receipt against the wire bytes and this attestation's signer.
    public func verifyModelResponse(request: Data, response: Data, signature: CompletionSignature) throws {
        try ResponseSignature.verifyModelResponse(request: [UInt8](request), response: [UInt8](response), signature: signature, attestation: self)
    }

    /// Checks a `gateway` receipt against the wire bytes and this attestation's signer.
    public func verifyGatewayResponse(request: Data, response: Data, signature: CompletionSignature) throws {
        try ResponseSignature.verifyGatewayResponse(request: [UInt8](request), response: [UInt8](response), signature: signature, attestation: self)
    }

    public func verifyModelResponse(model: String, requestSHA256: Data, responseSHA256: Data, signature: CompletionSignature) throws {
        try ResponseSignature.verifyModelResponse(
            model: model, requestSHA256: [UInt8](requestSHA256), responseSHA256: [UInt8](responseSHA256), signature: signature, attestation: self)
    }

    public func verifyGatewayResponse(requestSHA256: Data, responseSHA256: Data, signature: CompletionSignature) throws {
        try ResponseSignature.verifyGatewayResponse(
            requestSHA256: [UInt8](requestSHA256), responseSHA256: [UInt8](responseSHA256), signature: signature, attestation: self)
    }

    /// Returns the OHTTP key configuration once the attested signer's signature is checked.
    public func verifyOHTTPKeyConfig(_ attestation: OHTTPAttestation) throws -> VerifiedOHTTPKeyConfig {
        VerifiedOHTTPKeyConfig(bytes: Data(try OHTTPKeyConfig.verify(attestation, signer: signer)))
    }

    public func e2eeModelKey() throws -> E2EEModelKey {
        guard let key = signingPublicKey, !key.isEmpty else { throw NearAIError(.e2eeModelPublicKeyRequired) }
        return E2EEModelKey(signingAlgorithm: signer.signingAlgorithm, publicKey: key)
    }
}

/// An OHTTP key configuration signed by a verified gateway.
public struct VerifiedOHTTPKeyConfig: Sendable {
    public let bytes: Data

    init(bytes: Data) {
        self.bytes = bytes
    }
}

extension CompletionSignature {
    public func modelAttestations(in attestations: [VerifiedAttestation]) throws -> [VerifiedAttestation] {
        guard sameBytes(kind.rawValue, CompletionSignature.Kind.providerTEE.rawValue) else { throw NearAIError(.apiInvalidInput) }
        let matches = attestations.filter { $0.signer.signingAlgorithm == signer.signingAlgorithm && Hex.same($0.signer.signingAddress, signer.signingAddress) }
        if matches.isEmpty { throw NearAIError.detail(.apiModelAttestationNotFound, "matches", 0) }
        return matches
    }
}
