import Foundation
import Testing

@testable import NearAIVerifier

enum Repo {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static func bytes(_ path: String) -> [UInt8] {
        do {
            return [UInt8](try Data(contentsOf: root.appendingPathComponent(path)))
        } catch {
            fatalError("missing fixture \(path): \(error)")
        }
    }

    static func text(_ path: String) -> String {
        String(decoding: bytes(path), as: UTF8.self)
    }

    static func hexFile(_ path: String) -> String { hex(bytes(path)) }
}

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
}

enum Fixture {
    static let snpModule = "wasm/snp-tdx-verifier.wasm"
    static let dcapModule = "wasm/dcap.wasm"

    static let turinDetached = "verifier-fixtures/rs/src/dstack/fixtures/turin.scale"
    static let turinCRL = "verifier-fixtures/rs/src/dstack/fixtures/turin.crl"
    static let turinVCEK = "verifier-fixtures/rs/src/dstack/fixtures/turin-vcek.pem"
    static let turinASK = "verifier-fixtures/rs/src/snp/turin-ask.der"
    static let turinEmbedded = "test-fixtures/turin-with-chain.scale"
    static let customSNP = "test-fixtures/custom-snp.scale"
    static let milan = "test-fixtures/milan.scale"
    static let tdxEnvelope = "test-fixtures/tdx-quote.scale"
    static let encryptedPPIDQuote = "test-fixtures/tdx-quote-encrypted-ppid"

    static let tdxQuote = "verifier-fixtures/go/internal/dcap/testdata/tdx_quote"
    static let tdxCollateral = "verifier-fixtures/go/internal/dcap/testdata/tdx_quote_collateral.json"
    static let tdxBaseline = "verifier-fixtures/go/internal/dcap/testdata/native_verified_report.json"

    static let deploymentVector = "verifier-fixtures/derived/tdx-runtime-events-v2.json"

    static let turinNow: UInt64 = 1_797_292_800
    static let turinCRLNextUpdate: UInt64 = 1_799_456_400

    static let tdxNow: UInt64 = 1_752_919_234
    static let tdxIssued: UInt64 = 1_751_328_000
    static let tdxLate: UInt64 = 1_798_761_600

    static func snpVerifier(limits: VerifierLimits = .init()) throws -> SNPTDXVerifier {
        try SNPTDXVerifier(limits: limits)
    }

    static func dcapVerifier(limits: VerifierLimits = .init()) throws -> DCAPVerifier {
        try DCAPVerifier(limits: limits)
    }

    static func tdxCollateralValue() throws -> QuoteCollateralV3 {
        try JSONDecoder().decode(QuoteCollateralV3.self, from: Data(Repo.bytes(tdxCollateral)))
    }

    static func detachedCollateral() -> SNPCollateral {
        SNPCollateral(crl: Data(Repo.bytes(turinCRL)), vcek: Data(Repo.bytes(turinVCEK)), chain: Data(Repo.bytes(turinASK)))
    }
}

extension SNPTDXVerifier {
    func report(attestation: String) throws -> SNPReport {
        try #require(try prepare(attestation: attestation).snpReport, "not an SEV-SNP attestation")
    }

    func verifyAttestation(
        attestation: String, collateral: SNPCollateral, now: UInt64, policy: TCBPolicy = TCBPolicy()
    ) throws -> HardwareClaims {
        try verifySNPReport(report: try report(attestation: attestation), collateral: collateral, now: now, policy: policy)
    }
}

func failure<T>(
    _ body: () throws -> T, sourceLocation: SourceLocation = #_sourceLocation
) -> VerifierError? {
    do {
        _ = try body()
        Issue.record("expected a rejection, got a result", sourceLocation: sourceLocation)
        return nil
    } catch let error as VerifierError {
        return error
    } catch {
        Issue.record("expected a VerifierError, got \(error)", sourceLocation: sourceLocation)
        return nil
    }
}

func rejectionMessage(_ error: VerifierError?) -> String? {
    if case .rejected(let message) = error { return message }
    return nil
}
