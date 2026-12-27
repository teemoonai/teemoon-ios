import Foundation
import Testing

/// Files from this repository: the vendored SDK's upstream fixtures, the SEV-SNP package's captured fleet, and the
/// conformance vectors. Read in place, never copied.
enum Repo {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // NearAITrustTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // NearAITrust
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()

    static func data(_ path: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(path)) }

    static let sdk = "Vendor/nearai-inference-sdk-mobile/"
    static let snpFixtures = "Packages/SEVSNPVerifier/Tests/SEVSNPVerifierTests/Fixtures/"
}

enum SDKFixture {
    static let turinDetached = Repo.sdk + "verifier-fixtures/rs/src/dstack/fixtures/turin.scale"
    static let turinCRL = Repo.sdk + "verifier-fixtures/rs/src/dstack/fixtures/turin.crl"
    static let turinVCEK = Repo.sdk + "verifier-fixtures/rs/src/dstack/fixtures/turin-vcek.pem"
    static let turinASK = Repo.sdk + "verifier-fixtures/rs/src/snp/turin-ask.der"
    static let turinEmbedded = Repo.sdk + "test-fixtures/turin-with-chain.scale"
    static let tdxEnvelope = Repo.sdk + "test-fixtures/tdx-quote.scale"
    static let tdxCollateral = Repo.sdk + "verifier-fixtures/go/internal/dcap/testdata/tdx_quote_collateral.json"
    /// The SDK's own times for these fixtures (its Fixtures.swift).
    static let turinNow: UInt64 = 1_797_292_800
    static let tdxNow: UInt64 = 1_752_919_234
}

func unhex(_ text: String) -> Data {
    var out = Data()
    var chars = text.makeIterator()
    while let hi = chars.next(), let lo = chars.next() { out.append(UInt8(String([hi, lo]), radix: 16)!) }
    return out
}

/// DER of the first certificate in a PEM, as `SNPCollateralStore` keeps the ASK.
func der(fromPEM data: Data) throws -> Data {
    let text = String(decoding: data, as: UTF8.self)
    let begin = "-----BEGIN CERTIFICATE-----", end = "-----END CERTIFICATE-----"
    let from = try #require(text.range(of: begin))
    let to = try #require(text.range(of: end, range: from.upperBound..<text.endIndex))
    return try #require(Data(base64Encoded: text[from.upperBound..<to.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()))
}

struct QuoteVectors: Decodable {
    struct Measurements: Decodable { let mrConfigID: String; let reportData: String }
    struct Positive: Decodable {
        let quoteHex: String, nowSecs: UInt64, tcbStatus: String, dcapMrConfigIdHex: String, dcapReportDataHex: String
        let measurements: Measurements
    }
    struct Negative: Decodable { let quoteHex: String, nowSecs: UInt64, note: String, dcapOutcome: String }
    struct Vectors: Decodable { let quotes: [Positive]; let negatives: [Negative] }
    let vectors: Vectors

    static func load() throws -> Vectors { try JSONDecoder().decode(QuoteVectors.self, from: try Repo.data("conformance/quotes.json")).vectors }
}

struct CollateralVectors: Decodable {
    struct Vectors: Decodable { let quoteHex: String; let assembledCollateralFields: [String: String] }
    let vectors: Vectors

    /// The collateral JSON for the vectors' quote, field for field.
    static func json() throws -> (quoteHex: String, collateral: Data) {
        let v = try JSONDecoder().decode(CollateralVectors.self, from: try Repo.data("conformance/collateral.json")).vectors
        return (v.quoteHex, try JSONEncoder().encode(v.assembledCollateralFields))
    }
}
