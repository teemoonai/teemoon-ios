// Ported from nearai/inference-sdk go/e2ee.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum E2EECipher {
    private static func invalidModelKey() -> NearAIError { failure(.e2eeModelPublicKeyInvalid) }

    static func deriveKey(shared: [UInt8], algo: SigningAlgorithm) -> [UInt8] {
        Hkdf.derive(ikm: shared, salt: nil, info: Array((algo.rawValue + "_encryption").utf8))
    }

    static func symmetricAEAD(_ algo: SigningAlgorithm, key: [UInt8]) throws -> any AEAD {
        if key.count != 32 { throw e2eeDecryptionFailed() }
        switch algo {
        case .ed25519: return try XChaCha20Poly1305(key: key)
        case .ecdsa: return try AESGCM(key: key)
        }
    }

    static func canonicalReplyKey(_ algo: SigningAlgorithm, _ replyPublic: String) throws -> (suite: UInt8, key: [UInt8]) {
        guard var key = Hex.decode(replyPublic) else { throw invalidModelKey() }
        switch algo {
        case .ecdsa:
            if key.count == 64 { key = [4] + key }
            guard key.count == 65, key[0] == 4, Secp256k1.parsePublicKey(key) != nil else { throw invalidModelKey() }
            return (1, key)
        case .ed25519:
            guard Ed25519.toMontgomery(publicKey: key) != nil else { throw invalidModelKey() }
            return (2, key)
        }
    }

    struct Sealed {
        let hex: String
        let sharedSecret: [UInt8]
    }

    static func encrypt(_ plaintext: [UInt8], key: E2EEModelKey, aad: [UInt8]?, entropy: any Entropy) throws -> Sealed {
        guard var pub = Hex.decode(key.publicKey) else { throw invalidModelKey() }
        let prefix: [UInt8]
        let shared: [UInt8]
        switch key.signingAlgorithm {
        case .ed25519:
            guard let target = Ed25519.toMontgomery(publicKey: pub) else { throw invalidModelKey() }
            let ephemeral = entropy.bytes(32)
            guard let agreed = X25519.agree(secret: ephemeral, peerPublic: target), let own = X25519.publicKey(secret: ephemeral) else {
                throw invalidModelKey()
            }
            shared = agreed
            prefix = own
        case .ecdsa:
            if pub.count == 64 { pub = [4] + pub }
            guard let target = Secp256k1.parsePublicKey(pub) else { throw invalidModelKey() }
            let ephemeral = Secp256k1.generateSecret(entropy)
            guard let agreed = Secp256k1.sharedSecret(secret: ephemeral, peer: target), let own = Secp256k1.publicKey(secret: ephemeral) else {
                throw invalidModelKey()
            }
            shared = agreed
            prefix = own.uncompressed
        }
        let aead = try symmetricAEAD(key.signingAlgorithm, key: deriveKey(shared: shared, algo: key.signingAlgorithm))
        let nonce = entropy.bytes(aead.nonceSize)
        return Sealed(hex: Hex.encode(prefix + nonce + (try aead.seal(nonce: nonce, plaintext: plaintext, aad: aad))), sharedSecret: shared)
    }

    struct Opened {
        let plaintext: [UInt8]
        let sharedSecret: [UInt8]
    }

    static func decrypt(_ text: String, key: E2EEKey, aad: [UInt8]?) throws -> Opened {
        if text.isEmpty { throw e2eeDecryptionFailed() }
        guard let raw = Hex.decode(text) else { throw e2eeDecryptionFailed() }
        let prefix = key.algo == .ecdsa ? 65 : 32
        let nonceSize = key.algo == .ecdsa ? 12 : 24
        if raw.count < prefix + nonceSize + aeadTagSize { throw e2eeDecryptionFailed() }
        let shared: [UInt8]
        switch key.algo {
        case .ed25519:
            guard let agreed = X25519.agree(secret: key.secret, peerPublic: Array(raw[0..<prefix])) else { throw e2eeDecryptionFailed() }
            shared = agreed
        case .ecdsa:
            guard raw[0] == 4, let pub = Secp256k1.parsePublicKey(Array(raw[0..<prefix])),
                let agreed = Secp256k1.sharedSecret(secret: key.secret, peer: pub)
            else { throw e2eeDecryptionFailed() }
            shared = agreed
        }
        let aead: any AEAD
        do {
            aead = try symmetricAEAD(key.algo, key: deriveKey(shared: shared, algo: key.algo))
        } catch {
            throw e2eeDecryptionFailed(error)
        }
        guard let plaintext = aead.open(nonce: Array(raw[prefix..<(prefix + nonceSize)]), ciphertext: Array(raw[(prefix + nonceSize)...]), aad: aad) else {
            throw e2eeDecryptionFailed()
        }
        return Opened(plaintext: plaintext, sharedSecret: shared)
    }

    static func decryptText(_ text: String, key: E2EEKey, aad: [UInt8]? = nil) throws -> String {
        if text.isEmpty { return "" }
        guard let plain = Utf8.decode(try decrypt(text, key: key, aad: aad).plaintext) else { throw e2eeDecryptionFailed() }
        return plain
    }

    static func encryptText(_ text: String, key: E2EEModelKey, aad: [UInt8]?, entropy: any Entropy) throws -> String {
        try encrypt(Array(text.utf8), key: key, aad: aad, entropy: entropy).hex
    }
}
