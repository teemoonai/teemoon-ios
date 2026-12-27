// Ported from nearai/inference-sdk go/verification.go, go/model_hardware.go and
// go/compose_manager.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// Inspects read-only evidence and throws to reject it.
public typealias DeploymentVerifier = @Sendable (MeasuredDeployment) async throws -> Void

struct AuthenticatedQuote: Sendable {
    var tcbStatus: String
    var advisoryIDs: [String]
    var reportData: [UInt8]
    var mrConfigID: [UInt8]
    var rtmr3: [UInt8]
    var bootMeasurements: TDXBootMeasurements?

    init(
        tcbStatus: String, advisoryIDs: [String], reportData: [UInt8], mrConfigID: [UInt8], rtmr3: [UInt8], bootMeasurements: TDXBootMeasurements?
    ) {
        self.tcbStatus = tcbStatus
        self.advisoryIDs = advisoryIDs
        self.reportData = reportData
        self.mrConfigID = mrConfigID
        self.rtmr3 = rtmr3
        self.bootMeasurements = bootMeasurements
    }

    init(_ claims: HardwareClaims) throws {
        guard let reportData = Hex.decode(claims.reportData), reportData.count == 64 else { throw NearAIError(.quoteInvalidResult) }
        var mrConfigID: [UInt8] = [], rtmr3: [UInt8] = []
        if sameBytes(claims.kind, "tdx") {
            guard let config = claims.mrConfigID.flatMap(Hex.decode), let register = claims.rtmr3.flatMap(Hex.decode), config.count == 48, register.count == 48
            else { throw NearAIError(.quoteInvalidResult) }
            (mrConfigID, rtmr3) = (config, register)
        }
        self.init(
            tcbStatus: claims.tcbStatus.rawValue, advisoryIDs: claims.advisoryIDs, reportData: reportData, mrConfigID: mrConfigID, rtmr3: rtmr3,
            bootMeasurements: claims.bootMeasurements)
    }
}

struct FixedIntelQuote: Sendable {
    var tcbStatus: String
    var advisoryIDs: [String]
    var debugEnabled: Bool
    var reportData: [UInt8]
    var mrConfigID: [UInt8]
    var rtmr3: [UInt8]
    var bootMeasurements: TDXBootMeasurements?

    func accepted(by policy: TCBPolicy) throws -> AuthenticatedQuote {
        guard reportData.count == 64, mrConfigID.count == 48, rtmr3.count == 48 else { throw NearAIError(.quoteInvalidResult) }
        guard TCBPolicy.knownStatuses.contains(where: { sameBytes($0.rawValue, tcbStatus) }) else { throw NearAIError(.quoteInvalidResult) }
        if debugEnabled { throw NearAIError(.policyDebugEnabled) }
        guard policy.acceptedStatuses.contains(where: { sameBytes($0.rawValue, tcbStatus) }) else {
            throw NearAIError.detail(.policyTCBStatusNotAllowed, "actual", .string(tcbStatus))
        }
        return AuthenticatedQuote(
            tcbStatus: tcbStatus, advisoryIDs: advisoryIDs, reportData: reportData, mrConfigID: mrConfigID, rtmr3: rtmr3, bootMeasurements: bootMeasurements)
    }
}

/// Verifies attestation reports against what the client observed.
public struct AttestationVerifier: Sendable {
    public static let defaultAcceptedTCBStatuses: [TCBStatus] = [.upToDate, .outOfDate, .tdRelaunchAdvised]

    let environment: SDKEnvironment
    let intel: IntelCPUVerifier
    let amd: AMDCPUVerifier
    let nvidia: NVIDIAGPUVerifier
    let fixedIntel: (@Sendable (String) async throws -> FixedIntelQuote)?
    let fixedEnvelope: (@Sendable (AttestationReport, TCBPolicy) async throws -> (AuthenticatedQuote, RuntimeMeasurements))?

    public init(environment: SDKEnvironment = .default, nvidiaClockLeeway: Duration = .zero) {
        self.init(
            environment: environment, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil, nvidiaClockLeeway: nvidiaClockLeeway,
            fixedIntel: nil, fixedEnvelope: nil)
    }

    init(
        environment: SDKEnvironment, pccsURL: URL?, kdsURL: URL?, nrasURL: URL?, jwksURL: URL?, nvidiaClockLeeway: Duration = .zero,
        fixedIntel: (@Sendable (String) async throws -> FixedIntelQuote)?,
        fixedEnvelope: (@Sendable (AttestationReport, TCBPolicy) async throws -> (AuthenticatedQuote, RuntimeMeasurements))?
    ) {
        self.environment = environment
        intel = IntelCPUVerifier.default(pccsURL: pccsURL, environment: environment)
        amd = AMDCPUVerifier.default(kdsURL: kdsURL, environment: environment)
        nvidia = NVIDIAGPUVerifier.default(nrasURL: nrasURL, jwksURL: jwksURL, environment: environment, clockLeeway: nvidiaClockLeeway)
        self.fixedIntel = fixedIntel
        self.fixedEnvelope = fixedEnvelope
    }

    /// Verifies the quote, nonce, deployment measurements and, when advertised, the observed TLS key.
    public func verifyGatewayAttestation(
        _ attestation: AttestationReport, binding: ClientBinding, acceptedTCBStatuses: [TCBStatus] = AttestationVerifier.defaultAcceptedTCBStatuses,
        collateral: IntelTDXCollateral? = nil, cpu: CPUVerifiers = CPUVerifiers(), deploymentVerifier: DeploymentVerifier? = nil
    ) async throws -> VerifiedAttestation {
        if binding.keyMode != nil || !attestation.keyMode.isEmpty { throw NearAIError(.inputInvalid) }
        let policy = TCBPolicy(acceptedStatuses: acceptedTCBStatuses)
        let environment = self.environment
        var sources = defaultSources(gateway: true, cpu: cpu)
        if let collateral {
            sources = Sources(
                tdx: { quote, policy in try await LocalCollateral.tdx(quoteHex: quote, collateral: collateral, policy: policy, environment: environment) },
                snp: { _, _ in throw LocalCollateral.invalid("expected Intel TDX collateral") },
                gpu: { _, _ in throw LocalCollateral.invalid("missing GPU collateral") }, managerTDX: nil, managerNeedsReport: false, conflict: !cpu.isEmpty)
        }
        let verified = try await verify(
            attestation, binding, gateway: true, ephemeralModel: nil, policy: policy, requireGPUEvidence: false, sources: sources,
            deploymentVerifier: deploymentVerifier)
        if !attestation.spkiFingerprint.isEmpty && !Hex.same(attestation.spkiFingerprint, binding.spkiFingerprint ?? "") {
            throw NearAIError(.bindingSPKIFingerprintMismatch)
        }
        return verified
    }

    /// Verifies one model report's CPU and GPU evidence, nonce, signer, deployment and Compose Manager.
    public func verifyModelAttestation(
        _ attestation: AttestationReport, binding: ClientBinding, acceptedTCBStatuses: [TCBStatus] = AttestationVerifier.defaultAcceptedTCBStatuses,
        requireGPUEvidence: Bool = false, collateral: ModelCollateral? = nil, cpu: CPUVerifiers = CPUVerifiers(), gpu: GPUVerifiers = GPUVerifiers(),
        deploymentVerifier: DeploymentVerifier? = nil
    ) async throws -> VerifiedAttestation {
        try await verifyModel(
            attestation, binding: binding, acceptedTCBStatuses: acceptedTCBStatuses, requireGPUEvidence: requireGPUEvidence,
            collateral: collateral, cpu: cpu, gpu: gpu, deploymentVerifier: deploymentVerifier)
    }

    private func verifyModel(
        _ attestation: AttestationReport, binding: ClientBinding, acceptedTCBStatuses: [TCBStatus], requireGPUEvidence: Bool,
        collateral: ModelCollateral?, cpu: CPUVerifiers, gpu: GPUVerifiers, deploymentVerifier: DeploymentVerifier?
    ) async throws -> VerifiedAttestation {
        if !attestation.spkiFingerprint.isEmpty { throw NearAIError(.inputInvalid) }
        let policy = TCBPolicy(acceptedStatuses: acceptedTCBStatuses)
        let sources = modelSources(collateral: collateral, binding: binding, cpu: cpu, gpu: gpu)
        var ephemeralModel: String?
        if binding.keyMode == .ephemeral {
            let algorithm = binding.signingAlgorithm ?? .ed25519
            let model = binding.modelName ?? ""
            guard sameBytes(attestation.keyMode, E2EEKeyMode.ephemeral.rawValue), sameBytes(attestation.modelName, model), !model.isEmpty,
                attestation.signer?.signingAlgorithm == algorithm, !attestation.signingPublicKey.isEmpty
            else { throw NearAIError(.bindingModelPublicKeyMismatch) }
            ephemeralModel = model
        } else if !attestation.keyMode.isEmpty {
            throw NearAIError(.inputInvalid)
        }
        return try await verify(
            attestation, binding, gateway: false, ephemeralModel: ephemeralModel, policy: policy, requireGPUEvidence: requireGPUEvidence,
            sources: sources, deploymentVerifier: deploymentVerifier)
    }

    func modelSources(collateral: ModelCollateral?, binding: ClientBinding, cpu: CPUVerifiers = CPUVerifiers(), gpu: GPUVerifiers = GPUVerifiers()) -> Sources {
        let environment = self.environment
        guard let collateral else { return defaultSources(gateway: false, cpu: cpu, gpu: gpu) }
        var managerTDX: (@Sendable (String, TCBPolicy) async throws -> HardwareClaims)?
        if let manager = collateral.composeManager {
            managerTDX = { quote, policy in try await LocalCollateral.tdx(quoteHex: quote, collateral: manager, policy: policy, environment: environment) }
        }
        return Sources(
            tdx: { quote, policy in
                guard case .intel(let intel) = collateral.cpu else { throw LocalCollateral.invalid("expected Intel TDX collateral") }
                return try await LocalCollateral.tdx(quoteHex: quote, collateral: intel, policy: policy, environment: environment)
            },
            snp: { report, policy in
                guard case .amd(let amd) = collateral.cpu else { throw LocalCollateral.invalid("invalid AMD SNP collateral") }
                return try await LocalCollateral.snp(report: report, collateral: amd, policy: policy, environment: environment)
            },
            gpu: { payload, nonce in try await LocalCollateral.gpu(payload: payload, nonce: nonce, collateral: collateral.gpu, environment: environment) },
            managerTDX: managerTDX, managerNeedsReport: collateral.composeManager != nil, conflict: !cpu.isEmpty || gpu.nvidia != nil)
    }

    struct Sources: Sendable {
        let tdx: @Sendable (String, TCBPolicy) async throws -> HardwareClaims
        let snp: @Sendable (SNPReport, TCBPolicy) async throws -> HardwareClaims
        // Hold the verdict to the client's nonce, never to one read from the payload.
        let gpu: @Sendable (_ payload: String, _ nonce: String) async throws -> Void
        let managerTDX: (@Sendable (String, TCBPolicy) async throws -> HardwareClaims)?
        let managerNeedsReport: Bool
        var conflict = false
        // A caller's callback runs only after every earlier check has passed.
        var gpuIsTheCallers = false
    }

    func defaultSources(gateway: Bool, cpu: CPUVerifiers = CPUVerifiers(), gpu: GPUVerifiers = GPUVerifiers()) -> Sources {
        let nvidia = gpu.nvidia ?? self.nvidia
        let tdx: @Sendable (String, TCBPolicy) async throws -> HardwareClaims = { quote, policy in
            try await self.attestedTDX(quoteHex: quote, policy: policy, verifier: cpu.intel)
        }
        return Sources(
            tdx: tdx, snp: { report, policy in try await self.attestedSNP(report: report, policy: policy, verifier: cpu.amd) },
            gpu: { payload, nonce in try await VerifierCallback.gpu(nvidia, payload: payload, nonce: nonce) }, managerTDX: gateway ? nil : tdx, managerNeedsReport: false,
            gpuIsTheCallers: nvidia.own == nil)
    }

    func attestedTDX(quoteHex: String, policy: TCBPolicy, verifier: IntelCPUVerifier? = nil) async throws -> HardwareClaims {
        try await VerifierCallback.intel(verifier ?? intel, quoteHex: quoteHex).accepted(by: policy)
    }

    func attestedSNP(report: SNPReport, policy: TCBPolicy, verifier: AMDCPUVerifier? = nil) async throws -> HardwareClaims {
        try await VerifierCallback.amd(verifier ?? amd, report: report).accepted(by: policy)
    }

    func verifyQuote(_ quoteHex: String, policy: TCBPolicy, tdx: @Sendable (String, TCBPolicy) async throws -> HardwareClaims) async throws -> AuthenticatedQuote {
        guard let fixedIntel else { return try AuthenticatedQuote(try await tdx(quoteHex, policy)) }
        let fixed: FixedIntelQuote
        do {
            fixed = try await fixedIntel(quoteHex)
        } catch let error as NearAIError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw NearAIError(.quoteVerificationFailed, cause: error)
        }
        return try fixed.accepted(by: policy)
    }

    func verifyEnvelope(_ model: AttestationReport, policy: TCBPolicy, sources: Sources) async throws -> (AuthenticatedQuote, RuntimeMeasurements) {
        if let fixedEnvelope { return try await fixedEnvelope(model, policy) }
        let verified = try await ModelHardware.verify(
            model, policy: policy, tdx: sources.tdx, snp: sources.snp, limits: environment.verifierLimits)
        return (try AuthenticatedQuote(verified.claims), verified.measurements)
    }

    static func checkReportDataClaim(_ claimed: String, _ authenticated: [UInt8]) throws {
        if claimed.isEmpty { return }
        guard let bytes = AttestationDecoding.hexSize(claimed, 64), bytes == authenticated else { throw NearAIError(.bindingReportDataMismatch) }
    }

    static func measuresCompose(_ mrConfigID: [UInt8], _ appCompose: String) -> Bool {
        mrConfigID.count >= 33 && mrConfigID[0] == 1 && Array(mrConfigID[1..<33]) == Bytes.sha256(Array(appCompose.utf8))
    }

    private static func verifyDstackDeployment(_ appCompose: String, _ log: EventLog?, _ quote: AuthenticatedQuote) throws -> RuntimeMeasurements {
        guard measuresCompose(quote.mrConfigID, appCompose) else { throw NearAIError(.measurementAppComposeMRConfigIDMismatch) }
        return try EventLog.replay(log, expected: quote.rtmr3, composeHash: Bytes.sha256(Array(appCompose.utf8)))
    }

    static func sameBootRegisters(_ model: TDXBootMeasurements?, _ manager: TDXBootMeasurements?) -> Bool {
        func registers(_ b: TDXBootMeasurements?) -> [String] { b.map { [$0.mrTD, $0.rtmr0, $0.rtmr1, $0.rtmr2] } ?? ["", "", "", ""] }
        let left = registers(model), right = registers(manager)
        if left.allSatisfy(\.isEmpty) && right.allSatisfy(\.isEmpty) { return true }
        return zip(left, right).allSatisfy { Hex.decode($0)?.count == 48 && Hex.same($0, $1) }
    }

    static func sameBootEvents(_ model: RuntimeMeasurements, _ manager: RuntimeMeasurements) -> Bool {
        sameBootValue(model.osImageHash, manager.osImageHash) && sameBootValue(model.appID, manager.appID) && sameBootValue(model.mrKMS, manager.mrKMS)
    }

    private static func sameBootValue(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return sameBytes(Hex.foldASCII(Hex.withoutPrefix(a)), Hex.foldASCII(Hex.withoutPrefix(b)))
    }

    static func attestedPublicKey(_ attestation: AttestationReport, algorithm: SigningAlgorithm, signer: [UInt8]) throws -> [UInt8] {
        let mismatch = NearAIError(.bindingModelPublicKeyMismatch)
        guard var key = Hex.decode(attestation.signingPublicKey) else { throw mismatch }
        switch algorithm {
        case .ed25519:
            guard key == signer else { throw mismatch }
        case .ecdsa:
            if key.count == 64 { key = [4] + key }
            guard let parsed = Secp256k1.parsePublicKey(key), key.count == 65, ResponseSignature.ethereumAddress(parsed) == signer else { throw mismatch }
            key = Array(key[1...])
        }
        return key
    }

    func verifyComposeManager(
        _ evidence: ComposeManagerAttestation, appCompose: String, modelBoot: TDXBootMeasurements?, modelEvents: RuntimeMeasurements, nonce: String,
        authenticated: Result<AuthenticatedQuote, any Error>
    ) throws -> VerifiedComposeManagerAttestation {
        guard Hex.same(evidence.nonce, nonce) else { throw NearAIError(.bindingNonceMismatch) }
        let quote = try authenticated.get()
        guard let nonceBytes = AttestationDecoding.hexSize(nonce, 32), Array(quote.reportData[32...]) == nonceBytes else {
            throw NearAIError(.bindingNonceMismatch)
        }
        try Self.checkReportDataClaim(evidence.reportedQuoteData, quote.reportData)
        let actions = evidence.actions ?? []
        let mismatch = NearAIError(.bindingComposeManagerActionsMismatch)
        guard let canonical = ComposeManagerAction.canonical(actions) else { throw mismatch }
        let digest = Bytes.sha256(canonical)
        guard let advertised = AttestationDecoding.hexSize(evidence.actionsHash, 32), advertised == digest, Array(quote.reportData[..<32]) == digest else {
            throw mismatch
        }
        let events = try Self.verifyDstackDeployment(appCompose, evidence.eventLog, quote)
        if (modelEvents.snpLaunchMeasurement ?? "").isEmpty, !(Self.sameBootRegisters(modelBoot, quote.bootMeasurements) && Self.sameBootEvents(modelEvents, events)) {
            throw NearAIError(.bindingComposeManagerBootMismatch)
        }
        return VerifiedComposeManagerAttestation(
            actions: actions, tcbStatus: TCBStatus(rawValue: quote.tcbStatus), advisoryIDs: quote.advisoryIDs, runtimeMeasurements: events.absentAsNil)
    }

    private static func outcome<T: Sendable>(_ wanted: Bool, _ work: @Sendable () async throws -> T) async -> Result<T, any Error>? {
        guard wanted else { return nil }
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    func verify(
        _ a: AttestationReport, _ b: ClientBinding, gateway: Bool, ephemeralModel: String?, policy: TCBPolicy, requireGPUEvidence: Bool,
        sources: Sources,
        deploymentVerifier: DeploymentVerifier?
    ) async throws -> VerifiedAttestation {
        guard let nonce = AttestationDecoding.hexSize(b.nonce, 32) else { throw NearAIError(.inputInvalid) }
        guard Hex.same(a.nonce, b.nonce) else { throw NearAIError(.bindingNonceMismatch) }
        guard let identity = a.signer,
            let (algorithm, signer) = AttestationDecoding.signingBytes(algo: identity.signingAlgorithm.rawValue, address: identity.signingAddress)
        else { throw NearAIError(.inputInvalid) }
        if sources.conflict { throw LocalCollateral.invalid("collateral conflicts with custom CPU or GPU verification") }
        if sources.managerNeedsReport && a.composeManagerAttestation == nil { throw LocalCollateral.invalid("missing Compose Manager report") }

        // Independent lookups start together. Their results are judged in order below.
        let managerEvidenceToCheck = sources.managerTDX == nil ? nil : a.composeManagerAttestation
        let managerQuoteWanted = managerEvidenceToCheck.map { Hex.same($0.nonce, b.nonce) } ?? false
        async let managerQuote: Result<AuthenticatedQuote, any Error>? = Self.outcome(managerQuoteWanted) {
            try await self.verifyQuote(managerEvidenceToCheck!.intelQuote, policy: policy, tdx: sources.managerTDX!)
        }
        let gpuPayload = gateway ? nil : a.nvidiaPayload
        let gpuNonce = gpuPayload.flatMap { NVIDIAGPUVerifier.nonce(payload: Array($0.utf8)) }
        let gpuWanted = sources.gpuIsTheCallers ? false : gpuNonce.map { Hex.same($0, b.nonce) } ?? false
        async let gpuVerdict: Result<Void, any Error>? = Self.outcome(gpuWanted) { try await sources.gpu(gpuPayload!, b.nonce) }

        let envelope = !gateway && !a.dstackAttestation.isEmpty
        let quote: AuthenticatedQuote
        var measured: RuntimeMeasurements?
        if envelope {
            (quote, measured) = try await verifyEnvelope(a, policy: policy, sources: sources)
            guard quote.reportData.count == 64 else { throw NearAIError(.quoteInvalidResult) }
        } else {
            quote = try await verifyQuote(a.intelQuote, policy: policy, tdx: sources.tdx)
        }
        guard Array(quote.reportData[32...]) == nonce else { throw NearAIError(.bindingNonceMismatch) }
        try Self.checkReportDataClaim(a.reportedQuoteData, quote.reportData)

        var bound = signer + [UInt8](repeating: 0, count: 32 - signer.count)
        var publicKey: [UInt8]?
        if let ephemeralModel {
            let key = try Self.attestedPublicKey(a, algorithm: algorithm, signer: signer)
            publicKey = key
            bound = EphemeralModelKey.binding(publicKey: key, model: ephemeralModel, algo: algorithm)
        } else if !a.spkiFingerprint.isEmpty {
            guard let fingerprint = AttestationDecoding.hexSize(a.spkiFingerprint, 32) else { throw NearAIError(.inputInvalid) }
            bound = Bytes.sha256(signer + fingerprint)
        }
        guard Array(quote.reportData[..<32]) == bound else { throw NearAIError(.bindingReportDataMismatch) }

        let events = try measured ?? Self.verifyDstackDeployment(a.appCompose, a.eventLog, quote)

        var manager: VerifiedComposeManagerAttestation?
        if let evidence = managerEvidenceToCheck {
            // A manager under another nonce fails here without a lookup.
            let authenticated = await managerQuote ?? .failure(NearAIError(.bindingNonceMismatch))
            manager = try verifyComposeManager(
                evidence, appCompose: a.appCompose, modelBoot: quote.bootMeasurements, modelEvents: events, nonce: b.nonce, authenticated: authenticated)
        }
        let managerEvidence: ComposeManagerEvidence = a.composeManagerAttestation == nil ? .notProvided : manager == nil ? .notChecked : .verified
        let deployment = MeasuredDeployment(composeManager: manager, composeManagerEvidence: managerEvidence, appCompose: a.appCompose, runtimeMeasurements: events.absentAsNil)

        var provenance = DeploymentProvenance.notChecked
        if let deploymentVerifier {
            do {
                try await deploymentVerifier(deployment)
            } catch let error as CancellationError {
                throw error
            } catch {
                throw NearAIError(.provenanceVerificationFailed, cause: error)
            }
            provenance = .verified
        }

        var gpuEvidence: GPUEvidence?
        if !gateway {
            if let payload = a.nvidiaPayload {
                guard let gpuNonce, Hex.same(gpuNonce, b.nonce) else { throw NearAIError(.bindingNonceMismatch) }
                if sources.gpuIsTheCallers {
                    try await sources.gpu(payload, b.nonce)
                } else {
                    // Report earlier failures first, whichever lookup ended first.
                    guard let verdict = await gpuVerdict else { throw NearAIError(.bindingNonceMismatch) }
                    try verdict.get()
                }
                gpuEvidence = .verified
            } else if requireGPUEvidence {
                throw NearAIError(.policyGPUEvidenceRequired)
            } else {
                gpuEvidence = .notProvided
            }
            if !a.signingPublicKey.isEmpty && publicKey == nil {
                publicKey = try Self.attestedPublicKey(a, algorithm: algorithm, signer: signer)
            }
        }
        try Task.checkCancellation()
        return VerifiedAttestation(
            bootMeasurements: quote.bootMeasurements, report: a, signer: identity, tcbStatus: TCBStatus(rawValue: quote.tcbStatus),
            advisoryIDs: quote.advisoryIDs, deployment: deployment, deploymentProvenance: provenance, gpuEvidence: gpuEvidence,
            signingPublicKey: publicKey.map { Hex.encode($0) }, spkiFingerprint: a.spkiFingerprint.isEmpty ? nil : a.spkiFingerprint,
            modelName: a.modelName, instanceID: a.instanceID, isGateway: gateway)
    }
}
