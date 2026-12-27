//
//  ContentView.swift
//  teemoon
//
//  Created by Jordan Singer on 10/4/24.
//

import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import os

struct ContentView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ProviderStore.self) private var providerStore
    @Environment(ConfidentialSession.self) private var confidentialSession
    @Environment(\.modelContext) var modelContext
    @Environment(ChatGeneration.self) var llm
    @State var showSettings = false
    @State var showSettingsProviders = false
    /// Set by the web-answers chip before it opens settings, so the sheet lands
    /// on search rather than on the settings index.
    @State var showSettingsSearch = false
    /// Medium for the settings index, large when we deep-link past it.
    ///
    /// A fixed `.medium` cut the search screen off at the api key field — its
    /// keychain footer, which says the key is not synced, was not on screen at
    /// all. The index is a short list and looks right at half height; anything
    /// reached by a deep link is a full screen of content and is not.
    @State var settingsDetent: PresentationDetent = .medium
    @State var showChats = false
    /// 1.1.2 exposure filter (4A / D1 / Q1): the chats list, the transcript divider and the trust sheet read it.
    @State private var exposureWatch = ExposureWatch()
    @State private var chatImport = ChatImportModel()
    /// The Files import sheet until its dismissal finishes: the delete offer waits for it.
    @State private var importSheetUp = false
    /// A failed import's alert, raised once the file picker has gone.
    @State private var importAlert: ChatImportText.Alert?
    @State var currentThread: Thread?
    @FocusState var isPromptFocused: Bool
    #if os(iOS)
    /// The composer is a UIKit field outside SwiftUI's focus system: ask it for the keyboard here too.
    @State private var composerFocus = ComposerFocus()
    #endif
    /// The store-open failure banner: shown once at launch when the app is
    /// running on the in-memory fallback (see `TeemoonApp.storeOpenFailure`).
    @State private var showStoreFailure = TeemoonApp.storeOpenFailure != nil
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The sidebar shown or folded by the system's sidebar button ( A2), and what was last chosen for it.
    @State private var columns: SidebarColumns
    /// How often the person has asked for the list.
    @State private var listAsks = 0
    /// One chat model across both shells: unfolding or folding must not drop a draft or a reply in flight.
    @State private var chatModel = ChatView.makeViewModel()
    /// The whole window, safe areas and keyboard included; zero before the first layout. Its width sets the sidebar's
    /// (375 from 900, call 3).
    @State private var measuredWindow: CGSize = .zero
    private var window: CGSize { measuredWindow == .zero ? WindowSize.ofScene : measuredWindow }
    @State private var windowContentWidth: CGFloat = 0
    #if os(iOS)
    /// Where the list's column ends on screen; the split view's own divider follows it (ListEdgeCover).
    @State private var listEdge: CGFloat = 0
    #endif

    init(columnVisibility: NavigationSplitViewVisibility = .all, currentThread: Thread? = nil) {
        _columns = State(initialValue: SidebarColumns(columnVisibility))
        _currentThread = State(initialValue: currentThread)
    }

    private var layout: WindowLayout {
        WindowLayout.resolve(horizontalSizeClass: horizontalSizeClass, window: window, device: DeviceLayout.current)
    }

    /// `showSettings` on the one surface this width uses (SurfaceRoute).
    private func settingsShown(as presentation: SettingsPresentation) -> Binding<Bool> {
        Binding(get: { SurfaceRoute.shows(showSettings, route: layout.settingsPresentation, as: presentation) },
                set: { showSettings = $0 })
    }

    private func settingsView(_ presentation: SettingsPresentation) -> some View {
        SettingsView(currentThread: $currentThread, openToProviders: $showSettingsProviders,
                     openToSearch: $showSettingsSearch, presentation: presentation)
            .environment(llm)
            .environment(chatImport)
    }

    private func settingsDismissed() {
        if chatImport.showChatsRequested {
            chatImport.showChatsRequested = false
            revealChats()
        }
    }

    private func revealChats() {
        switch layout.chatsReveal {
        case .sheet: showChats = true
        case .sidebar: personShowsList()
        }
    }

    /// The list brought up by the person, not by the layout: it wins over an open inspector (WhereInspector.step).
    private func personShowsList() {
        PaneSlide.begin()
        withAnimation { columns.choose(.all) }
        listAsks += 1
    }

    #if DEBUG
    /// Once-per-process guard for UI-test seeding — see the .task below.
    @MainActor static var didSeedForUITests = false

    private static let seedPresets: [String: Provider] = [
        "nearai": .nearAI, "near.ai": .nearAI, "near": .nearAI,
        "grok": .grok, "xai": .grok, "fireworks": .fireworks,
        "openrouter": .openRouter, "nvidia": .nvidia,
        "brave": .braveAnswers, "braveanswers": .braveAnswers,
    ]

    static func seededCloudProvider(preset: String, env: [String: String]) -> Provider? {
        guard var seeded = seedPresets[preset.lowercased()] else { return nil }
        let override = env["UITEST_SEED_MODEL"] ?? (seeded.isNearAI ? env["UITEST_SEED_NEARAI_MODEL"] : nil)
        if let override, !seeded.isFixedAnswerService { seeded.model = override }
        // 's send rig: a model that reads photos, as near.ai's live list would say, so a photo send goes out.
        if env["UITEST_SEED_SEES_IMAGES"] == "1" { seeded.modelCapabilities = [.vision] }
        return seeded
    }
    #endif

    var body: some View {
        Group {
            switch layout {
            case .split:
                NavigationSplitView(columnVisibility: $columns.shown) {
                    ChatsListView(currentThread: $currentThread, isPromptFocused: $isPromptFocused)
                    #if os(iOS)
                    .background {
                        Color.clear.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { listEdge = $0 }
                            .ignoresSafeArea()
                            .accessibilityHidden(true)
                    }
                    #endif
                    #if os(macOS)
                    .navigationSplitViewColumnWidth(min: 240, ideal: 240, max: 320)
                    #else
                    .navigationSplitViewColumnWidth(WindowLayout.sidebarWidth(window: window.width))
                    #endif
                } detail: {
                    ChatView(currentThread: $currentThread, isPromptFocused: $isPromptFocused, showChats: $showChats, showSettings: $showSettings, showSettingsProviders: $showSettingsProviders, showSettingsSearch: $showSettingsSearch, viewModel: chatModel)
                }
                #if os(iOS)
                // Side by side at the Duo's 951 pt, never the list over the chat.
                .navigationSplitViewStyle(.balanced)
                .modifier(ListEdgeCover(shown: columns.shown != .detailOnly, edge: listEdge, chat: Themes.of(settings.appTheme)))
                #endif
            case .stack:
                ChatView(currentThread: $currentThread, isPromptFocused: $isPromptFocused, showChats: $showChats, showSettings: $showSettings, showSettingsProviders: $showSettingsProviders, showSettingsSearch: $showSettingsSearch, viewModel: chatModel)
            }
        }
        // Behind every safe area, the keyboard's too: the keyboard must never change the layout.
        .background {
            Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { measuredWindow = $0 }
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowContentWidth = $0 }
        .environment(\.windowLayout, layout)
        .environment(\.windowWidth, window.width)
        .environment(\.windowContentWidth, windowContentWidth)
        .environment(\.sidebarShown, layout == .stack || columns.shown != .detailOnly)
        .environment(\.sidebarToggle, SidebarToggle(
            show: { shown in
                PaneSlide.begin()
                withAnimation { columns.choose(shown ? .all : .detailOnly) }
            },
            ask: { personShowsList() },
            asks: listAsks))
        .onChange(of: layout) { _, now in
            columns.layoutChanged(to: now)
        }
        .environment(llm)
        .environment(exposureWatch)
        // The index is the trust sheet's; a near.ai setup or near.ai history loads it, or an incident never reaches the list.
        .task(id: providerStore.providers.contains(where: \.isNearAI) || exposureWatch.nearaiHistory) {
            let configured = providerStore.providers.contains(where: \.isNearAI)
            if exposureWatch.nearaiConfigured != configured {
                exposureWatch.nearaiConfigured = configured
                exposureWatch.refresh(context: modelContext)
            }
            if configured || exposureWatch.nearaiHistory, !HostedTestRun.isActive { AuditIndex.shared.loadIfNeeded() }
        }
        // Re-read when the index changes, and each minute: an incident's warning period ends on the clock.
        .task(id: AuditIndex.shared.index?.incidents) {
            while !Task.isCancelled {
                exposureWatch.refresh(context: modelContext)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // Q1: the trust sheet dismisses itself first; the list opens once it has gone.
        .onChange(of: exposureWatch.openFilteredRequested) { _, requested in
            guard requested else { return }
            if layout.chatsReveal == .sidebar { personShowsList(); return }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                showChats = true
            }
        }
        #if os(macOS)
        // File ▸ New Chat. Same effect as the sidebar's "+": drop the current
        // thread so the next message starts a fresh one, and put the caret in
        // the composer — a menu command that left focus elsewhere would make the
        // user click before typing, which is exactly what ⌘N exists to avoid.
        .onReceive(NotificationCenter.default.publisher(for: .teemoonNewChat)) { _ in
            currentThread = nil
            isPromptFocused = true
        }
        #endif
        // A tapped reply notice: its chat, over whatever was open.
        .onChange(of: ReadyNoticeCenter.shared.openRequest, initial: true) { _, id in
            guard let id else { return }
            ReadyNoticeCenter.shared.openRequest = nil
            guard let thread = try? modelContext.fetch(FetchDescriptor<Thread>(predicate: #Predicate { $0.id == id }))
                .first, !thread.isDeleted else { return }
            showSettings = false
            showChats = false
            currentThread = thread
        }
        .alert("couldn't open your conversations", isPresented: $showStoreFailure) {
            Button("ok", role: .cancel) {}
        } message: {
            Text("your chat history is still on this device — nothing was deleted — "
                + "but this build couldn't open it, so it is running without "
                + "history. error: \(TeemoonApp.storeOpenFailure ?? "unknown")")
        }
        .task {
            // Tiers FIRST, and synchronously cheap: what a near.ai model is
            // decides whether the row claims encryption, and the id guess
            // answers "own fleet" for anything it has not seen.
            LiveCatalogStore.shared.seedNearAITiers()
            // A saved near.ai setup can outlive its model (GLM-5.2, 2026-09-11):
            // move it to what near.ai serves, then re-verify if it was active.
            #if DEBUG
            guard !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
            #endif
            guard !HostedTestRun.isActive else { return }
            let moved = await providerStore.healRetiredNearAIModelsFromLive()
            if moved.contains(where: { $0.id.uuidString == providerStore.currentProviderID }) {
                confidentialSession.refreshAttestation()
            }
        }
        .task {
            // Release never reads the UI-test flag: a store launch is never a test run (audit 2026-12-08).
            #if DEBUG
            let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
            #else
            let isUITesting = false
            #endif
            // The chat index reconciles here and not from a hook, because the
            // reconciler is what makes hooks optional: Siri appends, a crash
            // mid-write, or an older build all leave the index stale, and a full
            // rebuild of the reference store costs 0.23 s.
            // Configure HERE and not during container creation: that is a lazy
            // static initialiser, and hopping to the main actor from inside one
            // deadlocks if a background thread got there first. This closure is
            // already main-actor, and a UI-test run leaves `storeURL` nil so no
            // sidecar is created at all.
            if let storeURL = TeemoonApp.conversationStoreURL, !isUITesting {
                ChatSearchService.shared.configure(storeURL: storeURL,
                                                   isStoredInMemoryOnly: false)
            }
            await ChatSearchService.shared.reconcile(in: modelContext)
            // Re-harden AFTER reconcile, never before: the sqlite is created
            // lazily by the first index write, so on the sidecar's first launch
            // an earlier reharden finds no file and no-ops — shipping a session
            // of plaintext history into backups before the second launch.
            ChatSearchService.shared.rehardenIfNeeded()
            #if DEBUG
            if isUITesting { UITestStoreSeeding.seedIncidentIndex() }
            // UI-test seeding: boot straight into a configured near.ai provider
            // so end-to-end tests can drive the real attestation flow without
            // onboarding. DEBUG-only, gated on --uitesting.
            // A whole multi-tier setup, for capture rigs (UITestSetupSeed.swift).
            if isUITesting,
               !Self.didSeedForUITests,
               let json = ProcessInfo.processInfo.environment["UITEST_SEED_SETUP"],
               let setup = UITestSetupSeed.parse(json),
               setup.apply(to: providerStore, presetLookup: { Self.seedPresets[$0.lowercased()] }) {
                Self.didSeedForUITests = true
            }
            if isUITesting,
               !Self.didSeedForUITests {
                let env = ProcessInfo.processInfo.environment
                let presetName = env["UITEST_SEED_PRESET"]
                    ?? (env["UITEST_SEED_NEARAI_MODEL"] != nil ? "nearai" : nil)
                if let presetName,
                   let seeded = Self.seededCloudProvider(preset: presetName, env: env) {
                    // Authoritative in test mode: replace whatever a previous
                    // simulator run persisted, so every test starts from its own
                    // declared state. Once per process — .task can re-fire on
                    // appearance changes (e.g. after a sheet dismisses), and
                    // re-seeding mid-test would silently revert edits the test
                    // itself made (observed: a saved model change snapped back).
                    Self.didSeedForUITests = true
                    os_log(.error, "[uitest] seeding %{public}@ model=%{public}@",
                           presetName, seeded.model)
                    providerStore.providers.removeAll()
                    providerStore.addProvider(seeded)
                    providerStore.currentProviderID = seeded.id.uuidString
                    // Key from a host file the runner staged (or a path-only
                    // home env), never from a process-environment secret.
                    // Overwrite so a stale Keychain slot cannot 401.
                    os_log(.error,
                           "[uitest] key lookup preset=%{public}@ staged=%{public}@ teemoonHome=%{public}@ simHome=%{public}@",
                           presetName,
                           UITestHostSecrets.stagedKeysDirectory ?? "nil",
                           UITestHostSecrets.teemoonHostHome ?? "nil",
                           UITestHostSecrets.simulatorHostHome ?? "nil")
                    if env["UITEST_SEED_NO_KEY"] == "1" {
                        // A keyed setup saved WITHOUT a key — the state the
                        // no-key send gate and the "needs key" badge exist for.
                        try? providerStore.setCredential("", forEndpoint: seeded.endpoint,
                                                         legacyID: seeded.id)
                        os_log(.error, "[uitest] seeded %{public}@ with no key", presetName)
                    } else if let fromFile = UITestHostSecrets.keyFromHostFile(preset: presetName) {
                        do {
                            try providerStore.setCredential(fromFile, forEndpoint: seeded.endpoint,
                                                            legacyID: seeded.id)
                            os_log(.error, "[uitest] seeded %{public}@ key from host file", presetName)
                        } catch {
                            os_log(.error, "[uitest] could not write %{public}@ key from host file", presetName)
                        }
                    } else if env["UITEST_SEED_ATTESTATION"] != nil || env["UITEST_SEED_PLACEHOLDER_KEY"] == "1" {
                        // An OFFLINE trust seed never reaches a server, so the
                        // key's value is irrelevant — but the no-key send gate
                        // runs before the trust gate, and on a machine with no
                        // key file (the GitHub runner) it answered first:
                        // "no api key" where the test expected "sending blocked"
                        // (2026-09-10). A placeholder keeps the trust gate under test. A catalogue served from
                        // the no-live-net fixtures asks for one too: keyless, the preset row opens the key form.
                        try? providerStore.setCredential("uitest-offline-seed",
                                                         forEndpoint: seeded.endpoint, legacyID: seeded.id)
                        os_log(.error, "[uitest] seeded %{public}@ with a placeholder key (offline trust seed)", presetName)
                    } else {
                        // No key file on this machine (the GitHub runner, or
                        // `UITEST_NO_HOST_KEYS=1`): clear the slot too, so a key a
                        // previous simulator run stored cannot make the runner's
                        // keyless state pass here.
                        try? providerStore.setCredential("", forEndpoint: seeded.endpoint,
                                                         legacyID: seeded.id)
                        os_log(.error, "[uitest] no host-file key for %{public}@ — slot cleared", presetName)
                    }
                }
            }
            // The same door for a LOCAL provider, so the self-hosted surfaces —
            // the machine glyph, "on your own machine", the trust sheet that
            // replaces the ladder — can be driven without hand-entering an
            // endpoint. Keyless and non-attested, exactly as a user's would be.
            // A second, NOT active local setup beside the cloud seed — for the
            // switch-then-send tests. The plain seed below stays one-provider.
            if isUITesting, Self.didSeedForUITests,
               let endpoint = ProcessInfo.processInfo.environment["UITEST_SEED_ALSO_LOCAL_ENDPOINT"],
               !providerStore.providers.contains(where: { $0.endpoint == endpoint }) {
                let model = ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_MODEL"] ?? "local-model"
                providerStore.addProvider(Provider(name: "local", endpoint: endpoint, model: model,
                                                   requiresAPIKey: false))
            }
            if isUITesting,
               !Self.didSeedForUITests,
               let endpoint = ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_ENDPOINT"] {
                Self.didSeedForUITests = true
                let model = ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_MODEL"] ?? "local-model"
                os_log(.error, "[uitest] seeding LOCAL provider endpoint=%{public}@ model=%{public}@",
                       endpoint, model)
                // B4: a label naming a vendor ("Fireworks") is how the error card finds its console
                var seeded = Provider(name: ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_NAME"] ?? "local",
                                      endpoint: endpoint, model: model, requiresAPIKey: false)
                // B9: a server that answers one question at a time, as Brave
                // Answers' preset does — the same `maxMessages` path, on the fake.
                if let max = ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_MAX_MESSAGES"].flatMap(Int.init) {
                    seeded.maxMessages = max
                }
                // A second equipped model on the same endpoint, so Where has two
                // rows a test can switch between without a second server.
                if let other = ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_MODEL_B"],
                   !other.isEmpty {
                    seeded.equippedModels = [model, other]
                }
                if ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_SEES_IMAGES"] == "1" {
                    seeded.modelCapabilities = [.vision]
                }
                providerStore.providers.removeAll()
                providerStore.addProvider(seeded)
                providerStore.currentProviderID = seeded.id.uuidString
                // What the Where probe would have recorded (an in-memory store records no probe).
                if ProcessInfo.processInfo.environment["UITEST_SEED_LOCAL_KIND"] == "ollama" {
                    ReasoningControl.seededKinds[seeded.endpoint] = .ollama
                }
            }
            // And the same door for an ON-DEVICE provider (MLX), so a UI test can
            // drive real local inference — including the tool round — without
            // tapping through Settings to download and select a model. The
            // weights must already be present; the test skips if they are not.
            if isUITesting,
               !Self.didSeedForUITests,
               let repoID = ProcessInfo.processInfo.environment["UITEST_SEED_ONDEVICE_MODEL"] {
                Self.didSeedForUITests = true
                os_log(.error, "[uitest] seeding ON-DEVICE provider model=%{public}@", repoID)
                // Catalog entries only: a model now carries a pinned revision
                // and checksum, so there is nothing sensible to invent for a
                // repo id that is not in the catalog.
                if let catalogEntry = LocalModelCatalog.model(id: repoID) {
                    let seeded = Provider.local(catalogEntry)
                    providerStore.providers.removeAll()
                    providerStore.addProvider(seeded)
                    providerStore.currentProviderID = seeded.id.uuidString
                } else {
                    os_log(.error, "[uitest] %{public}@ is not in the catalog — not seeding", repoID)
                }
            }
            // Grounding is a separate Keychain slot (`brave-grounding`), not a
            // provider credential. Opt-in so ordinary Product E2E does not
            // flip the sim's web-search switch.
            if isUITesting,
               ProcessInfo.processInfo.environment["UITEST_SEED_GROUNDING"] == "1" {
                if let key = UITestHostSecrets.braveGroundingKeyFromHostFile() {
                    do {
                        try settings.connectBraveGrounding(apiKey: key)
                        os_log(.error, "[uitest] seeded brave grounding key from host file")
                    } catch {
                        os_log(.error, "[uitest] could not write brave grounding key")
                    }
                } else {
                    os_log(.error, "[uitest] no host-file brave grounding key")
                }
            }
            // A placeholder key, never a host file: for tests that point UITEST_BRAVE_ENDPOINT at the fake
            if isUITesting, ProcessInfo.processInfo.environment["UITEST_SEED_GROUNDING"] == "placeholder" {
                try? settings.connectBraveGrounding(apiKey: "uitest-brave-key")
            }
            if isUITesting {
                // EVERY PRESET'S KEY SLOT that this launch did not seed starts empty. The provider store is ephemeral
                // under --uitesting, but keys live in the Keychain BY ENDPOINT, and a signed simulator keeps it: a
                // near.ai key an earlier test seeded made near.ai read "52 models" instead of "add key" in the next
                // test's where sheet (2026-10-04).
                let seededEndpoints = Set(providerStore.providers.map(\.endpoint))
                for preset in Provider.recognised where !seededEndpoints.contains(preset.endpoint) {
                    try? providerStore.setCredential("", forEndpoint: preset.endpoint, legacyID: preset.id)
                }
            }
            if isUITesting, !["1", "placeholder"].contains(ProcessInfo.processInfo.environment["UITEST_SEED_GROUNDING"] ?? "") {
                // NOT seeding grounding means a test runs KEYLESS — and a signed
                // simulator keeps its Keychain between runs, so a key an earlier
                // grounded run stored answered here instead: the keyless offer
                // tests failed on a second local run and passed on a fresh
                // simulator (2026-10-04). Clear the slot, as the provider seed does.
                try? Keychain.delete(for: BraveWebSearchTool.keychainKey)
                settings.braveGroundingEnabled = false
                os_log(.error, "[uitest] brave grounding cleared (not seeded)")
            }
            #endif
            // No first-run gate. An empty provider list is an ordinary state
            // now: the composer works, the Where chip says "choose where", and
            // the sheet behind it leads with a free on-device model.
            //
            // What used to be here presented a five-screen flow as a
            // fullScreenCover with `interactiveDismissDisabled` while nothing
            // was configured — so a new user could not look at the app before
            // committing to a vendor signup. For an audience that chose teemoon
            // over walled gardens, that was the wrong first impression, and it
            // was also the only surface still teaching near.ai-then-brave as
            // the shape of the product.
            // Focus the composer ONLY if something can answer.
            //
            // With no provider, the composer cannot send — so raising the
            // keyboard covers the bottom half of a screen whose only affordance
            // is the chip above it, and then has to dismiss again the moment the
            // user taps that chip. That produced the keyboard sliding down while
            // the Where sheet slid up: two vertical animations in opposite
            // directions, in the same region, for no reason.
            isPromptFocused = !providerStore.providers.isEmpty
            #if os(iOS)
            if !providerStore.providers.isEmpty { composerFocus.request() }
            #endif
        }
        #if os(iOS)
        .environment(composerFocus)
        #endif
        .gesture(layout == .stack && DeviceLayout.current == .phone ?
            DragGesture()
                .onChanged { gesture in
                    if !showChats && gesture.startLocation.x < 20 && gesture.translation.width > 100 {
                        Haptics.play()
                        showChats = true
                    }
                }
            : nil
        )
        .sheet(isPresented: $showChats, onDismiss: {
            // Only auto-focus for new empty threads — existing conversations
            // don't warrant assuming the user wants to type immediately.
            if currentThread?.messages.isEmpty != false {
                isPromptFocused = true
                #if os(iOS)
                composerFocus.request()
                #endif
            }
        }) {
            ChatsListView(currentThread: $currentThread, isPromptFocused: $isPromptFocused)
                // a sheet does not inherit .environment set inside the view it hangs on; without this the list has no filter
                .environment(exposureWatch)
                .environment(\.windowLayout, WindowLayout.stack)
                // Same reason as the settings sheet below: the composer chips
                // are directly behind every sheet this app presents, and the
                // default material is translucent enough to show them.
                .presentationBackground(PlatformColors.background)
                .presentationDragIndicator(.visible)
                .presentationDetents(DeviceLayout.current == .phone ? [.medium, .large] : [.large])
        }
        .onChange(of: showChats) { _, isShowing in
            // Resign focus when the sheet opens so iOS doesn't automatically
            // restore the TextField as first responder during the dismiss animation.
            if isShowing {
                isPromptFocused = false
                #if os(iOS)
                // The composer is a UIKit field outside SwiftUI's focus system: "false" alone doesn't reach it.
                ComposerTextView.dropKeyboard()
                #endif
            }
        }
        .onChange(of: showSettings) { _, isShown in
            // Read BEFORE SettingsView consumes the flags in its onAppear. The
            // deep-link bindings are set by the caller immediately before
            // `showSettings`, so they are already true by the time this fires.
            guard isShown else { return }
            settingsDetent = (showSettingsSearch || showSettingsProviders) ? .large : .medium
        }
        .sheet(isPresented: settingsShown(as: .sheet), onDismiss: settingsDismissed) {
            settingsView(.sheet)
                // OPAQUE. The default sheet material is translucent, and the
                // composer chips sat right behind this one — the Where chip
                // bled through as an orange smear across "places & keys" and
                // the web chip showed at the bottom edge. Exactly the bug
                // WhereSheetView already fixed this way; settings never got it. The pages' own ground: the sheet
                // grows for a form's page.
                .themeSheetGround()
                .presentationDragIndicator(.hidden)
                // Both detents offered on phone, so a user who lands on the
                // index can still drag up — the selection just picks the right
                // starting height.
                .presentationDetents(DeviceLayout.current == .phone
                                     ? [.medium, .large] : [.large],
                                     selection: $settingsDetent)
                .growsForSheetForms($settingsDetent)
        }
        #if os(iOS)
        // At regular width settings take the window as two columns, nothing dimmed behind a card ( V2).
        .fullScreenCover(isPresented: settingsShown(as: .columns), onDismiss: settingsDismissed) {
            settingsView(.columns)
                .presentationBackground(PlatformColors.background)
        }
        #endif
        // "show chats" on the done step: Settings (or the sheet below) closes, then the chats list opens.
        .onChange(of: chatImport.showChatsRequested) { _, requested in
            guard requested else { return }
            if showSettings {
                showSettings = false
            } else {
                chatImport.showChatsRequested = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    revealChats()
                }
            }
        }
        // A near.ai export opened from Files or the share sheet: the import sheet reads it and asks first.
        .onOpenURL { url in
            if let bundleID = Bundle.main.bundleIdentifier, ShareInbox.entryID(from: url, bundleID: bundleID) != nil {
                // Before the composer appears: the photo's send waits on this check, not on a fetch started at send.
                confidentialSession.refreshOnReturn()
                NotificationCenter.default.post(name: .teemoonShareArrived, object: nil)
                return
            }
            guard url.isFileURL, !chatImport.isBusy else { return }
            showSettings = false
            chatImport.dismissResult()
            chatImport.check(url: url, container: modelContext.container, fromOutside: true)
        }
        // A file opened from Files or the share sheet: the same sheet as Settings', at the file-chosen step.
        .sheet(isPresented: Binding(get: { chatImport.showsSheet }, set: { if !$0 { chatImport.dismissResult() } }),
               onDismiss: { importSheetUp = false }) {
            NavigationStack { NearImportView(importer: chatImport) }
                .presentationBackground(PlatformColors.background)
                .presentationDetents([.large])
        }
        .onChange(of: chatImport.showsSheet) { _, shown in if shown { importSheetUp = true } }
        .chatImportDeleteOffer(chatImport, fromOutside: true, sheetUp: importSheetUp)
        // A bad file fails while the picker is still dismissing, and an alert raised then is silently dropped.
        .onChange(of: chatImport.failureAlert) { _, alert in
            // The page shows its own alert; this one is for a file opened from outside.
            guard let alert, chatImport.openedFromOutside else { importAlert = nil; return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                if chatImport.failureAlert == alert { importAlert = alert }
            }
        }
        .alert(importAlert?.title ?? "",
               isPresented: Binding(get: { importAlert != nil },
                                    set: { if !$0 { importAlert = nil; chatImport.dismissResult() } }),
               presenting: importAlert) { _ in
            Button(ChatImportText.alertButton) { importAlert = nil; chatImport.dismissResult() }
        } message: { alert in
            if let message = alert.message { Text(message) }
        }
        #if !os(visionOS)
        .tint(settings.shownTokens.accentColor)
        .modifier(ThemeMotionScope())
        .environment(\.theme, settings.shownTokens)
        #endif
        #if os(iOS)
        .onChange(of: settings.shownTheme, initial: true) { _, _ in settings.shownTokens.applyToWindows() }
        .onChange(of: settings.appColorScheme, initial: true) { _, scheme in scheme.applyToWindows() }
        #endif
        .modifier(AppFonts(theme: Themes.of(settings.appTheme), design: settings.appFontDesign,
                           width: settings.appFontWidth))
        .modifier(LiftInk())
        .appTextSize(settings.appFontSize)
        .onAppear {
            settings.settleThemeFromTint()
            settings.incrementNumberOfVisits()
        }
    }
}


#Preview {
    ContentView()
}

#if os(iOS)
/// A2 at the Duo's unfolded size (951 × 669 pt, regular width): chats from today back to last month, one long
/// chat with code. `opensLongChat` opens it; otherwise the chat is new.
@MainActor private func duoUnfolded(_ columns: NavigationSplitViewVisibility, dark: Bool,
                                    opensLongChat: Bool = false) -> some View {
    let container = try! ModelContainer(for: Thread.self, Message.self, ImageAttachment.self,
                                        configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let day: TimeInterval = 86_400
    let chats: [(title: String, age: TimeInterval, reply: String)] = [
        ("lisbon in march", 0.1 * day, "Pack layers: mornings are cool, afternoons warm."),
        ("what is a trusted execution environment", 0.3 * day, "A TEE is hardware that runs code sealed off from the host."),
        ("sourdough starter", 2.5 * day, "Feed it twice a day at room temperature."),
        ("explain zero-knowledge proofs", 4 * day, "You prove you know a value without revealing it."),
        ("tax letter", 12 * day, "Start with the reference number at the top."),
    ]
    var longChat: Thread?
    for chat in chats {
        let thread = Thread()
        thread.title = chat.title
        thread.timestamp = Date.now.addingTimeInterval(-chat.age)
        container.mainContext.insert(thread)
        container.mainContext.insert(Message(role: .user, content: chat.title, thread: thread))
        container.mainContext.insert(Message(role: .assistant, content: chat.reply, thread: thread))
        if longChat == nil, chat.title.hasPrefix("what is") { longChat = thread }
    }
    if let longChat {
        let answer = (1...6).map { n in
            "Step \(n): the enclave measures what it runs, signs the measurement with a key fused into the chip, and "
                + "anyone can check that signature against the vendor's root before sending a word.\n\n"
                + "```swift\nlet quote = try await enclave.attest(nonce: nonce)\nguard quote.verifies(against: root) "
                + "else { throw TrustError.unverified }\n```"
        }.joined(separator: "\n\n")
        container.mainContext.insert(Message(role: .user, content: "and how do i check one?", thread: longChat))
        container.mainContext.insert(Message(role: .assistant, content: answer, thread: longChat))
    }
    let store = ProviderStore(inMemory: true)
    store.providers = [.nearAI]
    store.currentProviderID = Provider.nearAI.id.uuidString
    return ContentView(columnVisibility: columns, currentThread: opensLongChat ? longChat : nil)
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
        .environment(ChatGeneration())
        .modelContainer(container)
        .environment(\.horizontalSizeClass, .regular)
        .preferredColorScheme(dark ? .dark : .light)
}

#Preview("A2 · sidebar shown · light", traits: .fixedLayout(width: 951, height: 669)) {
    duoUnfolded(.all, dark: false)
}

#Preview("A2 · sidebar shown · dark", traits: .fixedLayout(width: 951, height: 669)) {
    duoUnfolded(.all, dark: true)
}

#Preview("A2 · folded · light", traits: .fixedLayout(width: 951, height: 669)) {
    duoUnfolded(.detailOnly, dark: false, opensLongChat: true)
}

#Preview("A2 · folded · dark", traits: .fixedLayout(width: 951, height: 669)) {
    duoUnfolded(.detailOnly, dark: true, opensLongChat: true)
}

#Preview("A2 · long chat beside the list · light", traits: .fixedLayout(width: 951, height: 669)) {
    duoUnfolded(.all, dark: false, opensLongChat: true)
}

#Preview("A2 · long chat beside the list · dark", traits: .fixedLayout(width: 951, height: 669)) {
    duoUnfolded(.all, dark: true, opensLongChat: true)
}
#endif
