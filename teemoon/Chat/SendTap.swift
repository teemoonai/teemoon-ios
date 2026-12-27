//
//  SendTap.swift
//  teemoon
//
//  What a tap was for: its place and, for a composer send, its draft. A send that starts later than its tap (a
//  refetch, a re-verify, a home model's photo check, the key card's save) reads both again after the wait. A tap
//  that no longer stands sends nothing and leaves the composer as it is.
//

import Foundation

struct SendTap: Equatable {
    /// The selected setup as a request would use it. An edit of the model or address, a delete, another pick or
    /// another key all make it a different place.
    struct Place: Equatable {
        let id: UUID
        let model: String
        let endpoint: String
        let key: String

        @MainActor init?(_ providers: ProviderStore) {
            guard let provider = providers.activeProvider else { return nil }
            self.init(provider, key: providers.credential(for: provider))
        }

        init(_ provider: Provider, key: String) {
            id = provider.id
            model = provider.model
            endpoint = provider.endpoint
            self.key = key
        }

        /// Still saved as it was (model, address, key), selected or not: what a turn reads again after its own waits.
        @MainActor func stillSaved(in providers: ProviderStore) -> Provider? {
            guard let saved = providers.providers.first(where: { $0.id == id }),
                  same(as: Place(saved, key: providers.credential(for: saved)), ignoringKey: false) else { return nil }
            return saved
        }

        func same(as other: Place?, ignoringKey: Bool) -> Bool {
            guard let other else { return false }
            return id == other.id && model == other.model && endpoint == other.endpoint
                && (ignoringKey || key == other.key)
        }
    }

    /// The composer at the tap. Nil for a retry: its message is a stored question, not the composer.
    struct Draft: Equatable {
        let text: String
        let images: [Data]
    }

    let place: Place?
    let draft: Draft?

    /// `ignoringKey`: the key card's save, whose only change is the key.
    @MainActor func placeStands(_ providers: ProviderStore, ignoringKey: Bool = false) -> Bool {
        let now = Place(providers)
        guard let place else { return now == nil }
        return place.same(as: now, ignoringKey: ignoringKey)
    }

    func draftStands(text: String, images: [ImageIntake.Image]) -> Bool {
        guard let draft else { return true }
        return draft == Draft(text: text, images: images.map(\.data))
    }
}
