//
//  E2EEPeer.swift
//  teemoon
//
//  The model a near.ai request is sealed to. near.ai's shared SDK seals (E2EE v4) and opens; each request gets a client key
//  of its own.
//

import Foundation
import NearAITrust

struct E2EEPeer: Sendable {
    /// The model's Ed25519 key, lowercase hex.
    let modelPubKeyHex: String
    private let key: NearModelKey?

    /// Whom a request on `record` is sealed to: the key of the listed report that verified, and no other. nil: nobody. A
    /// record no check made (previews, tests) has a peer that seals nothing. Never build one from key bytes.
    init?(_ record: AttestationRecord) {
        guard let model = record.modelEd25519PubKey, model.count == 32 else { return nil }
        key = record.modelCheck.flatMap { NearModelKey($0, sealedKey: model) }
        if record.modelCheck != nil, key == nil { return nil }
        modelPubKeyHex = model.hexString
    }

    /// Tests name the key; the app only ever reads one off a record.
    init(testing key: NearModelKey) { self.key = key; modelPubKeyHex = key.publicKeyHex }

    /// `body`, a chat request, sealed whole for `url`. When this throws, nothing may be sent.
    func seal(_ body: Data, to url: URL) throws -> NearSealedChat {
        guard let key else { throw E2EEError.encryptionFailed }
        return try key.seal(body, to: url)
    }
}

enum E2EEError: Error, LocalizedError, Equatable {
    case invalidHex
    /// The reply is not the whole authenticated answer to this request. It is refused, not shown.
    case decryptionFailed
    /// A request that promised sealing could not be sealed. Nothing touched the wire; plaintext is never sent instead.
    case encryptionFailed

    var errorDescription: String? {
        switch self {
        case .invalidHex: "Invalid hex string"
        case .decryptionFailed: "Decryption failed"
        case .encryptionFailed: "Encryption failed — the request was not sent"
        }
    }
}

/// The expert view's line on the encryption node: which E2EE version the last sealed request used.
enum E2EEVersionCopy {
    static func version(sentWith headers: [String: String]?) -> String? {
        headers?.first { $0.key.caseInsensitiveCompare("X-Encryption-Version") == .orderedSame }?.value
    }

    /// Final wording (the maintainer in 2026-11-29, the maintainer's feature notes): 1.1.1's label · value style. A change is
    /// a new go.
    static func expertLine(version: String?) -> String? {
        version.map { "encryption · near.ai E2EE v\($0)" }
    }
}
