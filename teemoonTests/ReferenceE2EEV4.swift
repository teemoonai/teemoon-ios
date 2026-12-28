//
//  E2EEV4.swift
//  teemoon
//
//  near.ai E2EE v4 (inference-proxy docs/e2ee.md "Version 4"): the whole request JSON in one Padme-padded envelope,
//  replies keyed per run from the request's ECDH secret and bound to the request nonce, frame kind and chunk_seq.
//  Pinned by conformance/e2ee-v4.sdk.json. HTTPTransport sends it by default (E2EEVersionMemory).
//

import CryptoKit
import Foundation
@testable import teemoon

enum E2EEV4 {
    static let version = "4"
    static let requestDomain = Data("nearai-e2ee-request-v4".utf8)
    static let responseDomain = Data("nearai-e2ee-response-v4".utf8)
    static let responseKeyDomain = Data("nearai-e2ee-response-key-v4".utf8)
    static let chatPath = "/v1/chat/completions"
    static let requestBlock = 256
    static let responseBlock = 64

    enum FrameKind: UInt8 {
        case response = 1, streamEvent = 2, streamEnd = 3, streamAbort = 4
    }

    /// Padme bucket (the proxy's `padme_len`).
    static func padme(_ length: Int) -> Int {
        guard length > 1 else { return length }
        let e = Int.bitWidth - 1 - length.leadingZeroBitCount
        let s = Int.bitWidth - e.leadingZeroBitCount
        let z = e - s
        guard z > 0 else { return length }
        let mask = (1 << z) - 1
        return (length + mask) & ~mask
    }

    /// Padme bucket raised to at least one block and rounded up to a whole block.
    static func paddedLength(_ length: Int, block: Int) -> Int {
        let p = max(padme(length), block)
        return (p + block - 1) / block * block
    }

    /// ECDSA keys gain their `04`; Ed25519 keys are used as sent.
    static func canonicalReplyKey(_ key: Data, suite: E2EESuite) throws -> Data {
        var k = Data(key)
        switch suite {
        case .ed25519: guard k.count == 32 else { throw ReferenceE2EEError.invalidKeyLength }
        case .ecdsa:
            if k.count == 64 { k.insert(0x04, at: 0) }
            guard k.count == 65, k.first == 0x04 else { throw ReferenceE2EEError.invalidKeyLength }
        }
        return k
    }

    static func requestAAD(suite: E2EESuite, replyKey: Data, path: String, model: String, stream: Bool) -> Data {
        requestDomain + Data([suite.rawValue]) + replyKey + Data([0]) + Data(path.utf8) + Data([0]) + Data(model.utf8)
            + Data([0, stream ? 1 : 0])
    }

    static func responseKey(sharedSecret: Data, salt: Data, suite: E2EESuite, replyKey: Data,
                            requestNonce: Data) -> SymmetricKey {
        let info = responseKeyDomain + Data([suite.rawValue]) + replyKey + Data([0]) + requestNonce
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: sharedSecret), salt: salt, info: info,
                                      outputByteCount: 32)
    }

    static func responseAAD(suite: E2EESuite, replyKey: Data, requestNonce: Data, salt: Data, path: String,
                            stream: Bool, kind: FrameKind, seq: UInt64, isFinal: Bool) -> Data {
        var aad = responseDomain + Data([suite.rawValue]) + replyKey + Data([0]) + requestNonce + Data([0]) + salt
        aad += Data([0]) + Data(path.utf8) + Data([0, stream ? 1 : 0, 0, kind.rawValue, 0])
        aad += withUnsafeBytes(of: seq.bigEndian) { Data($0) }
        aad.append(isFinal ? 1 : 0)
        return aad
    }

    /// `0x04 ‖ unix_secs_u64 ‖ nonce_16 ‖ len_u32 ‖ json ‖ zeros` to the request bucket.
    static func requestFrame(inner: Data, unixSecs: UInt64, nonce: Data) throws -> Data {
        guard nonce.count == 16, !inner.isEmpty, let length = UInt32(exactly: inner.count) else {
            throw ReferenceE2EEError.encryptionFailed
        }
        var frame = Data([0x04])
        frame += withUnsafeBytes(of: unixSecs.bigEndian) { Data($0) }
        frame += nonce
        frame += withUnsafeBytes(of: length.bigEndian) { Data($0) }
        frame += inner
        frame += Data(count: paddedLength(frame.count, block: requestBlock) - frame.count)
        return frame
    }

    /// `len_u32 ‖ json ‖ zeros`, refused unless the length is the canonical bucket and every pad byte is zero.
    static func unpadResponseFrame(_ frame: Data) throws -> Data {
        let bytes = [UInt8](frame)
        guard bytes.count >= 4 else { throw E2EEV4Error.badFrame }
        let length = bytes[0..<4].reduce(0) { $0 << 8 | Int($1) }
        let end = 4 + length
        guard end <= bytes.count, bytes.count == paddedLength(end, block: responseBlock),
              bytes[end...].allSatisfy({ $0 == 0 }) else { throw E2EEV4Error.badFrame }
        return Data(bytes[4..<end])
    }

    /// Opens one reply blob `salt_16 ‖ nonce ‖ ciphertext+tag`. Returns the inner JSON bytes and the blob's salt.
    static func openBlob(_ blob: Data, session: E2EEV4Session, kind: FrameKind, seq: UInt64,
                         isFinal: Bool) throws -> (json: Data, salt: Data) {
        let nonceLength = session.suite == .ed25519 ? 24 : 12
        guard blob.count >= 16 + nonceLength + 16 else { throw E2EEV4Error.authenticationFailed }
        let b = Data(blob)
        let salt = b.prefix(16)
        let key = responseKey(sharedSecret: session.sharedSecret, salt: salt, suite: session.suite,
                              replyKey: session.replyKey, requestNonce: session.requestNonce)
        let aad = responseAAD(suite: session.suite, replyKey: session.replyKey, requestNonce: session.requestNonce,
                              salt: salt, path: session.path, stream: session.stream, kind: kind, seq: seq,
                              isFinal: isFinal)
        let frame: Data
        do {
            switch session.suite {
            case .ed25519:
                frame = try XChaChaPoly.open(XChaChaPoly.SealedBox(combined: b.dropFirst(16)), using: key,
                                             authenticating: aad)
            case .ecdsa:
                frame = try AES.GCM.open(AES.GCM.SealedBox(combined: b.dropFirst(16)), using: key, authenticating: aad)
            }
        } catch { throw E2EEV4Error.authenticationFailed }
        return (try unpadResponseFrame(frame), Data(salt))
    }
}

enum E2EEV4Error: Error, Equatable {
    case authenticationFailed
    case badFrame
    /// The outer JSON carried a key outside v4's plaintext metadata, or not exactly one ciphertext.
    case unexpectedOuter(String)
    case saltChanged
    case chunkCountMismatch(expected: UInt64, got: Int?)
    case afterEnd
    /// `[DONE]` or the end of the body without an authenticated `encrypted_end`.
    case truncated
    case aborted(type: String, code: String)
}

/// What one sealed v4 request needs kept to open its reply. Holds the ECDH secret: never log or persist it.
struct E2EEV4Session {
    let suite: E2EESuite
    let replyKey: Data
    let sharedSecret: Data
    let requestNonce: Data
    let path: String
    let stream: Bool
}

struct E2EEV4SealedRequest {
    let body: Data
    let headers: [String: String]
    let session: E2EEV4Session
}

extension E2EEV4 {
    /// Seals a whole chat body to the peer's model key. `inner.model` and `inner.stream` become the outer pair.
    /// `nonce`, `ephemeral` and `aeadNonce` are test seams; production passes nil and draws fresh ones.
    static func sealChat(_ inner: [String: Any], peer: ReferencePeer, now: Date = Date(), nonce: Data? = nil,
                         ephemeral: Curve25519.KeyAgreement.PrivateKey? = nil,
                         aeadNonce: XChaChaPoly.Nonce? = nil) throws -> E2EEV4SealedRequest {
        guard let model = inner["model"] as? String, !model.isEmpty else { throw ReferenceE2EEError.encryptionFailed }
        let stream: Bool
        switch inner["stream"] {
        case nil, is NSNull: stream = false
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): stream = n.boolValue
        default: throw ReferenceE2EEError.encryptionFailed
        }
        let requestNonce = try nonce ?? randomBytes(16)
        let innerBytes = try JSONSerialization.data(withJSONObject: inner, options: [.sortedKeys, .withoutEscapingSlashes])
        let frame = try requestFrame(inner: innerBytes, unixSecs: UInt64(max(0, now.timeIntervalSince1970)),
                                     nonce: requestNonce)
        let replyKey = peer.signingKey.publicKey.rawRepresentation
        let aad = requestAAD(suite: .ed25519, replyKey: replyKey, path: chatPath, model: model, stream: stream)

        let eph = ephemeral ?? Curve25519.KeyAgreement.PrivateKey()
        let shared = try eph.sharedSecretFromKeyAgreement(with: peer.modelX25519PubKey)
        let secret = shared.withUnsafeBytes { Data($0) }
        guard secret.contains(where: { $0 != 0 }) else { throw ReferenceE2EEError.lowOrderPublicKey }
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(),
                                                 sharedInfo: Data("ed25519_encryption".utf8), outputByteCount: 32)
        let box = try XChaChaPoly.seal(frame, using: key, nonce: aeadNonce, authenticating: aad)
        let blob = eph.publicKey.rawRepresentation + box.combined

        var outer: [String: Any] = ["model": model, "encrypted_request": blob.hexString]
        if inner["stream"] != nil, !(inner["stream"] is NSNull) { outer["stream"] = stream }
        let body = try JSONSerialization.data(withJSONObject: outer, options: [.sortedKeys, .withoutEscapingSlashes])
        let headers = [
            "X-Signing-Algo": "ed25519",
            "X-Client-Pub-Key": peer.clientPubKeyHex,
            "X-Model-Pub-Key": peer.modelPubKeyHex,
            "X-Encryption-Version": version,
        ]
        return E2EEV4SealedRequest(body: body, headers: headers, session: E2EEV4Session(
            suite: .ed25519, replyKey: replyKey, sharedSecret: secret, requestNonce: requestNonce, path: chatPath,
            stream: stream))
    }

    private static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw ReferenceE2EEError.encryptionFailed
        }
        return Data(bytes)
    }

    static let outerMetadataKeys: Set<String> = ["id", "object", "created", "model", "service_tier", "usage"]

    /// Exactly one of `ciphertextKeys` and nothing outside the metadata allowlist. Returns the ciphertext key and blob.
    static func ciphertext(in outer: [String: Any], allowed ciphertextKeys: [String]) throws -> (String, Data) {
        var found: [(String, Any)] = []
        for (key, value) in outer {
            if ciphertextKeys.contains(key) { found.append((key, value)); continue }
            guard outerMetadataKeys.contains(key) else { throw E2EEV4Error.unexpectedOuter(key) }
        }
        guard found.count == 1, let hex = found[0].1 as? String, !hex.isEmpty,
              let blob = try? Data(hexString: hex) else { throw E2EEV4Error.unexpectedOuter("ciphertext") }
        return (found[0].0, blob)
    }

    /// A non-streaming reply: only the sealed object counts; the outer plaintext fields are ignored.
    static func openResponse(_ outer: [String: Any], session: E2EEV4Session) throws -> [String: Any] {
        let (_, blob) = try ciphertext(in: outer, allowed: ["encrypted_response"])
        let (json, _) = try openBlob(blob, session: session, kind: .response, seq: 0, isFinal: true)
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw E2EEV4Error.badFrame
        }
        if let id = outer["id"], !(id is NSNull), (object["id"] as? String) != (id as? String) {
            throw E2EEV4Error.unexpectedOuter("id")
        }
        return object
    }
}

/// Opens one v4 SSE stream in order. Each frame's seq is the count so far (never read from the wire); the salt of
/// frame 0 is pinned. The stream is complete only after `encrypted_end` with the matching count. Never pass through
/// a plaintext chunk or an `event: error`.
final class E2EEV4StreamOpener {
    enum Frame {
        case event([String: Any])
        case end(chunkCount: UInt64)
    }

    let session: E2EEV4Session
    private(set) var nextSeq: UInt64 = 0
    private(set) var pinnedSalt: Data?
    private(set) var ended = false

    init(session: E2EEV4Session) { self.session = session }

    /// One `data:` payload (without the prefix). `[DONE]` is accepted only after the end frame.
    func open(data payload: String) throws -> Frame? {
        if payload == "[DONE]" {
            guard ended else { throw E2EEV4Error.truncated }
            return nil
        }
        guard !ended else { throw E2EEV4Error.afterEnd }
        guard let outer = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            throw E2EEV4Error.unexpectedOuter("sse")
        }
        let (field, blob) = try E2EEV4.ciphertext(in: outer, allowed: ["encrypted_event", "encrypted_end",
                                                                         "encrypted_abort"])
        let kind: E2EEV4.FrameKind = switch field {
        case "encrypted_event": .streamEvent
        case "encrypted_end": .streamEnd
        default: .streamAbort
        }
        let (json, salt) = try E2EEV4.openBlob(blob, session: session, kind: kind, seq: nextSeq,
                                               isFinal: kind != .streamEvent)
        if let pinnedSalt, pinnedSalt != salt { throw E2EEV4Error.saltChanged }
        pinnedSalt = pinnedSalt ?? salt
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw E2EEV4Error.badFrame
        }
        switch kind {
        case .streamEvent:
            nextSeq += 1
            return .event(object)
        case .streamEnd:
            let count = Self.count(object["chunk_count"])
            guard object.count == 1, count == Int(nextSeq) else {
                throw E2EEV4Error.chunkCountMismatch(expected: nextSeq, got: count)
            }
            ended = true
            return .end(chunkCount: nextSeq)
        default:
            let count = Self.count(object["chunk_count"])
            guard count == Int(nextSeq), let error = object["error"] as? [String: Any] else {
                throw E2EEV4Error.chunkCountMismatch(expected: nextSeq, got: count)
            }
            ended = true
            throw E2EEV4Error.aborted(type: error["type"] as? String ?? "?",
                                      code: error["code"].map { "\($0)" } ?? "?")
        }
    }

    /// Call at the end of the body: a stream that never sent `encrypted_end` is truncated.
    func finish() throws {
        guard ended else { throw E2EEV4Error.truncated }
    }

    private static func count(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue == n.doubleValue.rounded(), n.intValue >= 0 else { return nil }
        return n.intValue
    }
}
