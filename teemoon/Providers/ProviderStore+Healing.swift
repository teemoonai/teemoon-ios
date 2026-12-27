//
//  ProviderStore+Healing.swift
//  teemoon
//
//  Identity repair: rewrite teemoon's own auto-labels, clear a wrong
//  requiresAPIKey flag, fold duplicate endpoints and machines. Kept
//  off ProviderStore.swift so CRUD is not also the migration.
//

import Foundation
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "providers")

extension ProviderStore {

    // MARK: Auto-label healing

    /// Rewrites a record still carrying teemoon's own "<place> <model>" auto-label,
    /// leaving anything the user typed alone.
    ///
    /// The label is generated once, when a setup is saved, and never refreshed —
    /// deliberately, because it may have been typed. So a machine added while running
    /// `gemma4:e2b-it-qat` is still CALLED that after every later model change, and a
    /// key added with Qwen is called "fireworks Qwen3.7 Plus" while it runs deepseek.
    ///
    /// Every surface that prints a name inherits it. Three were patched separately
    /// this week — the debug card header, the Where rows, the places-&-keys rows all
    /// reach for `canonicalName` now — but the EDIT screen shows the stored name,
    /// because that is the field being edited, and there it reads as teemoon insisting
    /// a computer is a model. The name is the thing that is wrong; the fix belongs in
    /// the data.
    ///
    /// **Only rewrites a name teemoon can prove it wrote**: `<place> <model>`, where
    /// place is the host (self-hosted) or the preset's name, and model is one this
    /// record actually carries. "my-mac local server" survives, because "local
    /// server" is a human-typed name, not a model of that machine's.
    func healAutoLabels() {
        var healed: [String] = []
        for (index, provider) in providers.enumerated() {
            guard !provider.isLocal,
                  let place = Self.generatedLabelPlace(for: provider),
                  Self.isGeneratedLabel(provider.name, place: place, provider: provider),
                  provider.name.caseInsensitiveCompare(place) != .orderedSame
            else { continue }
            healed.append(provider.name + " → " + place)
            providers[index].name = place
        }
        guard !healed.isEmpty else { return }
        logger.info("""
            [providers] renamed \(healed.count, privacy: .public) record(s) off teemoon's \
            own place-and-model label: \(healed.joined(separator: ", "), privacy: .public)
            """)
    }

    /// The place half of a generated label: the host for a machine, the preset's name
    /// for a known cloud provider. nil for a custom cloud endpoint, which teemoon
    /// never generated a prefix for.
    static func generatedLabelPlace(for provider: Provider) -> String? {
        if provider.isSelfHosted, let host = provider.openAIBaseURL?.host {
            return HostLabel.friendly(host).lowercased()
        }
        if let preset = Provider.recognised.first(where: {
            endpointKey($0.endpoint) == endpointKey(provider.endpoint)
        }) {
            return preset.name.lowercased()
        }
        return nil
    }

    /// Whether `name` is the label teemoon would have generated for this record: the
    /// place, a space, and a model this record carries — by id, by its last path
    /// component, or by a curated display name for that provider.
    static func isGeneratedLabel(_ name: String, place: String, provider: Provider) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix(place.lowercased() + " ") else { return false }
        let suffix = String(trimmed.dropFirst(place.count + 1)).trimmingCharacters(in: .whitespaces)
        guard !suffix.isEmpty else { return false }

        var candidates = Set<String>()
        var ids = provider.equipped
        if !provider.model.isEmpty { ids.append(provider.model) }
        for id in ids {
            candidates.insert(id.lowercased())
            candidates.insert(ModelCatalog.displayName(forID: id).lowercased())
            candidates.insert(ModelCatalog.compactName(forID: id).lowercased())
        }
        // A cloud label names the CATALOG's pretty name ("Qwen3.7 Plus"), which
        // the id alone does not produce — so the words come from what this
        // server actually answered with, whichever key fetched it.
        for model in LiveCatalogStore.shared.allModels(forEndpoint: provider.endpoint) {
            candidates.insert(model.displayName.lowercased())
            candidates.insert(model.id.lowercased())
            candidates.insert(ModelCatalog.displayName(forID: model.id).lowercased())
        }
        if candidates.contains(suffix.lowercased()) { return true }
        // A machine's label names whatever it ran THAT DAY, and the most stale labels
        // name a model the box no longer serves — which is the case that matters and
        // the one "must be one of its own models" rejected. A stale self-hosted label
        // can still say "my-mac gemma4:e2b-it-qat" after that model was deleted from
        // the machine.
        //
        // So for a self-hosted record, judge the SHAPE instead: a model ref is one
        // token with a tag or a namespace in it (`gemma4:e2b-it-qat`, `qwen3.5:4b`,
        // `hf.co/user/repo`). A name someone typed has spaces — "my-mac local
        // server", "my-mac in the closet" — and keeps its name.
        if provider.isSelfHosted, Self.looksLikeAModelRef(suffix) { return true }
        // The label was written from whatever catalogue was on screen at the time, and
        // a LIVE cloud catalogue spells a model differently from the shipped table:
        // "Kimi K2.6" against `kimi-k2p6`, "Qwen3.7 Plus" against `qwen3p7-plus`. Same
        // model, and the difference is punctuation plus Fireworks' `p`-for-`.`. Compare
        // on a key that ignores both, so the check still refuses "fireworks work
        // account" — which matches nothing at all.
        let fuzzy = Set(candidates.map(Self.fuzzyModelKey))
        return fuzzy.contains(Self.fuzzyModelKey(suffix))
    }

    /// Whether a label's suffix is shaped like a model reference rather than words.
    ///
    /// One token, no whitespace, carrying a tag or a namespace — which is every Ollama
    /// and HuggingFace ref and no phrase a person types for a computer.
    static func looksLikeAModelRef(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(" "), t.count >= 3 else { return false }
        return t.contains(":") || t.contains("/")
    }

    /// A model name reduced to what identifies it: lowercase alphanumerics, with a `p`
    /// between two digits read as the decimal point it stands in for.
    static func fuzzyModelKey(_ s: String) -> String {
        let lower = Array(s.lowercased())
        var out = ""
        for (i, ch) in lower.enumerated() {
            if ch == "p", i > 0, i + 1 < lower.count,
               lower[i - 1].isNumber, lower[i + 1].isNumber {
                continue                    // k2p6 → k26, matching "k2.6"
            }
            if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out
    }

    /// Clears `requiresAPIKey` on self-hosted records that have no key stored.
    ///
    /// The add-provider form hardcoded `requiresAPIKey: true` for everything it
    /// saved, including keyless boxes. That is not cosmetic: `machineIdentity`
    /// is nil whenever the flag is set, so `mergeDuplicateMachines` could never
    /// see two records of one Tailscale-served Ollama as the same machine, and
    /// the Where sheet rendered the server twice with identical rows. Observed
    /// on device: one host, two records, three models each, six rows.
    ///
    /// Fixing the save site stops new ones; this heals the records already
    /// written, because they are what the user is looking at.
    ///
    /// **Only ever flips a record with NO stored credential.** A self-hosted
    /// endpoint that genuinely holds a key keeps its flag, so no merge that
    /// follows can be the thing that deletes a secret — the records this
    /// touches have none to lose.
    func healSelfHostedKeyFlags() {
        var healed: [String] = []
        for (index, provider) in providers.enumerated() {
            guard provider.requiresAPIKey, !provider.isLocal, provider.isSelfHosted else { continue }
            let stored = Self.migratedCredential(for: provider)
            guard stored.isEmpty else { continue }
            providers[index].requiresAPIKey = false
            healed.append(provider.name)
        }
        guard !healed.isEmpty else { return }
        logger.info("""
            [providers] cleared requiresAPIKey on \(healed.count, privacy: .public) keyless \
            self-hosted record(s): \(healed.joined(separator: ", "), privacy: .public)
            """)
    }

    /// Collapses records already written for the same endpoint.
    ///
    /// `addProvider` upserts, so this state can no longer be created — but it
    /// was creatable, and the records are what the user is looking at. Observed:
    /// rotating a near.ai key left two records for one endpoint, the stale one
    /// holding the revoked key and still offering a model the other lacked.
    ///
    /// **Which record survives is the whole safety question**, because the loser
    /// is dropped and only one of them holds a working credential:
    ///
    ///   1. the SELECTED record, if either is — it is the one demonstrably in
    ///      use, and after a rotation it is the one holding the new key;
    ///   2. otherwise whichever has a key stored, when only one does;
    ///   3. otherwise the first, which is arbitrary and harmless — neither has
    ///      anything to lose.
    ///
    /// The survivor takes the union of the equipped sets, so no model the user
    /// could previously run disappears. The loser's Keychain entry is deleted
    /// only when the survivor has one — dropping the last copy of a secret to
    /// tidy up a duplicate would be the one unrecoverable move here.
    func mergeDuplicateEndpoints() {
        var keptIndexByEndpoint: [String: Int] = [:]
        var kept: [Provider] = []
        var dropped: [Provider] = []
        var newCurrentProviderID: String?

        for provider in providers {
            // Every on-device provider shares the literal endpoint "on-device".
            guard !provider.isLocal else { kept.append(provider); continue }
            let key = Self.endpointKey(provider.endpoint)
            guard let index = keptIndexByEndpoint[key] else {
                keptIndexByEndpoint[key] = kept.count
                kept.append(provider)
                continue
            }

            let incumbent = kept[index]
            let incumbentIsCurrent = incumbent.id.uuidString == currentProviderID
            let challengerIsCurrent = provider.id.uuidString == currentProviderID
            let incumbentHasKey = !Self.migratedCredential(for: incumbent).isEmpty
            let challengerHasKey = !Self.migratedCredential(for: provider).isEmpty

            let challengerWins = challengerIsCurrent
                || (!incumbentIsCurrent && challengerHasKey && !incumbentHasKey)

            var survivor = challengerWins ? provider : incumbent
            let loser = challengerWins ? incumbent : provider
            var models = survivor.equipped
            for model in loser.equipped where !models.contains(model) { models.append(model) }
            survivor.equippedModels = models
            if loser.id.uuidString == currentProviderID {
                survivor.model = loser.model
                newCurrentProviderID = survivor.id.uuidString
            }
            kept[index] = survivor
            dropped.append(loser)
        }

        guard !dropped.isEmpty else { return }
        logger.info("""
            [providers] folded \(dropped.count, privacy: .public) duplicate endpoint record(s): \
            \(dropped.map(\.name).joined(separator: ", "), privacy: .public)
            """)
        providers = kept
        if let newCurrentProviderID { currentProviderID = newCurrentProviderID }
        noteMerge(of: dropped, reason: "one connection was saved more than once")
        for loser in dropped where loser.isNearAI {
            if let survivor = kept.first(where: { !$0.isLocal && Self.endpointKey($0.endpoint) == Self.endpointKey(loser.endpoint) }) {
                sealedModels.moveMarks(fromSetup: loser.id, to: survivor.id)
            }
        }
        for loser in dropped {
            // Same endpoint means the SAME ACCOUNT now, so a survivor with a key and
            // a loser with one are reading the same secret — there is nothing left to
            // orphan. The legacy UUID copy is all that can remain.
            let survivorHasKey = kept.first { Self.endpointKey($0.endpoint) == Self.endpointKey(loser.endpoint) }
                .map { !Self.migratedCredential(for: $0).isEmpty } ?? false
            if survivorHasKey {
                try? Keychain.delete(for: loser.id.uuidString)
            } else {
                logger.error("""
                    [providers] kept the orphaned key of \(loser.name, privacy: .public): the \
                    surviving record has none, and discarding the last copy is not recoverable
                    """)
            }
        }
    }

    /// Builds the one-time notice. Names the surviving setups rather than the
    /// dropped ones: the user is looking at what is still there, and "we removed
    /// X" invites hunting for something that was a duplicate of a row in front
    /// of them.
    func noteMerge(of dropped: [Provider], reason: String) {
        guard !dropped.isEmpty else { return }
        let count = dropped.count
        let subject = count == 1 ? "one duplicate setup" : "\(count) duplicate setups"
        mergeNotice = "teemoon merged \(subject) — \(reason). nothing you could run has been lost."
    }

    /// The near.ai setup a near.ai-wide action applies to: the active one
    /// when it is near.ai, else the first configured. Never a /v1/messages setup.
    var nearAIProvider: Provider? {
        if let p = activeProvider, p.isSealableNearAI { return p }
        return providers.first { $0.isSealableNearAI }
    }

    /// A near.ai model that left, and the one its setups move to. Only REVIEWED pairs: the gateway answering
    /// for an old id with a new one is not a review, and a guess moves someone to a model they never chose.
    struct NearAIRetirement: Equatable {
        let retired: String
        let successor: String
        let retiredName: String
        let successorName: String
    }

    static let nearAIRetirements: [NearAIRetirement] = [
        // Gone from /v1/models 2026-12-04; its dsv4-flash host no longer answers TLS.
        NearAIRetirement(retired: "deepseek-ai/DeepSeek-V4-Flash", successor: "deepseek-ai/DeepSeek-V4.1-Flash-1017",
                         retiredName: "deepseek v4 flash", successorName: "deepseek v4.1 flash 1017"),
    ]

    /// near.ai retires models; a saved setup keeps pointing at one and every
    /// send through it is refused. Given the ids near.ai serves right now,
    /// move such a setup to its reviewed successor when that is served, else to
    /// the preset's default, or the first served model if the default is gone
    /// too; prune its equipped list; say each move once through the notice.
    /// `names` are the names the browser showed (lowercased by the notice).
    /// Returns the setups it moved; an empty `served` list moves nothing.
    @discardableResult
    func healRetiredNearAIModels(served ids: [String], names: [String: String] = [:], sealed: SealedModels = .app) -> [Provider] {
        guard let first = ids.first else { return [] }
        let served = Set(ids.map { $0.lowercased() })
        let fallback = served.contains(Provider.nearAI.model.lowercased()) ? Provider.nearAI.model : first
        func name(_ id: String) -> String {
            (names[id.lowercased()] ?? ModelCatalog.productName(ModelCatalog.displayName(forID: id),
                                                              vendor: ModelCatalog.vendorLabel(forID: id))).lowercased()
        }
        var moved: [Provider] = []
        var notices: [String] = []
        // A move off a model sent sealed carries the mark (audit 2026-12-09): TierDowngrade asks on the replacement if it
        // runs outside near.ai's enclaves. An unreadable list already asks, so it needs nothing here.
        let wasSealed: Set<String> = { if case .ids(let ids) = sealed.read { return ids }; return [] }()
        for p in providers where p.isSealableNearAI && !p.model.isEmpty {
            var healed = p
            var notice: String?
            if !served.contains(p.model.lowercased()) {
                let reviewed = Self.nearAIRetirements.first {
                    $0.retired.lowercased() == p.model.lowercased() && served.contains($0.successor.lowercased())
                }
                healed.model = reviewed?.successor ?? fallback
                notice = Self.retirementNotice(retiredName: reviewed?.retiredName ?? name(p.model),
                                               successorName: reviewed?.successorName ?? name(healed.model),
                                               place: "near.ai")
            }
            healed.equippedModels = p.equippedModels.map { list in
                var seen = Set<String>()
                let kept = list
                    .map { id in
                        Self.nearAIRetirements.first {
                            $0.retired.lowercased() == id.lowercased() && served.contains($0.successor.lowercased())
                        }?.successor ?? id
                    }
                    .filter { served.contains($0.lowercased()) && seen.insert($0.lowercased()).inserted }
                return kept.isEmpty ? [healed.model] : kept
            }
            guard healed != p else { continue }
            if wasSealed.contains(p.model.lowercased()), healed.model.lowercased() != p.model.lowercased() { sealed.arm(healed.model) }
            updateProvider(healed)
            moved.append(healed)
            if let notice, !notices.contains(notice) { notices.append(notice) }
        }
        announceRetirements(notices)
        return moved
    }

    /// Launch-time version of `healRetiredNearAIModels`: asks near.ai what it
    /// serves and heals from that. Through the one store, so the count and the
    /// browser's first frame get the same fresh list. Offline or keyless it
    /// moves nothing — a send would fail either way, and the next launch tries
    /// again.
    func healRetiredNearAIModelsFromLive() async -> [Provider] {
        guard let p = nearAIProvider else { return [] }
        let key = credential(for: p)
        guard !key.isEmpty else { return [] }
        // Read before the refresh: the saved list is the last place a retired model's name is.
        let before = LiveCatalogStore.shared.models(for: p, apiKey: key)
        guard let served = await LiveCatalogStore.shared.refresh(p, apiKey: key, maxAge: 0) else { return [] }
        var names: [String: String] = [:]
        for m in before + served { names[m.id.lowercased()] = m.displayName }
        return healRetiredNearAIModels(served: served.map(\.id), names: names)
    }

    /// A Fireworks model that left serverless, and the one that replaces it.
    /// Only ids with a KNOWN successor: a guess would move someone's setup to a
    /// model they never chose. Fireworks' /models needs the key, so this is static.
    struct FireworksRetirement: Equatable {
        let retired: String
        let successor: String
        let retiredName: String
        let successorName: String
        /// The retired id's last shipped price; the table no longer has it. Empty where no price is shown.
        let retiredPrice: String
        var source: EndpointModelCatalog.Source = .fireworks
        var place = "fireworks"

        var notice: String {
            guard !retiredPrice.isEmpty else {
                return ProviderStore.retirementNotice(retiredName: retiredName, successorName: successorName, place: place)
            }
            let price = KnownModel.fireworksPrices[successor] ?? ""
            return "\(retiredName) is no longer on \(place), so your \(place) setup now uses \(successorName) (\(price) per 1M tokens, was \(retiredPrice))."
        }
    }

    static let fireworksRetirements: [FireworksRetirement] = [
        FireworksRetirement(retired: "accounts/fireworks/models/kimi-k2p6",
                            successor: "accounts/fireworks/models/kimi-k3",
                            retiredName: "kimi k2.6", successorName: "kimi k3",
                            retiredPrice: "$0.95/$4.00"),
        // 404 on NVIDIA since 2026-10 (the maintainer picked lightning, 2026-10-22).
        FireworksRetirement(retired: "nvidia/nemotron-3-super-120b-a12b",
                            successor: "nvidia/nemotron-3.5-lightning-30b-a3b",
                            retiredName: "nemotron 3 super", successorName: "nemotron 3.5 lightning",
                            retiredPrice: "", source: .nvidia, place: "nvidia"),
    ]

    /// Moves Fireworks and NVIDIA setups (and their equipped lists) off retired ids, and
    /// says so once per retirement through the "tidied up" notice. Returns the
    /// setups it moved.
    @discardableResult
    func healRetiredFireworksModels() -> [Provider] {
        var moved: [Provider] = []
        var notices: [String] = []
        for retirement in Self.fireworksRetirements {
            var touched = false
            for p in providers where EndpointModelCatalog.Source.resolve(host: p.openAIBaseURL?.host) == retirement.source {
                var healed = p
                if p.model == retirement.retired { healed.model = retirement.successor }
                healed.equippedModels = p.equippedModels.map { list in
                    var seen = Set<String>()
                    return list.map { $0 == retirement.retired ? retirement.successor : $0 }
                        .filter { seen.insert($0).inserted }
                }
                guard healed != p else { continue }
                updateProvider(healed)
                moved.append(healed)
                touched = true
            }
            if touched { notices.append(retirement.notice) }
        }
        announceRetirements(notices)
        return moved
    }

    /// The approved retirement wording. Do not reword without the maintainer's go: it is user-visible copy.
    nonisolated static func retirementNotice(retiredName: String, successorName: String, place: String) -> String {
        "\(retiredName) is no longer on \(place), so your \(place) setup now uses \(successorName)."
    }

    /// Says retirement moves through the "tidied up" banner, and on disk until dismissed.
    func announceRetirements(_ notices: [String]) {
        guard !notices.isEmpty else { return }
        // On disk too: a Siri turn heals through its own store and shows nothing.
        let pending = Self.joinNotices(readPendingNotice(), notices.joined(separator: " "))
        writePendingNotice(pending)
        mergeNotice = Self.joinNotices(mergeNotice, pending)
    }

    /// Beside the config file; nil for an in-memory config.
    var pendingNoticeURL: URL? {
        config.fileURL?.deletingLastPathComponent().appendingPathComponent("teemoon-pending-notice.txt")
    }

    func readPendingNotice() -> String? {
        guard let url = pendingNoticeURL, let text = try? String(contentsOf: url, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    func writePendingNotice(_ text: String?) {
        guard let url = pendingNoticeURL else { return }
        if let text, !text.isEmpty {
            try? Data(text.utf8).write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Joins two notices, never repeating one already in the first.
    static func joinNotices(_ first: String?, _ second: String?) -> String? {
        guard let second, !second.isEmpty else { return first }
        guard let first, !first.isEmpty else { return second }
        return first.contains(second) ? first : first + " " + second
    }

    /// Test seam: the heals run at load, which an in-memory store skips.
    func healRetiredFireworksModelsForTesting() -> [Provider] { healRetiredFireworksModels() }
    func healKeylessSelfHostedForTesting() { healSelfHostedKeyFlags() }
    func healAutoLabelsForTesting() { healAutoLabels() }
    func mergeDuplicateEndpointsForTesting() { mergeDuplicateEndpoints() }

    /// Collapses records that point at the same self-hosted machine.
    ///
    /// The Where sheet lists one row per equipped model per provider, and
    /// `syncHomeEquipped` makes a home provider's equipped set BE the server's
    /// model list — so a second record for the same endpoint renders the whole
    /// machine twice, with identical captions and no way to tell which row is
    /// which. Deduping on `id` alone never caught it: the duplicate is a
    /// different record of the same thing, not the same record twice.
    ///
    /// Merges rather than deletes: the survivor inherits any models only the
    /// other one had, so nothing the user could previously run disappears.
    /// Scoped by `machineIdentity` to KEYLESS self-hosted endpoints, so two
    /// cloud keys on one host — a legitimate setup — are never touched, and no
    /// credential is ever the thing being dropped.
    func mergeDuplicateMachines() {
        var keptIndexByMachine: [String: Int] = [:]
        var kept: [Provider] = []
        var removed: [Provider] = []
        // Deferred: assigning `currentProviderID` fires `onActiveProviderChanged`,
        // and doing that mid-loop would hand the callback a provider list that
        // still holds the record being dropped and a survivor whose model has not
        // been updated yet.
        var newCurrentProviderID: String?

        for provider in providers {
            guard let machine = provider.machineIdentity else {
                kept.append(provider)
                continue
            }
            guard let index = keptIndexByMachine[machine] else {
                keptIndexByMachine[machine] = kept.count
                kept.append(provider)
                continue
            }
            var survivor = kept[index]
            let extras = provider.equipped.filter { !survivor.equipped.contains($0) }
            if !extras.isEmpty { survivor.equippedModels = survivor.equipped + extras }
            // If the record being dropped is the one currently selected, the
            // survivor takes over what it was running — the user keeps their
            // model, and only the redundant record goes.
            if provider.id.uuidString == currentProviderID {
                survivor.model = provider.model
                newCurrentProviderID = survivor.id.uuidString
            }
            kept[index] = survivor
            removed.append(provider)
        }

        guard !removed.isEmpty else { return }
        logger.info("""
            [providers] merged \(removed.count) duplicate record(s) of \
            already-configured machine(s): \
            \(removed.map(\.name).joined(separator: ", "), privacy: .public)
            """)
        providers = kept
        if let newCurrentProviderID { currentProviderID = newCurrentProviderID }
        noteMerge(of: removed, reason: "the same computer was saved more than once")
        // The UUID copy only: the survivor of a machine merge shares this endpoint, so
        // deleting the endpoint account would delete the key that still answers.
        for provider in removed { try? Keychain.delete(for: provider.id.uuidString) }
    }
}
