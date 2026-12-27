//
//  KeyCheckHTTP.swift
//  teemoon
//
//  The client a typed key is checked with. near.ai's attestation report with the key goes only to a gateway this phone has
//  verified (the maintainer's call, 2026-12-22): one verified within the hour, else one verified here first. No gateway
//  verified: the key goes nowhere and the check says it wasn't made. Every other provider's check is one plain request.
//

import Foundation
import NearAITrust

struct KeyCheckHTTP: HTTPClient {
    var base: any HTTPClient = CappedHTTP()
    /// Tests stand in the verified gateway's answer.
    var toVerifiedGateway: @Sendable (_ base: URL, _ url: URL, _ key: String) async -> (status: Int, body: Data)? = {
        await NearAI.reports.keyed($0, get: $1, apiKey: $2)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, Self.isNearReport(request) else { return try await base.data(for: request) }
        let gateway = url.deletingLastPathComponent().deletingLastPathComponent()
        let key = (request.value(forHTTPHeaderField: "Authorization") ?? "").dropFirst("Bearer ".count)
        guard let answer = await toVerifiedGateway(Self.withoutQuery(gateway), url, String(key)),
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil) else {
            throw URLError(.secureConnectionFailed)
        }
        return (answer.body, response)
    }

    static func isNearReport(_ request: URLRequest) -> Bool {
        Provider.isNearAIHost(request.url?.host) && request.url?.path.hasSuffix("/attestation/report") == true
    }

    private static func withoutQuery(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.query = nil
        let text = parts?.url?.absoluteString ?? url.absoluteString
        return URL(string: text.hasSuffix("/") ? String(text.dropLast()) : text) ?? url
    }
}

extension Provider {
    /// The key a request for a public list may carry: none to near.ai, which serves its lists to anyone.
    static func listKey(_ key: String, for url: URL?) -> String { isNearAIHost(url?.host) ? "" : key }
}
