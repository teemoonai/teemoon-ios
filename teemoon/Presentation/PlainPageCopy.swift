//
//  PlainPageCopy.swift
//  teemoon
//
//  "who can read this?" where there is nothing to attest: which of two sentences a page picks. The view only lays it out.
//  The words are approved, 2026-12-26, but where a line says DRAFT.
//

import Foundation

enum PlainPageCopy {
    struct Row: Equatable {
        /// The green tick; false is the neutral mark.
        let holds: Bool
        let title: String
        let detail: String
    }

    /// Whether near.ai's own list, saved or live, has named this model's tier. Before that the app goes by the model's id alone, which is enough
    /// to claim no encryption and not enough to say what near.ai does.
    static func listHasSaid(_ provider: Provider?) -> Bool {
        provider.map { !NearAIModelCatalog.knownTiers(forIDs: [$0.model]).isEmpty } ?? false
    }

    /// Why this chat is not end-to-end encrypted. near.ai does offer hardware proof, so never the last line for it.
    static func lead(provider: Provider?, providerName: String, modelName: String, listHasSaid: Bool) -> String {
        guard let provider, provider.isNearAI else {
            return "\(providerName) doesn't offer hardware proof, so teemoon can't lock this chat to a secure enclave."
        }
        if TierDowngrade.causeIsRoute(provider) { return "this setup uses near.ai's Messages API, which isn't end-to-end encrypted." }
        // DRAFT (2026-12-26).
        if !listHasSaid { return "near.ai's list doesn't say yet whether \(modelName) runs in a secure enclave, so teemoon can't lock this chat." }
        return "near.ai doesn't run \(modelName) in a secure enclave, so teemoon can't lock this chat to one."
    }

    /// near.ai's note about a model outside its enclaves. Never on its Messages API: near.ai may run that model in one. Nor before its list has said so.
    static func note(provider: Provider?, modelName: String, listHasSaid: Bool, noConfidentialEndpoint: Bool) -> String? {
        guard noConfidentialEndpoint, listHasSaid, provider.map(TierDowngrade.causeIsRoute) != true else { return nil }
        return "near.ai runs many models in secure enclaves, but not \(modelName). \(modelName) runs as an ordinary model, so near.ai can read your messages."
    }

    /// "messages stay on your network", for the user's own computer. The last sentence is a DRAFT (2026-12-26): a web search leaves it.
    static let ownNetwork = "teemoon sends messages straight to your server over your local network or tailnet. no third party gets them. with web search on, search queries go to Brave."

    /// The way to a provider's server.
    static func onTheWay(provider: Provider?, providerName: String) -> Row {
        if provider?.openAIBaseURL?.scheme?.lowercased() == "http" {
            return Row(holds: false, title: "not encrypted on the way",
                       detail: "this connection uses plain HTTP, so others along the way could read your messages.")
        }
        return Row(holds: true, title: "encrypted on the way",
                   detail: "HTTPS protects your messages on the way to \(providerName), like any secure site.")
    }

    /// The expert page's row about that way. Where the page's own card says it isn't encrypted (`onTheWay`), its words, never TLS.
    static func transportOnly(provider: Provider?) -> String {
        let way = onTheWay(provider: provider, providerName: "")
        return way.holds ? "transport only — the connection is TLS to the gateway/proxy, not end-to-end encrypted to a model key." : way.detail
    }

    /// The way to the user's own computer over http. A tailnet address is one Tailscale encrypts.
    static func plainHTTPAtHome(provider: Provider?) -> Row {
        let tailnet = provider?.openAIBaseURL?.host.map { Provider.isTailnetHost($0.lowercased()) } == true
        return Row(holds: false, title: tailnet ? "plain HTTP" : "not encrypted on the network",
                   detail: "this connection uses plain HTTP. unless a VPN such as Tailscale protects it, others on the network could read your messages.")
    }
}
