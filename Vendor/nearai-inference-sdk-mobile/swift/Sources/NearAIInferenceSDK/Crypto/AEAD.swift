import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

protocol AEAD: Sendable {
    var nonceSize: Int { get }
    func seal(nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]?) throws -> [UInt8]
    func open(nonce: [UInt8], ciphertext: [UInt8], aad: [UInt8]?) -> [UInt8]?
}

let aeadTagSize = 16

struct CryptoUsageError: Error, Sendable { let reason: String }

struct AESGCM: AEAD {
    private let key: SymmetricKey
    let nonceSize = 12

    init(key: [UInt8]) throws {
        guard key.count == 16 || key.count == 32 else { throw CryptoUsageError(reason: "AES key size") }
        self.key = SymmetricKey(data: key)
    }

    func seal(nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]?) throws -> [UInt8] {
        guard nonce.count == nonceSize else { throw CryptoUsageError(reason: "AES-GCM nonce size") }
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad ?? [])
        return Array(box.ciphertext) + Array(box.tag)
    }

    func open(nonce: [UInt8], ciphertext: [UInt8], aad: [UInt8]?) -> [UInt8]? {
        guard nonce.count == nonceSize, ciphertext.count >= aeadTagSize else { return nil }
        let split = ciphertext.count - aeadTagSize
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext[..<split], tag: ciphertext[split...])
            return Array(try AES.GCM.open(box, using: key, authenticating: aad ?? []))
        } catch {
            return nil
        }
    }
}

struct XChaCha20Poly1305: AEAD {
    private let key: [UInt8]
    let nonceSize = 24

    init(key: [UInt8]) throws {
        guard key.count == 32 else { throw CryptoUsageError(reason: "XChaCha20 key size") }
        self.key = key
    }

    private func inner(_ nonce: [UInt8]) -> (SymmetricKey, [UInt8]) {
        let subkey = Self.hChaCha20(key: key, nonce: Array(nonce[0..<16]))
        return (SymmetricKey(data: subkey), [0, 0, 0, 0] + nonce[16..<24])
    }

    func seal(nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]?) throws -> [UInt8] {
        guard nonce.count == nonceSize else { throw CryptoUsageError(reason: "XChaCha20 nonce size") }
        let (subkey, n) = inner(nonce)
        let box = try ChaChaPoly.seal(plaintext, using: subkey, nonce: ChaChaPoly.Nonce(data: n), authenticating: aad ?? [])
        return Array(box.ciphertext) + Array(box.tag)
    }

    func open(nonce: [UInt8], ciphertext: [UInt8], aad: [UInt8]?) -> [UInt8]? {
        guard nonce.count == nonceSize, ciphertext.count >= aeadTagSize else { return nil }
        let (subkey, n) = inner(nonce)
        let split = ciphertext.count - aeadTagSize
        do {
            let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: n), ciphertext: ciphertext[..<split], tag: ciphertext[split...])
            return Array(try ChaChaPoly.open(box, using: subkey, authenticating: aad ?? []))
        } catch {
            return nil
        }
    }

    private static func le32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }

    private static func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 { v << n | v >> (32 - n) }

    static func hChaCha20(key: [UInt8], nonce: [UInt8]) -> [UInt8] {
        precondition(key.count == 32 && nonce.count == 16, "HChaCha20 sizes")
        var s = [UInt32](repeating: 0, count: 16)
        s[0] = 0x6170_7865
        s[1] = 0x3320_646e
        s[2] = 0x7962_2d32
        s[3] = 0x6b20_6574
        for i in 0..<8 { s[4 + i] = le32(key, 4 * i) }
        for i in 0..<4 { s[12 + i] = le32(nonce, 4 * i) }
        func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            s[a] &+= s[b]; s[d] = rotl(s[d] ^ s[a], 16)
            s[c] &+= s[d]; s[b] = rotl(s[b] ^ s[c], 12)
            s[a] &+= s[b]; s[d] = rotl(s[d] ^ s[a], 8)
            s[c] &+= s[d]; s[b] = rotl(s[b] ^ s[c], 7)
        }
        for _ in 0..<10 {
            quarter(0, 4, 8, 12); quarter(1, 5, 9, 13); quarter(2, 6, 10, 14); quarter(3, 7, 11, 15)
            quarter(0, 5, 10, 15); quarter(1, 6, 11, 12); quarter(2, 7, 8, 13); quarter(3, 4, 9, 14)
        }
        var out: [UInt8] = []
        for word in [s[0], s[1], s[2], s[3], s[12], s[13], s[14], s[15]] {
            for j in 0..<4 { out.append(UInt8(truncatingIfNeeded: word >> (8 * UInt32(j)))) }
        }
        return out
    }
}
