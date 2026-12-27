//
//  KeyPrefix.swift
//  teemoon
//
//  Which service a key is for, guessed on the phone from how it starts. Never by trying it against providers.
//  The table is conformance/keypaste.json's `prefixes`; change both or KeyPasteConformanceTests fails. Providers that
//  are not presets are KeyProviderTable's.
//

import Foundation

/// A service a pasted key can be for. Raw values are the conformance fixture's words.
enum KeyService: String, CaseIterable, Sendable {
    case nearAI = "near.ai"
    case openRouter = "openrouter"
    case grok
    case fireworks
    case nvidia
    case braveAnswers = "brave-answers"
    /// The web-search key (AppSettings.connectBraveGrounding), not a chat provider.
    case braveSearch = "brave-search"

    /// The chat preset this key is saved under; nil for the web-search key.
    var preset: Provider? {
        switch self {
        case .nearAI: .nearAI
        case .openRouter: .openRouter
        case .grok: .grok
        case .fireworks: .fireworks
        case .nvidia: .nvidia
        case .braveAnswers: .braveAnswers
        case .braveSearch: nil
        }
    }

    /// The name screens show ("openrouter", "web search").
    var displayName: String {
        preset?.name.lowercased() ?? KeyAddCopy.webSearchName
    }

    /// The host this key is sent to. The web-search key goes to BraveWebSearchTool's host.
    var host: String? {
        switch self {
        case .braveSearch: "api.search.brave.com"
        default: preset.flatMap { URL(string: $0.endpoint)?.host?.lowercased() }
        }
    }

    /// The glyph beside its name in a found row or a guess.
    var glyph: String { self == .braveSearch ? "magnifyingglass" : WhereLocality.cloud.systemImage }

    static func service(for preset: Provider) -> KeyService? {
        allCases.first { $0.preset?.id == preset.id }
    }
}

enum KeyPrefix {
    enum Guess: Equatable, Sendable {
        case service(KeyService)
        /// BSA: Brave gives out look-alike keys for web search and for brave answers.
        case askBrave
        /// A bare sk-: near.ai, or another openai-compatible server. Never guessed.
        case askSK
        /// A provider that is not a preset (KeyProviderTable).
        case server(KeyServer)
        case notAChatKey(NeverChatKey)

        var isDefinite: Bool {
            switch self {
            case .service, .server: true
            case .askBrave, .askSK, .notAChatKey: false
            }
        }
    }

    /// First match wins: sk-or-v1- and sk-ant- must stay ahead of sk-.
    static let table: [(prefix: String, guess: Guess)] = [
        ("sk-or-v1-", .service(.openRouter)),
        ("xai-", .service(.grok)),
        ("nvapi-", .service(.nvidia)),
        ("fw_", .service(.fireworks)),
        ("BSA", .askBrave),
        ("sk-", .askSK),
    ]

    /// Case-sensitive, on the value with whitespace and line ends trimmed. KeyProviderTable first: its sk-ant-admin01-,
    /// sk-ant- and sk-proj- are narrower than the table's sk-.
    static func guess(_ value: String) -> Guess? {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let never = KeyProviderTable.neverChat.first(where: { $0.prefix.matches(v) }) { return .notAChatKey(never) }
        if let server = KeyProviderTable.servers.first(where: { $0.prefixes.contains { $0.matches(v) } }) { return .server(server) }
        let guess = table.first { v.hasPrefix($0.prefix) }?.guess
        if guess == .askSK, v.contains(KeyProviderTable.openAIMarker), let openAI = KeyServer.named("OPENAI_API_KEY") {
            return .server(openAI)
        }
        return guess
    }
}
