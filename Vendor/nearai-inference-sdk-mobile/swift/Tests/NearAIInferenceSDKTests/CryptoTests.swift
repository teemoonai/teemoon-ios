import Foundation
import Testing

@testable import NearAIInferenceSDK

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

@Suite struct PrimitivesTests {
    let vectors = fixture("verifier-fixtures/high-level/vectors/primitives.json") as! [String: Any]

    @Test func hexFollowsUpstreamsUnhex() {
        #expect(Hex.decode("0X00aBCd") == [0, 0xab, 0xcd])
        #expect(Hex.decode("0x01") == [1])
        for bad in ["", "0x", "0", "0g", "g0", "0x0", " 00", "00 ", "0x0x00", "+1", "００"] {
            #expect(Hex.decode(bad) == nil, "\(bad)")
        }
        #expect(Hex.encode([0, 0xab, 0xcd, 0xff]) == "00abcdff")
        #expect(Hex.same("0xAB", "ab"))
        #expect(!Hex.same("ab", "abab"))
        #expect(!Hex.same("", ""))
    }

    @Test func hkdfMatchesRfc5869() {
        let v = vectors.obj("hkdf_sha256")
        #expect(Hex.encode(Hkdf.derive(ikm: v.hex("ikm"), salt: v.hex("salt"), info: v.hex("info"), length: v.int("length"))) == v.str("okm"))
        #expect(Hkdf.extract(salt: nil, ikm: [1]) == Hkdf.extract(salt: [UInt8](repeating: 0, count: 32), ikm: [1]))
    }

    @Test func hChaCha20MatchesTheDraft() {
        let v = vectors.obj("hchacha20")
        #expect(Hex.encode(XChaCha20Poly1305.hChaCha20(key: v.hex("key"), nonce: v.hex("nonce"))) == v.str("output"))
    }

    @Test func xChaCha20Poly1305MatchesTheDraftAndRefusesEveryChangedByte() throws {
        let v = vectors.obj("xchacha20_poly1305")
        let aead = try XChaCha20Poly1305(key: v.hex("key"))
        let plaintext = utf8(v.str("plaintext"))
        let nonce = v.hex("nonce")
        let aad = v.hex("aad")
        let sealed = try aead.seal(nonce: nonce, plaintext: plaintext, aad: aad)
        #expect(Hex.encode(sealed) == v.str("sealed"))
        #expect(aead.open(nonce: nonce, ciphertext: sealed, aad: aad) == plaintext)
        for i in sealed.indices {
            var changed = sealed
            changed[i] ^= 1
            #expect(aead.open(nonce: nonce, ciphertext: changed, aad: aad) == nil, "byte \(i)")
        }
        #expect(aead.open(nonce: nonce, ciphertext: sealed, aad: nil) == nil)
        var n = nonce
        n[20] = 0
        #expect(aead.open(nonce: n, ciphertext: sealed, aad: aad) == nil)
        n = nonce
        n[3] = 0
        #expect(aead.open(nonce: n, ciphertext: sealed, aad: aad) == nil)
        #expect(aead.open(nonce: nonce, ciphertext: Array(sealed[0..<15]), aad: aad) == nil)
        var key = v.hex("key")
        key[0] = 0
        #expect(try XChaCha20Poly1305(key: key).open(nonce: nonce, ciphertext: sealed, aad: aad) == nil)
    }

    @Test func aesGcmRefusesChangedBytesAndShortInput() throws {
        let aead = try AESGCM(key: (0..<32).map { UInt8($0) })
        let nonce = [UInt8](repeating: 7, count: 12)
        let sealed = try aead.seal(nonce: nonce, plaintext: utf8("secret"), aad: utf8("aad"))
        #expect(sealed.count == 6 + 16)
        #expect(aead.open(nonce: nonce, ciphertext: sealed, aad: utf8("aad")) == utf8("secret"))
        for i in sealed.indices {
            var changed = sealed
            changed[i] ^= 0x80
            #expect(aead.open(nonce: nonce, ciphertext: changed, aad: utf8("aad")) == nil)
        }
        #expect(aead.open(nonce: nonce, ciphertext: sealed, aad: nil) == nil)
        #expect(aead.open(nonce: nonce, ciphertext: [UInt8](repeating: 0, count: 15), aad: nil) == nil)
    }

    @Test func hpkeMatchesRfc9180() throws {
        let v = vectors.obj("hpke_base_x25519_sha256_aes128gcm")
        let ikm = v.hex("ikm_e")
        var sender = try #require(try Hpke.setupBaseSender(recipientPublicKey: v.hex("pk_r"), info: v.hex("info"), entropy: FixedEntropy(ikm)))
        #expect(Hex.encode(sender.enc) == v.str("enc"))
        for s in v.list("seals") {
            #expect(Hex.encode(try sender.seal(v.hex("plaintext"), aad: s.hex("aad"))) == s.str("sealed"))
        }
        for e in v.list("exports") {
            #expect(Hex.encode(try sender.export(context: e.hex("context"), length: e.int("length"))) == e.str("value"))
        }
    }

    @Test func hpkeRefusesALowOrderRecipientKey() throws {
        let ones = ClosureEntropy { [UInt8](repeating: 1, count: $0) }
        #expect(try Hpke.setupBaseSender(recipientPublicKey: [UInt8](repeating: 0, count: 32), info: [], entropy: ones) == nil)
        #expect(try Hpke.setupBaseSender(recipientPublicKey: [1] + [UInt8](repeating: 0, count: 31), info: [], entropy: ones) == nil)
        #expect(try Hpke.setupBaseSender(recipientPublicKey: [UInt8](repeating: 0, count: 31), info: [], entropy: ones) == nil)
    }

    @Test func hpkeSendersMadeAtOnceEachUseTheirOwnEntropy() async throws {
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let suite = HPKE.Ciphersuite(kem: .Curve25519_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_128)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<200 {
                group.addTask {
                    let seed = [UInt8](repeating: UInt8(i), count: 32)
                    var sender = try #require(try Hpke.setupBaseSender(
                        recipientPublicKey: Array(recipient.publicKey.rawRepresentation), info: [1], entropy: i % 2 == 0 ? FixedEntropy(seed) : SystemEntropy()))
                    let expected = X25519.publicKey(secret: Hpke.deriveSecretKey(ikm: seed))
                    #expect((sender.enc == expected) == (i % 2 == 0))
                    var opener = try HPKE.Recipient(privateKey: recipient, ciphersuite: suite, info: Data([1]), encapsulatedKey: Data(sender.enc))
                    for n in 0..<3 {
                        let sealed = try sender.seal([UInt8(n)], aad: n == 1 ? [9] : nil)
                        #expect(try opener.open(sealed, authenticating: n == 1 ? [9] : []) == Data([UInt8(n)]))
                    }
                    #expect(try sender.export(context: [7], length: 16) == opener.exportSecret(context: [7], outputByteCount: 16).withUnsafeBytes { Array($0) })
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func keccak256IsTheOriginalKeccak() {
        for c in vectors.list("keccak256") {
            let input = utf8(String(repeating: c.str("ascii"), count: c.int("repeat")))
            #expect(Hex.encode(Keccak256.hash(input)) == c.str("hash"))
        }
    }

    @Test func ed25519KeysMapToX25519AsUpstreamsLibraryMapsThem() {
        let cases = vectors.obj("ed25519_to_x25519").list("cases")
        #expect(cases.contains { $0["x25519"] is NSNull })
        for c in cases {
            let expected = c["x25519"] as? String
            #expect(Ed25519.toMontgomery(publicKey: c.hex("ed25519")).map { Hex.encode($0) } == expected, "\(c.str("ed25519"))")
        }
        #expect(Ed25519.toMontgomery(publicKey: [UInt8](repeating: 0, count: 31)) == nil)
        #expect(Ed25519.toMontgomery(publicKey: [UInt8](repeating: 0, count: 33)) == nil)
    }

    @Test func fieldArithmeticRoundTrips() {
        let p: [UInt8] = [0xed] + [UInt8](repeating: 0xff, count: 30) + [0x7f]
        #expect(Fe25519(bytes: p).bytes == [UInt8](repeating: 0, count: 32))
        #expect(Fe25519(bytes: [0xee] + p[1...]).bytes == [1] + [UInt8](repeating: 0, count: 31))
        var raw: [UInt8] = []
        for i in 0..<32 { raw.append(i == 31 ? 0x55 : UInt8((i * 37 + 11) % 256)) }
        let x = Fe25519(bytes: raw)
        #expect(x * x.inverted() == .one)
        #expect((x - x).isZero)
        #expect((Fe25519.zero - .one).bytes == [0xec] + p[1...])
        #expect(Fe25519.zero.inverted().isZero)
        #expect(Fe25519(bytes: x.bytes) == x)
    }

    @Test func x25519RefusesAnAllZeroSharedSecret() {
        let secret = [UInt8](repeating: 9, count: 32)
        #expect(X25519.agree(secret: secret, peerPublic: [UInt8](repeating: 0, count: 32)) == nil)
        #expect(X25519.agree(secret: secret, peerPublic: [1] + [UInt8](repeating: 0, count: 31)) == nil)
        #expect(X25519.agree(secret: secret, peerPublic: [UInt8](repeating: 0, count: 31)) == nil)
        let alice = unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        let bobPublic = unhex("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
        #expect(X25519.publicKey(secret: alice).map { Hex.encode($0) } == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
        #expect(X25519.agree(secret: alice, peerPublic: bobPublic).map { Hex.encode($0) } == "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742")
    }

    @Test func ed25519VerifiesRfc8032AndRefusesChanges() {
        let seed = unhex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
        let pub = unhex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        let signature = unhex(
            "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        #expect(Ed25519.publicKey(seed: seed) == pub)
        #expect(Ed25519.verify(publicKey: pub, message: [0x72], signature: signature))
        #expect(!Ed25519.verify(publicKey: pub, message: [0x73], signature: signature))
        var changed = signature
        changed[0] ^= 1
        #expect(!Ed25519.verify(publicKey: pub, message: [0x72], signature: changed))
        #expect(!Ed25519.verify(publicKey: pub, message: [0x72], signature: Array(signature[0..<63])))
        #expect(!Ed25519.verify(publicKey: Array(pub[0..<31]), message: [0x72], signature: signature))
    }

    @Test func secp256k1ParsesOnlyPointsOnTheCurve() {
        let g = unhex("0479be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8")
        let one = [UInt8](repeating: 0, count: 31) + [1]
        #expect(Secp256k1.publicKey(secret: one)?.uncompressed == g)
        #expect(Secp256k1.parsePublicKey(g)?.uncompressed == g)
        #expect(Secp256k1.parsePublicKey([6] + g[1...])?.uncompressed == g)
        #expect(Secp256k1.parsePublicKey([7] + g[1...]) == nil)
        #expect(Secp256k1.parsePublicKey([5] + g[1...]) == nil)
        var offCurve = g
        offCurve[64] ^= 1
        #expect(Secp256k1.parsePublicKey(offCurve) == nil)
        #expect(Secp256k1.parsePublicKey(Array(g[0..<64])) == nil)
        #expect(Secp256k1.parsePublicKey([2] + g[1..<33]) == nil)
        #expect(Secp256k1.parsePublicKey([4] + [UInt8](repeating: 0, count: 64)) == nil)
        let p = unhex("fffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2f")
        #expect(Secp256k1.parsePublicKey([4] + p + g[33..<65]) == nil)
        #expect(Secp256k1.publicKey(secret: [UInt8](repeating: 0, count: 32)) == nil)
        #expect(Secp256k1.publicKey(secret: [UInt8](repeating: 0xff, count: 32)) == nil)
    }

    @Test func secp256k1SecretsAreDrawnUntilOneIsInRange() {
        let n = unhex("fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141")
        let two = [UInt8](repeating: 0, count: 31) + [2]
        let entropy = FixedEntropy([UInt8](repeating: 0, count: 32) + n + [UInt8](repeating: 0xff, count: 32) + two)
        #expect(Secp256k1.generateSecret(entropy) == two)
        #expect(entropy.used == 128)
    }

    @Test func secp256k1RecoveryRefusesComponentsOutOfRange() {
        let n = unhex("fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141")
        let one = [UInt8](repeating: 0, count: 31) + [1]
        let zero = [UInt8](repeating: 0, count: 32)
        let hash = [UInt8](repeating: 3, count: 32)
        #expect(Secp256k1.recover(r: one, s: one, oddY: false, hash: hash) != nil)
        #expect(Secp256k1.recover(r: zero, s: one, oddY: false, hash: hash) == nil)
        #expect(Secp256k1.recover(r: one, s: zero, oddY: false, hash: hash) == nil)
        #expect(Secp256k1.recover(r: n, s: one, oddY: false, hash: hash) == nil)
        #expect(Secp256k1.recover(r: one, s: n, oddY: false, hash: hash) == nil)
    }
}
