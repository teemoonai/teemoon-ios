//
//  ReferencePeer.swift
//  teemoon
//
//  The client/model key pair for near.ai E2EE. v4 (E2EEV4.swift, the default) seals the whole request JSON in one
//  envelope and keys replies per run from the request's ECDH secret; v3 (E2EEV3.swift, kept for a server that
//  answers only v3) seals field by field, binding each to its label and the reply key, with empty AAD on replies.
//
//  Envelope (E2EEEnvelope):
//    1. Ephemeral X25519 ECDH → shared secret
//    2. HKDF-SHA256(shared, info: "ed25519_encryption") → 32-byte key
//    3. XChaCha20-Poly1305 (see XChaChaPoly.swift), AAD = the v3 field AAD for a v3 request field; v4 builds its own
//    4. Wire format: ephemeral_pub (32) || nonce (24) || ciphertext+tag
//
//  Ed25519→X25519 conversion (Ed25519ToX25519 + Fe) uses GF(2^255-19)
//  arithmetic ported from TweetNaCl (public domain, tweetnacl.cr.yp.to);
//  `pubKeyConversion_matchesCryptoKit` cross-checks it against CryptoKit.
//

import CryptoKit
import Foundation
@testable import teemoon

// MARK: - E2EE peer

/// The client's key material paired with one model's public identity —
/// everything needed to encrypt requests to, and decrypt responses from,
/// a specific attested model.
final class ReferencePeer: @unchecked Sendable {
    /// Client Ed25519 signing key (public key goes in X-Client-Pub-Key header).
    let signingKey: Curve25519.Signing.PrivateKey
    /// Client X25519 key derived from the Ed25519 seed (used to decrypt responses).
    let agreementKey: Curve25519.KeyAgreement.PrivateKey
    /// Model's X25519 public key (converted from Ed25519).
    let modelX25519PubKey: Curve25519.KeyAgreement.PublicKey
    /// The v3 request AAD over this peer's reply key: the key in X-Client-Pub-Key.
    let requestAAD: E2EERequestAAD

    /// Ed25519 public key hex for the X-Client-Pub-Key header.
    var clientPubKeyHex: String {
        signingKey.publicKey.rawRepresentation.hexString
    }

    /// Model's Ed25519 public key hex for the X-Model-Pub-Key header.
    let modelPubKeyHex: String

    /// TEST SEAM: a fixed ephemeral key and nonce for the field at a JSON pointer (conformance/e2ee-v3.json).
    /// nil, or a nil answer, draws fresh ones. Production never passes it.
    typealias FieldSeal = (String) -> (Curve25519.KeyAgreement.PrivateKey, XChaChaPoly.Nonce)?

    init(modelEd25519PubKey: Data, clientSigningKey: Curve25519.Signing.PrivateKey = .init()) throws {
        self.signingKey = clientSigningKey
        self.agreementKey = try Ed25519ToX25519.privateKey(
            seed: signingKey.rawRepresentation
        )
        self.modelX25519PubKey = try Ed25519ToX25519.publicKey(edPub: modelEd25519PubKey)
        self.modelPubKeyHex = modelEd25519PubKey.hexString
        self.requestAAD = try E2EERequestAAD(suite: .ed25519, replyPublicKey: clientSigningKey.publicKey.rawRepresentation)
    }

    /// TEST SEAM (internal): a peer around a raw X25519 model key, BYPASSING
    /// the conversion guard above. Exists so the exploit suite can pin the
    /// layer below the guard — ECDH against a low-order key must throw
    /// mid-seal with nothing touching the wire — even though `publicKey(edPub:)`
    /// now refuses to build such a peer at all.
    init(bypassingConversionWith modelKey: Curve25519.KeyAgreement.PublicKey,
         modelPubKeyHex: String) throws {
        self.signingKey = Curve25519.Signing.PrivateKey()
        self.agreementKey = try Ed25519ToX25519.privateKey(
            seed: signingKey.rawRepresentation
        )
        self.modelX25519PubKey = modelKey
        self.modelPubKeyHex = modelPubKeyHex
        self.requestAAD = try E2EERequestAAD(suite: .ed25519, replyPublicKey: signingKey.publicKey.rawRepresentation)
    }

    /// The v3 HTTP headers (`X-Encrypt-All-Fields` is v3 only). v4 sends its own set from `E2EEV4.sealChat`
    /// (`X-Encryption-Version: 4`, no field flags). Never compute a version from a server answer.
    var headers: [String: String] {
        [
            "X-Signing-Algo": "ed25519",
            "X-Client-Pub-Key": clientPubKeyHex,
            "X-Model-Pub-Key": modelPubKeyHex,
            "X-Encryption-Version": E2EEV3.version,
            "X-Encrypt-All-Fields": "true",
            "X-No-Aliasing": "true",
        ]
    }

    /// Seals one request field for the model under its v3 label. Returns hex-encoded wire format.
    func encrypt(_ plaintext: String, field label: E2EEFieldLabel) throws -> String {
        try E2EEEnvelope.sealRequestField(Data(plaintext.utf8), to: modelX25519PubKey,
                                          aad: requestAAD.field(label)).hexString
    }

    /// Decrypts one reply field (empty AAD). Strictness lives in `E2EEReplyOpener`.
    func decrypt(_ hex: String) throws -> String {
        let data = try Data(hexString: hex)
        let decrypted = try E2EEEnvelope.open(wireFormat: data, privateKey: agreementKey)
        guard let text = String(data: decrypted, encoding: .utf8) else {
            throw ReferenceE2EEError.invalidUTF8
        }
        return text
    }

    /// Seals every request field the v3 table names (docs/E2EE_V3.md), each under its own label. A protected field of
    /// a type with no sealed form throws: never send it in the clear. "" and null go as they are.
    /// Returns `body` unchanged when it is not a chat body; the transport refuses that (nothing sealed, nothing sent).
    func encryptRequestBody(_ body: Data, sealing seam: FieldSeal? = nil) throws -> Data {
        guard var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]]
        else { return body }

        func seal(_ text: String, _ label: E2EEFieldLabel, at pointer: String) throws -> String {
            let fixed = seam?(pointer)
            return try E2EEEnvelope.sealRequestField(Data(text.utf8), to: modelX25519PubKey, aad: requestAAD.field(label),
                                                     ephemeral: fixed?.0, nonce: fixed?.1).hexString
        }
        func sealJSON(_ value: Any, _ label: E2EEFieldLabel, at pointer: String) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: value,
                                                  options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
            return try seal(String(decoding: data, as: UTF8.self), label, at: pointer)
        }
        func sealString(_ object: inout [String: Any], _ key: String, _ label: E2EEFieldLabel, at path: String) throws {
            switch object[key] {
            case nil, is NSNull: return
            case let text as String: if !text.isEmpty { object[key] = try seal(text, label, at: "\(path)/\(key)") }
            default: throw ReferenceE2EEError.unsealableContent
            }
        }
        func objectField(_ object: [String: Any], _ key: String) throws -> [String: Any]? {
            switch object[key] {
            case nil, is NSNull: return nil
            case let o as [String: Any]: return o
            default: throw ReferenceE2EEError.unsealableContent
            }
        }
        func sealFunction(_ fn: [String: Any], name: E2EEFieldLabel, arguments: E2EEFieldLabel?,
                          at path: String) throws -> [String: Any] {
            var f = fn
            try sealString(&f, "name", name, at: path)
            if let arguments { try sealString(&f, "arguments", arguments, at: path) }
            return f
        }

        json["messages"] = try messages.enumerated().map { i, msg -> [String: Any] in
            let path = "/messages/\(i)"
            var m = msg
            switch msg["content"] {
            case let text as String:
                if !text.isEmpty { m["content"] = try seal(text, .messagesContent, at: "\(path)/content") }
            case let parts as [Any]:
                // Text and image parts are serialized whole and sealed as one string.
                m["content"] = try sealJSON(parts, .messagesContent, at: "\(path)/content")
            case nil, is NSNull:
                break
            default:
                throw ReferenceE2EEError.unsealableContent
            }
            try sealString(&m, "reasoning_content", .messagesReasoningContent, at: path)
            try sealString(&m, "reasoning", .messagesReasoning, at: path)
            try sealString(&m, "name", .messagesName, at: path)
            try sealString(&m, "refusal", .messagesRefusal, at: path)
            if var audio = try objectField(msg, "audio") {
                try sealString(&audio, "data", .messagesAudioData, at: "\(path)/audio")
                m["audio"] = audio
            }
            switch msg["tool_calls"] {
            case nil, is NSNull: break
            case let calls as [Any]:
                m["tool_calls"] = try calls.enumerated().map { j, raw -> [String: Any] in
                    guard var call = raw as? [String: Any] else { throw ReferenceE2EEError.unsealableContent }
                    if let fn = try objectField(call, "function") {
                        call["function"] = try sealFunction(fn, name: .toolCallName, arguments: .toolCallArguments,
                                                            at: "\(path)/tool_calls/\(j)/function")
                    }
                    return call
                }
            default: throw ReferenceE2EEError.unsealableContent
            }
            if let fn = try objectField(msg, "function_call") {
                m["function_call"] = try sealFunction(fn, name: .messageFunctionCallName,
                                                      arguments: .messageFunctionCallArguments, at: "\(path)/function_call")
            }
            return m
        }

        // Tool definitions: name, description, and the parameters schema serialized whole (key-by-key would leave
        // its shape readable, which is most of what it discloses).
        switch json["tools"] {
        case nil, is NSNull: break
        case let tools as [Any]:
            json["tools"] = try tools.enumerated().map { i, raw -> [String: Any] in
                guard var tool = raw as? [String: Any] else { throw ReferenceE2EEError.unsealableContent }
                if var fn = try objectField(tool, "function") {
                    let path = "/tools/\(i)/function"
                    try sealString(&fn, "name", .toolName, at: path)
                    try sealString(&fn, "description", .toolDescription, at: path)
                    if let parameters = fn["parameters"], !(parameters is NSNull) {
                        fn["parameters"] = try sealJSON(parameters, .toolParameters, at: "\(path)/parameters")
                    }
                    tool["function"] = fn
                }
                return tool
            }
        default: throw ReferenceE2EEError.unsealableContent
        }

        // A named choice (an object); "auto"/"none" strings stay as they are.
        if var choice = json["tool_choice"] as? [String: Any], let fn = try objectField(choice, "function") {
            choice["function"] = try sealFunction(fn, name: .toolChoiceName, arguments: nil, at: "/tool_choice/function")
            json["tool_choice"] = choice
        }
        // The legacy named function choice: its name only.
        if let fn = json["function_call"] as? [String: Any] {
            json["function_call"] = try sealFunction(fn, name: .functionCallName, arguments: nil, at: "/function_call")
        }

        return try JSONSerialization.data(withJSONObject: json)
    }
}

enum ReferenceE2EEError: Error, LocalizedError, Equatable {
    case invalidHex
    case invalidUTF8
    case invalidKeyLength
    case decryptionFailed
    /// An Ed25519→X25519 conversion produced a small-order/degenerate point.
    /// Fail-closed at construction: no peer exists, so no send is possible
    /// under the E2EE promise.
    case lowOrderPublicKey
    /// A request that promised sealing could not be encrypted. Fail-closed:
    /// the transport throws this BEFORE anything touches the wire — plaintext
    /// is never sent as a fallback under an E2EE promise.
    case encryptionFailed
    /// A message `content` that is neither a string, an array of parts nor null: there is no
    /// sealed form for it, so the request is not sent.
    case unsealableContent
    /// A v3 request field was about to be sealed without the v3 field AAD (the v2 path). Nothing is sent.
    case missingRequestAAD
    /// A protected reply container of the wrong type (v3 strictness). The reply is refused, not shown.
    case malformedReply(String)

    var errorDescription: String? {
        switch self {
        case .invalidHex: "Invalid hex string"
        case .lowOrderPublicKey: "Model public key converts to a low-order point"
        case .invalidUTF8: "Decrypted data is not valid UTF-8"
        case .invalidKeyLength: "Invalid key length (expected 32 bytes)"
        case .decryptionFailed: "Decryption failed"
        case .encryptionFailed: "Encryption failed — the request was not sent"
        case .unsealableContent: "A message could not be sealed — the request was not sent"
        case .missingRequestAAD: "A request field had no v3 binding — the request was not sent"
        case .malformedReply(let path): "The encrypted answer is malformed at \(path)"
        }
    }
}


// MARK: - E2EE envelope (wire format)

/// The near.ai wire envelope: ephemeral-key hybrid encryption around
/// XChaChaPoly. `ephemeral_pub (32) || nonce (24) || ciphertext+tag`.
enum E2EEEnvelope {

    /// No AAD: the reply side's envelope (tests seal model replies with it). Never use it for a request field:
    /// a request field goes through `sealRequestField`, which refuses to seal without the v3 field AAD.
    static func seal(plaintext: Data, recipientPubKey: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        try seal(plaintext, to: recipientPubKey, aad: Data(), ephemeral: nil, nonce: nil)
    }

    /// One v3 request field. `aad` must be a v3 field AAD (domain ‖ suite ‖ reply key ‖ 0x00 ‖ a label);
    /// anything else — empty, the request prefix alone, another domain — throws before anything is sealed.
    static func sealRequestField(_ plaintext: Data, to recipient: Curve25519.KeyAgreement.PublicKey, aad: Data,
                                 ephemeral: Curve25519.KeyAgreement.PrivateKey? = nil,
                                 nonce: XChaChaPoly.Nonce? = nil) throws -> Data {
        guard isV3FieldAAD(aad) else { throw ReferenceE2EEError.missingRequestAAD }
        return try seal(plaintext, to: recipient, aad: aad, ephemeral: ephemeral, nonce: nonce)
    }

    static func isV3FieldAAD(_ aad: Data) -> Bool {
        let bytes = [UInt8](aad), domain = E2EEV3.domain.count
        guard bytes.count > domain, aad.starts(with: E2EEV3.domain) else { return false }
        let keyLength: Int
        switch E2EESuite(rawValue: bytes[domain]) {
        case .ed25519: keyLength = 32
        case .ecdsa: keyLength = 65
        case nil: return false
        }
        let separator = domain + 1 + keyLength
        return bytes.count > separator + 1 && bytes[separator] == 0
    }

    private static func seal(_ plaintext: Data, to recipient: Curve25519.KeyAgreement.PublicKey, aad: Data,
                             ephemeral: Curve25519.KeyAgreement.PrivateKey?, nonce: XChaChaPoly.Nonce?) throws -> Data {
        let ephemeral = ephemeral ?? Curve25519.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let key = deriveKey(from: shared)

        // XChaChaPoly.seal draws its nonce from the system CSPRNG and throws
        // on RNG failure — a predictable nonce is unrepresentable.
        let box = try XChaChaPoly.seal(plaintext, using: key, nonce: nonce, authenticating: aad)

        return ephemeral.publicKey.rawRepresentation + box.combined
    }

    /// `aad` empty for a reply; a request field opens only under its own v3 field AAD.
    static func open(wireFormat data: Data, privateKey: Curve25519.KeyAgreement.PrivateKey,
                     authenticating aad: Data = Data()) throws -> Data {
        guard data.count >= 32 + 24 + 16 else { throw ReferenceE2EEError.decryptionFailed }
        let ephPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: data.prefix(32))
        let box = try XChaChaPoly.SealedBox(combined: data.dropFirst(32))

        let shared = try privateKey.sharedSecretFromKeyAgreement(with: ephPub)
        let key = deriveKey(from: shared)
        do {
            return try XChaChaPoly.open(box, using: key, authenticating: aad)
        } catch {
            throw ReferenceE2EEError.decryptionFailed
        }
    }

    private static func deriveKey(from shared: SharedSecret) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: Data("ed25519_encryption".utf8),
            outputByteCount: 32
        )
    }
}

// MARK: - Ed25519 → X25519 key conversion

enum Ed25519ToX25519 {

    /// Converts an Ed25519 seed to an X25519 private key via SHA-512 + clamping
    /// (RFC 8032 §5.1.5 scalar derivation).
    static func privateKey(seed: Data) throws -> Curve25519.KeyAgreement.PrivateKey {
        let hash = SHA512.hash(data: seed)
        var h = Array(hash.prefix(32))
        h[0] &= 248
        h[31] &= 127
        h[31] |= 64
        return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(h))
    }

    /// Converts an Ed25519 public key to X25519 via the birational map
    /// u = (1+y)/(1-y) mod p (RFC 7748 §4.1).
    static func publicKey(edPub: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        guard edPub.count == 32 else { throw ReferenceE2EEError.invalidKeyLength }
        var bytes = Array(edPub)
        bytes[31] &= 0x7f  // clear sign bit → y coordinate

        let y = Fe.unpack(bytes)
        let num = Fe.add(Fe.one, y)
        let den = Fe.sub(Fe.one, y)
        let u = Data(Fe.pack(Fe.mul(num, Fe.invert(den))))

        // Small-order / degenerate results are REJECTED here, explicitly.
        // ECDH against any of these yields an all-zero or attacker-fixed
        // shared secret; CryptoKit would throw later at key agreement, but a
        // peer must fail to EXIST rather than fail to seal. `pack()` reduces
        // mod p, so only the canonical encodings below can ever appear.
        guard !Self.lowOrderUHex.contains(u.hexString.lowercased()) else {
            throw ReferenceE2EEError.lowOrderPublicKey
        }
        return try Curve25519.KeyAgreement.PublicKey(rawRepresentation: u)
    }

    /// Canonical low-order X25519 u-coordinates (libsodium's blocklist,
    /// canonical-encoding subset): u = 0, u = 1, the two order-8 points,
    /// and p − 1 (order 2).
    private static let lowOrderUHex: Set<String> = [
        "0000000000000000000000000000000000000000000000000000000000000000",
        "0100000000000000000000000000000000000000000000000000000000000000",
        "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
        "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
        "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
    ]
}

// MARK: - GF(2^255-19) Field Arithmetic

/// Minimal field arithmetic for Ed25519→X25519 public key conversion.
/// Ported from TweetNaCl's 16×Int64-limb representation (public domain,
/// tweetnacl.cr.yp.to): unpack25519/pack25519/A/Z/M/inv25519/car25519.
private enum Fe {
    typealias Element = [Int64]

    static let zero: Element = .init(repeating: 0, count: 16)
    static let one: Element = {
        var a = zero; a[0] = 1; return a
    }()

    static func unpack(_ n: [UInt8]) -> Element {
        var o = zero
        for i in 0..<16 { o[i] = Int64(n[2*i]) | (Int64(n[2*i+1]) << 8) }
        o[15] &= 0x7fff
        return o
    }

    static func pack(_ n: Element) -> [UInt8] {
        var t = n
        carry(&t); carry(&t); carry(&t)
        for _ in 0..<2 {
            var m = zero
            m[0] = t[0] - 0xffed
            for i in 1..<15 {
                m[i] = t[i] - 0xffff - ((m[i-1] >> 16) & 1)
                m[i-1] &= 0xffff
            }
            m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1)
            let b = (m[15] >> 16) & 1
            m[14] &= 0xffff
            for i in 0..<16 { t[i] = t[i] &* b &+ m[i] &* (1 &- b) }
        }
        var o = [UInt8](repeating: 0, count: 32)
        for i in 0..<16 {
            o[2*i]   = UInt8(truncatingIfNeeded: t[i])
            o[2*i+1] = UInt8(truncatingIfNeeded: t[i] >> 8)
        }
        return o
    }

    static func add(_ a: Element, _ b: Element) -> Element {
        (0..<16).map { a[$0] + b[$0] }
    }

    static func sub(_ a: Element, _ b: Element) -> Element {
        (0..<16).map { a[$0] - b[$0] }
    }

    static func mul(_ a: Element, _ b: Element) -> Element {
        var t = [Int64](repeating: 0, count: 31)
        for i in 0..<16 { for j in 0..<16 { t[i+j] &+= a[i] &* b[j] } }
        for i in stride(from: 30, through: 16, by: -1) { t[i-16] &+= 38 &* t[i] }
        var o = Array(t[0..<16])
        carry(&o); carry(&o)
        return o
    }

    /// a^(p-2) mod p via square-and-multiply. p-2 = 2^255-21, bits 2 and 4 are zero.
    static func invert(_ a: Element) -> Element {
        var c = a
        for i in stride(from: 253, through: 0, by: -1) {
            c = mul(c, c)
            if i != 2 && i != 4 { c = mul(c, a) }
        }
        return c
    }

    private static func carry(_ o: inout Element) {
        for i in 0..<16 {
            o[i] += (1 << 16)
            let c = o[i] >> 16
            o[i] -= c << 16
            if i < 15 { o[i+1] += c - 1 } else { o[0] += 38 * (c - 1) }
        }
    }
}
