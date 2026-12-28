import Foundation
internal import libsecp256k1

enum Secp256k1 {
    private nonisolated(unsafe) static let context: OpaquePointer = {
        guard let c = secp256k1_context_create(UInt32(SECP256K1_CONTEXT_NONE)) else {
            fatalError("libsecp256k1 could not create a context")
        }
        guard secp256k1_context_randomize(c, SystemEntropy().bytes(32)) == 1 else {
            fatalError("libsecp256k1 could not randomize its context")
        }
        return c
    }()

    struct PublicKey: Sendable, Equatable {
        let uncompressed: [UInt8]
    }

    private static func serialize(_ key: inout secp256k1_pubkey) -> PublicKey? {
        var out = [UInt8](repeating: 0, count: 65)
        var length = 65
        guard secp256k1_ec_pubkey_serialize(context, &out, &length, &key, UInt32(SECP256K1_EC_UNCOMPRESSED)) == 1, length == 65 else {
            return nil
        }
        return PublicKey(uncompressed: out)
    }

    private static func load(_ key: PublicKey) -> secp256k1_pubkey? {
        var parsed = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_parse(context, &parsed, key.uncompressed, key.uncompressed.count) == 1 else { return nil }
        return parsed
    }

    static func parsePublicKey(_ bytes: [UInt8]) -> PublicKey? {
        guard bytes.count == 65, bytes[0] == 4 || bytes[0] == 6 || bytes[0] == 7 else { return nil }
        var parsed = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_parse(context, &parsed, bytes, bytes.count) == 1 else { return nil }
        return serialize(&parsed)
    }

    private static func validSecret(_ secret: [UInt8]) -> Bool {
        secret.count == 32 && secp256k1_ec_seckey_verify(context, secret) == 1
    }

    static func generateSecret(_ entropy: any Entropy) -> [UInt8] {
        while true {
            let candidate = entropy.bytes(32)
            if validSecret(candidate) { return candidate }
        }
    }

    static func publicKey(secret: [UInt8]) -> PublicKey? {
        guard validSecret(secret) else { return nil }
        var key = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_create(context, &key, secret) == 1 else { return nil }
        return serialize(&key)
    }

    static func sharedSecret(secret: [UInt8], peer: PublicKey) -> [UInt8]? {
        guard validSecret(secret), var point = load(peer) else { return nil }
        var out = [UInt8](repeating: 0, count: 32)
        let copyX: secp256k1_ecdh_hash_function = { output, x32, _, _ in
            guard let output, let x32 else { return 0 }
            output.update(from: x32, count: 32)
            return 1
        }
        guard secp256k1_ecdh(context, &out, &point, secret, copyX, nil) == 1 else { return nil }
        return out
    }

    static func recover(r: [UInt8], s: [UInt8], oddY: Bool, hash: [UInt8]) -> PublicKey? {
        guard r.count == 32, s.count == 32, hash.count == 32 else { return nil }
        var signature = secp256k1_ecdsa_recoverable_signature()
        guard secp256k1_ecdsa_recoverable_signature_parse_compact(context, &signature, r + s, oddY ? 1 : 0) == 1 else { return nil }
        var key = secp256k1_pubkey()
        guard secp256k1_ecdsa_recover(context, &key, &signature, hash) == 1 else { return nil }
        return serialize(&key)
    }
}

/// The original padding, not SHA3-256.
enum Keccak256 {
    private static let roundConstants: [UInt64] = [
        0x0000_0000_0000_0001, 0x0000_0000_0000_8082, 0x8000_0000_0000_808a, 0x8000_0000_8000_8000,
        0x0000_0000_0000_808b, 0x0000_0000_8000_0001, 0x8000_0000_8000_8081, 0x8000_0000_0000_8009,
        0x0000_0000_0000_008a, 0x0000_0000_0000_0088, 0x0000_0000_8000_8009, 0x0000_0000_8000_000a,
        0x0000_0000_8000_808b, 0x8000_0000_0000_008b, 0x8000_0000_0000_8089, 0x8000_0000_0000_8003,
        0x8000_0000_0000_8002, 0x8000_0000_0000_0080, 0x0000_0000_0000_800a, 0x8000_0000_8000_000a,
        0x8000_0000_8000_8081, 0x8000_0000_0000_8080, 0x0000_0000_8000_0001, 0x8000_0000_8000_8008,
    ]
    private static let rotations: [UInt64] = [1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14, 27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44]
    private static let lanes: [Int] = [10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1]

    private static func permute(_ a: inout [UInt64]) {
        var c = [UInt64](repeating: 0, count: 5)
        for round in 0..<24 {
            for x in 0..<5 { c[x] = a[x] ^ a[x + 5] ^ a[x + 10] ^ a[x + 15] ^ a[x + 20] }
            for x in 0..<5 {
                let d = c[(x + 4) % 5] ^ (c[(x + 1) % 5] << 1 | c[(x + 1) % 5] >> 63)
                for y in stride(from: 0, to: 25, by: 5) { a[x + y] ^= d }
            }
            var current = a[1]
            for i in 0..<24 {
                let j = lanes[i]
                let next = a[j]
                a[j] = current << rotations[i] | current >> (64 - rotations[i])
                current = next
            }
            for y in stride(from: 0, to: 25, by: 5) {
                for x in 0..<5 { c[x] = a[y + x] }
                for x in 0..<5 { a[y + x] = c[x] ^ (~c[(x + 1) % 5] & c[(x + 2) % 5]) }
            }
            a[0] ^= roundConstants[round]
        }
    }

    static func hash(_ input: [UInt8]) -> [UInt8] {
        let rate = 136
        var padded = input
        padded.append(0x01)
        while padded.count % rate != 0 { padded.append(0) }
        padded[padded.count - 1] |= 0x80
        var state = [UInt64](repeating: 0, count: 25)
        for block in stride(from: 0, to: padded.count, by: rate) {
            for i in 0..<(rate / 8) {
                var lane: UInt64 = 0
                for j in 0..<8 { lane |= UInt64(padded[block + 8 * i + j]) << (8 * UInt64(j)) }
                state[i] ^= lane
            }
            permute(&state)
        }
        var out: [UInt8] = []
        for i in 0..<4 {
            for j in 0..<8 { out.append(UInt8(truncatingIfNeeded: state[i] >> (8 * UInt64(j)))) }
        }
        return out
    }
}
