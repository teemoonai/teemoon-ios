// Ported from nearai/inference-sdk go/e2ee.go and go/types.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// The end-to-end encryption wire protocol version.
public enum E2EEVersion: Int, Sendable, CaseIterable {
    case v3 = 3
    case v4 = 4
}

/// Ephemeral mode asks the enclave for a key of its own for each attestation.
public enum E2EEKeyMode: String, Sendable, CaseIterable {
    case ephemeral
}

/// A model public key to encrypt for. Take it from a verified attestation.
public struct E2EEModelKey: Sendable {
    public let signingAlgorithm: SigningAlgorithm
    public let publicKey: String

    init(signingAlgorithm: SigningAlgorithm, publicKey: String) {
        self.signingAlgorithm = signingAlgorithm
        self.publicKey = publicKey
    }
}

func failure(_ code: ErrorCode, cause: (any Error)? = nil) -> NearAIError { NearAIError(code, cause: cause) }

func e2eeDecryptionFailed(_ cause: (any Error)? = nil) -> NearAIError { failure(.e2eeDecryptionFailed, cause: cause) }

struct E2EEKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let algo: SigningAlgorithm
    let `public`: String
    let secret: [UInt8]

    var description: String { "E2EEKey(\(algo.rawValue))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    static func generate(_ algo: SigningAlgorithm, entropy: any Entropy) throws -> E2EEKey {
        switch algo {
        case .ecdsa:
            let secret = Secp256k1.generateSecret(entropy)
            guard let key = Secp256k1.publicKey(secret: secret) else { throw CryptoUsageError(reason: "secp256k1 key generation") }
            return E2EEKey(algo: algo, public: Hex.encode(key.uncompressed[1...]), secret: secret)
        case .ed25519:
            let seed = entropy.bytes(32)
            guard let key = Ed25519.publicKey(seed: seed) else { throw CryptoUsageError(reason: "Ed25519 key generation") }
            return E2EEKey(algo: algo, public: Hex.encode(key), secret: Ed25519.x25519Secret(seed: seed))
        }
    }
}
