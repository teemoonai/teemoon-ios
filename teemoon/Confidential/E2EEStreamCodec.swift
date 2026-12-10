//
//  E2EEStreamCodec.swift
//  teemoon
//
//  Request-body sealing around an E2EEPeer for the transport.
//

import Foundation

/// Thin wrapper around `E2EEPeer` for the request path. Replies are opened by `E2EEReplyOpener`.
struct E2EEStreamCodec {
    let peer: E2EEPeer

    /// HTTP headers announcing the client's E2EE public key.
    var headers: [String: String] { peer.headers }

    /// Encrypts a request body. Returns nil when encryption left the body
    /// unchanged — guards against `encryptRequestBody` silently returning the
    /// original on parse failure, so callers never send E2EE headers alongside
    /// a plaintext body.
    func encryptedBodyIfChanged(_ body: Data) throws -> Data? {
        let encrypted = try peer.encryptRequestBody(body)
        return encrypted == body ? nil : encrypted
    }
}
