//
//  ModelStars.swift
//  teemoon
//
//  The model browser's star ( E2) is the shipped equipped set, nothing new: a starred model shows in where.
//  Starring never switches the model in use, and the model in use cannot be unstarred.
//

import Foundation

enum ModelStars {

    static func isStarred(_ modelID: String, on provider: Provider) -> Bool {
        provider.equipped.contains(modelID)
    }

    static func canToggle(_ modelID: String, on provider: Provider) -> Bool {
        modelID != provider.model
    }

    /// Starring gets a light tick; unstarring is quieter.
    static func ticks(from wasStarred: Bool, to isStarred: Bool) -> Bool { !wasStarred && isStarred }

    static func toggled(_ modelID: String, on provider: Provider) -> Provider {
        guard canToggle(modelID, on: provider) else { return provider }
        if isStarred(modelID, on: provider) { return provider.unequipping(modelID) }
        var copy = provider
        copy.equippedModels = provider.equipped + [modelID]
        return copy
    }

    /// What the browser's rows ask and do. Reads the store each time, so a star tapped twice sees its own write.
    struct Hooks {
        let isStarred: (String) -> Bool
        let canToggle: (String) -> Bool
        let toggle: (String) -> Void
    }

    @MainActor
    static func hooks(providerID: UUID, store: ProviderStore) -> Hooks {
        func current() -> Provider? { store.providers.first { $0.id == providerID } }
        return Hooks(
            isStarred: { id in current().map { isStarred(id, on: $0) } ?? false },
            canToggle: { id in current().map { canToggle(id, on: $0) } ?? false },
            toggle: { id in
                guard let p = current() else { return }
                store.updateProvider(toggled(id, on: p))
            })
    }
}
