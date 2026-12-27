import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

enum X25519 {
    static let size = 32

    static func publicKey(secret: [UInt8]) -> [UInt8]? {
        guard secret.count == size else { return nil }
        do {
            return Array(try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret).publicKey.rawRepresentation)
        } catch {
            return nil
        }
    }

    // Platform libraries differ on low-order points, so check the result too.
    static func agree(secret: [UInt8], peerPublic: [UInt8]) -> [UInt8]? {
        guard secret.count == size, peerPublic.count == size else { return nil }
        do {
            let own = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret)
            let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublic)
            let shared = try own.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes { Array($0) }
            return shared.count == size && !Bytes.isAllZero32(shared) ? shared : nil
        } catch {
            return nil
        }
    }
}

enum Ed25519 {
    static let publicKeySize = 32
    static let signatureSize = 64

    static func publicKey(seed: [UInt8]) -> [UInt8]? {
        guard seed.count == 32 else { return nil }
        do {
            return Array(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation)
        } catch {
            return nil
        }
    }

    static func verify(publicKey: [UInt8], message: [UInt8], signature: [UInt8]) -> Bool {
        guard publicKey.count == publicKeySize, signature.count == signatureSize else { return false }
        do {
            return try Curve25519.Signing.PublicKey(rawRepresentation: publicKey).isValidSignature(signature, for: message)
        } catch {
            return false
        }
    }

    static func x25519Secret(seed: [UInt8]) -> [UInt8] {
        var secret = Array(Bytes.sha512(seed)[0..<32])
        secret[0] &= 248
        secret[31] = (secret[31] & 127) | 64
        return secret
    }

    static func toMontgomery(publicKey: [UInt8]) -> [UInt8]? {
        guard publicKey.count == publicKeySize else { return nil }
        var le = publicKey
        le[31] &= 127
        let y = Fe25519(bytes: le)
        let yy = y * y
        let u = yy - .one
        let v = Fe25519.d * yy + .one
        if v.isZero { return nil }
        let xx = u * v.inverted()
        let isSquare = xx.isZero || xx.pow(Fe25519.halfPMinusOne) == .one
        if !isSquare { return nil }
        let denominator = Fe25519.one - y
        let montgomery = denominator.isZero ? Fe25519.zero : (Fe25519.one + y) * denominator.inverted()
        return montgomery.bytes
    }
}

struct Fe25519: Equatable {
    private var l: (UInt64, UInt64, UInt64, UInt64, UInt64)
    private static let mask: UInt64 = (1 << 51) - 1

    static let zero = Fe25519(small: 0)
    static let one = Fe25519(small: 1)
    static let d = (Fe25519.zero - Fe25519(small: 121665)) * Fe25519(small: 121666).inverted()
    private static let pMinusTwo: [UInt8] = [0xeb] + [UInt8](repeating: 0xff, count: 30) + [0x7f]
    static let halfPMinusOne: [UInt8] = [0xf6] + [UInt8](repeating: 0xff, count: 30) + [0x3f]

    init(small: UInt64) { l = (small, 0, 0, 0, 0) }

    init(bytes b: [UInt8]) {
        precondition(b.count == 32)
        func load(_ at: Int) -> UInt64 {
            var v: UInt64 = 0
            for i in 0..<8 where at + i < 32 { v |= UInt64(b[at + i]) << (8 * UInt64(i)) }
            return v
        }
        l = (
            load(0) & Self.mask, (load(6) >> 3) & Self.mask, (load(12) >> 6) & Self.mask, (load(19) >> 1) & Self.mask,
            (load(24) >> 12) & Self.mask
        )
    }

    private mutating func carry() {
        for _ in 0..<2 {
            l.1 += l.0 >> 51; l.0 &= Self.mask
            l.2 += l.1 >> 51; l.1 &= Self.mask
            l.3 += l.2 >> 51; l.2 &= Self.mask
            l.4 += l.3 >> 51; l.3 &= Self.mask
            l.0 += 19 * (l.4 >> 51); l.4 &= Self.mask
        }
    }

    private func reduced() -> Fe25519 {
        var r = self
        r.carry()
        r.carry()
        var q = (r.l.0 + 19) >> 51
        q = (r.l.1 + q) >> 51
        q = (r.l.2 + q) >> 51
        q = (r.l.3 + q) >> 51
        q = (r.l.4 + q) >> 51
        r.l.0 += 19 * q
        r.l.1 += r.l.0 >> 51; r.l.0 &= Self.mask
        r.l.2 += r.l.1 >> 51; r.l.1 &= Self.mask
        r.l.3 += r.l.2 >> 51; r.l.2 &= Self.mask
        r.l.4 += r.l.3 >> 51; r.l.3 &= Self.mask
        r.l.4 &= Self.mask
        return r
    }

    var bytes: [UInt8] {
        let r = reduced().l
        var out = [UInt8](repeating: 0, count: 32)
        var acc = UInt128(r.0) | UInt128(r.1) << 51 | UInt128(r.2 & ((1 << 26) - 1)) << 102
        for i in 0..<16 {
            out[i] = UInt8(truncatingIfNeeded: acc)
            acc >>= 8
        }
        var high = UInt128(r.2 >> 26) | UInt128(r.3) << 25 | UInt128(r.4) << 76
        for i in 16..<32 {
            out[i] = UInt8(truncatingIfNeeded: high)
            high >>= 8
        }
        return out
    }

    var isZero: Bool { bytes.allSatisfy { $0 == 0 } }

    static func == (a: Fe25519, b: Fe25519) -> Bool { a.bytes == b.bytes }

    static func + (a: Fe25519, b: Fe25519) -> Fe25519 {
        var r = a
        r.l = (a.l.0 + b.l.0, a.l.1 + b.l.1, a.l.2 + b.l.2, a.l.3 + b.l.3, a.l.4 + b.l.4)
        r.carry()
        return r
    }

    static func - (a: Fe25519, b: Fe25519) -> Fe25519 {
        var r = a
        r.l = (
            a.l.0 + 0xFFFFFFFFFFFDA - b.l.0, a.l.1 + 0xFFFFFFFFFFFFE - b.l.1, a.l.2 + 0xFFFFFFFFFFFFE - b.l.2,
            a.l.3 + 0xFFFFFFFFFFFFE - b.l.3, a.l.4 + 0xFFFFFFFFFFFFE - b.l.4
        )
        r.carry()
        return r
    }

    static func * (a: Fe25519, b: Fe25519) -> Fe25519 {
        func m(_ x: UInt64, _ y: UInt64) -> UInt128 { UInt128(x) * UInt128(y) }
        let (a0, a1, a2, a3, a4) = a.l
        let (b0, b1, b2, b3, b4) = b.l
        let b1x = b1 * 19, b2x = b2 * 19, b3x = b3 * 19, b4x = b4 * 19
        var r0 = m(a0, b0) + m(a1, b4x) + m(a2, b3x) + m(a3, b2x) + m(a4, b1x)
        var r1 = m(a0, b1) + m(a1, b0) + m(a2, b4x) + m(a3, b3x) + m(a4, b2x)
        var r2 = m(a0, b2) + m(a1, b1) + m(a2, b0) + m(a3, b4x) + m(a4, b3x)
        var r3 = m(a0, b3) + m(a1, b2) + m(a2, b1) + m(a3, b0) + m(a4, b4x)
        var r4 = m(a0, b4) + m(a1, b3) + m(a2, b2) + m(a3, b1) + m(a4, b0)
        let mask = UInt128(Self.mask)
        r1 += r0 >> 51; r0 &= mask
        r2 += r1 >> 51; r1 &= mask
        r3 += r2 >> 51; r2 &= mask
        r4 += r3 >> 51; r3 &= mask
        r0 += 19 * (r4 >> 51); r4 &= mask
        r1 += r0 >> 51; r0 &= mask
        var r = Fe25519(small: 0)
        r.l = (UInt64(r0), UInt64(r1), UInt64(r2), UInt64(r3), UInt64(r4))
        r.carry()
        return r
    }

    func pow(_ exponent: [UInt8]) -> Fe25519 {
        var result = Fe25519.one
        for byte in exponent.reversed() {
            for bit in (0..<8).reversed() {
                result = result * result
                if (byte >> UInt8(bit)) & 1 == 1 { result = result * self }
            }
        }
        return result
    }

    func inverted() -> Fe25519 { pow(Self.pMinusTwo) }
}
