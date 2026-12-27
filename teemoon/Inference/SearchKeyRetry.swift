//
//  SearchKeyRetry.swift
//  teemoon
//
//  The question a web-search offer left waiting, and the shared Brave key check
//  that decides whether closing Settings re-asks it.
//

import Foundation

/// The question a web-search offer left waiting, and the place (provider, model and endpoint) it was asked of.
struct PendingSearchRetry: Equatable {
    let threadID: UUID
    let userMessageID: UUID
    let providerID: UUID
    let model: String
    /// `ProviderStore.endpointKey` of the endpoint the turn was sent to. Do not drop it for the id:
    /// an edited record keeps its id and model and points at another server.
    let endpointKey: String

    init(threadID: UUID, userMessageID: UUID, askedOf place: Provider) {
        self.threadID = threadID
        self.userMessageID = userMessageID
        providerID = place.id
        model = place.model
        endpointKey = ProviderStore.endpointKey(place.endpoint)
    }

    func wasAsked(of place: Provider?) -> Bool {
        guard let place else { return false }
        return place.id == providerID && place.model == model
            && ProviderStore.endpointKey(place.endpoint) == endpointKey
    }
}

/// The newest offer's question, and the key Brave accepted while it waited.
/// Pinned by SearchKeyRetryRuleTests; do not hand `takeDue` anything but `AppSettings.groundingAPIKey`
/// and the provider a send would go to right now.
struct SearchKeyRetry: Equatable {
    private(set) var pending: PendingSearchRetry?
    private(set) var acceptedKey: String?

    mutating func offerRaised(_ question: PendingSearchRetry) {
        pending = question
        acceptedKey = nil
    }

    /// Declined, or answered inside the card.
    mutating func offerSettled(inThread threadID: UUID) {
        guard pending?.threadID == threadID else { return }
        clear()
    }

    /// Only for a key whose check came back `.valid` — rejected keys are saved too.
    mutating func keyAccepted(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        guard pending != nil, !trimmed.isEmpty else { return }
        acceptedKey = trimmed
    }

    /// The question to re-ask now, at most once. With no accepted key the offer keeps waiting;
    /// with one it is consumed either way, so a removed or swapped key never re-asks later.
    /// Never returns a question for a place it was not asked of: a re-ask is a send nobody tapped.
    mutating func takeDue(currentKey: String?, currentPlace: Provider?) -> PendingSearchRetry? {
        guard let pending, let acceptedKey else { return nil }
        clear()
        guard pending.wasAsked(of: currentPlace) else { return nil }
        return currentKey?.trimmingCharacters(in: .whitespaces) == acceptedKey ? pending : nil
    }

    private mutating func clear() {
        pending = nil
        acceptedKey = nil
    }
}

/// The stored Brave key as the settings sheet opened. A close may check the key, turn search on and
/// re-ask only when `closed` is true; never widen that to "a key is stored": search the user switched
/// off stays off.
struct SearchKeyVisit: Equatable {
    private var keyAtOpen: String?
    /// Which visit this is; a check records its answer only in the visit that started it.
    private(set) var id = UUID()
    /// Brave's answer to the visit's last check; a close reuses it instead of asking again.
    private var lastAnswer: (key: String, result: BraveWebSearchTool.KeyCheck)?
    /// The user's last flip of the search switch in this visit was to off.
    private(set) var switchedOff = false

    static func == (a: Self, b: Self) -> Bool {
        a.keyAtOpen == b.keyAtOpen && a.id == b.id && a.lastAnswer?.key == b.lastAnswer?.key
            && a.lastAnswer?.result == b.lastAnswer?.result && a.switchedOff == b.switchedOff
    }

    mutating func opened(savedKey: String?) {
        keyAtOpen = savedKey
        id = UUID()
        lastAnswer = nil
        switchedOff = false
    }

    /// The search switch, as the user flipped it.
    mutating func searchSwitched(on: Bool) {
        switchedOff = !on
    }

    /// Ignored unless `visit` is this visit's id: an answer from an earlier visit never seeds the next.
    mutating func answered(_ key: String, _ result: BraveWebSearchTool.KeyCheck, inVisit visit: UUID) {
        guard visit == id else { return }
        lastAnswer = (key.trimmingCharacters(in: .whitespaces), result)
    }

    /// Only within the visit that asked: a key can be revoked between visits.
    func answer(for key: String) -> BraveWebSearchTool.KeyCheck? {
        guard let lastAnswer, lastAnswer.key == key.trimmingCharacters(in: .whitespaces) else { return nil }
        return lastAnswer.result
    }

    /// Whether the stored key was added, replaced or removed during the visit. The close's key is the
    /// next baseline, so a close with no open before it reads as unchanged.
    mutating func closed(savedKey: String?) -> Bool {
        defer { keyAtOpen = savedKey }
        return savedKey != keyAtOpen
    }
}

/// One Brave key check per key at a time: the settings field's release and the sheet closing share it.
/// Its only timeout is the check's own request timeout; do not add a second one here.
@MainActor
final class SearchKeyCheck {
    typealias Result = BraveWebSearchTool.KeyCheck

    private let run: @MainActor @Sendable (String) async -> Result
    /// Only a RUNNING check is shared; never cache an answer, a key can be revoked.
    private var inFlight: (key: String, task: Task<Result, Never>)?

    init(run: @escaping @MainActor @Sendable (String) async -> Result = { await BraveWebSearchTool.checkKey($0) }) {
        self.run = run
    }

    func check(_ key: String) async -> Result {
        let key = key.trimmingCharacters(in: .whitespaces)
        if let inFlight, inFlight.key == key { return await inFlight.task.value }
        let run = self.run
        let task = Task { await run(key) }
        inFlight = (key, task)
        let result = await task.value
        if inFlight?.task == task { inFlight = nil }
        return result
    }
}
