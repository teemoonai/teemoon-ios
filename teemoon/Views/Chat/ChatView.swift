//
//  ChatView.swift
//  teemoon
//
//  Created by Jordan Singer on 12/3/24.
//

import SwiftUI


struct ChatView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ProviderStore.self) private var providerStore
    @Environment(ConfidentialSession.self) private var confidentialSession
    @Environment(\.modelContext) var modelContext
    @Binding var currentThread: Thread?
    @Environment(ChatGeneration.self) var llm
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    /// Lift's hairline chrome glyphs in light; nil keeps dark's weight.
    /// One glyph per action in both modes (pm 2026-11-29, q13; android d3038061): Lift's light strokes in dark too.
    private var liftGlyphWeight: Font.Weight? { .light }
    #if os(iOS)
    @Environment(ComposerFocus.self) private var composerFocus: ComposerFocus?
    #endif
    @Namespace var bottomID
    @Environment(ExposureWatch.self) private var exposureWatch: ExposureWatch?
    /// The near.ai incident's one-time sheet while it is up; IncidentSheetRule decides when it is due.
    @State private var incidentSheet: IncidentNotice.Notice?
    private let incidentSeen = IncidentSheetSeen.shared
    /// Due only while nothing else is presented over the chat: two sheets on one screen fight.
    private func incidentSheetDue(_ notices: [IncidentNotice.Notice]) -> IncidentNotice.Notice? {
        guard !showChats, !showSettings, !showActiveModelDetail, keylessProviderToEdit == nil,
              !showWhereSheet, imageWhere == nil else { return nil }
        return IncidentSheetRule.sheet(notices, seen: incidentSeen.isSeen)
    }
    @State private var viewModel: ChatViewModel = {
        let vm = ChatViewModel()
        vm.onPlayHaptic = { Haptics.play() }
        return vm
    }()
    @State private var showNoProviderAlert = false
    @State private var showNoKeyAlert = false
    @State private var showImagesUnsupportedAlert = false
    /// The keyless setup the no-key alert sends the user to edit.
    @State private var keylessProviderToEdit: Provider?
    @State private var showE2EEDegradedAlert = false
    @State private var e2eeRetrying = false
    /// Where sheet — option B chip above the composer.
    @State private var showWhereSheet = false
    /// The chat whose rename sheet is up (a long-press on the title).
    @State private var renamingThread: Thread?
    /// Detail for the model currently answering, raised by long-pressing the
    /// Where chip.
    @State private var showActiveModelDetail = false
    #if os(macOS)
    /// The everyday rung, in a popover hanging off the toolbar trust chip.
    @State private var showTrustPopover = false
    @Environment(\.openWindow) private var openWindow
    #endif
    /// Observed so the composer un-gates the moment a download finishes, with
    /// no trip back through settings to "use" the model.
    @State private var downloader = LocalModelDownloader.shared
    /// Server-side pulls, so a home model still landing on its machine blocks the
    /// send for the same reason a phone model still downloading does. Optional
    /// because not every host injects it.
    @Environment(OllamaDownloadCenter.self) private var pullCenter: OllamaDownloadCenter?
    /// Raised when send is pressed while the selected model is still arriving.
    @State private var showDownloadingAlert = false
    /// A restart tapped on mobile data, waiting on the user's answer.
    @State private var cellularRequest: CellularDownloadRequest?
    private let pathObserver = NetworkPathObserver.shared
    /// Measured height of the whole bottom inset (note + chip + composer + padding).
    @State private var bottomInsetHeight: CGFloat = 96
    /// The chat's height at rest with the composer's inset, and the composer's without the mascot's strip (MascotPlacement.shown).
    @State private var chatRest = ChatRestHeight()
    @State private var composerHeight: CGFloat = 0
    /// The composer panel's frame on screen and the screen's width: the theme row's slots and its label's bounds.
    @State private var panelFrame: CGRect = .zero
    @State private var screenWidth: CGFloat = 0
    @Environment(\.trustPresence) private var trustPresence
    /// The jump character's state: the transcript writes whether the jump is available, the character draws it.
    @State private var jumpCharacter = JumpCharacterModel()
    /// The Where chip's frame in the inset's own coordinate space. Both edges
    /// matter: the transcript stays crisp above the chip's TOP, and is fully
    /// hidden below its BOTTOM — including the gap before the composer, which is
    /// where text kept bleeding through.
    @State private var chipFrameInInset = CGRect(x: 0, y: 16, width: 0, height: 44)
    /// The theme pattern's screen-sized frame (global): the empty chat's moon keeps clear of a placed element in it.
    @State private var patternRoot: CGRect = .zero
    /// The poster title block's bottom in the window (ConversationView.posterTitleBottom).
    @State private var posterTitleBottom: CGFloat = 0
    /// Names the inset's coordinate space so the chip can be measured inside it.
    private static let insetSpace = "chatBottomInset"
    /// Shape of the transcript's bottom fade. See `ChatFadeBand`.
    private var fadeBand: ChatFadeBand {
        ChatFadeBand(chipTop: chipFrameInInset.minY,
                     chipBottom: chipFrameInInset.maxY,
                     insetHeight: bottomInsetHeight,
                     chipMinX: chipFrameInInset.minX,
                     chipWidth: chipFrameInInset.width,
                     endTrim: MascotPlacement.endTrim(mascotSize, character))
    }
    /// Deep link empty setups into Get (add provider), not Settings.
    @State private var whereOpenToGet = false
    /// "find a model that reads images": the where sheet opens the browser filtered to them.
    /// The where sheet with "reads images" on (§4e), from the attach sheet's "choose an image-capable model". An item,
    /// not a flag beside showWhereSheet: the sheet's content read that flag stale (measured, S44c).
    @State private var imageWhere: ImageWhere?
    struct ImageWhere: Identifiable { let id = UUID() }
    /// When the degraded-send alert is raised by a message RETRY (not a fresh
    /// send), the message to retry — so the same gate covers both paths.
    @FocusState.Binding var isPromptFocused: Bool
    @Binding var showChats: Bool
    @Binding var showSettings: Bool
    @Binding var showSettingsProviders: Bool
    /// Raised before `showSettings` so the sheet opens on search. See the web
    /// chip's unconfigured action.
    @Binding var showSettingsSearch: Bool

    /// Incremented when the offer card is declined, so the chip can point at
    /// itself once. A token rather than a Bool: two declines in a row must
    /// produce two pulses, and a Bool that is already true produces none.
    @State private var webChipPointToken = 0

    /// The web chip's three states, derived — never stored. A key with the
    /// toggle off is a real and distinct state from no key at all: the first
    /// is a choice the user made and can undo in one tap, the second is a
    /// setup they have not done. Collapsing them would send someone who
    /// deliberately turned search off back into settings to turn it on.
    ///
    /// The catalogue entry for the model currently answering.
    ///
    /// Prefers real published metadata — the on-device catalogue, then the
    /// provider's — and falls back to identity alone rather than to nil.
    private var activeKnownModel: KnownModel? {
        guard let provider = providerStore.activeProvider else { return nil }
        if let local = LocalModelCatalog.model(id: provider.model) { return .onDevice(local) }
        if let known = WhereProviderPresentation.browseModels(
            for: provider, apiKey: providerStore.browseCredential(for: provider))
            .first(where: { $0.id == provider.model }) { return known }
        // NEVER NIL FOR A REAL PROVIDER, or the menu renders EMPTY and the long
        // press looks broken. The catalogue consulted here is the shipped
        // snapshot, which is always behind — `deepseek-v4-flash-0731` was the
        // model answering while the table only knew the undated one, so the chip
        // naming it had no menu at all. Identity needs no catalogue; the page
        // opens with what is certain and fills in from `liveLoader`.
        return KnownModel(
            id: provider.model,
            displayName: ModelCatalog.compactName(forID: provider.model),
            vendor: WhereProviderPresentation.canonicalName(for: provider),
            price: "",
            capabilities: provider.modelCapabilities,
            confidentialityNote: WhereProviderPresentation.placeCaption(for: provider))
    }

    /// The live catalogue entry for the active model — the same fetch the model
    /// browser makes, against the provider that is actually answering.
    private func activeModelOffersLoader() -> (() async -> [ModelOffer])? {
        guard let provider = providerStore.activeProvider,
              let loader = WhereProviderPresentation.offersLoader(
                  for: provider, apiKey: providerStore.browseCredential(for: provider))
        else { return nil }
        let id = provider.model
        return { await loader(id) }
    }

    private func activeModelLiveLoader() -> (() async -> KnownModel?)? {
        guard let provider = providerStore.activeProvider,
              // ONE loader, shared with the Where sheet — including the
              // both-lookup key rule, which this reimplemented and got wrong.
              let loader = WhereProviderPresentation.liveModelsLoader(
                  for: provider,
                  apiKey: providerStore.browseCredential(for: provider),
                  homeKind: providerStore.storedKind(of: provider))
        else { return nil }
        let id = provider.model
        return { await loader()?.first { $0.id == id } }
    }

    /// What the where chip's menu offers. Two items deliberately: iOS renders a
    /// lone entry as an oversized pill, and a single-item menu is better as a
    /// direct action than as a menu.
    @ViewBuilder
    private var chipMenuItems: some View {
        if let model = activeKnownModel {
            Button {
                // The keyboard goes before the page covers the composer, or a menu on the page brings it back.
                #if os(iOS)
                ComposerTextView.dropKeyboard()
                #endif
                showActiveModelDetail = true
            } label: {
                Label("model info", systemImage: "info.circle")
            }
            // The id is what goes on the wire, and the detail page already
            // treats it as the thing worth copying.
            Button {
                #if os(iOS)
                UIPasteboard.general.string = model.id
                #endif
                Haptics.play()
            } label: {
                Label("copy model id", systemImage: "square.on.square")
            }
        }
    }

    private var webSearchState: WebSearchChip.State {
        // NOTHING EQUIPPED means grounding cannot run whatever the setting
        // says, and this is the only state that dims. It is what frees the dim
        // to mean "you cannot tap this" — while anything else is using it, the
        // signal is spent.
        guard providerStore.activeProvider != nil else { return .disabled }
        if settings.braveSearchKey.isEmpty { return .unconfigured }
        return settings.braveGroundingEnabled ? .on : .off
    }

    /// The composer panel's row rules for this model and text size (docs/COMPOSER_PANEL.md).
    private var panelPolicy: ComposerPanelPolicy {
        ComposerPanelPolicy(modelTakesTools: providerStore.activeProvider?.modelCapabilities.map { $0.contains(.tools) },
                            chipHasStatus: arrivingAnywhere != nil,
                            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                            chipShowsLevel: chipReasoningLevel != nil)
    }

    /// Developer mode's reasoning level on the where chip; nil when it shows none (docs/REASONING_LEVEL.md). Held, not
    /// computed per draw: it searches the saved model list, and only a model, mode or pick change moves it.
    @State private var chipReasoningLevel: String?

    private func refreshChipReasoningLevel() {
        let level = providerStore.activeProvider.flatMap { provider -> String? in
            // While a Think Harder runs: the level its request carries; on end, stop, failure or a refusal, the pick.
            if settings.developerModeEnabled, llm.running, let turn = viewModel.thinkHarderLevel,
               !ReasoningEffort.wasRefused(by: provider) {
                return turn
            }
            return ReasoningLevel.Setup(provider, model: provider.model, store: providerStore)
                .chipLevel(developerMode: settings.developerModeEnabled)
        }
        if level != chipReasoningLevel { chipReasoningLevel = level }
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Where the model runs, then web answers: the panel's row on iOS, the row above the field elsewhere.
    @ViewBuilder
    private var whereAndWebChips: some View {
        #if os(macOS)
        WhereChip(
            provider: providerStore.activeProvider,
            // nil unless the selected model's weights are still
            // arriving — the chip is the only place that says so
            // now, and the send button is disabled to match.
            progress: arrivingAnywhere?.fraction,
            progressLabel: arrivingWaitingLabel,
            // A HOME pull with no fraction yet has started and is
            // simply pre-bytes, so it must not read as "needs
            // download" — that badge means the weights aren't
            // coming, which for a phone model is true and here
            // isn't.
            needsDownload: arrivingModel != nil && arrivingModel?.fraction == nil,
            action: {
                Haptics.play()
                runImageEvent(.tapWhereChip)
            }
        )
        // A POPUP BUTTON OPENS A POPOVER, NOT A MODAL.
        //
        // This chip is a popup button in everything but name: it
        // shows the current value, carries the up/down chevron
        // that means "there is a list behind this", and its whole
        // job is picking one item from that list.
        //
        // It was opening a modal sheet — a card centred in the
        // window, dimming everything behind it, anchored to
        // nothing. On a Mac that is the vocabulary of a
        // consequential interruption: a save panel, a
        // confirmation. Choosing which model answers your next
        // message is neither. Safari's downloads, Xcode's scheme
        // picker, the Notes format menu — all popovers hanging
        // off the control you clicked.
        //
        // The anchoring is the point, not the chrome. A popover
        // points at its source, so the list is visibly ABOUT the
        // chip; the modal made the connection something you had
        // to remember. It also stops dimming a conversation the
        // user is likely re-reading while they choose.
        .popover(isPresented: $showWhereSheet,
                 attachmentAnchor: .rect(.bounds),
                 arrowEdge: .top) {
            WhereSheetView(openToGet: whereOpenToGet)
                .onDisappear { whereOpenToGet = false }
        }
        #else
        // A MENU, NOT A CONTEXT MENU.
        //
        // `.contextMenu` LIFTS its source out of the layout for
        // as long as it is open, and this HStack then re-centres
        // around the hole — pressing the where chip visibly slid
        // the web chip to the middle of the screen. `.fixedSize()`
        // was tried and did nothing: the chip's size was never
        // the problem, its ABSENCE was.
        //
        // `Menu(primaryAction:)` anchors a popover instead of
        // lifting anything, so nothing moves. It is also the
        // right control for a chip rather than a content row:
        // tap still opens Where — switching models is what this
        // is for and stays one tap — and a long press gets the
        // menu.
        Menu {
            chipMenuItems
        } label: {
            WhereChip(
                provider: providerStore.activeProvider,
                // nil unless the selected model's weights are
                // still arriving — the chip is the only place
                // that says so now, and the send button is
                // disabled to match.
                progress: arrivingAnywhere?.fraction,
            progressLabel: arrivingWaitingLabel,
                // A HOME pull with no fraction yet has started
                // and is simply pre-bytes, so it must not read as
                // "needs download" — that badge means the weights
                // aren't coming, which for a phone model is true
                // and here isn't.
                needsDownload: arrivingModel != nil && arrivingModel?.fraction == nil,
                // The chip's own button never fires: `Menu` owns
                // the gestures now, and hit testing is off below
                // so the inner Button cannot swallow the tap.
                action: {},
                inPanel: true,
                reasoningLevel: chipReasoningLevel
            )
            .allowsHitTesting(false)
        } primaryAction: {
            Haptics.play()
            runImageEvent(.tapWhereChip)
        }
        .buttonStyle(.plain)
        // The Menu is what VoiceOver lands on; the chip's own label stays inside it unless said here.
        .accessibilityLabel(WhereChip.accessibilityLabel(for: providerStore.activeProvider,
                                                         reasoningLevel: chipReasoningLevel))
        .accessibilityHint("opens where the model runs")
        .onReceive(UserDefaults.standard.publisher(for: \.reasoningLevels)) { _ in refreshChipReasoningLevel() }
        .onChange(of: providerStore.activeProvider, initial: true) { refreshChipReasoningLevel() }
        .onChange(of: settings.developerModeEnabled) { refreshChipReasoningLevel() }
        // A refusal is noted during the turn, not in defaults: the chip drops its level when the turn ends.
        .onChange(of: llm.running) { refreshChipReasoningLevel() }
        .onReceive(NotificationCenter.default.publisher(for: .reasoningLevelRefused).receive(on: RunLoop.main)) { _ in
            refreshChipReasoningLevel()
        }
        // The chip stops growing at xxxLarge; a long press there shows its label large.
        .accessibilityShowsLargeContentViewer()
        // The name gives way before web's word or the + and send do (docs/COMPOSER_PANEL.md).
        .layoutPriority(1)
        .modifier(PanelHitArea())
        #endif
        // WEB ANSWERS, second — never first. The Where chip
        // answers "who is replying", which has no default and
        // gates send; this one answers "may it look things up",
        // which has a working default either way. Reading order
        // is the priority order.
        if panelPolicy.showsWebChip {
            WebSearchChip(
                state: webSearchState,
                pointHereToken: webChipPointToken,
            iconOnly: panelPolicy.webIconOnly,
                action: {
                    Haptics.play()
                    if settings.braveSearchKey.isEmpty {
                        // Nothing to toggle — send them to the one
                        // screen that can change that, deep-linked
                        // so they land ON search, not on an index.
                        showSettingsSearch = true
                        showSettings = true
                    } else {
                        settings.braveGroundingEnabled.toggle()
                    }
                }
            )
            // Never shrinks: the where chip's name gives way first (docs/COMPOSER_PANEL.md).
            .fixedSize()
            #if os(iOS)
            .modifier(PanelHitArea())
            #endif
        }
    }

    private var rowChips: AnyView? {
        #if os(iOS)
        // Each chip keeps a 44 hit area reaching 5 past its 34 capsule, so -2 between them draws the table's 8.
        AnyView(HStack(spacing: -2) { whereAndWebChips })
        #else
        nil
        #endif
    }

    var chatInput: some View {
        ChatComposer(viewModel: viewModel, isPromptFocused: $isPromptFocused, onSend: { generate() },
                     onChooseImageModel: { imageWhere = ImageWhere() }, rowChips: rowChips, maxLines: panelPolicy.maxLines)
            .onChange(of: providerStore.activeProvider?.localModelID, initial: true) { _, localModelID in
                viewModel.imageLimit = ChatViewModel.imagesPerSend(localModelID: localModelID)
            }
    }

    /// A trust screen or the send gate is up over the chat: no mascot, no pattern (themes-1.1.md guardrail 8).
    private var trustPresented: Bool { trustPresence.count > 0 || showE2EEDegradedAlert }

    /// The character drawn: the theme's mascot, or the one the theme row opened from while it is up (the preview changes
    /// theme, and the composer's strip and the drag must keep theirs).
    private var character: ThemeMascot? { jumpCharacter.rowCharacter ?? theme.jumpCharacter }

    #if os(iOS)
    /// Where the theme row goes: equal slots across the panel; each character's home size is what this chat would give it.
    private var rowLayout: ThemeRowLayout? {
        guard mascotSize != nil, panelFrame.width > 0 else { return nil }
        let characters = Themes.shown.compactMap(\.jumpCharacter)
        guard characters.count == Themes.shown.count else { return nil }
        let sizes = characters.map {
            MascotPlacement.shown($0, trustPresented: trustPresented, chat: chatRest.height,
                                  composer: composerHeight) ?? $0.peek
        }
        return ThemeRowLayout(width: panelFrame.width, panelMinX: panelFrame.minX, screenWidth: screenWidth,
                              characters: characters, homeSizes: sizes, panelMinY: panelFrame.minY)
    }
    #endif

    /// The character's size here, or nil (MascotPlacement.shown).
    private var mascotSize: CGFloat? {
        MascotPlacement.shown(character, trustPresented: trustPresented,
                              chat: chatRest.height, composer: composerHeight)
    }

    #if os(iOS)
    /// The character with its foot `sink` below the panel's top. Not a zero-height frame: SwiftUI hit-tests inside the
    /// frame, and a character drawn outside it never got a tap.
    private func seated(_ character: ThemeMascot, size: CGFloat, part: JumpCharacterView.Part = .whole) -> some View {
        JumpCharacterView(character: character, size: size, model: jumpCharacter, part: part,
                          focusComposer: { askForKeyboard() })
            .padding(.trailing, MascotPlacement.end)
            .offset(y: JumpCharacterGeometry.sink(size, character) - JumpCharacterGeometry.height(size, character))
    }

    /// The ground behind the panel across a peeker's columns (its target and the poses' sway), in the panel's shape.
    private func peekerCover(_ size: CGFloat) -> some View {
        let sway: CGFloat = 4
        return RoundedRectangle(cornerRadius: theme.drawnShape.panelRadius, style: .continuous)
            .fill(theme.groundColor)
            .mask(alignment: .topTrailing) {
                Rectangle().frame(width: JumpCharacterGeometry.target(size) + 2 * sway)
                    .padding(.trailing, MascotPlacement.end - sway)
            }
            .allowsHitTesting(false)
    }

    /// The chat's title block: the plain one in the bar, or a poster's under its own controls row.
    private func titleBlock(incidentOrange: Bool, poster: PosterStyle?) -> some View {
        E2EETitleBlock(
            title: poster != nil && currentThread == nil ? poster!.emptyTitle : chatTitle,
            state: confidentialSession.chipState,
            provider: providerStore.activeProvider,
            // Surface the RED states the plain attestationState can't:
            // a hard integrity break (sending blocked) and a reply
            // signature mismatch — so the header never reads greener
            // than the sheet's hero.
            isHardFailure: confidentialSession.degradeIsHardFailure,
            hardwareUnconfirmedButSealed: confidentialSession.sealedButHardwareUnconfirmed,
            mismatchCount: confidentialSession.effectiveMismatchCount,
            incidentLockOrange: incidentOrange,
            heroSeverity: TrustHero.severity(confidentialSession, provider: providerStore.activeProvider, audit: .shared, timedOut: false,
                                             incidentEveryday: incidentOrange),
            // The WhereChip above the composer owns the model name.
            showsModel: false,
            onRename: currentThread.map { thread in { renamingThread = thread } },
            poster: poster,
            date: CanFacts.date(currentThread?.sortedMessages.first?.timestamp),
            slotWidth: ChatTitleSlot.width(bar: patternRoot.width)
        )
    }

    private func posterHeader(_ poster: PosterStyle, incidentOrange: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if DeviceLayout.current == .phone {
                    CanControl(systemImage: "list.bullet") { Haptics.play(); showChats.toggle() }
                }
                Spacer(minLength: 0)
                CanControl(systemImage: "gear", id: "chat.settings") { Haptics.play(); showSettings.toggle() }
            }
            .padding(.horizontal, 4)
            titleBlock(incidentOrange: incidentOrange, poster: poster)
        }
        .padding(.bottom, 4)
        // the banner's peek, as the chat's own decor (the header sits outside the chat's environment)
        .environment(\.chatDecorHidden, trustPresented)
        .background(theme.groundColor.ignoresSafeArea(edges: .top))
    }

    #endif

    /// The can face's verdict line: the chip's own caption, only when the starburst would show.
    private func posterFaceCaption(incidentOrange: Bool) -> String? {
        let mode = PosterTrust.chipMode(state: confidentialSession.chipState, provider: providerStore.activeProvider,
                                        isHardFailure: confidentialSession.degradeIsHardFailure,
                                        hardwareUnconfirmedButSealed: confidentialSession.sealedButHardwareUnconfirmed,
                                        mismatchCount: confidentialSession.effectiveMismatchCount)
        return CanFaceCaption.of(mode, incidentOrange: incidentOrange,
                                 label: TrustVerdict.chipCaption(mode: mode, state: confidentialSession.chipState,
                                                                 hardwareUnconfirmedButSealed: confidentialSession.sealedButHardwareUnconfirmed))
    }

    /// The left column: replies · provider · date, only what the chat has.
    private var posterFacts: String {
        let messages = currentThread?.sortedMessages ?? []
        return CanFacts.left(replies: messages.filter { $0.role == .assistant }.count, hasMessages: !messages.isEmpty,
                             place: providerStore.activeProvider?.name, date: CanFacts.date(messages.first?.timestamp))
    }

    var chatTitle: String {
        if let currentThread, let first = ThreadListTitle.header(title: currentThread.title,
            messages: currentThread.sortedMessages.lazy.map { (role: $0.role, content: $0.content) }) {
            #if os(macOS)
            // The window title is also the Window menu item: clip it, never a paragraph.
            return Self.windowTitle(from: first)
            #else
            return first
            #endif
        }
        return "chat"
    }

    #if os(macOS)
    /// First line, clipped to a word boundary near 48 characters.
    static func windowTitle(from content: String, limit: Int = 48) -> String {
        let firstLine = content
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? content
        guard firstLine.count > limit else { return firstLine }

        let clipped = firstLine.prefix(limit)
        // Back up to the last space so a word is never cut in half. If there is
        // no space — one very long token — take the hard cut rather than
        // returning the whole thing, which is the case this exists for.
        let stem = clipped.lastIndex(of: " ").map { clipped[clipped.startIndex..<$0] } ?? clipped
        return stem.trimmingCharacters(in: .whitespaces) + "…"
    }
    #endif

    var body: some View {
        // Once per pass each: the sheet rule and the title lock read the same notices, and the alert's title, buttons
        // and message the same ask (it runs the trust verdict and a key conversion).
        let incidents = confidentialSession.incidentNotices()
        let e2eeAsk = self.e2eeAsk
        let incidentOrange = TrustHero.incidentDemotes(incidents, seen: incidentSeen.isSeen)
        NavigationStack {
            // ONE container, not a Group: a Group hands its modifiers to each branch, so the composer's safeAreaInset
            // below was a different view per branch and the first send of a new chat crossfaded two composers
            // (the maintainer's recording, 2026-11-13; tools/measure_send_motion.py).
            ZStack {
                if let currentThread {
                    ConversationView(messages: viewModel.replies.transcriptRows(llm.superseding.visible(currentThread.sortedMessages)), threadID: currentThread.id, generatingThreadID: viewModel.generatingThreadID, onRetry: { retry(from: $0) }, onThinkHarder: thinkHarder, thinkHarderAvailable: { canThinkHarder }, onSetUpWebSearch: {
                        // Same destination as the composer chip's unconfigured
                        // tap. Two entry points, one screen — if they diverged,
                        // the card would be teaching a route the chip doesn't use.
                        showSettingsSearch = true
                        showSettings = true
                    }, onRetryAfterSetup: { userMessage in
                        // Brave already accepted the key inside the card, so
                        // there is nothing to wait for — re-ask immediately.
                        // `retry(from:)` deletes the refusal along with
                        // everything after it, which is what stops the model
                        // copying it on the new turn.
                        retry(from: userMessage)
                    }, onDeclineWebSearch: {
                        // The offer does not just vanish — it MOVES. The card
                        // is transient, the chip is permanent, so declining
                        // hands the idea to the control that will still be
                        // there tomorrow.
                        webChipPointToken += 1
                    }, fadeBand: fadeBand, posterTitleBottom: theme.poster != nil ? posterTitleBottom : 0)
                } else if let poster = theme.poster {
                    // It gives way when the band is short (the keyboard up): the art first (its ground shrinks), then a smaller hero, then
                    // no hero, then not at all. A face
                    // taller than the band pushed the controls under the status bar and the composer under the keyboard
                    // (the maintainer's phone, pm 2026-11-30 14:47; CoconutKeyboardTests).
                    let caption = posterFaceCaption(incidentOrange: incidentOrange)
                    ViewThatFits(in: .vertical) {
                        // CanHero.scales, in order
                        CanFace(poster: poster, place: providerStore.activeProvider?.name, verifiedCaption: caption, heroScale: 1)
                        CanFace(poster: poster, place: providerStore.activeProvider?.name, verifiedCaption: caption, heroScale: 0.6)
                        CanFace(poster: poster, place: providerStore.activeProvider?.name, verifiedCaption: caption, heroScale: -1)
                        CanFace(poster: poster, place: providerStore.activeProvider?.name, verifiedCaption: caption, heroScale: 0)
                        Color.clear
                    }
                    .padding(.horizontal, poster.columnWidth + 4).padding(.vertical, 4)
                } else {
                    VStack {
                        Spacer()
                        // DECORATIVE, AND IT WAS SAYING SO OUT LOUD.
                        //
                        // With no label, an `Image(systemName:)` announces its
                        // SF Symbol name — a VoiceOver user opening an empty
                        // chat heard "moonphase.waning.gibbous". The glyph is
                        // branding: it carries no information a person needs,
                        // and the pane's actual content is the composer below.
                        //
                        // Hidden rather than labelled, because a label here
                        // would be inventing meaning for a decoration. Caught by
                        // MacAccessibilityAuditUITests, which reads the same
                        // tree VoiceOver does — none of this is visible to the
                        // eye, so nothing else could have caught it.
                        Image(systemName: MoonPhase.currentSymbolName)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 32, height: 32)
                            .modifier(ClearOfThemeArt(patternRoot: patternRoot))
                            // Lift: the label at 18 %, as android's moon; Lift's ink leaves `.quaternary` too dark.
                            .foregroundStyle(LiftStyle.current(colorScheme) == nil ? AnyShapeStyle(.quaternary)
                                             : AnyShapeStyle(LiftTone.of(theme.light.ink.opacity(0.18))))
                            .accessibilityHidden(true)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let poster = theme.poster {
                    // the can's sides: the chat's own facts, and the approved line
                    HStack(spacing: 0) {
                        CanColumn(text: posterFacts, ink: poster.leftColumn, width: poster.columnWidth, poster: poster)
                        Spacer(minLength: 0)
                        CanColumn(text: poster.sideLine, ink: poster.rightColumn, width: poster.columnWidth, poster: poster)
                    }
                    .padding(.vertical, 4)
                    .allowsHitTesting(false)
                }
            }
            #if os(iOS)
            .environment(\.chatDecorHidden, trustPresented)
            // With a character the transcript hands it the jump and draws no chevron.
            .environment(\.jumpCharacter, mascotSize == nil ? nil : jumpCharacter)
            // The theme's ground and pattern; the default's dark resolves to systemBackground, the black this screen
            // always had.
            .background(ZStack { theme.groundColor; ThemePattern(trustPresented: trustPresented) }.ignoresSafeArea()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { patternRoot = $0 })
            #endif
            #if os(macOS)
            // The inspector is opened from a toolbar popover and from a menu
            // command, neither of which carries the scene environment reliably —
            // so both post, and this is the one place holding `openWindow`.
            .onReceive(NotificationCenter.default.publisher(for: .teemoonOpenAttestation)) { _ in
                openWindow(id: MacAttestationInspector.windowID)
            }
            #endif
            // NEW CHAT HAS TO EMPTY THE COMPOSER, AND IT DID NOT.
            //
            // ContentView answers this notification by dropping the thread and
            // refocusing the composer, but the draft lives here — `viewModel` is
            // this view's private state, so nothing out there could clear it.
            // The result was that ⌘N (and iOS +) carried the half-written
            // message from the old thread into the new one. Cleared here
            // rather than by widening `viewModel`'s reach, because each view
            // already answers this notification for the state it owns.
            .onReceive(NotificationCenter.default.publisher(for: .teemoonNewChat)) { _ in
                viewModel.prompt = ""
            }
            .chatScrollEdgeEffects()
            #if os(iOS)
            // A poster draws its own controls row and title block: no glass bar.
            .safeAreaInset(edge: .top, spacing: 0) {
                if let poster = theme.poster {
                    posterHeader(poster, incidentOrange: incidentOrange)
                        // The transcript is full-bleed under it and finds only the bar's title: give it this one's bottom.
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { posterTitleBottom = $0 }
                }
            }
            .toolbar(theme.poster != nil ? .hidden : .automatic, for: .navigationBar)
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    #if os(iOS)
                    // One panel (docs/COMPOSER_PANEL.md): the chips ride in the composer's bottom row.
                    HStack(alignment: .bottom) { chatInput }
                    .modifier(PosterComposerFrame(poster: theme.poster))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { panelFrame = $0 }
                    // The jump character at the panel's right, in a strip the inset grows by: a stander whole on the top
                    // edge in front of the panel (android 87be0217), a peeker BEHIND it with its lower part hidden (pm
                    // 2026-12-02). Never masked or clipped: z-order hides a peeker's foot, so no frame is ever cut.
                    // Between the two, the chat's ground in the panel's shape under the peeker's columns: dark's glass
                    // reads through to what is behind it, and drew a blurred ghost of the hidden part.
                    .background(alignment: .topTrailing) {
                        if let size = mascotSize, let character, character.seat == .peek { peekerCover(size) }
                    }
                    .background(alignment: .topTrailing) {
                        if let size = mascotSize, let character, character.seat == .peek { seated(character, size: size, part: .art) }
                    }
                    // A long press on it: the theme row, behind the panel across all of it (the chat's ground under the
                    // panel there, as the peeker's cover), its label and sparkles in front.
                    .background(alignment: .topLeading) {
                        if jumpCharacter.row != nil {
                            RoundedRectangle(cornerRadius: theme.drawnShape.panelRadius, style: .continuous)
                                .fill(theme.groundColor).allowsHitTesting(false)
                        }
                    }
                    .background(alignment: .topLeading) { ThemeRowView(model: jumpCharacter) }
                    .overlay(alignment: .topTrailing) {
                        if let size = mascotSize, let character, character.seat == .stand { seated(character, size: size) }
                    }
                    // a peeker's touch, in front of the panel down to its foot
                    .overlay(alignment: .topTrailing) {
                        if let size = mascotSize, let character, character.seat == .peek { seated(character, size: size, part: .target) }
                    }
                    .overlay(alignment: .topLeading) { ThemeRowLabelView(model: jumpCharacter) }
                    // The fade band starts HERE, at the panel's top: measured before the mascot's strip, or the
                    // band's hole and ramp sit a strip above the panel and tear the line passing under the mascot.
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(Self.insetSpace))
                    } action: { frame in
                        chipFrameInInset = frame
                    }
                    .padding(.top, mascotSize.flatMap { size in character.map { MascotPlacement.reserve(size, $0) } } ?? 0)
                    #else
                    // Option B: model·place chip opens Where; title stays trust.
                    HStack {
                        whereAndWebChips
                        Spacer(minLength: 0)
                    }
                    // The fade band starts HERE — at the chip's top edge, not at
                    // the top of the inset. Measured in the inset's own coordinate
                    // space rather than derived from padding constants, so it
                    // can't drift when the padding or the note changes.
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(Self.insetSpace))
                    } action: { frame in
                        chipFrameInInset = frame
                    }
                    HStack(alignment: .bottom) { chatInput }
                    #endif
                }
                    // 8 under the field, not 16: the home indicator (or the
                    // keyboard) already keeps its own distance, and 16 on top
                    // of that floats the composer. Sides and top stay 16.
                    .padding([.horizontal, .top])
                    .padding(.bottom, 8)
                    #if os(macOS)
                    // Same 720pt column as the transcript above (see
                    // ConversationView). Capping only the transcript would leave
                    // the composer and the chips running the full window width
                    // under a centred column of text — the two would visibly
                    // fail to line up, which reads worse than either choice
                    // applied consistently.
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity, alignment: .center)
                    #endif
                    .coordinateSpace(.named(Self.insetSpace))
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        bottomInsetHeight = height
                    }
                    // A GRADIENT SCRIM, drawn from inside the inset.
                    //
                    // The inset had no backing at all, on the theory that
                    // `chatBottomScrollFade` kept the transcript out of the
                    // capsules' gaps. It cannot: that mask is laid out in the
                    // SCROLL VIEW's bounds, which end where this chrome begins,
                    // so it has no reach over the area the chips occupy. This is
                    // exactly what `ChatFadeBandTests`'
                    // `theHiddenRegionCoversTheGapBetweenTheCapsules` has been
                    // failing about — "the mask ENDS where the chrome BEGINS" —
                    // and what a device photo showed: an answer running straight
                    // through both chips.
                    //
                    // The `.bar` shelf that was tried and reverted failed for two
                    // reasons, and both are avoidable. Its HARD TOP EDGE sliced
                    // glyphs mid-line — so this ramps from fully clear over the
                    // top 40%, and text dissolves instead of being cut. And it
                    // read as a GREY SLAB on the keyboard's grey — so this is
                    // `systemBackground`, the same black as the transcript, not a
                    // material.
                    //
                    // Height comes from the top padding below: the ramp needs
                    // room ABOVE the chips to finish in, or the dissolve lands on
                    // the capsules themselves.
                    .padding(.top, 22)
                    // No shelf on iOS: the collection view's glass overlays are
                    // the dissolve; an extra `systemBackground` gradient here is
                    // the black band that fights Liquid Glass. A comments-only
                    // branch breaks the postfix-#if parse — keep this one-sided.
                    #if os(macOS)
                    .background {
                        LinearGradient(
                            stops: [
                                .init(color: PlatformColors.background.opacity(0), location: 0),
                                .init(color: PlatformColors.background, location: 0.2),
                                .init(color: PlatformColors.background, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                    }
                    #endif
            }
            #if os(iOS)
            // Outside the composer's inset: the mascot's strip must not shrink what decides the strip.
            .modifier(ChatRestGeometry(rest: $chatRest, screenWidth: $screenWidth))
            .onChange(of: rowLayout, initial: true) { _, layout in jumpCharacter.rowLayout = layout }
            .modifier(WakesOnTyping(viewModel: viewModel, model: jumpCharacter))
            #endif
            .sheet(isPresented: $showActiveModelDetail) {
                if let model = activeKnownModel {
                    NavigationStack {
                        ModelDetailView(
                            model: model,
                            // Same rule as the Where sheet: the entry says what
                            // it knows, this view does not decide.
                            confidentiality: model.confidentialityNote,
                            liveLoader: activeModelLiveLoader(),
                            offersLoader: activeModelOffersLoader(),
                            reasoning: providerStore.activeProvider.map {
                                ReasoningLevel.Setup($0, model: $0.model, store: providerStore)
                            }
                        )
                    }
                    .presentationDetents([.large])
                }
            }
            // Every way out (got it, a swipe, an outside tap) counts as seen: the content's onDisappear marks it.
            .sheet(item: $incidentSheet) { notice in
                IncidentSheetView(notice: notice, exposedCount: exposureWatch?.state.count ?? 0,
                                  onShowExposed: { incidentSheet = nil; exposureWatch?.openFilteredRequested = true },
                                  onGotIt: { incidentSheet = nil })
                    .trustSurface()
                    .onDisappear { incidentSeen.markSeen(notice) }
            }
            .onChange(of: incidentSheetDue(incidents), initial: true) { _, due in
                if incidentSheet == nil, let due { incidentSheet = due }
            }
            .sheet(item: $renamingThread) { RenameChatSheet(thread: $0) }
            .sheet(item: $keylessProviderToEdit) { provider in
                AddEditProviderView(mode: .edit(provider))
            }
            // iOS keeps the sheet; the popover above replaces it on macOS.
            #if !os(macOS)
            .sheet(isPresented: $showWhereSheet, onDismiss: {
                whereOpenToGet = false
            }) {
                WhereSheetView(openToGet: whereOpenToGet)
            }
            .sheet(item: $imageWhere) { _ in
                WhereSheetView(showingOnly: [.vision])
            }
            #endif
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #elseif os(visionOS)
            .navigationTitle(chatTitle)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .navigationTitle(chatTitle)
            #endif
                .alert("still downloading", isPresented: $showDownloadingAlert) {
                    // Restarting is offered HERE, not only in the Where sheet: an
                    // interrupted download is discovered at the moment of sending,
                    // and making the user navigate away to fix it is a detour
                    // through a screen that would tell them the same thing.
                    if let arriving = arrivingModel, arriving.fraction == nil {
                        Button("restart download") {
                            // Same gate as the Where sheet: on mobile data this
                            // asks before moving gigabytes, in a second alert.
                            cellularRequest = CellularDownloadRequest.resolve(
                                arriving.model, path: pathObserver
                            ) { model, network in downloader.start(model, network: network) }
                        }
                    }
                    Button("choose another", role: .cancel) { showWhereSheet = true }
                    Button("wait", role: .cancel) {}
                } message: {
                    Text(downloadingAlertMessage)
                }
                .cellularDownloadPrompt($cellularRequest) { model, network in
                    downloader.start(model, network: network)
                }
                .alert("no provider configured", isPresented: $showNoProviderAlert) {
                    // One way in, and it is the same one the chip offers — no
                    // "open settings" button, which is the route this redesign
                    // demotes. Deep-links into Get rather than dropping the
                    // user on a list that is empty by definition.
                    Button("add a provider") {
                        whereOpenToGet = true
                        showWhereSheet = true
                    }
                    Button("cancel", role: .cancel) {}
                } message: {
                    // PHONE, COMPUTER, CLOUD — the app's one ordering for the
                    // three tiers, and it was inverted here. Everywhere else
                    // (the Where sheet's `get` section, the first-run sheet)
                    // runs local, home, cloud; this alert put cloud second, so
                    // the one surface a stuck user is guaranteed to see taught
                    // a different order from the sheet it sends them to.
                    //
                    // The order is also an argument, which is why it is fixed:
                    // it runs cheapest-and-most-private first. The phone needs
                    // no key and no other machine; a computer needs a machine
                    // but still no account; the cloud needs both a key and
                    // trusting someone else with the text.
                    Text("download a model to this phone, connect a computer, or add a cloud key — then send again.")
                }
                .alert("no api key", isPresented: $showNoKeyAlert) {
                    // Straight to the key field of THIS setup — not the
                    // settings root, not the places list two taps away.
                    Button("add a key") {
                        keylessProviderToEdit = providerStore.activeProvider
                    }
                    Button("cancel", role: .cancel) {}
                } message: {
                    Text("\(providerStore.activeProvider?.name.lowercased() ?? "this provider") needs an api key, and none is saved on this phone. add one under setups, then send again.")
                }
                .alert(shownImageRefusal?.title ?? "", isPresented: $showImagesUnsupportedAlert) {
                    ForEach(shownImageRefusal?.buttons ?? [], id: \.self) { label in
                        switch label {
                        case ImageRefusalAlert.chooseModel: Button(label) { runImageEvent(.alertChooseModel) }
                        case ImageRefusalAlert.sendTextOnly: Button(label) { runImageEvent(.sendWithoutImages) }
                        case ImageRefusalAlert.cancel, ImageRefusalAlert.ok: Button(label, role: .cancel) {}
                        default: Button(label) { useSmallerPhoneModel() }
                        }
                    }
                } message: {
                    if let message = shownImageRefusal?.message, !message.isEmpty { Text(message) }
                }
                // 1.0.6's alert (the maintainer, 2026-10-31: "Revert all to 1.0.6"). E2EESendChoice owns the order and the
                // rule that a hard integrity break offers no send.
                .background(e2eeAlertAnchor)
                .onChange(of: confidentialSession.sendPending) {
                    viewModel.settleSentBeforeConfirmed(session: confidentialSession, modelContext: modelContext)
                }
                .onChange(of: viewModel.hardwareConfirmRequested) { _, asked in
                    if asked { showE2EEDegradedAlert = true }
                }
                .onChange(of: showE2EEDegradedAlert) { _, shown in
                    if !shown { viewModel.hardwareConfirmRequested = false }
                }
                #if os(iOS) && DEBUG
                // Design-tour routes only, compiled out of Release; the ask's words still come from the session.
                .task { if DesignTour.raisesSendAsk { showE2EEDegradedAlert = true } }
                #endif
                .toolbar {
                    #if os(macOS)
                    // THE MAC'S ROUTE INTO THE PROOF, WHICH DID NOT EXIST.
                    //
                    // iOS puts this in the navigation title. A Mac window has no
                    // navigation title, so the whole trust ladder — the app's
                    // central claim — was unreachable on the platform even
                    // though the engine behind it was running.
                    //
                    // State only: the composer chip already carries the model
                    // name, and the same fact twice in one frame is noise.
                    ToolbarItem(placement: .navigation) {
                        MacTrustChip(
                            state: confidentialSession.chipState,
                            isHardFailure: confidentialSession.degradeIsHardFailure,
                            provider: providerStore.activeProvider
                        ) { showTrustPopover.toggle() }
                        .popover(isPresented: $showTrustPopover,
                                 attachmentAnchor: .rect(.bounds),
                                 arrowEdge: .bottom) {
                            MacTrustPopover {
                                showTrustPopover = false
                                MacAttestationInspector.open(rung: .expert)
                            }
                        }
                    }
                    #endif
                    #if os(iOS) || os(visionOS)
                    if DeviceLayout.current == .phone {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                Haptics.play()
                                showChats.toggle()
                            } label: { Image(systemName: "list.bullet").fontWeight(liftGlyphWeight) }
                        }
                    }
                    #if os(iOS)
                    ToolbarItem(placement: .principal) {
                        titleBlock(incidentOrange: incidentOrange, poster: nil)
                    }
                    #endif
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Haptics.play()
                            showSettings.toggle()
                        } label: { Image(systemName: "gear").fontWeight(liftGlyphWeight) }
                            .accessibilityIdentifier("chat.settings")
                    }
                    #elseif os(macOS)
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Haptics.play()
                            showSettings.toggle()
                        } label: { Label("settings", systemImage: "gear") }
                    }
                    #endif
                }
                // FRAME 6's trigger. Fires when the settings sheet CLOSES,
                // which is the moment the user is back in the thread and a key
                // either exists or does not.
                .onChange(of: showSettings) { _, isShown in
                    guard !isShown else { return }
                    runPendingSearchRetryIfReady()
                }
                // Back from the background: an on-device turn cut off while the
                // app was away is re-asked. Policy lives on the view-model; the
                // retry goes through the same send gate as any other.
                // A share waiting in the inbox opens after that, in a new chat (docs/SHARE_IN.md).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard phase == .active else { return }
                    viewModel.appBecameActive()
                    if let message = viewModel.interruptedUserMessage(in: currentThread, llm: llm) {
                        retry(from: message)
                    }
                    #if os(iOS)
                    openShare()
                    if shareKeyboardPending {
                        shareKeyboardPending = false
                        askForKeyboard()
                    }
                    #endif
                }
                #if os(iOS)
                .onReceive(NotificationCenter.default.publisher(for: .teemoonShareArrived)) { _ in openShare() }
                #endif
        }
    }

    private var e2eeAsk: E2EEAsk { viewModel.e2eeAsk(session: confidentialSession) }

    /// The send gate's system alert, on a clear view of its own so its tint reaches the alert's buttons, not the chat.
    private var e2eeAlertAnchor: some View {
        Color.clear.alert(e2eeAsk.title, isPresented: $showE2EEDegradedAlert) {
            // The buttons carry the kind of the ask they were drawn for; the session's ask may move under the tap.
            let ask = e2eeAsk
            ForEach(ask.choices, id: \.label) { choice in
                switch choice {
                case .retryVerification: Button(choice.label) { retryE2EEAndGenerate() }
                case .sendAnyway: Button(choice.label, role: choice.isDestructive ? .destructive : nil) { generateBypassing(answering: ask.kind) }
                case .sendSealedUnconfirmed: Button(choice.label) { generateBypassing(answering: ask.kind) }
                case .dontSend, .wait: Button(choice.label, role: .cancel) {
                    viewModel.clearPendingRetry()
                    viewModel.returnGatedQuestion(currentThread: currentThread, modelContext: modelContext)
                }
                // The draft goes back to the composer; the setup's form holds its key.
                case .fixKey: Button(choice.label) {
                    viewModel.clearPendingRetry()
                    viewModel.returnGatedQuestion(currentThread: currentThread, modelContext: modelContext)
                    keylessProviderToEdit = providerStore.activeProvider
                }
                }
            }
        } message: {
            Text(e2eeAsk.message)
        }
        .tint(theme.alertTint)
    }

    /// "waiting for wi-fi" for a parked phone download, else nil (show progress).
    private var arrivingWaitingLabel: String? {
        guard let localID = providerStore.activeProvider?.localModelID,
              let network = downloader.network(localID) else { return nil }
        return CellularDownloadGate.waitingLabel(network: network, parked: downloader.isParked(localID))
    }

    private var arrivingModel: (model: LocalModel, fraction: Double?)? {
        guard let localID = providerStore.activeProvider?.localModelID,
              let model = LocalModelCatalog.model(id: localID),
              !LocalModelStorage.isInstalled(model) else { return nil }
        return (model, downloader.progress(localID))
    }

    private var arrival: ChatViewModel.Arrival? {
        if let phone = arrivingModel {
            return .init(
                name: phone.model.displayName.lowercased(),
                fraction: phone.fraction,
                kind: .phone
            )
        }
        guard let provider = providerStore.activeProvider,
              WhereLocality.of(provider) == .home,
              let base = provider.openAIBaseURL,
              let pull = pullCenter?.inProgress.first(where: {
                  $0.id == provider.model && $0.baseURL == base
              })
        else { return nil }
        return .init(
            name: provider.model,
            fraction: pull.fraction,
            kind: pull.fraction == nil ? .homeManifest : .home
        )
    }

    private var arrivingAnywhere: (name: String, fraction: Double?)? {
        arrival.map { ($0.name, $0.fraction) }
    }

    private var downloadingAlertMessage: String { arrival?.alertMessage ?? "" }

    /// FRAME 6. The user tapped "set it up", went and got a key, and came back.
    /// Re-ask the question that was waiting, so setup ends in the answer it
    /// promised rather than in the refusal that prompted it.
    ///
    /// Runs on the sheet CLOSING rather than on the key changing: the key is
    /// written on every keystroke while typing, and re-generating mid-paste
    /// would fire against a half-entered key.
    private func runPendingSearchRetryIfReady() {
        guard let pending = llm.pendingSearchRetry else { return }
        // Consumed either way. If they backed out without a key, the offer has
        // been dismissed and re-asking on some later, unrelated sheet close
        // would be a jump scare.
        llm.pendingSearchRetry = nil

        guard !settings.braveSearchKey.isEmpty, settings.braveGroundingEnabled,
              let thread = currentThread, thread.id == pending.threadID,
              let message = thread.sortedMessages.first(where: { $0.id == pending.userMessageID })
        else { return }

        retry(from: message)
    }

    /// While a home recheck runs, a second refusal goes straight to the alert (no loop).
    @State private var imageRecheckRunning = false
    #if os(iOS)
    /// A share that arrived before the scene was active asks for the keyboard once it is (ShareFocus).
    @State private var shareKeyboardPending = false
    #endif

    /// Taken when the alert is raised: body must not read the draft, or the whole chat screen re-runs on every keystroke.
    @State private var shownImageRefusal: ImageRefusalAlert?

    private func imageRefusal() -> ImageRefusalAlert {
        let provider = providerStore.activeProvider
        let name = provider.map { WhereProviderPresentation.chipLabel(for: $0) } ?? "this model"
        if let id = provider?.localModelID, PhoneImageMemory.refused(modelID: id) {
            return ImageRefusalAlert(phoneModel: name.lowercased(),
                                     smaller: smallerPhoneModel.map { WhereProviderPresentation.chipLabel(for: $0).lowercased() })
        }
        return ImageRefusalAlert(modelName: name, hasText: !viewModel.isPromptEmpty)
    }

    /// The smaller phone model that fits, when it is already on the phone (as Android offers it).
    private var smallerPhoneModel: Provider? {
        guard let id = providerStore.activeProvider?.localModelID,
              let smaller = PhoneImageMemory.smallerModel(than: id) else { return nil }
        return providerStore.providers.first { $0.localModelID == smaller }
    }

    private func useSmallerPhoneModel() {
        guard let provider = smallerPhoneModel else { return }
        providerStore.activate(modelID: provider.model, on: provider)
    }

    #if os(iOS)
    /// A shared entry lands in a new chat with the keyboard up. Do not send from here: the user presses send.
    private func openShare() {
        guard viewModel.takeShare(from: ShareInbox.inApp()) != nil else { return }
        currentThread = nil
        switch ShareFocus.plan(sceneActive: scenePhase == .active) {
        case .now: askForKeyboard()
        case .dropThenOnActive:
            ComposerTextView.dropKeyboard()
            shareKeyboardPending = true
        }
    }

    private func askForKeyboard() {
        isPromptFocused = true
        composerFocus?.request()
    }
    #endif

    /// The composer's images, as ComposerImageMachine sees them.
    private var imageState: ComposerImageMachine.State { viewModel.pendingImages.isEmpty ? .empty : .attached }

    /// Runs the machine's effects for an event the chat screen owns, in the order it gives (§4d).
    private func runImageEvent(_ event: ComposerImageMachine.Event) {
        let effects = ComposerImageMachine.next(imageState, event).1
        #if os(iOS)
        // The keyboard goes BEFORE an alert or sheet covers the composer: otherwise UIKit hands it back to the composer
        // when that closes, and the composer shows on the way to the where sheet (the maintainer 2026-11-12).
        if effects.contains(where: { [.openWhere, .openWhereReadsImages, .showRefusedAlert].contains($0) }) {
            ComposerTextView.dropKeyboard()
        }
        #endif
        for effect in effects {
            switch effect {
            case .openWhere: showWhereSheet = true
            case .openWhereReadsImages: imageWhere = ImageWhere()
            case .showRefusedAlert:
                shownImageRefusal = imageRefusal()
                showImagesUnsupportedAlert = true
            case .removeAll: viewModel.pendingImages.removeAll()
            case .sendText: generate()
            case .openAttachSheet, .openAttachSheetCantSee, .closeAttachSheet, .attach, .remove, .sendImages: break
            }
        }
    }

    private func generate(reread: Bool = false) {
        presentSend(viewModel.prepareSend(
            hasProvider: providerStore.activeProvider != nil,
            hasKey: activeProviderHasKey,
            isDownloading: arrival != nil,
            trust: confidentialSession.sendPolicyAfterConfirmations,
            seesImages: providerStore.activeProvider?.modelSeesImages ?? false
        ), again: reread ? nil : { generate(reread: true) }) { performGenerate() }
    }

    /// Present the matching alert, or run `ready`. `again`: a confirm/block gate asks near.ai once more first, then
    /// re-reads through it (nil on the re-read): ChatViewModel.refetchBeforeAsk.
    private func presentSend(_ prep: ChatViewModel.SendPrep, again: (() -> Void)? = nil, ready: () -> Void) {
        switch prep {
        case .blockedEmptyPrompt, .blockedImagesLoading, .blockedTooManyImages: return
        case .blockedImagesUnsupported: recheckHomeImagesThenRefuse()
        case .blockedNoProvider: showNoProviderAlert = true
        case .blockedNoKey: showNoKeyAlert = true
        case .blockedDownloading: showDownloadingAlert = true
        case .confirmE2EE, .blockedE2EE:
            guard let again else { showE2EEDegradedAlert = true; return }
            Task {
                switch await viewModel.refetchBeforeAsk(session: confidentialSession) {
                case .askNow: showE2EEDegradedAlert = true
                case .readAgain: again()
                case .drop: break
                }
            }
        case .ready: ready()
        }
    }

    /// A home model's own machine is asked once before its photo is refused (HomeCapabilityRefresh); a yes sends.
    private func recheckHomeImagesThenRefuse() {
        guard !imageRecheckRunning, let provider = providerStore.activeProvider else { return runImageEvent(.sendBlind) }
        imageRecheckRunning = true
        Task {
            let sees = await HomeCapabilityRefresh.shared.recheckBeforeRefusing(
                provider, kind: providerStore.storedKind(of: provider),
                adopt: { providerStore.adoptCapabilities(from: $0, forServer: $1) })
            if sees { generate() } else { runImageEvent(.sendBlind) }
            imageRecheckRunning = false
        }
    }

    /// True when no provider is active only so the no-provider case wins.
    private var activeProviderHasKey: Bool {
        providerStore.activeProvider.map { providerStore.hasCredential(for: $0) } ?? true
    }

    private func performGenerate(acceptedDegrade: Bool = false) {
        // One motion (the maintainer 2026-11-12): the keyboard starts down in the same frame the strip and text clear, and the
        // panel shrinks with it; the strip used to vanish un-animated while the keyboard slid.
        // Only a send that goes drops the keyboard; a refused one leaves it and the text where they were.
        #if os(iOS)
        if viewModel.canSend { ComposerTextView.dropKeyboard() }
        #endif
        withAnimation(sendMotion) {
            viewModel.generate(
                currentThread: &currentThread,
                modelContext: modelContext,
                settings: settings,
                providers: providerStore,
                session: confidentialSession,
                llm: llm,
                acceptedDegrade: acceptedDegrade
            )
        }
        isPromptFocused = false
    }

    /// The keyboard's own curve and length; Reduce Motion: none.
    private var sendMotion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.25) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The user chose to proceed from the degraded alert (soft degrades only —
    /// the hard-failure alert offers no bypass). Runs the pending retry if the
    /// alert was raised by one, else a fresh send.
    private func generateBypassing(answering ask: E2EEAsk.Kind) {
        viewModel.sendAnyway(answering: ask, currentThread: &currentThread, modelContext: modelContext, settings: settings,
                             providers: providerStore, session: confidentialSession, llm: llm)
        isPromptFocused = false
    }

    private func retryE2EEAndGenerate() {
        // C2: after a HARD integrity break, never auto-send when verification
        // "clears." refreshAttestation resets the async verdicts (recipe/DCAP/
        // NRAS/TLS) to nil, and attestationState reads pending as `.ok`, so
        // attestationOutcome can return before the failed check re-runs — a send
        // here would slip through in that window. Re-verify and require the user
        // to re-initiate against the SETTLED state.
        let wasHardBlock = confidentialSession.degradeIsHardFailure
        // Re-verify answers a still-checking ask by declining it (F3): a fresh send's question returns to the composer;
        // a held retry stays pending so a later "send anyway" resends it.
        viewModel.reverify(currentThread: currentThread, modelContext: modelContext)
        let captured = viewModel.reverifyCapture(in: currentThread)
        e2eeRetrying = true
        confidentialSession.retryVerification()
        Task {
            await confidentialSession.attestationOutcome(waitingUpTo: .seconds(10))
            e2eeRetrying = false
            guard viewModel.reverifyStillCurrent(captured, in: currentThread) else { return }
            if wasHardBlock || confidentialSession.sendPolicy != .allow {
                // Still (or was) blocked → don't auto-send; surface the state.
                // The pending retry stays in the view model, so a subsequent confirm still targets it.
                showE2EEDegradedAlert = true
            } else if let retry = viewModel.pendingRetry {
                viewModel.clearPendingRetry()
                performRetry(from: retry.question, effort: retry.effort)
            } else {
                performGenerate()
            }
        }
    }

    /// C1: a message RETRY must pass the same send-gate as a fresh send — the
    /// message row must not be a hole that resends the whole thread into a
    /// compromised/unverified enclave.
    /// Asks the reply's question again at high effort, in place of the reply.
    /// Offered only where the active provider has a higher level to ask for. Read when the menu
    /// opens: a server's kind can be learned (the Where sheet's probe) after the reply was drawn.
    private var canThinkHarder: Bool {
        guard let provider = providerStore.activeProvider else { return false }
        return ReasoningEffort.canThinkHarder(ReasoningControl.resolve(provider: provider, store: providerStore),
                                              provider: provider)
    }

    private func thinkHarder(_ reply: Message) {
        guard let thread = currentThread,
              let question = ChatViewModel.question(answeredBy: reply, in: thread) else { return }
        retry(from: question, effort: .thinkHarder)
    }

    private func retry(from message: Message, effort: ReasoningEffort = .chatDefault, reread: Bool = false) {
        let prep = viewModel.prepareSend(
            hasProvider: providerStore.activeProvider != nil,
            hasKey: activeProviderHasKey,
            isDownloading: arrival != nil,
            trust: confidentialSession.sendPolicy,
            requirePrompt: false
        )
        if prep == .confirmE2EE || prep == .blockedE2EE {
            viewModel.holdRetryForAlert(message, effort: effort)
        }
        presentSend(prep, again: reread ? nil : { retry(from: message, effort: effort, reread: true) }) {
            performRetry(from: message, effort: effort)
        }
    }

    private func performRetry(from message: Message, acceptedDegrade: Bool = false,
                              effort: ReasoningEffort = .chatDefault) {
        viewModel.retry(
            from: message,
            currentThread: &currentThread,
            modelContext: modelContext,
            settings: settings,
            providers: providerStore,
            session: confidentialSession,
            llm: llm,
            acceptedDegrade: acceptedDegrade,
            effort: effort
        )
    }
}

#Preview("No Security") {
    @FocusState var isPromptFocused: Bool
    let store = ProviderStore()
    ChatView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused, showChats: .constant(false), showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
        .environment(ChatGeneration())
}

#Preview("Encrypted") {
    @FocusState var isPromptFocused: Bool
    let store: ProviderStore = {
        let s = ProviderStore()
        s.providers = [.nearAI]
        s.currentProviderID = Provider.nearAI.id.uuidString
        return s
    }()
    let session: ConfidentialSession = {
        let c = ConfidentialSession(providers: store)
        c.attestation = .preview
        c.lastRequestUsedE2EE = true
        return c
    }()
    ChatView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused, showChats: .constant(false), showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(session)
        .environment(ChatGeneration())
}

#Preview("Loading") {
    @FocusState var isPromptFocused: Bool
    let store: ProviderStore = {
        let s = ProviderStore()
        s.providers = [.nearAI]
        s.currentProviderID = Provider.nearAI.id.uuidString
        return s
    }()
    ChatView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused, showChats: .constant(false), showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
        .environment(ChatGeneration())
}

#Preview("Degraded (no E2EE key)") {
    @FocusState var isPromptFocused: Bool
    let store: ProviderStore = {
        let s = ProviderStore()
        s.providers = [.nearAI]
        s.currentProviderID = Provider.nearAI.id.uuidString
        return s
    }()
    let session: ConfidentialSession = {
        let c = ConfidentialSession(providers: store)
        c.attestation = .previewDegraded
        return c
    }()
    ChatView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused, showChats: .constant(false), showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(session)
        .environment(ChatGeneration())
}

/// Brave answers one question at a time (its API 422s on a second message), so
/// the composer says so once a conversation exists — otherwise a context-free
/// follow-up reads as the model losing the thread.
#Preview("Single-turn provider note") {
    @FocusState var isPromptFocused: Bool
    let store: ProviderStore = {
        let s = ProviderStore(inMemory: true)
        s.providers = [.braveAnswers]
        s.currentProviderID = Provider.braveAnswers.id.uuidString
        return s
    }()
    let thread: Thread = {
        let t = Thread()
        t.messages = [
            Message(role: .user, content: "what is the capital of france", thread: t),
            Message(role: .assistant, content: "**Paris** is the capital and most populous city of France.", thread: t),
        ]
        return t
    }()
    ChatView(currentThread: .constant(thread), isPromptFocused: $isPromptFocused,
             showChats: .constant(false), showSettings: .constant(false),
             showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
        .environment(ChatGeneration())
}

/// A conversation long enough to run off the bottom of the screen, so the edge
/// where the list meets the composer is actually visible. What to look for: text
/// passing this edge should blur into the glass, not stay crisp (which ghosts it
/// through the capsule) and not fade to black (which erases it). Claude iOS is
/// the reference: frost + a dim, text still faintly readable through the chrome.
/// Both fades, top and bottom, are intentional. Note the preview cannot raise a
/// keyboard — the stranded-line case this guards against only reproduces on device.
#Preview("Long answer (bottom edge)") {
    @FocusState var isPromptFocused: Bool
    let store: ProviderStore = {
        let s = ProviderStore(inMemory: true)
        s.providers = [.nearAI]
        s.currentProviderID = Provider.nearAI.id.uuidString
        return s
    }()
    let thread: Thread = {
        let t = Thread()
        t.messages = [
            Message(role: .user, content: "why does the list crash on refresh", thread: t),
            Message(role: .assistant, content: """
            The crash is a **nil unwrap**: the view caches its data source on first \
            load, the refresh path replaces the underlying array, and the cached \
            reference now points at a value that no longer exists.

            The fix is one line: read the source through the accessor on every load.

            **One important distinction:** the bug is in the *caching*, not the \
            refresh. The refresh is entitled to swap the array; a cache that assumes \
            otherwise is holding state it never owned. Patching the refresh instead \
            would paper over it and break again the next time anything else swaps \
            the array.

            Three places to check before calling it fixed:
            - the first load, which populates the cache
            - the refresh, which invalidates it
            - the empty state, which never had a cache at all

            The distinction matters because the two fixes fail differently. Patching \
            the refresh hides the crash until a new call site appears; fixing the \
            cache removes the stale reference entirely, so there is nothing left \
            to go stale.
            """, thread: t),
        ]
        return t
    }()
    ChatView(currentThread: .constant(thread), isPromptFocused: $isPromptFocused,
             showChats: .constant(false), showSettings: .constant(false),
             showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
        .environment(ChatGeneration())
}

#if os(iOS)
/// A 34-tall panel item in a 44 hit area: 5 past it on each side (docs/COMPOSER_PANEL.md spacing).
private struct PanelHitArea: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 5).frame(minHeight: 44).contentShape(Rectangle())
    }
}
#endif

#if os(iOS)
/// The chat's height at rest (ChatRestHeight) and the screen's width.
private struct ChatRestGeometry: ViewModifier {
    @Binding var rest: ChatRestHeight
    @Binding var screenWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows).first { $0.isKeyWindow }
                rest.measured(frame, safeBottom: window.map { $0.bounds.height - $0.safeAreaInsets.bottom })
                screenWidth = frame.maxX
            }
    }
}
#endif
