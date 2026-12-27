//
//  Signatures.swift
//  SEVSNPVerifier
//
//  The two signature schemes in an AMD chain: RSASSA-PSS (SHA-384, MGF1-SHA-384, 48-byte salt) on the certificates
//  and ECDSA P-384 on the report. The platform's own crypto does the math; nothing is implemented here.
//

import Foundation
@testable import SEVSNPVerifier
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Security)
import Security
#else
import _CryptoExtras
#endif

enum AMDSignature {
    /// The two AlgorithmIdentifier encodings AMD signs certificates with: rsassaPss, sha384, mgf1 with sha384, salt
    /// length 48, the trailer field written out (ARK, ASK) or left at its default (VCEK). Anything else is refused, so
    /// the parameters never need interpreting.
    static let rsaPSSSHA384Encodings: [[UInt8]] = [pss(explicitTrailer: true), pss(explicitTrailer: false)]

    private static func pss(explicitTrailer: Bool) -> [UInt8] {
        let sha384: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x05, 0x00]
        let mgf1: [UInt8] = [0x30, 0x1A, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x08] + sha384
        var parameters: [UInt8] = [0xA0, 0x0F] + sha384 + [0xA1, 0x1C] + mgf1 + [0xA2, 0x03, 0x02, 0x01, 0x30]
        if explicitTrailer { parameters += [0xA3, 0x03, 0x02, 0x01, 0x01] }
        let body: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0A, 0x30, UInt8(parameters.count)] + parameters
        return [0x30, UInt8(body.count)] + body
    }

    static func rsaPSSSHA384IsValid(signature: [UInt8], message: [UInt8], pkcs1PublicKey: [UInt8]) -> Bool {
        #if canImport(Security)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(Data(pkcs1PublicKey) as CFData, attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(key, .rsaSignatureMessagePSSSHA384, Data(message) as CFData, Data(signature) as CFData, nil)
        #else
        guard let key = try? _RSA.Signing.PublicKey(derRepresentation: Data(pkcs1PublicKey)) else { return false }
        return key.isValidSignature(_RSA.Signing.RSASignature(rawRepresentation: Data(signature)),
                                    for: SHA384.hash(data: Data(message)), padding: .PSS)
        #endif
    }

    /// `rs` is r ‖ s, 48 bytes each, big-endian; `point` the uncompressed public key.
    static func ecdsaP384SHA384IsValid(rs: [UInt8], message: [UInt8], point: [UInt8]) -> Bool {
        guard let key = try? P384.Signing.PublicKey(x963Representation: Data(point)),
              let signature = try? P384.Signing.ECDSASignature(rawRepresentation: Data(rs)) else { return false }
        return key.isValidSignature(signature, for: Data(message))
    }
}
