import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import NearAITrust

/// An Ed25519 key a test signs receipts with.
struct Curve25519Key {
    private let key = Curve25519.Signing.PrivateKey()
    var publicHex: String { lowerHex(key.publicKey.rawRepresentation) }
    func sign(_ text: String) throws -> String { lowerHex(try key.signature(for: Data(text.utf8))) }
}
