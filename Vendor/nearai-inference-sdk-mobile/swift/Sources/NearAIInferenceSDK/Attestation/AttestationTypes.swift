// Ported from nearai/inference-sdk go/types.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// What the client itself knows about a fetch. Reports are verified against it.
public struct ClientBinding: Sendable, Equatable {
    public var nonce: String
    /// SHA-256 of the SubjectPublicKeyInfo observed on the connection, hex.
    public var spkiFingerprint: String?
    public var modelName: String?
    public var keyMode: E2EEKeyMode?
    public var signingAlgorithm: SigningAlgorithm?

    public init(
        nonce: String, spkiFingerprint: String? = nil, modelName: String? = nil, keyMode: E2EEKeyMode? = nil,
        signingAlgorithm: SigningAlgorithm? = nil
    ) {
        self.nonce = nonce
        self.spkiFingerprint = spkiFingerprint
        self.modelName = modelName
        self.keyMode = keyMode
        self.signingAlgorithm = signingAlgorithm
    }
}

public struct FetchedGatewayAttestation: Sendable {
    public let attestation: AttestationReport
    public let clientBinding: ClientBinding
    public let ohttpAttestation: OHTTPAttestation?
}

public struct FetchedModelAttestations: Sendable {
    public let attestations: [AttestationReport]
    public let clientBinding: ClientBinding

    init(attestations: [AttestationReport], clientBinding: ClientBinding) {
        self.attestations = attestations
        self.clientBinding = clientBinding
    }
}

public struct ModelMetadata: Sendable, Equatable {
    public let modelID: String
    public let providerType: String
    public let attestationSupported: Bool

    /// Whether NEAR model reports are expected for this entry.
    public var supportsNearModelAttestation: Bool { sameBytes(providerType, "vllm") && attestationSupported }
}

/// Whether the caller's deployment verifier ran and accepted.
public struct DeploymentProvenance: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let notChecked = DeploymentProvenance(rawValue: "not_checked")
    public static let verified = DeploymentProvenance(rawValue: "verified")
}

/// What became of a model report's GPU evidence.
public struct GPUEvidence: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let notProvided = GPUEvidence(rawValue: "not_provided")
    /// Verified by the built-in verifier, or accepted by the caller's callback.
    public static let verified = GPUEvidence(rawValue: "verified")}

/// What became of a report's Compose Manager evidence.
public struct ComposeManagerEvidence: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let notProvided = ComposeManagerEvidence(rawValue: "not_provided")
    /// The report carried evidence that nothing checked.
    public static let notChecked = ComposeManagerEvidence(rawValue: "not_checked")
    public static let verified = ComposeManagerEvidence(rawValue: "verified")
}

/// What a verified report says is running.
public struct MeasuredDeployment: Sendable, Equatable {
    public let composeManager: VerifiedComposeManagerAttestation?
    public let composeManagerEvidence: ComposeManagerEvidence
    /// The app-compose document that the hardware evidence measures.
    public let appCompose: String
    public let runtimeMeasurements: RuntimeMeasurements

    init(composeManager: VerifiedComposeManagerAttestation?, composeManagerEvidence: ComposeManagerEvidence, appCompose: String, runtimeMeasurements: RuntimeMeasurements) {
        self.composeManager = composeManager
        self.composeManagerEvidence = composeManagerEvidence
        self.appCompose = appCompose
        self.runtimeMeasurements = runtimeMeasurements
    }
}

/// A report that passed every check. Only `AttestationVerifier` makes one.
public struct VerifiedAttestation: Sendable {
    public let bootMeasurements: TDXBootMeasurements?
    /// The original report, for reading only.
    public let report: AttestationReport
    public let signer: SigningIdentity
    public let tcbStatus: TCBStatus
    public let advisoryIDs: [String]
    public let deployment: MeasuredDeployment
    public let deploymentProvenance: DeploymentProvenance
    public let gpuEvidence: GPUEvidence?
    /// The attested key that E2EE encrypts to.
    public let signingPublicKey: String?
    /// The TLS key a gateway report binds, also seen on the connection.
    public let spkiFingerprint: String?
    public let modelName: String
    public let instanceID: String
    let isGateway: Bool

    init(
        bootMeasurements: TDXBootMeasurements?, report: AttestationReport, signer: SigningIdentity, tcbStatus: TCBStatus, advisoryIDs: [String],
        deployment: MeasuredDeployment, deploymentProvenance: DeploymentProvenance, gpuEvidence: GPUEvidence?, signingPublicKey: String?,
        spkiFingerprint: String?, modelName: String, instanceID: String, isGateway: Bool
    ) {
        self.bootMeasurements = bootMeasurements
        self.report = report
        self.signer = signer
        self.tcbStatus = tcbStatus
        self.advisoryIDs = advisoryIDs
        self.deployment = deployment
        self.deploymentProvenance = deploymentProvenance
        self.gpuEvidence = gpuEvidence
        self.signingPublicKey = signingPublicKey
        self.spkiFingerprint = spkiFingerprint
        self.modelName = modelName
        self.instanceID = instanceID
        self.isGateway = isGateway
    }
}
