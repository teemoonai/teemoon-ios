import Foundation
import NearAIInferenceSDK

/// The model a request is sealed to: the key of a report that verified. The SDK gives one only from a
/// `VerifiedAttestation`, so nothing here can seal to a key no check vouched for: not a saved one, not one read off the
/// wire. Never add a way to make one from bytes.
public struct NearModelKey: Sendable {
    private let key: E2EEModelKey
    /// The Ed25519 key a sealed request names, lowercase hex.
    public let publicKeyHex: String

    /// nil unless `check` passed and its key is `sealedKey`, the one the record names. A key a request can't be sealed to
    /// (a low-order point) makes none either: no peer exists for it.
    public init?(_ check: NearReportCheck, sealedKey: Data) {
        guard let key = try? check.verified?.e2eeModelKey(), key.signingAlgorithm == .ed25519, key.publicKey.lowercased() == lowerHex(sealedKey) else { return nil }
        self.init(key)
    }

    /// Internal: only a test names a key the SDK did not take from a verified report.
    init?(_ key: E2EEModelKey) {
        self.key = key
        publicKeyHex = key.publicKey.lowercased()
        guard (try? seal(Data(#"{"model":"-","messages":[]}"#.utf8), to: URL(string: "https://localhost/v1/chat/completions")!)) != nil else { return nil }
    }

    /// `body`, a chat completions request to `url`, sealed as E2EE v4 with a fresh client key and nonce. Its model must be
    /// the attested id. When this throws, nothing may be sent.
    public func seal(_ body: Data, to url: URL) throws -> NearSealedChat {
        let request = try TransportRequest(method: "POST", url: url, body: body, purpose: .inference)
        return try NearSealedChat(PreparedE2EEChatRequest(request: request, key: key, version: .v4))
    }
}

/// One sealed request and the only thing that opens its reply. Serves one request.
public struct NearSealedChat: Sendable {
    /// The bytes to send, and what a receipt is over.
    public let body: Data
    /// What goes beside the caller's own headers: the version, the two keys, no aliasing.
    public let headers: [String: String]
    private let prepared: PreparedE2EEChatRequest

    init(_ prepared: PreparedE2EEChatRequest) throws {
        guard let body = prepared.request.body, prepared.request.headers["X-Encryption-Version"] == "4" else { throw NearAIError(.apiInvalidInput) }
        self.prepared = prepared
        self.body = body
        headers = Dictionary(prepared.request.headers.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
    }

    /// The plaintext events of a streamed reply, each as it authenticates; `wire` is read in the reader's own task. Ends
    /// without an error only for the whole reply to this request: a plaintext chunk, a frame out of order or of another
    /// request, an abort or an end that never came throws.
    public func open<Wire: AsyncSequence>(_ wire: sending Wire) -> DecryptedSSEStream where Wire.Element == Data { prepared.decryptSSE(wire) }

    /// A reply that is no stream. Every request teemoon seals asks for one, so the SDK refuses it.
    public func openJSON(_ wire: Data) throws -> Data { try prepared.decryptJSON(wire) }

    /// The model's enclave said, authenticated, that it stopped before the end: every chunk before it opened.
    public static func wasAborted(_ error: any Error) -> Bool { (error as? NearAIError)?.code == .apiStreamAborted }

    /// The error is near.ai's reply not opening, not the network failing under it.
    public static func didNotOpen(_ error: any Error) -> Bool { (error as? NearAIError).map { $0.code != .apiTransportFailed } ?? false }
}
