//
//  KeyedRedirectGuard.swift
//  teemoon
//
//  A request carrying a credential header other than Authorization follows a redirect only to its own scheme, host and
//  port, and never to/from near.ai. URLSession copies custom headers onto a redirect. AnthropicMessagesReview*Tests.
//  A sealed near.ai request never comes here: its transport follows no redirect at all (NearWire).
//  A send (HTTPTransport) is held to its own scheme, host and port with any header or none: the body is the
//  conversation. SendRedirectTests.
//

import Foundation

final class KeyedRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = KeyedRedirectGuard(neverNearAI: true)
    /// For a send without a credential header: its own origin only, judged against the first request.
    static let sameOrigin = KeyedRedirectGuard(neverNearAI: false)

    private let neverNearAI: Bool
    private init(neverNearAI: Bool) { self.neverNearAI = neverNearAI }

    /// Credential headers a request can carry besides Authorization; a setup's own custom header is marked on the request.
    static let credentialHeaders: Set<String> = ["x-api-key", "api-key", "x-subscription-token"]
    static let markKey = "ai.teemoon.credentialHeader"

    /// Sets a key under a setup's own header name and marks the name (never sent), so the guard covers it.
    static func setCredential(_ value: String, header: String, on request: inout URLRequest) {
        guard KeyEntry.isClean(value, at: request.url) else { return }
        request.setValue(value, forHTTPHeaderField: header)
        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return }
        URLProtocol.setProperty(header.lowercased(), forKey: markKey, in: mutable)
        request = mutable as URLRequest
    }

    /// A key goes into a header through these two and `setCredential` only: one with a space, a line break or a control
    /// character inside never does (KeyEntry; spaces only to a server of the user's own). A caller that would then ask with no key must not ask.
    static func setBearer(_ key: String, on request: inout URLRequest) {
        if KeyEntry.isClean(key, at: request.url) { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    }
    /// `header` is one of `credentialHeaders`.
    static func setKey(_ key: String, header: String, on request: inout URLRequest) {
        if KeyEntry.isClean(key, at: request.url) { request.setValue(key, forHTTPHeaderField: header) }
    }

    static func carriesCredential(_ request: URLRequest) -> Bool {
        let names = Set((request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() })
        if !names.isDisjoint(with: credentialHeaders) { return true }
        guard let marked = URLProtocol.property(forKey: markKey, in: request) as? String else { return false }
        return names.contains(marked)
    }

    /// The task delegate for `request` on `session`: this guard when it carries a credential header, else nil. A
    /// request kept to its origin (`keepToOrigin`) gets `sameOrigin` without one.
    static func delegate(for request: URLRequest) -> URLSessionTaskDelegate? {
        switch URLProtocol.property(forKey: originKey, in: request) as? String {
        case Kept.none.rawValue?: return RefusesRedirects.shared
        case Kept.origin.rawValue?: return carriesCredential(request) ? shared : sameOrigin
        default: return carriesCredential(request) ? shared : nil
        }
    }

    static let originKey = "ai.teemoon.keptToOrigin"
    private enum Kept: String { case origin, none }
    /// A model list or a key check carrying the key under Authorization: held to its own scheme, host and port like a
    /// send, instead of trusting the loading system to drop the key on a redirect elsewhere; `followsNone`: no
    /// redirect at all. ListRedirectTests.
    static func keepToOrigin(_ request: inout URLRequest, followsNone: Bool = false) {
        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return }
        URLProtocol.setProperty(followsNone ? Kept.none.rawValue : Kept.origin.rawValue, forKey: originKey, in: mutable)
        request = mutable as URLRequest
    }

    /// The task delegate for a send: never nil, so no send leaves its origin on a redirect.
    static func sendDelegate(for request: URLRequest) -> URLSessionTaskDelegate { carriesCredential(request) ? shared : sameOrigin }

    static func allows(from: URL?, to: URL?) -> Bool {
        guard let from, let to, let a = from.host?.lowercased(), let b = to.host?.lowercased(),
              let s = from.scheme?.lowercased(), s == to.scheme?.lowercased() else { return false }
        return a == b && (from.port ?? defaultPort(s)) == (to.port ?? defaultPort(s))
    }

    /// `allows`, except never for a near.ai host at all.
    static func follows(from: URL?, to: URL?) -> Bool {
        guard !Provider.isNearAIHost(from?.host) else { return false }
        return allows(from: from, to: to)
    }

    private static func defaultPort(_ scheme: String) -> Int { scheme == "http" ? 80 : 443 }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        let from = task.originalRequest?.url
        return (neverNearAI ? Self.follows(from: from, to: request.url) : Self.allows(from: from, to: request.url)) ? request : nil
    }
}
