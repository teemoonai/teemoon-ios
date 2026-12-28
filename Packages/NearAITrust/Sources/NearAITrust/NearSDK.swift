import Foundation
import NearAIInferenceSDK
import NearAIVerifier
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// near.ai's shared SDK as teemoon runs it: over which network, with what kept between launches, and what each of its
/// refusals means to the send gate (`outcome`). The app reads those outcomes and no error code of its own.
public enum NearSDK {
    /// teemoon accepts these TCB statuses and no others, on every call: narrower than the SDK's default, which adds
    /// TDRelaunchAdvised. An SEV-SNP report counts as UpToDate; its firmware floor is teemoon's own.
    public static let acceptedTCB: [NearAIVerifier.TCBStatus] = [.upToDate, .outOfDate]
    /// For AMD's bare report and the deployment chain, whose verifiers take a policy.
    static let tcbPolicy = TCBPolicy(acceptedStatuses: acceptedTCB)

    // MARK: What is kept between launches

    /// Under Application Support. Public, signed documents only.
    public static let storeFolder = "nearai-kept-documents"

    /// What earlier versions kept in Application Support. Nothing reads them any more.
    public static let retiredFiles = ["intel-pcs-collateral.json", "nvidia-nras-jwks.json", "amd-sev-snp-collateral", "nearai-sdk-collateral"]

    /// The kept documents' folder in `parent`, left out of backups. nil when it can't be kept out of them: the caller then
    /// keeps nothing between launches.
    static func shelf(in parent: URL) -> (any KeptDocuments.Shelf)? {
        var folder = parent.appendingPathComponent(storeFolder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        } catch { return nil }
        return KeptInFolder(folder: folder)
    }

    /// Deletes `retiredFiles`. Best effort: a leftover is never read.
    public static func dropRetired(in parent: URL) {
        for name in retiredFiles { try? FileManager.default.removeItem(at: parent.appendingPathComponent(name)) }
    }

    /// The last near.ai setup is gone: what was kept for its checks goes too. Never remove the folder itself: it carries the
    /// mark that keeps it out of backups, and this launch's shelf writes on into it.
    public static func clearKept(in parent: URL) {
        let folder = parent.appendingPathComponent(storeFolder, isDirectory: true)
        for kept in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: kept)
        }
        dropRetired(in: parent)
    }

    // MARK: What a refusal means

    /// Which call failed: the same code can mean different things to the gate.
    public enum Leg: Sendable, CaseIterable {
        /// The gateway's own report, fetched and verified.
        case gateway
        /// near.ai's list for the model, fetched, and each of its reports verified: the sealed key's own among them.
        case listed
        /// One quote or report checked by itself: the direct node's, its compose manager's, the TLS probe's.
        case hardware
        /// teemoon's own call of NVIDIA's service.
        case nvidia
        /// A message on its way, and its reply's stream.
        case send
    }

    /// What the gate does with a failure. No value lets a send through by itself; `soft` asks.
    public enum Outcome: Sendable, Equatable, CaseIterable {
        /// Evidence: blocks, no "send anyway".
        case hard
        /// It couldn't be checked: blocks, said as that, retry offered, no "send anyway".
        case cant
        /// It couldn't be checked, an outage: the send asks, and "send anyway" goes out sealed.
        case soft
        /// near.ai gave no report: the failed fetch's own rules.
        case fetch
        /// near.ai rejected the key.
        case key
        /// The gateway's certificate is not the attested one, before a byte was written.
        case pinRefused
        /// The turn ends and its text stays.
        case turn
    }

    /// Total over every code, one added upstream included. Never return `soft` for a code that is not named here: an
    /// unknown failure must not become a send. A cancellation is no failure: rethrow it, never pass it here.
    public static func outcome(_ error: NearAIError, on leg: Leg) -> Outcome {
        switch leg {
        case .gateway, .listed, .hardware: attested(error, leg) ?? unknown(leg)
        case .nvidia: nvidia(error) ?? unknown(leg)
        // A refused pin wrote no byte; every other failure ends the turn and never sends it again.
        case .send: error.code == .bindingSPKIFingerprintMismatch ? .pinRefused : unknown(leg)
        }
    }

    static func unknown(_ leg: Leg) -> Outcome { leg == .send ? .turn : .cant }

    private static func attested(_ error: NearAIError, _ leg: Leg) -> Outcome? {
        switch error.code {
        case .apiHTTPStatus:
            if leg == .hardware { return nil }
            return leg == .listed && [401, 403].contains(error.status) ? .key : .fetch
        case .apiTransportFailed, .apiInvalidJSON, .apiBodyTooLarge:
            return leg == .hardware ? nil : .fetch
        case .bindingSPKIFingerprintRequired: return .cant
        case .bindingSPKIFingerprintMismatch, .bindingNonceMismatch, .bindingReportDataMismatch, .bindingModelPublicKeyMismatch,
             .bindingComposeManagerActionsMismatch, .bindingComposeManagerBootMismatch: return .hard
        case .quoteCollateralUnavailable: return collateral(error, leg)
        case .quoteVerificationFailed: return couldntRun(error) || revocationUnchecked(error) ? .cant : .hard
        case .quoteInvalidResult, .quoteUnsupportedReportType, .policyDebugEnabled, .policyTCBStatusNotAllowed,
             .measurementAppComposeMRConfigIDMismatch, .measurementEventLogInvalid, .measurementRTMR3Mismatch: return .hard
        case .e2eeModelPublicKeyInvalid, .e2eeModelPublicKeyRequired: return leg == .listed ? .hard : nil
        case .verifierEngineUnavailable: return .cant
        default: return nil
        }
    }

    /// Intel out of reach with nothing kept blocks the gateway's and a listed enclave's report, with retry (the
    /// maintainer's call, 2026-12-22). To ask instead, as before 1.2.2, empty this set.
    static let intelUnreachableBlocks: Set<Leg> = [.gateway, .listed]

    /// AMD's documents: a report carries no certificate, so without them nothing in it is authenticated. Intel's: 404, 400
    /// or 422 on a request built from the quote's own fields, and a quote whose fields name no request, are evidence
    /// about the quote (sendgate.json `pcsStatus`); an answer too long to use is no outage either.
    private static func collateral(_ error: NearAIError, _ leg: Leg) -> Outcome {
        guard error.text("service") == "intel_pcs" else { return .cant }
        let reason = error.text("reason"), piece = error.text("collateral")
        if reason == "http_status", [404, 400, 422].contains(error.status), piece == "tcb_info" || piece == "pck_crl" { return .hard }
        if reason == "invalid", piece == nil { return .hard }
        if reason == "body_too_large" { return .cant }
        return intelUnreachableBlocks.contains(leg) ? .cant : .soft
    }

    private static func nvidia(_ error: NearAIError) -> Outcome? {
        switch error.code {
        case .apiTransportFailed, .apiInvalidJSON, .apiBodyTooLarge, .gpuNRASRequestFailed: return .soft
        case .apiInvalidResponse, .gpuNRASResponseInvalid, .gpuAttestationRejected: return .hard
        case .gpuJWTVerificationFailed:
            if unknownNVIDIAKey(error) { return .soft }
            // The token's times against this phone's clock, past the leeway: it couldn't be checked, and it blocks.
            return ["not_yet_valid", "expired"].contains(error.text("reason") ?? "") ? .cant : .hard
        default: return nil
        }
    }

    /// The token names a key NVIDIA's set has no usable one for, asked for again: NVIDIA is changing its keys, an outage
    /// (sendgate.json nrasTlsCases). A token that names no key has the same reason and is evidence: the detail `kid` tells them
    /// apart, "unknown" and "absent". Any other word of it blocks.
    static func unknownNVIDIAKey(_ error: NearAIError) -> Bool {
        error.code == .gpuJWTVerificationFailed && error.text("reason") == "key_not_found" && error.text("kid") == "unknown"
    }

    /// near.ai's verifier could not run to a verdict on this phone: nothing was decided about the evidence. `invalidInput`
    /// is a request in no shape to hand to the module: teemoon's or the SDK's assembly, never the enclave's.
    static func couldntRun(_ error: NearAIError) -> Bool {
        if error.code == .verifierEngineUnavailable { return true }
        guard error.code == .quoteVerificationFailed else { return false }
        if error.verifierFailure != nil || error.text(NearAIError.verifierDetailKey) != nil { return true }
        if case .invalidInput? = error.cause as? VerifierError { return true }
        return false
    }

    /// The modules did not load: this sticks until the app restarts, so checking again here cannot help.
    static func modulesNotLoaded(_ error: NearAIError) -> Bool {
        error.code == .verifierEngineUnavailable || error.verifierFailure == .moduleHashMismatch || error.verifierFailure == .unavailable
    }

    /// A revocation list outside its window, AMD's or Intel's: revocation couldn't be checked (this phone's clock, or an old
    /// list served). It says nothing against the enclave and is no pass.
    static func revocationUnchecked(_ error: NearAIError) -> Bool {
        guard error.code == .quoteVerificationFailed else { return false }
        if error.rejectionCode == .crlOutsideValidity { return true }
        guard case .rejected(let message)? = error.cause as? VerifierError else { return false }
        return message.hasPrefix("CrlExpired {") || message.contains(": CrlExpired {")
    }
}

extension NearAIError {
    func text(_ key: String) -> String? { if case .string(let value)? = details[key] { value } else { nil } }
    /// The HTTP status near.ai or a service answered with; 0 when the failure names none.
    public var status: Int { if case .int(let value)? = details["status"] { value } else { 0 } }
    /// What the module or the service said, for a detail line and the log.
    var words: String { cause.map { "\($0)" } ?? code.rawValue }
}

/// What teemoon asks near.ai, Intel, AMD and NVIDIA through, for the life of the process. Make one: NVIDIA's keys and
/// every document in memory are shared through it.
public struct NearServices: Sendable {
    let environment: SDKEnvironment
    let gpu: NVIDIAGPUVerifier
    private let documents: KeptDocuments
    /// For the trust page alone.
    public let failures = NearFailureLog()

    /// `folder`: where documents are kept between launches; nil keeps them in memory only. `sigstore`: the app's, for any image the SDK itself checks.
    public init(transport: any NearAIInferenceSDK.HTTPTransport, folder: URL?, sigstore: SigstoreKeys? = nil) {
        self.init(environment: SDKEnvironment(transport: transport, verifierLimits: NearAIModules.limits, sigstoreRootUpdates: sigstore?.updates), shelf: folder.flatMap(NearSDK.shelf(in:)) ?? KeptInMemory())
    }

    /// Tests hand in an environment with a clock of their own, and `now` read off the same clock.
    init(environment: SDKEnvironment, shelf: any KeptDocuments.Shelf = KeptInMemory(), now: @escaping @Sendable () -> Date = { Date() }) {
        documents = KeptDocuments(environment.transport, shelf: shelf, now: now)
        var environment = environment
        environment.transport = documents
        self.environment = environment
        gpu = NVIDIAGPUVerifier.default(environment: environment, clockLeeway: NVIDIAGPUVerifier.maxClockLeeway)
    }

    /// How long one request to each service may take: the SDK's own limits.
    public var requestLimits: (intel: Duration, amd: Duration, nvidia: Duration) {
        (environment.timeouts.intelPCS, environment.timeouts.amdKDS, environment.timeouts.nvidia)
    }

    /// Runs one check whose documents are `urls` (`KeptDocuments.checked`). Every check that asks Intel or AMD goes through
    /// here: outside it nothing is kept for an outage, and a spoiled file would fail every check for an hour.
    func checked<T: Sendable>(_ urls: Set<String>, _ verify: @Sendable () async throws -> T) async throws -> T {
        try await documents.checked(urls, verify).value
    }

    /// Every document of `urls` is held now.
    func holds(_ urls: Set<String>) -> Bool { documents.holds(urls) }
}
