//
//  ModelBrowserView.swift
//  teemoon
//
//  Model picker sheet. Lived inside AddEditProviderView.swift; the form and
//  the browser are different products.
//

import SwiftUI

// MARK: - Model browser sheet

struct ModelBrowserView: View {
    @Binding var selectedModel: String
    /// Everything this browser knows about the catalogue it is opened onto.
    let door: ModelBrowserDoor
    var onSelect: ((KnownModel) -> Void)? = nil
    /// Filters on when it opens, e.g. "reads images" from the paperclip's "find a model that reads images".
    var initialFilters: ModelBrowserQuery.Filter = []
    /// The sort it opens with. A row names its maker only in a sorted list, which a render test has to draw.
    var initialSort = ModelBrowserQuery.Sort.recommended
    /// False when pushed inside another stack (the where sheet, §4e): no stack of its own, the back arrow, no cancel.
    var embedsNavigationStack = true
    enum Page { case list, info }
    /// Told as the list and a model's own page come on screen and go, for a page under them that keeps keys.
    var onScreen: ((Page, _ isShown: Bool) -> Void)? = nil
    @State private var appliedInitialFilters = false
    @State private var liveModels: [KnownModel]? = nil
    @State private var isLoadingLive = false
    @State private var loadFailed = false
    @State private var query = ModelBrowserQuery()
    @State private var detailModel: KnownModel? = nil
    /// Secondary text is ink2, never `.secondary`: in a row's plain button that is the ink at half strength (3.0:1 in light).
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PageDismiss() var dismiss

    private var effectiveModels: [KnownModel] { liveModels ?? door.models }

    private var listing: ModelBrowserListing {
        ModelBrowserListing(models: effectiveModels,
                            query: query,
                            tiered: door.showsConfidentialityTags,
                            selectedID: selectedModel,
                            allowsCustomID: door.allowsCustomID,
                            carried: initialFilters,
                            title: door.title)
    }

    var body: some View {
        if embedsNavigationStack {
            NavigationStack { page }.environment(\.inInspector, false)
        } else {
            page
        }
    }

    private var page: some View {
        Group {
            let listing = listing
            List {
                Group {
                    if !effectiveModels.isEmpty {
                        Section {
                            controls(listing)
                        } footer: {
                            if door.stars != nil { FormNote { Text(KeyAddCopy.starNote) }.textCase(.lowercase) }
                        }
                    }
                    if let typed = listing.customID {
                        Section {
                            Button {
                                pick(KnownModel(id: typed,
                                                displayName: typed.split(separator: "/").last.map(String.init) ?? typed,
                                                vendor: "", price: ""))
                            } label: {
                                Label("use “\(typed)” as model id", systemImage: "plus.circle")
                                    .textCase(.lowercase)
                            }
                        } footer: {
                            FormNote { Text("no match in the list — sends the typed id as-is.") }.textCase(.lowercase)
                        }
                    }
                    ForEach(listing.sections) { section in
                        Section {
                            ForEach(section.rows) { row in modelRow(row) }
                        } header: {
                            if let header = section.header { Text(header).textCase(.lowercase) }
                        }
                    }
                }
                .paneRows()
            }
            .overlay { emptyState(listing) }
            .modifier(InspectorSearch(text: $query.text, prompt: "search models"))
            .themePage()
            .systemBar { content in
                content
                    .themeNavigationTitle(door.title ?? ModelListTitle.unknown, spoken: ModelListTitle.spoken(door.title), place: .page)
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        #if os(iOS) || os(visionOS)
                        if embedsNavigationStack {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("cancel") { dismiss() }.sheetControl()
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            if isLoadingLive { ProgressView() }
                        }
                        #elseif os(macOS)
                        ToolbarItem(placement: .cancellationAction) {
                            Button("cancel") { dismiss() }
                        }
                        #endif
                    }
            }
            .inspectorPage(door.title ?? ModelListTitle.unknown) { if isLoadingLive { ProgressView() } }
            .task { await loadLive() }
            .onDisappear { onScreen?(.list, false) }
            .onAppear {
                onScreen?(.list, true)
                guard !appliedInitialFilters else { return }
                appliedInitialFilters = true
                query.filters.formUnion(initialFilters)
                query.sort = initialSort
            }
            .refreshable { await loadLive(force: true) }
            // A PUSH, not another sheet. The browser is already presented
            // modally — from Where, on top of a second sheet — and stacking a
            // third would leave the user two dismissals from the transcript.
            .pushedPage(item: $detailModel) { model in
                ModelDetailView(
                    model: model,
                    // near.ai is the only catalogue that tiers its models, and
                    // that tier is the app's central claim — so it is passed in
                    // only where it is real.
                    confidentiality: door.showsConfidentialityTags
                        ? NearAIModelCatalog.confidentiality(forID: model.id).label
                        : nil,
                    // An alias has no providers of its own; ask about the model
                    // it redirects to.
                    offersLoader: door.offersLoader.map { loader in
                        { await loader(model.aliasOf ?? model.id) }
                    },
                    reasoning: door.reasoning?(model.id)
                )
                .onAppear { onScreen?(.info, true) }
                .onDisappear { onScreen?(.info, false) }
            }
        }
    }

    /// The count on the left, one menu on the right. Both dimensions live in
    /// that menu, so sort and filter are never two separate hunts, and the
    /// caption under it says what is currently hiding rows.
    @ViewBuilder
    private func controls(_ listing: ModelBrowserListing) -> some View {
        // Stacked at accessibility sizes: side by side, "recommended" broke into a column of letter pairs.
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Text(listing.countLabel)
                .font(.subheadline)
                .foregroundStyle(theme.color(\.ink2))
                .textCase(.lowercase)
                .accessibilityIdentifier("modelBrowser.count")
            if !stacked { Spacer(minLength: 6) }
            Menu {
                Picker("sort", selection: $query.sort) {
                    ForEach(listing.sorts, id: \.self) { sort in
                        Text(sort.label).tag(sort)
                    }
                }
                if !listing.filters.isEmpty {
                    Section("show only") {
                        ForEach(listing.filters, id: \.self) { filter in
                            Toggle(filter.label, isOn: binding(for: filter))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease").font(.caption)
                    Text(listing.effectiveSort.summary).textCase(.lowercase)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.subheadline)
                .foregroundStyle(theme.color(\.ink2))
            }
            .accessibilityIdentifier("modelBrowser.sortMenu")
        }
        if let active = listing.activeSummary {
            HStack {
                Text(active).font(.caption).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
                Spacer()
                Button("clear") { query.filters = [] }
                    .font(.caption)
                    .textCase(.lowercase)
            }
        }
    }

    private func binding(for filter: ModelBrowserQuery.Filter) -> Binding<Bool> {
        Binding(get: { query.filters.contains(filter) },
                set: { on in
                    if on { query.filters.insert(filter) } else { query.filters.remove(filter) }
                })
    }

    /// Three empty states, because they need three different answers: still
    /// loading, the fetch failed with nothing saved, or the filters hide
    /// everything.
    @ViewBuilder
    private func emptyState(_ listing: ModelBrowserListing) -> some View {
        if effectiveModels.isEmpty && isLoadingLive {
            ProgressView("loading models…").textCase(.lowercase)
        } else if effectiveModels.isEmpty && loadFailed && listing.customID == nil {   // a typed id has its own row there
            ContentUnavailableView {
                Label("couldn't load models", systemImage: "wifi.exclamationmark")
            } description: {
                if !door.mayHaveNoList {
                    Text("check the key and network.")
                        .textCase(.lowercase)
                }
            } actions: {
                Button("try again") { Task { await loadLive(force: true) } }
                    .textCase(.lowercase)
                    .accessibilityIdentifier("modelBrowser.retry")
            }
        } else if listing.isEmpty && listing.customID == nil && !effectiveModels.isEmpty {
            ContentUnavailableView {
                Label("no models match", systemImage: "line.3.horizontal.decrease")
            } description: {
                Text(listing.activeSummary == nil ? "try a different search."
                                                  : "try a different search, or clear the filters.")
                    .textCase(.lowercase)
            }
        }
    }

    /// One fetch per appearance; `force` is the retry, from pull-down or the
    /// failed state's button, and clears the failure so the states re-evaluate.
    private func loadLive(force: Bool = false) async {
        guard let liveLoader = door.liveLoader, force || liveModels == nil else { return }
        loadFailed = false
        isLoadingLive = true
        if let live = await liveLoader(), !live.isEmpty { liveModels = live } else if liveModels == nil { loadFailed = true }
        isLoadingLive = false
    }

    private func pick(_ model: KnownModel) {
        selectedModel = model.id
        onSelect?(model)
        dismiss()
    }

    @ViewBuilder
    private func modelRow(_ row: ModelBrowserListing.Row) -> some View {
        if let stars = door.stars {
            // A sibling of the row's button, not nested in it: the row picks, the star equips.
            HStack(spacing: 8) {
                modelRowButton(row)
                starButton(row.model.id, stars)
            }
        } else {
            modelRowButton(row)
        }
    }

    private func starButton(_ id: String, _ stars: ModelStars.Hooks) -> some View {
        let starred = stars.isStarred(id)
        // MOTION.md §4: a spring pop and a light tick on star, as Music's favourite; unstar is quiet.
        return Button { stars.toggle(id) } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .foregroundStyle(starred ? Color.yellow : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: reduceMotion ? false : starred)
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.impact(weight: .light), trigger: starred) { old, new in ModelStars.ticks(from: old, to: new) }
        .disabled(!stars.canToggle(id))
        .accessibilityLabel(starred ? KeyAddCopy.unstar : KeyAddCopy.star)
        .accessibilityHint(stars.canToggle(id) ? "" : KeyAddCopy.inUseStays)
        .accessibilityIdentifier("modelBrowser.star")
    }

    @ViewBuilder
    private func modelRowButton(_ row: ModelBrowserListing.Row) -> some View {
        let model = row.model
        Button {
            pick(model)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if dynamicTypeSize.isAccessibilitySize {
                    // The name on its own line, whole; the tags and price under it.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        selectedMark(row)
                        Text(model.displayName).tint(.primary).textCase(.lowercase)
                    }
                    HStack(spacing: 6) {
                        tags(model)
                        Spacer(minLength: 6)
                        meta(model)
                    }
                } else {
                    // One flowing line: name (truncates, never wraps) → tags right
                    // after it → price/context right-aligned.
                    HStack(spacing: 6) {
                        selectedMark(row)
                        Text(model.displayName)
                            .tint(.primary)
                            .textCase(.lowercase)
                            .lineLimitGrowing(1)
                        tags(model)
                        Spacer(minLength: 6)
                        meta(model)
                    }
                }
                // Only when the list is flat. Grouped, the header above the row
                // already says the vendor or the tier, and repeating it spends
                // the width the name needs.
                if row.showsVendor || row.showsTier {
                    HStack(spacing: 6) {
                        if row.showsVendor, !model.vendor.isEmpty {
                            Text(model.vendor).font(.caption).foregroundStyle(theme.color(\.ink2))
                                .textCase(.lowercase).lineLimitGrowing(1)
                        }
                        if row.showsTier, let tier = row.tier {
                            confidentialityTag(tier).fixedSize()
                        }
                    }
                }
            }
            // The whole row: a plain button takes only what its label draws, and the middle is empty.
            .contentShape(Rectangle())
        }
        // .plain so price/context + tier tags render in true label colors instead of
        // inheriting the row Button's accent (the "everything went blue" bug).
        #if os(macOS)
        .buttonStyle(.borderless)
        #else
        .buttonStyle(.plain)
        #endif
        // LONG PRESS, not a second tap target in the row.
        //
        // Tapping a row selects the model, and this sheet exists to switch
        // models quickly — an extra tap on that path costs more than the detail
        // is worth. Nesting a button inside the row Button was tried elsewhere
        // in this app and rejected: two tap targets in one row make which one
        // fired ambiguous.
        .contextMenu {
            Button {
                detailModel = model
            } label: {
                Label("model info", systemImage: "info.circle")
            }
        }
    }

    @ViewBuilder
    private func selectedMark(_ row: ModelBrowserListing.Row) -> some View {
        // With stars there is no tick: the chat's chip names the model in use.
        if row.isSelected, door.stars == nil {
            Image(systemName: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func tags(_ model: KnownModel) -> some View {
        if model.capabilities?.contains(.vision) == true {
            Image(systemName: ImageModelChoice.markerGlyph)
                .font(.caption)
                .foregroundStyle(theme.color(\.ink2))
                .fixedSize()
                .accessibilityLabel(ImageModelChoice.marker)
        }
        // RETIRING, next to `new` and in its place when both would
        // show: a model on its way out is the more decision-relevant
        // fact, and two badges is where the name starts truncating.
        if model.isRetiring {
            badge("retiring", WarningTone.color)
        } else if model.isNew {
            badge("new", Color.accentColor)
        }
    }

    private func meta(_ model: KnownModel) -> some View {
        Text(model.metaLabel)
            .font(.caption)
            .foregroundStyle(theme.color(\.ink2))      // reference data, in the quiet ink
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()                      // price stays intact; the name yields first
    }

    private func badge(_ text: String, _ tint: Color) -> some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.13)))
            .fixedSize()
    }

    // Trust-tier badge is now the file-level `confidentialityTag(_:)` so the inline
    // add-provider rows can render it identically to the browser.

    /// Extracts the input price from "$2.00/$6.00" → 2.00
    private func inputPrice(_ model: KnownModel) -> Double {
        let s = model.price.drop(while: { $0 == "$" })
        return Double(s.prefix(while: { $0.isNumber || $0 == "." })) ?? 0
    }
}

// MARK: Where → get → "browse X · add key"
//
// The place is already chosen, so: no preset grid, title "add {vendor} key",
// endpoint filled, and the key field is the whole job. Previews per provider
// because each one's identity tile, signup link and model section differ — and
// brave answers has no model browser at all.

#Preview("Where → add near.ai key") {
    AddEditProviderView(mode: .add, initialPreset: .nearAI)
        .environment(ProviderStore(inMemory: true))
}

#Preview("Where → add grok key") {
    AddEditProviderView(mode: .add, initialPreset: .grok)
        .environment(ProviderStore(inMemory: true))
}

#Preview("Where → add fireworks key") {
    AddEditProviderView(mode: .add, initialPreset: .fireworks)
        .environment(ProviderStore(inMemory: true))
}

#Preview("Where → add openrouter key") {
    AddEditProviderView(mode: .add, initialPreset: .openRouter)
        .environment(ProviderStore(inMemory: true))
}

#Preview("Where → add nvidia key") {
    AddEditProviderView(mode: .add, initialPreset: .nvidia)
        .environment(ProviderStore(inMemory: true))
}

#Preview("Where → add brave answers key") {
    // Fixed model, single-turn: connection check, no model browser.
    AddEditProviderView(mode: .add, initialPreset: .braveAnswers)
        .environment(ProviderStore(inMemory: true))
}

#Preview("Edit Provider") {
    // Cloud preset detail: identity tile + quiet "open console" (not "get api key").
    AddEditProviderView(mode: .edit(Provider.nearAI))
        .environment(ProviderStore(inMemory: true))
}

// Brave publishes no model list, so this screen shows a connection check instead
// of a model picker — there is nothing to fetch, pick, or refresh.
/// A KEYED cloud setup — the state this screen is opened in most of the time, and the
/// one a canvas could not show: the key comes from the Keychain, which is empty here.
///
/// Both destructive actions are visible, which is the point of having two. Revoking a
/// key at the vendor means clearing it here, and that used to require emptying the
/// field and saving — an edit gesture for a removal — so the only obvious button
/// deleted the whole setup and took the equipped models with it.
///
/// The key field looks EMPTY in this render and isn't: a `SecureField`'s dots don't
/// draw in a preview snapshot. The copy button beside it and the `remove key` section
/// below both appear only when a key is present, so they are the proof.
#Preview("Edit Provider — keyed") {
    let store = ProviderStore(inMemory: true)
    var near = Provider.nearAI
    near.equippedModels = ["z-ai/glm-5.2", "z-ai/glm-5.1"]
    store.providers = [near]
    return AddEditProviderView(mode: .edit(near),
                               keyOverride: "near-sk-preview-000000000000000000")
        .environment(store)
}

/// What `places & keys` opens now: a SERVER-and-key page. No model field, no fetch, no
/// "use this provider" — those belong to the Where chip, and having them here is what
/// made a key look like a property of a model.
///
/// The model is not lost, only absent: `save()` writes back what was loaded, so the
/// equipped set and the active id survive.
/// Every failure this screen can show, which none of them had a preview for — nine
/// strings that are the only explanation a user gets for a setup that won't connect.
///
/// Also the on-device state that exposed the duplicate: the message
/// no longer carries its own "try again", because the button directly above it —
/// "refresh models" here, "test connection" in the connection section — already runs
/// the same probe.
#Preview("Add key — connection failed") {
    AddEditProviderView(mode: .add,
                        connOverride: .failed(.unauthorized),
                        initialPreset: .grok)
        .environment(ProviderStore(inMemory: true))
}

/// A SAVED provider whose key was removed — reachable via "remove key" above.
/// Edit mode with an empty field, so it is exactly the state the old
/// `!isEditing` gate stranded: the screen asks for a key and, before the gate
/// moved to "field is empty", offered no way to get one.
#Preview("Server & key — cloud, key removed") {
    let store = ProviderStore(inMemory: true)
    var near = Provider.nearAI
    near.equippedModels = ["z-ai/glm-5.2"]
    store.providers = [near]
    return AddEditProviderView(scope: .serverAndKey, mode: .edit(near),
                               keyOverride: "")
        .environment(store)
}

#Preview("Server & key — cloud") {
    let store = ProviderStore(inMemory: true)
    var near = Provider.nearAI
    near.equippedModels = ["z-ai/glm-5.2", "z-ai/glm-5.1"]
    store.providers = [near]
    return AddEditProviderView(scope: .serverAndKey, mode: .edit(near),
                               keyOverride: "near-sk-preview-000000000000000000")
        .environment(store)
}

/// The same page for a machine — which CAN need a key (llama.cpp and vLLM both take
/// `--api-key`, and a proxied Ollama can want a bearer token), so the field is here
/// too. This one is keyless, which is the common case.
#Preview("Server & key — machine") {
    let store = ProviderStore(inMemory: true)
    var box = Provider(name: "ringzero", endpoint: "https://ringzero.tailnet-name.ts.net:11434/v1",
                       model: "gemma4:e4b", requiresAPIKey: false)
    box.equippedModels = ["gemma4:e4b", "qwen3.5:4b"]
    store.providers = [box]
    return AddEditProviderView(scope: .serverAndKey, mode: .edit(box))
        .environment(store)
}

#Preview("Edit Provider — Brave (no models)") {
    AddEditProviderView(mode: .edit(Provider.braveAnswers))
        .environment(ProviderStore(inMemory: true))
}

// The cloud previews below build their rows through the ADAPTER, from a sample of
// the real wire payload — not from the curated block. The curated lists always
// looked right in a preview, which is exactly how the live pickers came to render
// bare ids with no price or vendor without anyone noticing.

/// Grok rows as the app builds them, from a sample of the real
/// `/v1/language-models` + `/v1/models` pair. Shared with the parity preview at
/// the bottom of this file so the two can't drift into two fixtures.
private func previewGrokRows() -> [KnownModel] {
    let sample = """
    {"models":[
     {"id":"grok-4.5","created":1782691200,"input_modalities":["text","image"],
      "prompt_text_token_price":20000,"completion_text_token_price":60000},
     {"id":"grok-4.3","created":1776384000,"input_modalities":["text","image"],
      "prompt_text_token_price":12500,"completion_text_token_price":25000},
     {"id":"grok-build-0.1","created":1776297600,"input_modalities":["text","image"],
      "prompt_text_token_price":10000,"completion_text_token_price":20000},
     {"id":"grok-4.20-0309-reasoning","created":1773014400,"input_modalities":["text","image"],
      "prompt_text_token_price":12500,"completion_text_token_price":25000}]}
    """
    let list = try! JSONDecoder().decode(XAIAdapter.LanguageModelsResponse.self, from: Data(sample.utf8))
    return XAIAdapter.buildModels(
        from: list.models.map(XAIAdapter.Entry.init(language:)),
        contexts: ["grok-4.5": 500_000, "grok-4.3": 1_000_000,
                   "grok-build-0.1": 256_000, "grok-4.20-0309-reasoning": 1_000_000],
        // Pinned, like the near.ai live preview below: the badge is part of what
        // makes these rows match, so it must not depend on the clock.
        now: previewNow)
}

/// 2026-07-29, so `isNew` is asserted by the fixture rather than by the calendar.
private let previewNow: Date = {
    var when = DateComponents()
    when.year = 2026; when.month = 7; when.day = 29
    when.timeZone = TimeZone(identifier: "UTC")
    return Calendar(identifier: .gregorian).date(from: when)!
}()

#Preview("Model Browser — Grok") {
    ModelBrowserView(selectedModel: .constant("grok-4.5"), door: .init(models: previewGrokRows()))
}

#Preview("Model Browser — LM Studio (local)") {
    let sample = """
    {"data":[
     {"id":"qwen2.5-7b-instruct","type":"llm","publisher":"bartowski","arch":"qwen2",
      "quantization":"Q4_K_M","state":"loaded","max_context_length":32768,
      "capabilities":["tool_use"]},
     {"id":"gemma-4-e4b-it-qat@q4_k_xl","type":"vlm","publisher":"unsloth","arch":"gemma4",
      "quantization":"Q4_K_XL","state":"not-loaded","max_context_length":131072,
      "capabilities":["tool_use"]},
     {"id":"gemma-4-e4b-it-qat@q2_k_xl","type":"vlm","publisher":"unsloth","arch":"gemma4",
      "quantization":"Q2_K_XL","state":"not-loaded","max_context_length":131072,
      "capabilities":["tool_use"]},
     {"id":"text-embedding-nomic-embed-text-v1.5","type":"embeddings","publisher":"nomic-ai",
      "arch":"nomic-bert","quantization":"Q4_K_M","state":"not-loaded","max_context_length":2048}]}
    """
    let list = try! JSONDecoder().decode(LMStudioAdapter.ModelsResponse.self, from: Data(sample.utf8))
    return ModelBrowserView(selectedModel: .constant("qwen2.5-7b-instruct"),
                            door: .init(models: LMStudioAdapter.buildModels(from: list.data)))
}

/// The near.ai catalog as the app builds it, from a captured `/v1/models`.
///
/// Real `created` values from a captured `/v1/models`, and `now` pinned to
/// 2026-07-29, so the badge is asserted rather than left to the clock: glm-5.2
/// (2026-06-17, 42 days) wears it and Qwen3.6-27B / DeepSeek-V4-Flash
/// (2026-06-04, 55 days) do not. Those last two were the rows the frozen
/// snapshot was still badging.
///
/// `models: []` is the cold case: nothing saved yet, so anything on screen
/// came from the live path.
#Preview("Model Browser — near.ai · live") {
    let sample = """
    {"object":"list","data":[
     {"id":"z-ai/glm-5.2","created":1781700379,"owned_by":"nearai","name":"GLM 5.2",
      "pricing":{"input":1.4,"output":4.4},"context_length":1000000,
      "supported_features":["tools"],"input_modalities":["text"]},
     {"id":"deepseek/deepseek-v3.2","created":1781515743,"owned_by":"nearai","name":"DeepSeek V3.2",
      "pricing":{"input":0.27,"output":0.41},"context_length":163840,
      "supported_features":["tools"],"input_modalities":["text"]},
     {"id":"Qwen/Qwen3.6-27B-FP8","created":1780589812,"owned_by":"nearai","name":"Qwen3.6 27B",
      "pricing":{"input":0.33,"output":3.25},"context_length":262144,
      "supported_features":["tools"],"input_modalities":["text"]},
     {"id":"deepseek-ai/DeepSeek-V4-Flash","created":1780561470,"owned_by":"nearai","name":"DeepSeek V4 Flash",
      "pricing":{"input":0.17,"output":0.35},"context_length":1000000,
      "supported_features":["tools"],"input_modalities":["text"]},
     {"id":"google/gemini-3.5-flash","created":1779214705,"owned_by":"openrouter","name":"Gemini 3.5 Flash",
      "pricing":{"input":0.3,"output":2.5},"context_length":1048576,
      "supported_features":["tools"],"input_modalities":["text","image"]}
    ]}
    """
    var when = DateComponents()
    when.year = 2026; when.month = 7; when.day = 29
    when.timeZone = TimeZone(identifier: "UTC")
    let pinned = Calendar(identifier: .gregorian).date(from: when)!
    return ModelBrowserView(
        selectedModel: .constant("z-ai/glm-5.2"),
        door: .init(
            liveLoader: {
                guard let list = try? JSONDecoder().decode(
                    NearAIModelCatalog.ModelsResponse.self, from: Data(sample.utf8)
                ) else { return nil }
                return await NearAIModelCatalog.buildModels(from: list.data, now: pinned)
            },
            showsConfidentialityTags: true))
}

/// Fireworks rows as the app builds them, from a sample of the real control-plane
/// list. Shared with the parity preview below.
///
/// `createTime` values are the REAL ones from that capture (2026-07-25), because
/// two things a Fireworks row does are derived from them and both were invisible
/// while the field was missing from this sample: the `new` badge, and the vendor
/// ordering (each section ranked by its newest model). Against `previewNow`,
/// glm 5.2 (2026-06-16, 43 days) earns the badge and kimi k2.7 code (47 days)
/// just misses it — which is the badge working, not the badge broken.
/// near.ai rows shaped like the live catalogue's: one row per tier, so the
/// parity preview shows the tags a near.ai browse actually carries.
private func previewNearAIRows() -> [KnownModel] {
    [
        KnownModel(id: "z-ai/glm-5.3-flash", displayName: "GLM 5.3 Flash", vendor: "Z.ai",
                   price: "$0.15/$0.50", contextWindow: "1M",
                   directBaseURL: "https://glm-5-3-flash.completions.near.ai/v1"),
        KnownModel(id: "moonshotai/kimi-k3", displayName: "Kimi K3", vendor: "Moonshot",
                   price: "$3.30/$16.50", contextWindow: "1M"),
        KnownModel(id: "anthropic/claude-sonnet-5", displayName: "Claude Sonnet 5",
                   vendor: "Anthropic", price: "$2.00/$10.00", contextWindow: "1M"),
    ]
}

private func previewFireworksRows() -> [KnownModel] {
    let sample = """
    {"models":[
     {"name":"accounts/fireworks/models/kimi-k2p7-code","displayName":"Kimi K2.7 Code",
      "kind":"HF_BASE_MODEL","state":"READY","contextLength":262144,"createTime":"2026-06-12T17:00:00.491288Z",
      "supportsServerless":true,"supportsTools":true,"supportsImageInput":true},
     {"name":"accounts/fireworks/models/deepseek-v4-flash","displayName":"DeepSeek-V4-Flash",
      "kind":"HF_BASE_MODEL","state":"READY","contextLength":1048576,"createTime":"2026-04-24T04:09:07.488210Z",
      "supportsServerless":true,"supportsTools":true,"supportsImageInput":false},
     {"name":"accounts/fireworks/models/glm-5p2","displayName":"GLM 5.2",
      "kind":"HF_BASE_MODEL","state":"READY","contextLength":1048576,"createTime":"2026-06-16T17:18:13.939706Z",
      "supportsServerless":true,"supportsTools":true,"supportsImageInput":false},
     {"name":"accounts/fireworks/models/minimax-m3","displayName":"Minimax M3",
      "kind":"HF_BASE_MODEL","state":"READY","contextLength":512000,"createTime":"2026-06-11T21:52:28.589913Z",
      "supportsServerless":true,"supportsTools":true,"supportsImageInput":false},
     {"name":"accounts/fireworks/models/nemotron-3-ultra-nvfp4","displayName":"NVIDIA Nemotron 3 Ultra NVFP4",
      "kind":"HF_BASE_MODEL","state":"READY","contextLength":262144,"createTime":"2026-06-02T15:48:46.182132Z",
      "supportsServerless":true,"supportsTools":true,"supportsImageInput":false},
     {"name":"accounts/fireworks/models/gpt-oss-20b","displayName":"OpenAI gpt-oss-20b",
      "kind":"HF_BASE_MODEL","state":"READY","contextLength":131072,"createTime":"2025-08-04T22:11:06.445132Z",
      "supportsServerless":true,"supportsTools":false,"supportsImageInput":false},
     {"name":"accounts/fireworks/models/qwen3-embedding-8b","displayName":"Qwen3 Embedding 8B",
      "kind":"EMBEDDING_MODEL","state":"READY","contextLength":40960,"createTime":"2025-08-20T16:24:50.233084Z",
      "supportsServerless":true,"supportsTools":false,"supportsImageInput":false}]}
    """
    let list = try! JSONDecoder().decode(FireworksAdapter.ModelsResponse.self, from: Data(sample.utf8))
    return FireworksAdapter.buildModels(from: list.models, now: previewNow)
}

#Preview("Model Browser — Fireworks") {
    ModelBrowserView(selectedModel: .constant("accounts/fireworks/models/kimi-k2p7-code"),
                     door: .init(models: previewFireworksRows()))
}

/// The comparison being made on the device: the three cloud catalogues side
/// by side, each rendered by the browser the Where sheet opens.
///
/// They did not look alike, and the difference was never the design — it was what
/// reached the rows. near.ai fetched live from this sheet and grok and fireworks
/// did not, so they fell back to a curated snapshot: `grokDisplayNames` is a NAME
/// table (`price: ""`, no context, no badge) and `fireworksPrices` is a PRICE
/// table (no context, no badge). One column had a full right-hand rail, one had
/// half of it, one had nothing.
///
/// All three columns now come through `ModelCatalog.liveCatalog` in the app, so
/// all three carry the same run: name · badge · price · context. near.ai keeps
/// its confidentiality grouping — that is a near.ai FACT, not a fourth row shape,
/// and it is the one difference that should survive.
#Preview("Model Browser — cloud parity", traits: .fixedLayout(width: 1240, height: 880)) {
    HStack(spacing: 0) {
        ModelBrowserView(selectedModel: .constant("grok-4.5"), door: .init(models: previewGrokRows()))
        Divider()
        ModelBrowserView(selectedModel: .constant("accounts/fireworks/models/kimi-k2p7-code"),
                         door: .init(models: previewFireworksRows()))
        Divider()
        ModelBrowserView(selectedModel: .constant("z-ai/glm-5.3-flash"),
                         door: .init(models: previewNearAIRows(), showsConfidentialityTags: true))
    }
}
