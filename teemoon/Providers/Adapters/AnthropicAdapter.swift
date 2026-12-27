//
//  AnthropicAdapter.swift
//  teemoon
//
//  Anthropic's model list (docs/ANTHROPIC_MESSAGES.md §2, §7): `GET {base}/models?limit=1000`, paged with
//  `after_id = last_id` while `has_more`, sent with the same x-api-key and anthropic-version as a Messages request.
//  The list carries no price; `ListPriceSnapshot` fills it for this host or it stays blank.
//

import Foundation

enum AnthropicAdapter {

    /// A runaway `has_more` stops here; one page of 1000 is the expected case.
    static let maxPages = 20

    static func headers() -> [String: String] { ["anthropic-version": AnthropicMessagesRequest.version] }

    static func listModels(baseURL: URL, apiKey: String,
                           session: URLSession = .shared) async -> EndpointModelCatalog.ProbeResult {
        var models: [KnownModel] = []
        var after: String?
        for _ in 0..<maxPages {
            switch await EndpointModelCatalog.fetchList(
                ModelsPage.self, from: pageURL(baseURL: baseURL, after: after), apiKey: apiKey,
                authHeaderName: "x-api-key", extraHeaders: headers(), session: session) {
            case .failure(let kind):
                return .failed(kind)
            case .success(let page):
                models += page.data.compactMap { knownModel($0, host: baseURL.host) }
                guard page.has_more == true, let last = page.last_id, last != after else {
                    return models.isEmpty ? .failed(.badResponse) : .connected(models)
                }
                after = last
            }
        }
        return models.isEmpty ? .failed(.badResponse) : .connected(models)
    }

    static func pageURL(baseURL: URL, after: String?) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "limit", value: "1000")] + (after.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
        return c.url!
    }

    /// nil for a retired model: it is never requested. A deprecated one still lists.
    static func knownModel(_ m: ModelsPage.Model, host: String?) -> KnownModel? {
        guard m.lifecycleStatus != "retired", ModelCatalog.isPlainID(m.id) else { return nil }
        var caps: ModelCapabilities = [.tools]
        if m.capabilities?.image_input?.supported == true { caps.insert(.vision) }
        if m.capabilities?.thinking?.types?.adaptive?.supported == true { caps.insert(.thinking) }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return KnownModel(
            id: m.id,
            displayName: m.display_name?.nilIfBlank.flatMap { ModelCatalog.isPlainID($0) ? $0 : nil } ?? ModelCatalog.displayName(forID: m.id),
            vendor: "anthropic",
            price: ListPriceSnapshot.price(host: host, modelID: m.id),
            contextWindow: ModelCatalog.contextLabel(m.max_input_tokens),
            created: m.created_at.flatMap { iso.date(from: $0) },
            capabilities: caps,
            maxOutputTokens: m.max_tokens,
            inputModalities: caps.contains(.vision) ? ["text", "image"] : ["text"],
            openWeights: false
        )
    }

    // MARK: - Wire contract

    struct ModelsPage: Decodable {
        let data: [Model]
        let has_more: Bool?
        let last_id: String?

        struct Model: Decodable {
            let id: String
            let display_name: String?
            let created_at: String?
            let max_input_tokens: Int?
            let max_tokens: Int?
            let capabilities: Capabilities?
            /// "active" | "deprecated" | "retired", as a string or `{ "status": … }`; read loosely, never fatal.
            let lifecycleStatus: String?

            enum CodingKeys: String, CodingKey {
                case id, display_name, created_at, max_input_tokens, max_tokens, capabilities, lifecycle
            }
            struct Lifecycle: Decodable { let status: String? }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(String.self, forKey: .id)
                display_name = try? c.decodeIfPresent(String.self, forKey: .display_name)
                created_at = try? c.decodeIfPresent(String.self, forKey: .created_at)
                max_input_tokens = try? c.decodeIfPresent(Int.self, forKey: .max_input_tokens)
                max_tokens = try? c.decodeIfPresent(Int.self, forKey: .max_tokens)
                capabilities = try? c.decodeIfPresent(Capabilities.self, forKey: .capabilities)
                lifecycleStatus = (try? c.decodeIfPresent(String.self, forKey: .lifecycle))
                    ?? (try? c.decodeIfPresent(Lifecycle.self, forKey: .lifecycle))?.status
            }
        }

        struct Supported: Decodable { let supported: Bool? }
        struct Capabilities: Decodable {
            let image_input: Supported?
            let thinking: Thinking?
        }
        struct Thinking: Decodable {
            let supported: Bool?
            let types: Types?
            struct Types: Decodable { let adaptive: Supported? }
        }
    }
}
