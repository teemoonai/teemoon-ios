import Foundation
import NearAIVerifier

/// What the SDK touches outside its own memory: network, clock, caches and limits.
public struct SDKEnvironment: Sendable {
    public var transport: any HTTPTransport
    package var clock: any SDKClock
    public var timeouts: SDKTimeouts
    public var caches: VerifiedCaches
    public var verifierLimits: VerifierLimits
    /// Keeps Sigstore's keys current. Unset, the SDK uses the root it carries and contacts nothing more.
    public var sigstoreRootUpdates: SigstoreRootUpdates?

    public init(
        transport: any HTTPTransport = URLSessionTransport(),
        timeouts: SDKTimeouts = SDKTimeouts(),
        caches: VerifiedCaches = .shared,
        verifierLimits: VerifierLimits = .mobile,
        sigstoreRootUpdates: SigstoreRootUpdates? = nil
    ) {
        self.init(
            transport: transport, clock: SystemClock(), timeouts: timeouts, caches: caches, verifierLimits: verifierLimits, sigstoreRootUpdates: sigstoreRootUpdates)
    }

    @_disfavoredOverload
    package init(
        transport: any HTTPTransport = URLSessionTransport(),
        clock: any SDKClock,
        timeouts: SDKTimeouts = SDKTimeouts(),
        caches: VerifiedCaches = .shared,
        verifierLimits: VerifierLimits = .mobile,
        sigstoreRootUpdates: SigstoreRootUpdates? = nil
    ) {
        self.transport = transport
        self.clock = clock
        self.timeouts = timeouts
        self.caches = caches
        self.verifierLimits = verifierLimits
        self.sigstoreRootUpdates = sigstoreRootUpdates
    }

    public static var `default`: SDKEnvironment { SDKEnvironment() }
}

/// Time limits by kind of request.
public struct SDKTimeouts: Sendable, Equatable {
    public var attestation: Duration
    public var session: Duration
    public var amdKDS: Duration
    public var intelPCS: Duration
    public var nvidia: Duration
    public var goldenMeasurements: Duration
    public var provenance: Duration

    public init(
        attestation: Duration = .seconds(30), session: Duration = .seconds(60), amdKDS: Duration = .seconds(15),
        intelPCS: Duration = .seconds(15), nvidia: Duration = .seconds(20), goldenMeasurements: Duration = .seconds(20),
        provenance: Duration = .seconds(30)
    ) {
        self.attestation = attestation
        self.session = session
        self.amdKDS = amdKDS
        self.intelPCS = intelPCS
        self.nvidia = nvidia
        self.goldenMeasurements = goldenMeasurements
        self.provenance = provenance
    }
}

/// Hosts the SDK contacts with nothing else configured.
public enum NearAIHosts {
    public static let cloudAPI = URL(string: "https://cloud-api.near.ai/v1")!
    public static let amdKDS = URL(string: "https://kdsintf.amd.com")!
    public static let intelPCS = URL(string: "https://api.trustedservices.intel.com")!
    public static let intelCertificates = URL(string: "https://certificates.trustedservices.intel.com")!
    public static let nvidiaNRAS = URL(string: "https://nras.attestation.nvidia.com")!
    public static let gitHub = URL(string: "https://github.com")!
    public static let gitHubRaw = URL(string: "https://raw.githubusercontent.com")!
    public static let gitHubAPI = URL(string: "https://api.github.com")!

    public static let all: [URL] = [cloudAPI, amdKDS, intelPCS, intelCertificates, nvidiaNRAS, gitHub, gitHubRaw, gitHubAPI]

    public static var hostNames: [String] { all.compactMap(\.host) }
}
