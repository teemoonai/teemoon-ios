//
//  ModelBrowserDoor.swift
//  teemoon
//
//  What a browser is opened onto: the saved rows to show first, how to fetch
//  fresh ones, and what this catalogue can say about itself. Built once per
//  setup here, so the three screens that open a browser hand it one value
//  instead of assembling the same arguments by hand.
//

import Foundation

/// What a model list is called: the provider it belongs to (the maintainer, 2026-12-26). The rule, for every door.
enum ModelListTitle {
    static let unknown = "browse models"

    /// The provider as the rest of the app writes it: a known service's name, a computer's own name, else the setup's label;
    /// a server with no label yet is its host. nil: nothing to say.
    static func name(for provider: Provider) -> String? {
        let name = WhereProviderPresentation.canonicalName(for: provider).trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        return provider.openAIBaseURL?.host?.lowercased()
    }

    /// VoiceOver's: the bare name does not say what is listed.
    static func spoken(_ title: String?) -> String { title.map { "\($0), models" } ?? unknown }

    /// The header over a list of one vendor, when it only says the title again. `vendors`: of the whole list, not of what a
    /// search left. A list grouped by trust has no vendor headers.
    static func isSaidByTheTitle(vendors: [String], title: String?) -> Bool {
        guard let title, let only = vendors.first, vendors.count == 1 else { return false }
        return only.caseInsensitiveCompare(title) == .orderedSame
    }
}

struct ModelBrowserDoor {
    /// Whose list it is (`ModelListTitle.name`); nil where no one provider is known.
    var title: String? = nil
    /// What this server last answered with, shown immediately.
    var models: [KnownModel] = []
    /// Fetches the current list; on failure whatever was saved stays on screen.
    var liveLoader: (() async -> [KnownModel]?)? = nil
    /// near.ai only: its models carry a trust tier.
    var showsConfidentialityTags = false
    /// Offers the typed text as a model id when nothing matches. Never for
    /// near.ai: an unknown id there classifies as own-fleet, which would claim
    /// an encryption teemoon cannot check.
    var allowsCustomID = false
    /// A server teemoon has no catalogue for may have no list at all: a failed one then says nothing of the key.
    var mayHaveNoList = false
    /// Who can serve a given model, for the model card. nil for a catalogue
    /// that publishes no such list — an empty table would imply it does.
    var offersLoader: ((String) async -> [ModelOffer])? = nil
    /// A model id on this door's setup, for developer mode's reasoning menu. nil where there is no setup yet.
    var reasoning: (@MainActor (String) -> ReasoningLevel.Setup)? = nil
    /// A setup's equipped set as a star per row ( E2); nil where there is no setup to star on.
    var stars: ModelStars.Hooks? = nil

    /// The Where sheet's door: a setup's whole catalogue.
    @MainActor
    static func browsing(_ provider: Provider, apiKey: String, homeKind: LocalServerKind?) -> ModelBrowserDoor {
        ModelBrowserDoor(
            title: ModelListTitle.name(for: provider),
            models: WhereProviderPresentation.browseModels(for: provider, apiKey: apiKey),
            liveLoader: WhereProviderPresentation.liveModelsLoader(for: provider, apiKey: apiKey, homeKind: homeKind),
            showsConfidentialityTags: WhereProviderPresentation.showsConfidentialityTags(for: provider),
            allowsCustomID: !provider.isNearAI,
            mayHaveNoList: WhereProviderPresentation.liveCatalogSource(for: provider) == .generic,
            offersLoader: WhereProviderPresentation.offersLoader(for: provider, apiKey: apiKey),
            reasoning: { ReasoningLevel.Setup(provider, model: $0, serverKind: homeKind) })
    }

    /// The trust ladder's door: near.ai filtered to what teemoon can seal —
    /// own-fleet models with a published confidential host.
    @MainActor
    static func encryptedPicker(for provider: Provider, apiKey: String) -> ModelBrowserDoor {
        ModelBrowserDoor(
            title: ModelListTitle.name(for: provider),
            models: NearAIModelCatalog.encryptedChoices(from: LiveCatalogStore.shared.models(for: provider, apiKey: apiKey)),
            liveLoader: {
                guard let rows = await LiveCatalogStore.shared.refresh(provider, apiKey: apiKey, maxAge: 3600) else { return nil }
                let choices = NearAIModelCatalog.encryptedChoices(from: rows)
                return choices.isEmpty ? nil : choices
            },
            showsConfidentialityTags: true)
    }
}
