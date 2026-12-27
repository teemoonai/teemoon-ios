// Ported from nearai/inference-sdk go/types.go and go/compose_manager.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// One attestation report as the service returned it. Nothing in it is verified.
public struct AttestationReport: Sendable, Equatable {
    public var vmConfig: String
    public var composeManagerAttestation: ComposeManagerAttestation?
    public var nonce: String
    public var signer: SigningIdentity?
    /// The dstack envelope, hex. Empty when the report carries a bare TDX quote.
    public var dstackAttestation: String
    public var intelQuote: String
    public var eventLog: EventLog?
    public var appCompose: String
    public var reportedQuoteData: String
    public var signingPublicKey: String
    /// The NVIDIA evidence, exactly as received.
    public var nvidiaPayload: String?
    public var spkiFingerprint: String
    public var modelName: String
    public var keyMode: String
    public var instanceID: String

    public init(
        vmConfig: String = "", composeManagerAttestation: ComposeManagerAttestation? = nil, nonce: String = "", signer: SigningIdentity? = nil,
        dstackAttestation: String = "", intelQuote: String = "", eventLog: EventLog? = nil, appCompose: String = "", reportedQuoteData: String = "",
        signingPublicKey: String = "", nvidiaPayload: String? = nil, spkiFingerprint: String = "", modelName: String = "", keyMode: String = "",
        instanceID: String = ""
    ) {
        self.vmConfig = vmConfig
        self.composeManagerAttestation = composeManagerAttestation
        self.nonce = nonce
        self.signer = signer
        self.dstackAttestation = dstackAttestation
        self.intelQuote = intelQuote
        self.eventLog = eventLog
        self.appCompose = appCompose
        self.reportedQuoteData = reportedQuoteData
        self.signingPublicKey = signingPublicKey
        self.nvidiaPayload = nvidiaPayload
        self.spkiFingerprint = spkiFingerprint
        self.modelName = modelName
        self.keyMode = keyMode
        self.instanceID = instanceID
    }
}

/// The Compose Manager's own evidence inside a model report.
public struct ComposeManagerAttestation: Sendable, Equatable {
    public var actions: [ComposeManagerAction]?
    public var actionsHash: String
    public var nonce: String
    public var intelQuote: String
    public var eventLog: EventLog?
    public var reportedQuoteData: String

    public init(
        actions: [ComposeManagerAction]? = nil, actionsHash: String = "", nonce: String = "", intelQuote: String = "", eventLog: EventLog? = nil,
        reportedQuoteData: String = ""
    ) {
        self.actions = actions
        self.actionsHash = actionsHash
        self.nonce = nonce
        self.intelQuote = intelQuote
        self.eventLog = eventLog
        self.reportedQuoteData = reportedQuoteData
    }
}

/// The lookup inputs for a TDX quote's Intel collateral.
public struct IntelCollateralParams: Sendable, Equatable, Hashable {
    public let fmspc: String
    public let ca: String
}

/// The AMD KDS paths of a report's collateral.
public struct AMDSNPCollateralParams: Sendable, Equatable, Hashable {
    public let crlPath: String
    public let vcekPath: String?
    public let chainPath: String?
}

public enum CPUCollateralParams: Sendable, Equatable, Hashable {
    case intel(IntelCollateralParams)
    case amd(AMDSNPCollateralParams)
}

/// The lookup inputs for a model report and its Compose Manager quote.
public struct ModelCollateralParams: Sendable, Equatable, Hashable {
    public let cpu: CPUCollateralParams
    public let composeManager: IntelCollateralParams?
}
