import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

/// HPKE (RFC 9180) base mode with X25519, HKDF-SHA256 and AES-128-GCM.
enum Hpke {
    static let kemID: UInt8 = 0x20
    static let kdfID: UInt8 = 0x01
    static let aeadID: UInt8 = 0x01
    private static let suite = HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_128)

    static func deriveSecretKey(ikm: [UInt8]) -> [UInt8] {
        precondition(ikm.count == 32, "HPKE seed size")
        let prefix = Array("HPKE-v1KEM".utf8) + [0, kemID]
        let prk = Hkdf.extract(salt: nil, ikm: prefix + Array("dkp_prk".utf8) + ikm)
        return Hkdf.expand(prk: prk, info: [0, 32] + prefix + Array("sk".utf8), length: 32)
    }

    struct Sender {
        let enc: [UInt8]
        private var sender: HPKE.Sender

        fileprivate init(_ sender: HPKE.Sender) {
            self.sender = sender
            enc = [UInt8](sender.encapsulatedKey)
        }

        mutating func seal(_ plaintext: [UInt8], aad: [UInt8]?) throws -> [UInt8] {
            [UInt8](try sender.seal(plaintext, authenticating: aad ?? []))
        }

        func export(context: [UInt8], length: Int) throws -> [UInt8] {
            try sender.exportSecret(context: context, outputByteCount: length).withUnsafeBytes { [UInt8]($0) }
        }
    }

    static func setupBaseSender(recipientPublicKey: [UInt8], info: [UInt8], entropy: any Entropy) throws -> Sender? {
        guard recipientPublicKey.count == X25519.size else { return nil }
        let recipient = RecipientKey(key: try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPublicKey))
        let ephemeral = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: deriveSecretKey(ikm: entropy.bytes(32)))
        do {
            return Sender(try EphemeralKey.$next.withValue(ephemeral) { try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: Data(info)) })
        } catch is NoSharedSecret {
            return nil
        }
    }

    private struct NoSharedSecret: Error {}

    private struct RecipientKey: HPKEDiffieHellmanPublicKey {
        typealias EphemeralPrivateKey = EphemeralKey
        let key: Curve25519.KeyAgreement.PublicKey

        init(key: Curve25519.KeyAgreement.PublicKey) { self.key = key }
        init<D: ContiguousBytes>(_ serialization: D, kem: HPKE.KEM) throws { key = try .init(serialization, kem: kem) }
        func hpkeRepresentation(kem: HPKE.KEM) throws -> Data { try key.hpkeRepresentation(kem: kem) }
    }

    private struct EphemeralKey: HPKEDiffieHellmanPrivateKeyGeneration {
        @TaskLocal static var next: Curve25519.KeyAgreement.PrivateKey?
        let key: Curve25519.KeyAgreement.PrivateKey

        init() { key = Self.next ?? .init() }
        var publicKey: RecipientKey { RecipientKey(key: key.publicKey) }

        // Platform libraries differ on low-order points, so check the result too.
        func sharedSecretFromKeyAgreement(with peer: RecipientKey) throws -> SharedSecret {
            guard let secret = try? key.sharedSecretFromKeyAgreement(with: peer.key), !secret.withUnsafeBytes({ Bytes.isAllZero32(Array($0)) }) else {
                throw NoSharedSecret()
            }
            return secret
        }
    }
}
