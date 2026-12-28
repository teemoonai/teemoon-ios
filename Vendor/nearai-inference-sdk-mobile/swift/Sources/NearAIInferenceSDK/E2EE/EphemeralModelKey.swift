// Ported from nearai/inference-sdk go/verification.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum EphemeralModelKey {
    static func binding(publicKey: [UInt8], model: String, algo: SigningAlgorithm) -> [UInt8] {
        let domain: [UInt8]
        switch algo {
        case .ecdsa: domain = Array("nearai-ephemeral-ecdsa-model-key-v1".utf8) + [0]
        case .ed25519: domain = Array("nearai-ephemeral-ed25519-model-key-v1".utf8) + [0]
        }
        let name = Array(model.utf8)
        let length = (0..<4).map { UInt8(truncatingIfNeeded: name.count >> (8 * (3 - $0))) }
        return Bytes.sha256(domain + publicKey + length + name + [0])
    }
}
