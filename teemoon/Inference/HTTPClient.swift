//
//  HTTPClient.swift
//  teemoon
//
//  One-method GET/POST seam so attestation, key check, and search validation
//  can run against planted bytes. Production uses URLSession; tests do not
//  touch the network. Same shape as NRASHTTPClient / CollateralHTTPClient.
//

import Foundation

protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    /// Stops reading once the body passes `limit` bytes and throws `HTTPBodyTooLarge`.
    func data(for request: URLRequest, limit: Int) async throws -> (Data, URLResponse)
    /// The same request on a fresh connection whose leaf SPKI hash (hex) comes back: the gateway leg's TLS
    /// evidence (C1). A seam with no connection returns nil for the peer.
    func dataCapturingPeer(for request: URLRequest) async throws -> (Data, URLResponse, String?)
}

struct HTTPBodyTooLarge: Error, Equatable {}

extension HTTPClient {
    /// Seams that hand back planted bytes: the limit is checked on what they return.
    func data(for request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
        let (data, response) = try await data(for: request)
        guard data.count <= limit else { throw HTTPBodyTooLarge() }
        return (data, response)
    }

    func dataCapturingPeer(for request: URLRequest) async throws -> (Data, URLResponse, String?) {
        let (data, response) = try await data(for: request)
        return (data, response, nil)
    }
}

struct URLSessionHTTP: HTTPClient {
    let session: URLSession

    init(session: URLSession = .chat) { self.session = session }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    /// Streams the body and cancels the transfer past `limit`: an oversize answer is never downloaded whole.
    func data(for request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        if response.expectedContentLength > Int64(limit) { bytes.task.cancel(); throw HTTPBodyTooLarge() }
        var data = Data()
        data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), Int64(limit))))
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { bytes.task.cancel(); throw HTTPBodyTooLarge() }
        }
        return (data, response)
    }

    /// Its own ephemeral session, so the connection is new and its certificate is the one that answered.
    func dataCapturingPeer(for request: URLRequest) async throws -> (Data, URLResponse, String?) {
        let capture = PeerSPKICapture()
        let probe = URLSession(configuration: .chatLike, delegate: capture, delegateQueue: nil)
        defer { probe.finishTasksAndInvalidate() }
        let (data, response) = try await probe.data(for: request)
        return (data, response, capture.spki)
    }
}
