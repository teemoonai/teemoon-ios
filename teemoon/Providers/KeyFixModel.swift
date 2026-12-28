//
//  KeyFixModel.swift
//  teemoon
//
//  The fix-it card for a key at send time ( F1/F2): which card, its words, and the key's save through the
//  shipped save check (SaveKeyProbe). The view keeps the message and resends once `save` returns true.
//

import Foundation
import Observation

@Observable
@MainActor
final class KeyFixModel {
    enum Kind: Equatable {
        /// The provider answered 401/403 to the saved key: a card under the unsent message.
        case rejected
        /// No key saved: a panel over the composer, with "send with something else".
        case missing
    }

    /// Which card an error calls for, if any. Only a cloud provider's own key: not web search, not a computer.
    static func kind(for error: LLMError?, provider: Provider?, hasKey: Bool) -> Kind? {
        guard let error, let provider, case .provider = error.source,
              provider.requiresAPIKey, !provider.isLocal, !provider.isSelfHosted else { return nil }
        if !hasKey { return .missing }
        if error.httpStatus == 401 || error.httpStatus == 403 { return .rejected }
        return nil
    }

    let kind: Kind
    let provider: Provider
    var key = "" {
        didSet {
            guard key != oldValue else { return }
            rejected = false
            refusedLine = nil
        }
    }
    private(set) var checking = false
    /// The provider said no to the key in the field.
    private(set) var rejected = false
    /// Why the text is no key of this provider's, where the app has words for it, or that the keychain refused the key: nothing
    /// was saved or sent.
    private(set) var refusedLine: String?
    /// One success / one error signal per attempt, for the card's haptics.
    private(set) var saves = 0
    /// After a save: whether the host may send again. False when the card's place is no longer the selected one, as
    /// it was when the card came up: the key is saved and nothing is sent.
    private(set) var resendStands = true
    private(set) var rejections = 0
    private let http: any HTTPClient

    init(kind: Kind, provider: Provider, http: any HTTPClient = KeyCheckHTTP()) {
        self.kind = kind
        self.provider = provider
        self.http = http
    }

    private var name: String { provider.consoleDisplayName.lowercased() }

    var title: String {
        kind == .rejected ? KeyAddCopy.rejectedAtSend(name) : KeyAddCopy.missingAtSend(name)
    }
    var body: String { kind == .rejected ? KeyAddCopy.notSent : KeyAddCopy.missingBody }
    var offersSomethingElse: Bool { kind == .missing }
    var keyPage: URL? { provider.consoleURL }
    var keyPageLabel: String { SetupCopy.getKey(name) }
    var trustLine: String { KeyTrustLine.text(host: provider.openAIBaseURL?.host) }
    var rejectedLine: String { KeyAddCopy.rejectedTitle(name) }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSave: Bool { !trimmedKey.isEmpty && !checking }

    private var place: KeyEntry.Place { .at(provider.endpoint) }

    /// The text the paste button brought: only this provider's key goes into the field.
    func paste(_ text: String) {
        switch KeyEntry.take(text, for: place) {
        case .empty: return
        case .key(let found): key = found
        case .refused(let why): refuse(why)
        }
    }

    private func refuse(_ why: KeyEntry.Refusal) {
        refusedLine = KeyAddCopy.refused(why, for: place)
        rejections += 1
    }

    /// Checks the key with this provider only, then stores it. False keeps the card: empty, rejected, or the
    /// keychain refused. Offline or a 5xx says nothing about the key, so it saves as typed, as the key form does.
    func save(into store: ProviderStore) async -> Bool {
        guard !checking else { return false }
        let typed: String
        switch KeyEntry.take(key, for: place) {
        case .empty: return false
        case .key(let found): typed = found
        case .refused(let why):
            refuse(why)
            return false
        }
        if key != typed { key = typed }
        refusedLine = nil
        if let request = Self.checkRequest(for: provider, key: typed) {
            checking = true
            // `key:` so a UI test's fake key is answered inside the app, as on the key form.
            let verdict = await SaveKeyProbe.check(request, key: typed, http: http)
            checking = false
            guard key == typed else { return false }
            if verdict == .rejected {
                rejected = true
                rejections += 1
                return false
            }
        }
        do {
            try store.setCredential(typed, forProviderID: provider.id)
        } catch {
            // The key stays in the field: the same tap tries again.
            refusedLine = SetupCopy.keyNotStored
            rejections += 1
            return false
        }
        // The active setup asks again with the key just stored, as the key form's save does.
        if provider.id.uuidString == store.currentProviderID {
            store.onActiveProviderChanged?(store.activeProvider)
        }
        // Only the key may differ from the place the card came up for: another pick, an edit or a delete sends nothing.
        resendStands = store.activeProvider.map {
            $0.id == provider.id && $0.model == provider.model && $0.endpoint == provider.endpoint
        } ?? false
        saves += 1
        return true
    }

    /// nil where no check can say a key is wrong: NVIDIA (SaveKeyProbe) and Brave Answers (a paid search).
    static func checkRequest(for provider: Provider, key: String) -> URLRequest? {
        guard !provider.sameEndpoint(as: .braveAnswers), let base = provider.openAIBaseURL else { return nil }
        return SaveKeyProbe.request(host: base.host, base: base, model: provider.model, key: key,
                                    authHeaderName: provider.authHeaderName)
    }
}
