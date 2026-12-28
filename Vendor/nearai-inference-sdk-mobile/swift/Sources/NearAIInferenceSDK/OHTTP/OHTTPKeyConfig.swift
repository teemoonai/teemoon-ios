// Ported from nearai/inference-sdk go/verification.go and go/ohttp.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum OHTTPKeyConfig {
    static func verify(_ attestation: OHTTPAttestation, signer: SigningIdentity) throws -> [UInt8] {
        if attestation.signingAlgorithm != .ed25519 || signer.signingAlgorithm != .ed25519 || !Hex.same(attestation.signingKey, signer.signingAddress) {
            throw NearAIError(.ohttpSignerMismatch)
        }
        guard let key = Hex.decode(attestation.signingKey), key.count == 32 else { throw NearAIError(.inputInvalid) }
        guard let config = Hex.decode(attestation.keyConfig) else { throw NearAIError(.ohttpSignatureInvalid) }
        guard let signature = Hex.decode(attestation.signature), signature.count == 64,
            Ed25519.verify(publicKey: key, message: config, signature: signature)
        else { throw NearAIError(.ohttpSignatureInvalid) }
        return config
    }

    struct Parsed {
        let keyID: UInt8
        let publicKey: [UInt8]
    }

    static func parse(_ config: [UInt8]) throws -> Parsed {
        let invalid = NearAIError(.ohttpKeyConfigInvalid)
        if config.count < 41 || config[1] != 0 || config[2] != 32 { throw invalid }
        let size = Int(config[35]) << 8 | Int(config[36])
        if size == 0 || size % 4 != 0 || config.count != 37 + size { throw invalid }
        var supported = false
        for i in stride(from: 37, to: config.count, by: 4) where Array(config[i..<(i + 4)]) == [0, 1, 0, 1] {
            supported = true
        }
        if !supported { throw invalid }
        return Parsed(keyID: config[0], publicKey: Array(config[3..<35]))
    }
}
