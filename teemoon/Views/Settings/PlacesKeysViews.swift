//
//  PlacesKeysViews.swift
//  teemoon
//
//  places & keys, one page (the maintainer, 2026-12-26): the paste card, "pick a provider instead", the saved cloud keys, the
//  home machines. Daily model switching lives on the chat Where chip, not here.
//
//  Related: SettingsView, KeyPasteCard, CloudKeyProviderPickerView, AddEditProviderView.
//

import SwiftUI

struct PlacesKeysHubView: View {
    @Environment(ProviderStore.self) private var providerStore
    /// Preview seam — see `PlaceManageRow.hasKeyOverride`.
    var hasKey: ((Provider) -> Bool)?
    @State private var paste = KeyPasteCard()
    @State private var page: Page?
    /// The setup a swipe or a long press has proposed deleting, pending confirmation: it takes its key and its equipped models
    /// with it, and Where asks before the same thing.
    @State private var pendingDelete: Provider?

    /// The pages a row opens, one at a time, inside the settings sheet (the maintainer 2026-12-22).
    private enum Page: Hashable {
        case pickProvider, connectComputer
        case edit(Provider)
    }

    private func setups(_ locality: WhereLocality) -> [Provider] {
        providerStore.providers.filter { WhereLocality.of($0) == locality }
    }

    var body: some View {
        Form {
            KeyPasteSection(paste: paste)
            Section {
                PlacePageRow(title: KeyAddCopy.pickInstead, caption: KeyAddCopy.pickInsteadCaption) { show(.pickProvider) }
                    .accessibilityIdentifier("places.pickProvider")
            }
            if !setups(.cloud).isEmpty {
                Section { rows(setups(.cloud)) } header: { Text("cloud keys").listSectionHeader() }
            }
            // No "on this phone": a downloaded model has no key and no host. Where downloads and deletes it.
            Section {
                rows(setups(.home))
                PlacePageRow(title: "connect a computer") { show(.connectComputer) }
                    .accessibilityIdentifier("places.connectComputer")
            } header: {
                Text("home machines").listSectionHeader()
            }
        }
        .formStyle(.grouped)
        .themePage()
        .navigationTitle("places & keys")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // Full height while a page of it is up, then back to the height it had.
        .asksFullSheetHeight(page != nil || paste.showsFound, id: "places")
        .navigationDestination(item: $page) { page in
            switch page {
            case .pickProvider:
                CloudKeyProviderPickerView(showsPaste: false)
            case .connectComputer:
                // As Where's "connect a computer": the whole form, its model too, for a machine you host yourself.
                AddEditProviderView(mode: .add, startsCustom: true, customStart: .computer,
                                    embedInNavigationStack: false, focusesEndpointOnAppear: false)
            case .edit(let provider):
                AddEditProviderView(scope: .serverAndKey, mode: .edit(provider), embedInNavigationStack: false)
            }
        }
        .pushesFoundKeys(paste, otherPageIsUp: page != nil || pendingDelete != nil)
        // Same words as the Where sheet's, including the clause about the key —
        // one action, described one way, wherever it is reached from.
        .alert(item: $pendingDelete) { provider in
            Alert(
                title: Text("delete \(WhereProviderPresentation.canonicalName(for: provider))?"),
                message: Text(provider.requiresAPIKey
                              ? "this removes the setup and its api key. you'll have to paste the key again to use it."
                              : "this removes the setup. you can add it again later."),
                primaryButton: .destructive(Text("delete")) {
                    providerStore.removeProvider(provider)
                    Haptics.play()
                },
                secondaryButton: .cancel(Text("keep"))
            )
        }
    }

    private func show(_ next: Page) {
        paste.leave()
        page = next
    }

    private func rows(_ providers: [Provider]) -> some View {
        ForEach(providers) { provider in
            PlaceManageRow(provider: provider, hasKeyOverride: hasKey) { show(.edit(provider)) }
                .swipeActions(edge: .trailing) { deleteButton(provider) }
                .contextMenu { if paste.allowsMenus { deleteButton(provider) } }
        }
    }

    private func deleteButton(_ provider: Provider) -> some View {
        Button(role: .destructive) { paste.leave(); pendingDelete = provider } label: { Label("delete", systemImage: "trash") }
    }
}

/// A row that opens a page.
private struct PlacePageRow: View {
    let title: String
    var caption: String?
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let caption {
                    TwoLineLabel(title: title, caption: caption)
                } else {
                    Text(title).foregroundStyle(theme.color(\.ink)).textCase(.lowercase)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.color(\.ink3)).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rows (no daily “use” / checkmark)

private struct PlaceManageRow: View {
    @Environment(ProviderStore.self) private var providerStore
    let provider: Provider
    /// Preview/test seam. The real answer reads the Keychain, which is empty in a
    /// canvas — so without this every cloud row renders "needs key" and the state
    /// that matters most on this screen is the one that can never be looked at.
    var hasKeyOverride: ((Provider) -> Bool)?
    let onEdit: () -> Void

    var body: some View {
        PlacePageRow(title: title, caption: subtitle, action: onEdit)
            .accessibilityLabel("\(title), edit")
            .accessibilityValue(subtitle)
    }

    /// The PLACE, never the record's label.
    ///
    /// This was `provider.name` — an auto-label generated as "<provider> <model>"
    /// when the key is saved and never refreshed — so a key row was titled
    /// "fireworks Qwen3.7 Plus" while that key was running deepseek. Both lines of a
    /// key row named a model, one of them wrong, which is why keys looked like they
    /// belonged to models. They never did: the Keychain entry hangs off `Server.id`,
    /// one record per endpoint, and the record outlives its models (§2.1).
    private var title: String {
        WhereProviderPresentation.canonicalName(for: provider)
    }

    /// Facts about the PLACE — what this screen manages. The current model is
    /// deliberately absent: it is chosen on the Where chip, it changes far more often
    /// than anything here, and printing it is what made this screen look like a model
    /// picker with a key attached.
    private var subtitle: String {
        if WhereLocality.of(provider) == .home {
            // The host is the title here, so the subtitle carries what else is worth
            // knowing about the machine: what it runs, and how much.
            let kind = providerStore.storedKind(of: provider).map { k -> String in
                switch k {
                case .ollama:   return "ollama"
                case .lmStudio: return "lm studio"
                case .unknown:  return "openai-compatible"
                }
            }
            // KEY STATE HERE TOO. A home server can need one — llama.cpp and vLLM
            // both take `--api-key`, and a reverse-proxied Ollama can demand a bearer
            // token — and teemoon discovers it from a 401 (`authRequirement =
            // .needed`), so a keyed machine is a normal record, not an exotic one.
            // Omitted, a machine whose key was revoked read "ollama · 2 models" and
            // looked healthy while every request 401'd. `keyState` is nil unless the
            // record claims a key, so the keyless common case prints nothing extra.
            return [kind, modelCount, keyState].compactMap { $0 }.joined(separator: " · ")
        }
        // Endpoint, how many models are equipped on it, and whether the key is
        // actually there — the three things you would act on.
        let host = provider.openAIBaseURL?.host?.lowercased()
        return [host, modelCount, keyState].compactMap { $0 }.joined(separator: " · ")
    }

    private var modelCount: String? {
        let n = provider.equipped.count
        guard n > 0 else { return "no models" }
        return n == 1 ? "1 model" : "\(n) models"
    }

    /// BOTH lookups, the way `hasKey` does it: keys are stored per provider instance,
    /// so a key added from one screen lives under a different id than a preset's, and
    /// checking one id reports "needs key" for a provider that has one.
    private var keyState: String? {
        guard provider.requiresAPIKey else { return nil }
        if let hasKeyOverride { return hasKeyOverride(provider) ? "key set" : "needs key" }
        let byID = providerStore.credential(for: provider)
            .trimmingCharacters(in: .whitespaces)
        if !byID.isEmpty { return "key set" }
        let byEndpoint = (providerStore.credential(forEndpoint: provider.endpoint) ?? "")
            .trimmingCharacters(in: .whitespaces)
        return byEndpoint.isEmpty ? "needs key" : "key set"
    }
}

#if os(iOS)
/// One keyed setup of each kind, one with no key, a label that no longer says what runs, and a machine that wants a key.
#Preview("places & keys") {
    let store = ProviderStore(inMemory: true)
    var near = Provider.nearAI
    near.name = "near.ai glm 5.2"                     // the auto-label, as saved
    near.equippedModels = ["z-ai/glm-5.2", "z-ai/glm-5.1", "deepseek/deepseek-v3.2"]
    var fireworks = Provider.fireworks
    fireworks.name = "fireworks Qwen3.7 Plus"         // stale: it runs deepseek now
    // `equipped` folds in the ACTIVE model, so the active one has to be in the list
    // or the count reads one higher than the fixture claims.
    fireworks.model = "accounts/fireworks/models/deepseek-v4-flash"
    fireworks.equippedModels = ["accounts/fireworks/models/deepseek-v4-flash"]
    var grok = Provider.grok
    grok.name = "grok"
    grok.model = "grok-4.5"
    grok.equippedModels = ["grok-4.5"]
    var ringzero = Provider(name: "ringzero gemma4:e2b-it-qat",
                            endpoint: "https://ringzero.tailnet-name.ts.net:11434/v1",
                            model: "gemma4:e4b", requiresAPIKey: false)
    ringzero.equippedModels = ["gemma4:e4b", "qwen3.5:4b"]
    // llama.cpp started with `--api-key`, its key missing: it must not read as a healthy row.
    var guarded = Provider(name: "llama.cpp",
                           endpoint: "http://192.168.1.50:8080/v1",
                           model: "qwen3.5-7b", requiresAPIKey: true)
    guarded.equippedModels = ["qwen3.5-7b"]
    store.providers = [near, fireworks, grok, ringzero, guarded]
    return NavigationStack {
        PlacesKeysHubView(hasKey: { $0.id != Provider.grok.id && $0.id != guarded.id })
            .environment(store)
            .environment(AppSettings())
    }
}

#Preview("places & keys — nothing saved") {
    NavigationStack {
        PlacesKeysHubView()
            .environment(ProviderStore(inMemory: true))
            .environment(AppSettings())
    }
}
#endif
