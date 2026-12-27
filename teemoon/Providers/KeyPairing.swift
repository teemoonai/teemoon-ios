//
//  KeyPairing.swift
//  teemoon
//
//  Where a key goes when an address was pasted under the same stem. The pasted address wins over the table, except
//  against a prefix only another provider uses. Only an address that is the key's own provider's is one of ours;
//  every other one waits for the save tap.
//

import Foundation

enum KeyPairing {

    /// A provider teemoon knows, preset or not.
    private enum Known: Equatable {
        case service(KeyService)
        case server(KeyServer)

        var bases: [String] {
            switch self {
            case .service(let s): s.preset?.openAIBaseURL.map { [$0.absoluteString] } ?? []
            case .server(let s): s.addresses.map(\.base)
            }
        }
        var label: String {
            switch self {
            case .service(let s): s.displayName
            case .server(let s): s.label
            }
        }
        static let all: [Known] = KeyService.allCases.map(Known.service) + KeyProviderTable.servers.map(Known.server)
        /// Whose host an address is: the first in `all` that has it. Made once, never per key.
        static let byHost: [String: Known] = Dictionary(
            all.flatMap { known in known.bases.map { (PastedAddress.host(of: $0), known) } }, uniquingKeysWith: { first, _ in first })
    }

    /// nil when the address says nothing about where this key goes.
    static func verdict(name: String, meaning: KeyPaste.NameMeaning?, guess: KeyPrefix.Guess?,
                        address: PastedAddress) -> KeyPaste.Found.Verdict? {
        let namedOwner: Known?
        switch meaning {
        case .service(.braveSearch)?, .askBrave?:
            // Not a chat key: an address of Brave's own changes nothing, and no other one can take it.
            if case .url(_, let authority, _) = address, authority == KeyService.braveSearch.host { return nil }
            return .badAddress(problem(address) ?? .unreadable)
        case .service(let s)?: namedOwner = .service(s)
        case .server(let s)?: namedOwner = .server(s)
        case nil: namedOwner = nil
        }
        let keyOwner: Known? = switch guess {
        case .service(let s)?: .service(s)
        case .server(let s)?: .server(s)
        case .askBrave?, .askSK?, .notAChatKey?, nil: nil
        }

        guard case .url(let scheme, let authority, let path) = address else {
            let why = problem(address) ?? .unreadable
            // CATALOG_API_KEY beside CATALOG_ENDPOINT=/v2/items is no server of the user's.
            return namedOwner == nil && keyOwner == nil && why == .unreadable ? nil : .badAddress(why)
        }

        let hostOwner = Known.byHost[authority]
        if let guess, let keyOwner, hostOwner != keyOwner, hostOwner != nil || (namedOwner != nil && namedOwner != keyOwner) {
            return .mismatch(looksLike: guess)
        }

        let ours = hostOwner?.bases.first { PastedAddress.isSame(scheme: scheme, authority: authority, path: path, as: $0) }
        if ours != nil, let hostOwner, hostOwner == keyOwner || hostOwner == namedOwner {
            switch hostOwner {
            case .service(let s): return .service(s)
            case .server(let s) where !s.asksRegion: return .server(s)
            case .server: break   // the text picked the region, so it waits for the tap
            }
        }

        let isAnthropics = namedOwner == .server(.anthropic) || keyOwner == .server(.anthropic)
        var (base, messages) = PastedAddress.base(scheme: scheme, authority: authority, path: path, messages: isAnthropics)
        if let ours {
            base = ours
            switch hostOwner {
            case .server(let s)?: messages = s.messages
            case .service(let s)?: messages = s.preset?.wireFormat == .anthropicMessages
            case nil: break
            }
        }
        // The host, never a name from the text: a paste could call a stranger's server "openai prod" (review).
        return .pasted(KeyDestination(label: authority, base: base, messages: messages, fromPaste: true,
                                      saysAPI: ours != nil || messages || path.hasSuffix("/chat/completions")))
    }

    private static func problem(_ address: PastedAddress) -> PastedAddress.Problem? {
        if case .bad(let why) = address { why } else { nil }
    }
}
