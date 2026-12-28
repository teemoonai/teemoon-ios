//
//  BoundedAnswer.swift
//  teemoon
//
//  One request's whole answer: never more than a cap, never later than a deadline. A request's own timeout is only the
//  wait between two packets, so a server that sends a byte now and then never trips it, and one that never stops
//  fills memory. Never read a key check or a model list with `URLSession.data(for:)`.
//

import Foundation

enum BoundedAnswer {
    static let keyCheckCap = 8 << 20
    static let listCap = 32 << 20
    static let deadline: Duration = .seconds(30)

    /// `work`'s answer, or nil once `deadline` has passed. `work` is cancelled then, and must end when it is.
    static func within<T: Sendable>(_ deadline: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(for: deadline); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// The body, read to `cap` bytes. One more throws `dataLengthExceedsMaximum` and stops the transfer; what the
    /// server sent compressed is counted as it is read.
    static func data(for request: URLRequest, session: URLSession, cap: Int,
                     delegate: URLSessionTaskDelegate?) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > cap {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
        }
        return (data, response)
    }
}

/// The plain client of a key check: the redirect rules of `URLSessionHTTP`, the answer read to the cap.
struct CappedHTTP: HTTPClient {
    var session: URLSession = .chat

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await BoundedAnswer.data(for: request, session: session, cap: BoundedAnswer.keyCheckCap,
                                     delegate: KeyedRedirectGuard.delegate(for: request))
    }
}
