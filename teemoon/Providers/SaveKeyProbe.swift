//
//  SaveKeyProbe.swift
//  teemoon
//
//  The one request a save sends to check a key, and what its answer says. KeySaveCheckTests pins each provider.
//

import Foundation

enum SaveKeyProbe {

    /// What one save-time check of the key said. Only `.rejected` refuses the save.
    enum Verdict: Equatable { case accepted, rejected, unchecked }

    /// The request for this setup, or nil when no check can say a key is wrong (save as before, no notice).
    /// Never point near.ai at /models or add an NVIDIA check: both answer 200 to any key (probed 2026-11-26).
    static func request(host: String?, base: URL, model: String, key: String, authHeaderName: String?) -> URLRequest? {
        let key = key.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        let url: URL
        if Provider.isNearAIHost(host) {
            url = nearAttestationReportURL(base: base, model: model)
        } else if OpenRouterAdapter.handles(host: host) {
            url = URL(string: ProviderKeyValidator.openRouterAuthKeyURL)!
        } else if NVIDIAAdapter.handles(host: host) {
            return nil
        } else {
            url = base.appendingPathComponent("models")
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        let header = authHeaderName?.trimmingCharacters(in: .whitespaces)
        if let header, !header.isEmpty, !Provider.isNearAIHost(host), !OpenRouterAdapter.handles(host: host) {
            request.setValue(key, forHTTPHeaderField: header)
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// The gateway report the session's model leg asks for (model, ed25519, a fresh nonce): served only to a real key.
    static func nearAttestationReportURL(base: URL, model: String) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("attestation/report"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "signing_algo", value: "ed25519"),
                     URLQueryItem(name: "nonce", value: AttestationService.randomNonce())]
        let model = model.trimmingCharacters(in: .whitespaces)
        if !model.isEmpty { items.insert(URLQueryItem(name: "model", value: model), at: 0) }
        c.queryItems = items
        return c.url!
    }

    /// 401/403 and xAI's 400 "incorrect api key" reject; 2xx and 402 accept; anything else says nothing about the key.
    static func verdict(status: Int, body: Data) -> Verdict {
        switch EndpointModelCatalog.failureKind(forStatus: status, body: body, sentKey: true) {
        case nil, .paymentRequired?: .accepted
        case .unauthorized?: .rejected
        default: .unchecked
        }
    }

    /// Never log the request: its headers carry the key.
    static func check(_ request: URLRequest, http: any HTTPClient) async -> Verdict {
        guard let (body, response) = try? await http.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .unchecked }
        return verdict(status: status, body: body)
    }
}
