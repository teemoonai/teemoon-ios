import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

enum Hkdf {
    private static let hashLength = 32

    static func extract(salt: [UInt8]?, ikm: [UInt8]) -> [UInt8] {
        HKDF<SHA256>.extract(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt).withUnsafeBytes { Array($0) }
    }

    static func expand(prk: [UInt8], info: [UInt8], length: Int) -> [UInt8] {
        precondition(length >= 0 && length <= 255 * hashLength, "HKDF output too long")
        if length == 0 { return [] }
        return HKDF<SHA256>.expand(pseudoRandomKey: prk, info: info, outputByteCount: length).withUnsafeBytes { Array($0) }
    }

    static func derive(ikm: [UInt8], salt: [UInt8]?, info: [UInt8], length: Int = 32) -> [UInt8] {
        expand(prk: extract(salt: salt, ikm: ikm), info: info, length: length)
    }
}
