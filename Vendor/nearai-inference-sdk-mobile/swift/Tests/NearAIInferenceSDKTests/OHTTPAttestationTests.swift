import Foundation
import Testing

@testable import NearAIInferenceSDK

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

struct NoTransport: HTTPTransport {
    struct Unexpected: Error {}
    func send(_ request: TransportRequest) async throws -> TransportResponse { throw Unexpected() }
    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw Unexpected() }
}

@Suite struct OHTTPKeyConfigTests {
    static func sign(seed: [UInt8], _ message: [UInt8]) -> [UInt8] {
        Array(try! Curve25519.Signing.PrivateKey(rawRepresentation: seed).signature(for: message))
    }

    let seed = (1...32).map { UInt8($0) }
    let config = utf8("config")

    var attestation: OHTTPAttestation {
        OHTTPAttestation(
            signingAlgorithm: .ed25519, signingKey: Hex.encode(Ed25519.publicKey(seed: seed)!), keyConfig: Hex.encode(config),
            signature: Hex.encode(Self.sign(seed: seed, config)))
    }

    var signer: SigningIdentity { SigningIdentity(signingAlgorithm: .ed25519, signingAddress: attestation.signingKey) }

    func with(_ change: (inout OHTTPAttestation) -> Void) -> OHTTPAttestation {
        var copy = attestation
        change(&copy)
        return copy
    }

    @Test func ohttpAttestation() throws {
        let attestation = self.attestation
        let signer = self.signer
        func ed(_ address: String) -> SigningIdentity { SigningIdentity(signingAlgorithm: .ed25519, signingAddress: address) }
        #expect(try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(attestation).bytes == Data(config))
        #expect(try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.signingKey = "0X" + attestation.signingKey.uppercased() }).bytes == Data(config))
        expectCode(.ohttpSignatureInvalid) { _ = try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.keyConfig = "0000" }).bytes }
        expectCode(.ohttpSignatureInvalid) { _ = try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.signature = String(repeating: "00", count: 64) }).bytes }
        expectCode(.ohttpSignerMismatch) { _ = try VerifiedAttestation.forTest(signer: ed(String(repeating: "22", count: 32))).verifyOHTTPKeyConfig(attestation).bytes }
        expectCode(.ohttpSignerMismatch) { _ = try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.signingAlgorithm = .ecdsa }).bytes }
        expectCode(.ohttpSignerMismatch) { _ = try VerifiedAttestation.forTest(signer: SigningIdentity(signingAlgorithm: .ecdsa, signingAddress: attestation.signingKey)).verifyOHTTPKeyConfig(attestation).bytes }
        expectCode(.ohttpSignerMismatch) { _ = try VerifiedAttestation.forTest(signer: ed("")).verifyOHTTPKeyConfig(with { $0.signingKey = "" }).bytes }
        expectCode(.ohttpSignerMismatch) { _ = try VerifiedAttestation.forTest(signer: ed("zz")).verifyOHTTPKeyConfig(with { $0.signingKey = "zz" }).bytes }
        expectCode(.inputInvalid) { _ = try VerifiedAttestation.forTest(signer: ed("aa")).verifyOHTTPKeyConfig(with { $0.signingKey = "aa" }).bytes }
        for bad in ["", "zz", "00", String(repeating: "00", count: 63), String(repeating: "00", count: 65), attestation.signature + "00"] {
            expectCode(.ohttpSignatureInvalid, bad) { _ = try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.signature = bad }).bytes }
        }
        for bad in ["", "zz", "0"] {
            expectCode(.ohttpSignatureInvalid, bad) { _ = try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.keyConfig = bad }).bytes }
        }
        let forged = Self.sign(seed: [UInt8](repeating: 9, count: 32), config)
        expectCode(.ohttpSignatureInvalid) { _ = try VerifiedAttestation.forTest(signer: signer).verifyOHTTPKeyConfig(with { $0.signature = Hex.encode(forged) }).bytes }
    }

    @Test func keyConfigurationShape() throws {
        let key = [UInt8](repeating: 7, count: 32)
        let prefix: [UInt8] = [1, 0, 32] + key
        let good = prefix + [0, 4, 0, 1, 0, 1]
        func make(_ config: [UInt8], _ url: String = "https://gateway.test") throws -> OHTTPTransport {
            try OHTTPTransport(keyConfig: VerifiedOHTTPKeyConfig(bytes: Data(config)), baseURL: URL(string: url)!, base: NoTransport())
        }
        #expect(try make(good, "https://gateway.test/v1").relayURL == "https://gateway.test/ohttp")
        _ = try make(prefix + [0, 8, 0, 1, 0, 3, 0, 1, 0, 1])
        var otherKEM = good
        otherKEM[1] = 1
        var p256 = good
        p256[2] = 16
        let bad: [[UInt8]] = [
            [], Array(good[0..<40]),
            otherKEM,
            p256,
            prefix + [0, 0],
            prefix + [0, 3, 0, 1, 0],
            good + [0],
            prefix + [0, 8, 0, 1, 0, 1],
            prefix + [0, 4, 0, 1, 0, 2],
            prefix + [0, 4, 0, 2, 0, 1],
            prefix + [0, 8, 0, 0, 1, 0, 1, 0, 0, 0],
        ]
        for (i, config) in bad.enumerated() { expectCode(.ohttpKeyConfigInvalid, "config \(i)") { _ = try make(config) } }
        for url in ["gateway.test", "ftp://gateway.test", "https://user@gateway.test", "https://user:pw@gateway.test", "/v1", "https:///v1"] {
            expectCode(.apiInvalidInput, url) { _ = try make(good, url) }
        }
    }
}
