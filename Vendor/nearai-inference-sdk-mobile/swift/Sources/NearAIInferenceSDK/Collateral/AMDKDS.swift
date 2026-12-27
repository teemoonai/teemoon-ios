// Ported from nearai/inference-sdk go/snp_collateral.go, go/snp.go and
// go/internal/snp_tdx_verifier/collateral.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// Verifies AMD SEV-SNP reports using the trusted AMD roots.
public struct AMDCPUVerifier: Sendable {
    let own: DefaultAMDCPUVerifier?
    private let function: @Sendable (SNPReport) async throws -> SNPReportVerificationResult

    public init(_ verify: @escaping @Sendable (_ report: SNPReport) async throws -> SNPReportVerificationResult) {
        own = nil
        function = verify
    }

    init(own: DefaultAMDCPUVerifier) {
        self.own = own
        function = { report in try await own.verify(report: report) }
    }

    /// Omit the URL to use AMD's KDS endpoint.
    public static func `default`(kdsURL: URL? = nil, environment: SDKEnvironment = .default) -> AMDCPUVerifier {
        var base = (kdsURL ?? NearAIHosts.amdKDS).absoluteString
        var invalid: NearAIError?
        if base.contains("#") || base.contains("?") || URL(string: base)?.host == nil {
            invalid = NearAIError(.inputInvalid, details: ["field": "kdsURL", "reason": "invalid_url"])
        }
        while base.hasSuffix("/") { base.removeLast() }
        return AMDCPUVerifier(own: DefaultAMDCPUVerifier(kdsURL: base, invalid: invalid, environment: environment))
    }

    public func callAsFunction(_ report: SNPReport) async throws -> SNPReportVerificationResult {
        try await function(report)
    }

    public func verify(report: SNPReport, policy: TCBPolicy = TCBPolicy()) async throws -> HardwareClaims {
        try SNPReportVerificationResult.requireUpToDateAccepted(by: policy)
        return try await callAsFunction(report).accepted(by: policy)
    }
}

struct DefaultAMDCPUVerifier: Sendable {
    let kdsURL: String
    let invalid: NearAIError?
    let environment: SDKEnvironment

    func verify(report: SNPReport) async throws -> SNPReportVerificationResult { SNPReportVerificationResult(claims: try await claims(report)) }

    private func claims(_ report: SNPReport) async throws -> HardwareClaims {
        if let invalid { throw invalid }
        let environment = self.environment
        let verifier: SNPTDXVerifier
        let paths: SNPCollateralPaths
        do {
            verifier = try SNPTDXVerifier(limits: environment.verifierLimits)
            let core = verifier
            paths = try await VerifierCall.run { try core.snpCollateralPaths(report: report) }
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
        let client = SNPCollateralClient(environment: environment)
        let requests: [CollateralRequest]
        do {
            requests = try client.requests(kdsURL: kdsURL, paths: paths)
        } catch {
            throw CollateralUnavailable.error(error)
        }
        let loader = CollateralLoader(cache: environment.caches.amdKDS)
        do {
            return try await loader.verifyWith(requests, evictOn: { error in
                (error as? VerifierError)?.rejectionCode == .crlOutsideValidity ? [0] : []
            }) { entries in
                let collateral = SNPCollateral(
                    crl: Data(entries[0].value), vcek: entries.count == 3 ? Data(entries[1].value) : nil,
                    chain: entries.count == 3 ? Data(entries[2].value) : nil)
                let now = UInt64(max(0, environment.clock.now().timeIntervalSince1970))
                return try await VerifierCall.run { try verifier.verifySNPReport(report: report, collateral: collateral, now: now) }
            }
        } catch {
            throw CollateralLoader.callerError(error)
        }
    }
}

struct SNPCollateralClient: Sendable {
    static let maxBodyBytes = 1 << 20
    static let service = "amd_kds"

    let environment: SDKEnvironment

    func requests(kdsURL: String, paths: SNPCollateralPaths) throws -> [CollateralRequest] {
        let vcek = paths.vcekPath ?? "", chain = paths.chainPath ?? ""
        guard !paths.crlPath.isEmpty, vcek.isEmpty == chain.isEmpty else { throw invalidPaths }
        var pieces = [("crl", paths.crlPath)]
        if !vcek.isEmpty { pieces += [("vcek", vcek), ("chain", chain)] }
        return try pieces.map { piece, path in
            // One leading slash keeps the path on the configured host.
            let text = kdsURL + path
            guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("#"), !path.contains("\\"),
                path.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7f }), !Self.hasDotSegment(path), let url = URL(string: text)
            else { throw invalidPaths }
            let downloads = self.downloads
            return CollateralRequest(key: text, preflight: {
                if let held = downloads.heldPastBudget(text, piece: piece) { throw held }
            }) { try await download(url, key: text, piece: piece) }
        }
    }

    static func hasDotSegment(_ path: String) -> Bool {
        let beforeQuery = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return beforeQuery.split(separator: "/", omittingEmptySubsequences: false).contains { segment in
            let plain = segment.replacingOccurrences(of: "%2e", with: ".", options: .caseInsensitive)
            return plain == "." || plain == ".."
        }
    }

    private var invalidPaths: CollateralUnavailable {
        CollateralUnavailable(reason: .invalid, service: Self.service, collateral: nil, cause: InvalidKDSPaths())
    }

    struct InvalidKDSPaths: Error, CustomStringConvertible { var description: String { "invalid AMD KDS paths" } }

    var downloads: ServiceDownloads {
        ServiceDownloads(
            service: Self.service, holds: environment.caches.amdKDSHolds, budget: environment.timeouts.amdKDS,
            maxBodyBytes: Self.maxBodyBytes, retry: .onceWithinBudget, purpose: .amdKDS, accepts: { $0 == 200 },
            transport: environment.transport, clock: environment.clock)
    }

    func download(_ url: URL, key: String, piece: String) async throws -> [UInt8] {
        let cache = environment.caches.amdKDS
        switch try await downloads.download(url, key: key, piece: piece, verified: { await cache.peek(key)?.value }) {
        case .response(let response): return [UInt8](response.body)
        case .verified(let bytes): return bytes
        }
    }
}
