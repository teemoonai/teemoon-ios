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
    /// One glyph per action in both modes (2026-11-29, q13; android d3038061): Lift's light strokes in dark too.
    private var liftGlyphWeight: Font.Weight? { .light }
    #if os(iOS)
    @Environment(ComposerFocus.self) private var composerFocus: ComposerFocus?
    #endif
    @Namespace var bottomID
    @Environment(ExposureWatch.self) private var exposureWatch: ExposureWatch?
    /// The near.ai incident's one-time sheet while it is up; IncidentSheetRule decides when it is due.
    @State private var incidentSheet: IncidentNotice.Notice?
    private let incidentSeen = IncidentSheetSeen.shared
    @State private var viewModel: ChatViewModel = ChatView.makeViewModel()

    static func makeViewModel() -> ChatViewModel {
        let vm = ChatViewModel()
        vm.onPlayHaptic = { Haptics.play() }
        vm.askCovered = { PresentationProbe.somethingPresented() }
        return vm
    }

    /// `viewModel`: the window's, so a fold or unfold that rebuilds this view keeps the draft and the reply in flight.
    init(currentThread: Binding<Thread?>, isPromptFocused: FocusState<Bool>.Binding, showChats: Binding<Bool>,
         showSettings: Binding<Bool>, showSettingsProviders: Binding<Bool>, showSettingsSearch: Binding<Bool>,
         viewModel: ChatViewModel? = nil) {
        _currentThread = currentThread
        _isPromptFocused = isPromptFocused
        _showChats = showChats
        _showSettings = showSettings
        _showSettingsProviders = showSettingsProviders
        _showSettingsSearch = showSettingsSearch
        if let viewModel { _viewModel = State(initialValue: viewModel) }
    }
    @Environment(\.windowLayout) private var windowLayout
    @Environment(\.sidebarShown) private var sidebarShown
    @Environment(\.windowWidth) private var windowWidth
    @Environment(\.windowContentWidth) private var windowContentWidth
    @Environment(\.sidebarToggle) private var sidebarToggle
    /// The chat column's width inside its safe areas: split's title slot is measured against it ( call 6).
    @State private var columnWidth: CGFloat = 0
    @State private var composerRoom = ComposerRoom()

    /// The top bar's items ( calls 2 and 6).
    private var band: ChatBand { ChatBand(layout: windowLayout, sidebarShown: sidebarShown) }
    @State private var showNoProviderAlert = false
    /// F2: the keyless setup whose key panel is up over the composer (it replaced the "no api key" alert).
    @State private var keyFixProvider: Provider?
    /// The composer at the key card's "save and send" tap.
    @State private var keyFixTap: SendTap?
    @State private var showImagesUnsupportedAlert = false
    /// The setup whose key form the E2EE ask's "fix key" opens.
    @State private var keylessProviderToEdit: Provider?
    @State private var showE2EEDegradedAlert = false
    @State private var e2eeRetrying = false
    /// Where (the chip above the composer opens it): the window's view model holds it across a fold or unfold.
    private var showWhereSheet: Bool {
        get { viewModel.whereOpen }
        nonmutating set { viewModel.whereOpen = newValue }
    }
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
    /// Counts phone downloads that landed while this chat was up: the one `.success` haptic's trigger.
    @State private var landings = 0
    /// The chip's checkmark, for a moment after a download lands.
    @State private var chipLanded = false
    /// Raised when send is pressed while the selected model is still arriving.
    @State private var showDownloadingAlert = false
    /// The model a "not sent" question's retry waits for, when that alert is about it and not the active place.
    @State private var retryMissingModel: LocalModel?
    /// A restart tapped on mobile data, waiting on the user's answer.
    @State private var cellularRequest: CellularDownloadRequest?
    private let pathObserver = NetworkPathObserver.shared
    /// Measured height of the whole bottom inset (note + chip + composer + padding).
    /// The chat's height at rest with the composer's inset, and the composer's without the mascot's strip (MascotPlacement.shown).
    @State private var chatRest = ChatRestHeight()
    @State private var composerHeight: CGFloat = 0
    /// The composer panel's frame on screen and the screen's width: the theme row's slots and its label's bounds.
    /// The composer panel's frame on screen (the theme row's layout), never observed (ChatGeometry.swift).
    @State private var panel = ChatPanelFrame()
    /// The transcript's bottom fade, measured from the chrome; ConversationView reads it (ChatGeometry.swift).
    @State private var fadeSource = ChatFadeSource()
    @State private var screenWidth: CGFloat = 0
    @Environment(\.trustPresence) private var trustPresence
    /// The jump character's state: the transcript writes whether the jump is available, the character draws it.
    @State private var jumpCharacter = JumpCharacterModel()
    /// The Where chip's frame in the inset's own coordinate space. Both edges
    /// matter: the transcript stays crisp above the chip's TOP, and is fully
    /// hidden below its BOTTOM — including the gap before the composer, which is
    /// where text kept bleeding through.
    /// The theme pattern's screen-sized frame (global): the empty chat's moon keeps clear of a placed element in it.
    @State private var patternRoot: CGRect = .zero
    /// Names the inset's coordinate space so the chip can be measured inside it.
    private static let insetSpace = "chatBottomInset"
    /// Deep link empty setups into Get (add provider), not Settings.
    @State private var whereOpenToGet = false
    /// "find a model that reads images": the where sheet opens the browser filtered to them.
    /// The where sheet with "reads images" on (§4e), from the attach sheet's "choose an image-capable model". An item,
    /// not a flag beside showWhereSheet: the sheet's content read that flag stale (measured, S44c).
    @State private var imageWhere: ImageWhere?
    struct ImageWhere: Identifiable { let id = UUID() }
    /// The setup with no model a send was for: the where sheet on its list.
    @State private var modelWhere: Provider?
    /// `showWhereSheet` as the one presentation this width uses; the other stays down (SurfaceRoute).
    private func whereShown(as presentation: WherePresentation) -> Binding<Bool> {
        Binding(get: { SurfaceRoute.shows(showWhereSheet, route: whereRoute, as: presentation) },
                // A surface that goes because the layout moved on closes nothing.
                set: { if $0 { showWhereSheet = true } else if whereRoute == presentation { closeWhere() } })
    }
    /// Where and the trust view's surface in this window.
    private var whereRoute: WherePresentation {
        WhereInspector.route(layout: windowLayout, phone: DeviceLayout.current == .phone, content: windowContentWidth)
    }
    /// The pages open in the inspector's stack.
    @State private var inspectorPages = InspectorPages()
    /// The list has no room beside the inspector, and a page there holds what was typed: the list's button waits.
    private var listHeld: Bool {
        inspectorAsked && inspectorPages.isUp
            && WhereInspector.foldsSidebar(window: windowWidth, content: windowContentWidth, sidebarShown: true)
    }
    /// The trailing inspector may be drawn: the sidebar it folds has gone (WhereInspector.step).
    @State private var inspectorUp = false
    /// Where or trust is asked for and this width shows it in the inspector.
    private var inspectorAsked: Bool {
        whereRoute == .inspector
            && InspectorPane.shown(whereOpen: showWhereSheet, trustOpen: viewModel.trustInInspector) != nil
    }
    private var inspectorRoom: WhereInspector.Room {
        WhereInspector.Room(open: inspectorAsked, window: windowWidth, content: windowContentWidth, column: columnWidth,
                            sidebarShown: sidebarShown, listAsks: sidebarToggle.asks)
    }
    /// The trailing inspector, showing where or the trust view (InspectorPane).
    private var inspectorShown: Binding<Bool> {
        Binding(get: { inspectorAsked && inspectorUp },
                set: { if !$0 { inspectorWentDown() } })
    }
    /// When the window last changed its width.
    @State private var windowChangedAt = Date.distantPast
    /// The list still stands where the inspector needs the room.
    private var listInTheWay: Bool {
        inspectorAsked && WhereInspector.foldsSidebar(window: windowWidth, content: windowContentWidth, sidebarShown: sidebarShown)
    }
    /// The system took the inspector down, not its X. It does so by itself when a window narrows: then where stays asked
    /// for and comes back beside the chat once the list has gone.
    private func inspectorWentDown() {
        if WhereInspector.downByPerson(scene: WindowSize.ofScene.width, window: windowWidth, listInTheWay: listInTheWay,
                                       sinceWindowChanged: Date().timeIntervalSince(windowChangedAt)) {
            closeInspector()
        } else {
            inspectorUp = false
        }
    }
    private func foldList() {
        viewModel.whereFoldedSidebar = true
        withAnimation(WhereInspector.slide) { sidebarToggle.show(false) }
    }
    private func modelDetailShown(as presentation: AnchoredPresentation) -> Binding<Bool> {
        Binding(get: { SurfaceRoute.shows(showActiveModelDetail, route: windowLayout.modelDetailPresentation,
                                          as: presentation) },
                set: { showActiveModelDetail = $0 })
    }
    /// Every way into where. The inspector slides in on WhereInspector.slide once settleInspector has made it room.
    private func openWhere() {
        guard whereRoute == .inspector else { showWhereSheet = true; return }
        openInspector(.whereList)
    }

    /// The trust view in the inspector; with where open, the column swaps its content and stays.
    private func openTrust() { openInspector(.trust) }

    private func openInspector(_ pane: InspectorPane) {
        PaneSlide.begin()
        withAnimation(WhereInspector.slide) {
            let next = InspectorPane.open(pane)
            showWhereSheet = next.whereOpen
            viewModel.trustInInspector = next.trustOpen
        }
    }

    /// Folds the sidebar first, then presents: also for a picker opened folded that an unfold moves here.
    private func settleInspector(from old: WhereInspector.Room, to now: WhereInspector.Room) {
        if now.open, old.window != now.window || old.content != now.content { windowChangedAt = Date() }
        switch WhereInspector.step(from: old, to: now, presented: inspectorUp, pageUp: inspectorPages.isUp) {
        case .down: inspectorUp = false
        case .wait: break
        case .foldSidebar: foldList()
        case .present:
            if !inspectorUp { PaneSlide.begin(); withAnimation(WhereInspector.slide) { inspectorUp = true } }
        case .yieldToSidebar:
            viewModel.whereFoldedSidebar = false
            closeInspector()
        }
    }

    /// The trailing inspector's one column: the trust view or where, their pages with no stack of their own (PanelPages).
    /// The phone's sheets have none of it: nothing is built there.
    @ViewBuilder private func inspectorContent() -> some View {
        #if os(iOS)
        if whereRoute == .inspector {
            inspectorPane()
                .modifier(PanelRoot(pages: inspectorPages))
                .inspectorColumnWidth(WhereInspector.width)
        }
        #elseif os(visionOS)
        inspectorPane()
            .inspectorColumnWidth(WhereInspector.width)
        #endif
    }

    @ViewBuilder private func inspectorPane() -> some View {
        switch InspectorPane.content(layout: windowLayout, whereOpen: showWhereSheet,
                                     trustOpen: viewModel.trustInInspector) {
        case .trust:
            PageStack { TrustLadderView(onClose: closeInspector) }
                .trustSurface()
        case .whereList:
            WhereSheetView(openToGet: whereOpenToGet, presentedAs: .inspector, onClose: closeWhere)
                .onDisappear { whereOpenToGet = false }
        case nil:
            EmptyView()
        }
    }

    private func closeWhere() {
        guard whereRoute == .inspector else {
            showWhereSheet = false
            restoreSidebar() // folded for the inspector, closed after a fold to compact
            return
        }
        closeInspector()
    }

    private func closeInspector() {
        PaneSlide.begin()
        withAnimation(WhereInspector.slide) {
            showWhereSheet = false
            viewModel.trustInInspector = false
            inspectorUp = false
            restoreSidebar()
        }
    }

    private func restoreSidebar() {
        if WhereInspector.restoresSidebar(foldedByInspector: viewModel.whereFoldedSidebar) { sidebarToggle.show(true) }
        viewModel.whereFoldedSidebar = false
    }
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

    /// Model info for the model answering: the phone's sheet, or the chip's popover at regular width.
    @ViewBuilder
    private var activeModelDetail: some View {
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
                            chipShowsLevel: chipReasoningLevel != nil,
                            nothingSetUp: providerStore.activeProvider == nil,
                            narrow: ComposerPanelPolicy.isNarrow(column: columnWidth))
    }

    /// Developer mode's reasoning level on the where chip; nil when it shows none (docs/REASONING_LEVEL.md). Held, not
    /// computed per draw: it searches the saved model list, and only a model, mode or pick change moves it.
    @State private var chipReasoningLevel: String?

    private func refreshChipReasoningLevel() {
        let level = providerStore.activeProvider.flatMap { provider -> String? in
            // While a Think Harder runs: the level its request carries; on end, stop, failure or a refusal, the pick.
            if settings.developerModeEnabled, llm.running, viewModel.generatingThreadID == currentThread?.id,
               let turn = viewModel.thinkHarderLevel(in: currentThread?.id),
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
    private var whereAndWebChips: some View { chips() }

    @ViewBuilder
    private func chips() -> some View {
        #if os(macOS)
        WhereChip(
            provider: providerStore.activeProvider,
            // nil unless the selected model's weights are still
            // arriving — the chip is the only place that says so
            // now, and the send button is disabled to match.
            progress: arrivingAnywhere?.fraction,
            justLanded: chipLanded,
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
        .popover(isPresented: $viewModel.whereOpen,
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
                justLanded: chipLanded,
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
                reasoningLevel: chipReasoningLevel,
                showsChevron: panelPolicy.chipShowsChevron
            )
            .allowsHitTesting(false)
        } primaryAction: {
            Haptics.play()
            runImageEvent(.tapWhereChip)
        }
        .buttonStyle(.plain)
        // At regular width model info hangs off the chip, the chat undimmed beside it ( V2).
        .popover(isPresented: modelDetailShown(as: .popover), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            activeModelDetail
                .frame(width: 400, height: 560)
                .presentationCompactAdaptation(.popover)
        }
        // The Menu is what VoiceOver lands on; the chip's own label stays inside it unless said here.
        .accessibilityLabel(WhereChip.accessibilityLabel(for: providerStore.activeProvider,
                                                         reasoningLevel: chipReasoningLevel,
                                                         status: chipSpokenStatus))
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
                action: tapWeb
            )
            // Never shrinks: the where chip's name gives way first (docs/COMPOSER_PANEL.md).
            .fixedSize()
            #if os(iOS)
            .modifier(PanelHitArea())
            #endif
        }
    }

    private func tapWeb() {
        Haptics.play()
        if settings.braveSearchKey.isEmpty {
            // Nothing to toggle — send them to the one screen that can change that, deep-linked so they land ON
            // search, not on an index.
            showSettingsSearch = true
            showSettings = true
        } else {
            settings.braveGroundingEnabled.toggle()
        }
    }

    private var rowChips: AnyView? {
        #if os(iOS)
        // Each chip keeps a 44 hit area reaching 5 past its 34 capsule, so -2 between them draws the table's 8.
        return AnyView(HStack(spacing: -2) { chips() })
        #else
        return nil
        #endif
    }

    var chatInput: some View {
        ChatComposer(viewModel: viewModel, isPromptFocused: $isPromptFocused, onSend: { generate() },
                     onChooseImageModel: { imageWhere = ImageWhere() }, rowChips: rowChips, maxLines: panelPolicy.maxLines,
                     wide: windowLayout == .split, room: composerRoom)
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
        let panelFrame = panel.frame
        guard mascotSize != nil, panelFrame.width > 0 else { return nil }
        let characters = Themes.shown.compactMap(\.jumpCharacter)
        guard characters.count == Themes.shown.count else { return nil }
        let sizes = characters.map {
            MascotPlacement.shown($0, trustPresented: trustPresented, chat: chatRest.height,
                                  composer: liveComposerHeight) ?? $0.peek
        }
        return ThemeRowLayout(width: panelFrame.width, panelMinX: panelFrame.minX, screenWidth: screenWidth,
                              characters: characters, homeSizes: sizes, panelMinY: panelFrame.minY)
    }
    #endif

    /// The panel's latest height. Reads `composerHeight` so a pass follows a change that matters; the value is the
    /// measured one, also when another input (the chat's height, a trust screen) changes what it decides.
    private var liveComposerHeight: CGFloat {
        _ = composerHeight
        return panel.height
    }

    /// Every size the composer's height decides here: the character's and each theme row slot's. Equal sizes for two
    /// heights mean nothing on this screen differs between them.
    private func characterSizes(composer: CGFloat) -> [CGFloat?] {
        ([character] + Themes.shown.map(\.jumpCharacter)).map {
            MascotPlacement.shown($0, trustPresented: trustPresented, chat: chatRest.height, composer: composer)
        }
    }

    /// The character's size here, or nil (MascotPlacement.shown).
    private var mascotSize: CGFloat? {
        MascotPlacement.shown(character, trustPresented: trustPresented,
                              chat: chatRest.height, composer: liveComposerHeight)
    }

    #if os(iOS)
    /// The character with its foot `sink` below the panel's top. Not a zero-height frame: SwiftUI hit-tests inside the
    /// frame, and a character drawn outside it never got a tap.
    private func seated(_ character: ThemeMascot, size: CGFloat, part: JumpCharacterView.Part = .whole) -> some View {
        JumpCharacterView(character: character, size: size, model: jumpCharacter, part: part,
                          focusComposer: { askForKeyboard() })
            .background { if part != .art { JumpTouchTraceProbe() } }
            .padding(.trailing, MascotPlacement.end)
            .offset(y: JumpCharacterGeometry.sink(size, character) - JumpCharacterGeometry.height(size, character))
    }

    /// The ground behind the panel across a peeker's columns (its target and the poses' sway), in the panel's shape.
    private func peekerCover(_ size: CGFloat) -> some View {
        let sway: CGFloat = 4
        return RoundedRectangle(cornerRadius: theme.shape.panelRadius, style: .continuous)
            .fill(theme.groundColor)
            .mask(alignment: .topTrailing) {
                Rectangle().frame(width: JumpCharacterGeometry.target(size) + 2 * sway)
                    .padding(.trailing, MascotPlacement.end - sway)
            }
            .allowsHitTesting(false)
    }

    /// Split's band over the chat column: folded, the sidebar's toggle and compose lead; the title centred within its
    /// slot; settings trailing. The items come from ChatBand; nothing here decides them.
    private var splitBand: some View {
        ZStack {
            HStack(spacing: ChatBand.gap) {
                ForEach(band.leading, id: \.self) { bandItem($0) }
                Spacer(minLength: 0)
                ForEach(band.trailing, id: \.self) { bandItem($0) }
            }
            .imageScale(.large)
            .foregroundStyle(.primary)
            titleBlock()
        }
    }

    @ViewBuilder
    private func bandItem(_ item: ChatBand.Item) -> some View {
        switch item {
        case .chats:
            EmptyView()
        case .sidebar:
            Button {
                Haptics.play()
                sidebarToggle.ask()
            } label: {
                Image(systemName: SidebarToggle.glyph).fontWeight(liftGlyphWeight)
                    .frame(width: ChatBand.item, height: ChatBand.item).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(listHeld)
            .accessibilityLabel(SidebarToggle.label(shown: false))
            .accessibilityIdentifier(SidebarToggle.identifier)
        case .compose:
            Button {
                Haptics.play()
                currentThread = nil
                NotificationCenter.default.post(name: .teemoonNewChat, object: nil)
            } label: {
                Image(systemName: windowLayout.newChatGlyph).fontWeight(liftGlyphWeight)
                    .frame(width: ChatBand.item, height: ChatBand.item).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Compose")
            .accessibilityIdentifier("chat.compose")
        case .settings:
            settingsButton.buttonStyle(.plain).frame(width: ChatBand.item, height: ChatBand.item).contentShape(Rectangle())
        }
    }

    /// The chat's title block in the bar. The check's state is read by ChatTitleHost, not here: a check that changes
    /// redraws the title, never the whole chat screen and its transcript.
    private func titleBlock() -> some View {
        ChatTitleHost(
            title: chatTitle,
            retrying: e2eeRetrying,
            onRename: currentThread.map { thread in { renamingThread = thread } },
            slotWidth: band.titleSlot(column: columnWidth) ?? ChatTitleSlot.width(bar: patternRoot.width),
            windowLayout: windowLayout,
            onOpenTrust: whereRoute == .inspector ? { openTrust() } : nil
        )
    }

    #endif

    #if os(iOS) || os(visionOS)
    private var settingsButton: some View {
        Button {
            Haptics.play()
            showSettings.toggle()
        } label: { Image(systemName: "gear").fontWeight(liftGlyphWeight) }
            .accessibilityIdentifier("chat.settings")
    }
    #endif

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
        #if DEBUG
        let _ = RedrawCounts.chatView += 1
        #endif
        #if TEEMOON_FRAME_LOG
        let _ = RowFrameLog.transcript("body", "ChatView")
        let _ = Self._logChanges()
        #endif
        // The check's state is read by small views of its own (ChatTitleHost, IncidentSheetTrigger, SendPendingWatch)
        // and by the send ask only while it is up: a check that changes never redraws this screen ( round 2).
        NavigationStack {
            // ONE container, not a Group: a Group hands its modifiers to each branch, so the composer's safeAreaInset
            // below was a different view per branch and the first send of a new chat crossfaded two composers
            // (The maintainer's recording, 2026-11-13; tools/measure_send_motion.py).
            ZStack {
                if let currentThread {
                    // In its closures `currentThread` is the chat that was drawn; `self.currentThread` is the one open at the tap.
                    ConversationView(messages: viewModel.replies.transcriptRows(viewModel.supersession(in: currentThread.id).visible(currentThread.sortedMessages)), threadID: currentThread.id, generatingThreadID: viewModel.generatingThreadID, onRetry: { if viewModel.retryTapStands($0, open: self.currentThread) { retry(from: $0) } }, unsentQuestionID: viewModel.unsentQuestionID(in: currentThread, providers: providerStore), heldRows: viewModel.heldRows(in: currentThread, providers: providerStore), onRemoveQuestion: { question in viewModel.removeQuestion(question, in: currentThread, modelContext: modelContext, providers: providerStore) }, errorRetryQuestionID: viewModel.errorRetryQuestionID(in: currentThread, providers: providerStore), turnError: viewModel.lastError(in: currentThread.id), cardPlaceStands: viewModel.cardPlaceStands(in: currentThread.id, providers: providerStore), turnUnderWay: viewModel.turnUnderWay(in: currentThread.id), onThinkHarder: thinkHarder, thinkHarderAvailable: { canThinkHarder }, onSetUpWebSearch: {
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
                        // Not after the reader opened another chat or a turn started here while Brave answered.
                        if viewModel.retryTapStands(userMessage, open: self.currentThread) { retry(from: userMessage) }
                    }, onDeclineWebSearch: {
                        // The offer does not just vanish — it MOVES. The card
                        // is transient, the chip is permanent, so declining
                        // hands the idea to the control that will still be
                        // there tomorrow.
                        webChipPointToken += 1
                    }, fadeSource: fadeSource)
                    .modifier(ReadingColumn(width: windowLayout.chatWidth(column: columnWidth)))
                } else if firstRunCard != .hidden {
                    FirstRunCardColumn {
                        FirstRunCardView(state: firstRunCard, onElsewhere: { showWhereSheet = true })
                    }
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
                        //
                        // Not while the key card is up: beside a keyboard the card needs the moon's room.
                        if keyFixProvider == nil {
                            Image(systemName: MoonPhase.currentSymbolName)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 32, height: 32)
                                .modifier(ClearOfThemeArt(patternRoot: patternRoot))
                                // Lift: the label at 18 %, as android's moon; Lift's ink leaves `.quaternary` too dark.
                                .foregroundStyle(LiftStyle.current(colorScheme) == nil ? AnyShapeStyle(.quaternary)
                                                 : AnyShapeStyle(LiftTone.of(theme.light.ink.opacity(0.18))))
                                .accessibilityHidden(true)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // The open chat's own Think Harder supersession: never another chat's turn.
            .environment(\.replySupersession, SupersessionReader { [viewModel, id = currentThread?.id] in
                viewModel.supersession(in: id)
            })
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
            .modifier(HeldSendObservers(releaseKey: heldReleaseKey, generatingThreadID: viewModel.generatingThreadID,
                                        arrivingModelID: arrivingModel?.model.id, landings: landings,
                                        release: { releaseHeldQuestion() }, settled: { viewModel.heldReleaseSettled() },
                                        holdsChanged: { viewModel.heldSendsChanged() },
                                        landed: { noteLanding(old: $0, new: $1) }))
            .chatScrollEdgeEffects()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    composerNotices
                    #if os(iOS)
                    // One panel (docs/COMPOSER_PANEL.md): the chips ride in the composer's bottom row.
                    HStack(alignment: .bottom) { chatInput }
                    // ChatView redraws only when the height changes a character's size, never every frame of the
                    // composer's motion (ChatGeometry.swift).
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        let before = characterSizes(composer: panel.height)
                        panel.height = height
                        if characterSizes(composer: height) != before { composerHeight = height }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        panel.frame = frame
                        let layout = rowLayout
                        if jumpCharacter.rowLayout != layout { jumpCharacter.rowLayout = layout }
                    }
                    // The jump character at the panel's right, in a strip the inset grows by: a stander whole on the top
                    // edge in front of the panel (android 87be0217), a peeker BEHIND it with its lower part hidden (review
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
                            RoundedRectangle(cornerRadius: theme.shape.panelRadius, style: .continuous)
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
                        fadeSource.chipFrame = frame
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
                        fadeSource.chipFrame = frame
                    }
                    HStack(alignment: .bottom) { chatInput }
                    #endif
                }
                    // 8 under the field, not 16: the home indicator (or the
                    // keyboard) already keeps its own distance, and 16 on top
                    // of that floats the composer. Sides and top stay 16.
                    #if os(iOS)
                    // Split: the transcript's own side margin, so text, composer and mascot share their edges ( call 8).
                    .padding(.horizontal, windowLayout == .split
                             ? TranscriptRowPadding.insets(LiftStyle.current(colorScheme), layout: windowLayout).horizontal : nil)
                    .padding(.top)
                    .padding(.bottom, 8)
                    #else
                    .padding([.horizontal, .top])
                    .padding(.bottom, 8)
                    #endif
                    // The transcript's own width, so the two line up; before the space the fade is measured in.
                    .modifier(ChatWidthCap(width: windowLayout.chatWidth(column: columnWidth)))
                    .coordinateSpace(.named(Self.insetSpace))
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        fadeSource.insetHeight = height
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
                    .modifier(ReadingColumn(width: windowLayout == .split ? .infinity : nil))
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
            .modifier(ChatRestGeometry(rest: $chatRest, screenWidth: $screenWidth, room: composerRoom, layout: windowLayout))
            .onChange(of: rowLayout, initial: true) { _, layout in jumpCharacter.rowLayout = layout }
            .onChange(of: MascotPlacement.endTrim(mascotSize, character), initial: true) { _, trim in fadeSource.endTrim = trim }
            .modifier(WakesOnTyping(viewModel: viewModel, model: jumpCharacter))
            #endif
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
            .sheet(isPresented: modelDetailShown(as: .sheet)) {
                activeModelDetail.presentationDetents([.large])
            }
            // Every way out (got it, a swipe, an outside tap) counts as seen: the content's onDisappear marks it.
            .sheet(item: $incidentSheet) { notice in
                IncidentSheetView(notice: notice, exposedCount: exposureWatch?.state.count ?? 0,
                                  onShowExposed: { incidentSheet = nil; exposureWatch?.openFilteredRequested = true },
                                  onGotIt: { incidentSheet = nil })
                    .trustSurface()
                    .onDisappear { incidentSeen.markSeen(notice) }
            }
            .background(IncidentSheetTrigger(blocked: showChats || showSettings || showActiveModelDetail
                                                 || keylessProviderToEdit != nil || showWhereSheet || imageWhere != nil || modelWhere != nil,
                                             seen: incidentSeen.isSeen) { due in
                if incidentSheet == nil, let due { incidentSheet = due }
            })
            .sheet(item: $renamingThread) { RenameChatSheet(thread: $0) }
            .sheet(item: $keylessProviderToEdit) { provider in
                AddEditProviderView(mode: .edit(provider))
            }
            .sheet(item: $modelWhere) { WhereSheetView(browsing: $0) }
            // iOS keeps the sheet; the popover above replaces it on macOS.
            #if !os(macOS)
            .sheet(isPresented: whereShown(as: .sheet), onDismiss: {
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
            .modifier(SplitBand(layout: windowLayout, identifier: "duo.band.chat") { splitBand })
            #elseif os(visionOS)
            .navigationTitle(chatTitle)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .navigationTitle(chatTitle)
            #endif
            #if !os(macOS)
            // Where beside the chat at regular width, the chat and its band narrowing in step; compact keeps the sheet
            // above. Open through +, the keyboard and rotation: only its X, a pick or a fold to compact ends it here.
            .inspector(isPresented: inspectorShown) { inspectorContent() }
            .onChange(of: inspectorRoom, initial: true) { old, now in settleInspector(from: old, to: now) }
            .task(id: inspectorAsked && !inspectorUp) {
                guard inspectorAsked, !inspectorUp else { return }
                try? await Task.sleep(for: .seconds(WhereInspector.patience))
                guard !Task.isCancelled, !inspectorUp else { return }
                withAnimation(WhereInspector.slide) { inspectorUp = true }
            }
            // The split view writes its own columns while a window turns and can undo the fold: ask again until it holds.
            .task(id: listInTheWay) {
                guard listInTheWay else { return }
                for _ in 0..<5 {
                    try? await Task.sleep(for: .seconds(0.4))
                    guard !Task.isCancelled else { return }
                    foldList()
                }
            }
            #endif
                .alert("still downloading", isPresented: $showDownloadingAlert) {
                    // Restarting is offered HERE, not only in the Where sheet: an
                    // interrupted download is discovered at the moment of sending,
                    // and making the user navigate away to fix it is a detour
                    // through a screen that would tell them the same thing.
                    if let arriving = alertModel, arriving.fraction == nil {
                        Button("restart download") {
                            // Same gate as the Where sheet: on mobile data this
                            // asks before moving gigabytes, in a second alert.
                            cellularRequest = CellularDownloadRequest.resolve(
                                arriving.model, path: pathObserver
                            ) { model, network in downloader.start(model, network: network) }
                        }
                    }
                    Button("choose another", role: .cancel) { openWhere() }
                    Button("wait", role: .cancel) {}
                } message: {
                    Text(downloadingAlertMessage)
                }
                .cellularDownloadPrompt($cellularRequest) { model, network in
                    downloader.start(model, network: network)
                }
                .alert(SetupCopy.chooseTitle, isPresented: $showNoProviderAlert) {
                    Button(SetupCopy.chooseWhere) {
                        whereOpenToGet = true
                        openWhere()
                    }
                    Button("cancel", role: .cancel) {}
                } message: {
                    Text(SetupCopy.chooseBody)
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
                .background(SendPendingWatch {
                    viewModel.settleSentBeforeConfirmed(session: confidentialSession, modelContext: modelContext)
                    if viewModel.settleAsk(shown: showE2EEDegradedAlert, session: confidentialSession, thread: currentThread,
                                           modelContext: modelContext) { showE2EEDegradedAlert = false }
                })
                // The still-checking ask is its chat's: raised only while that chat is open, again when it opens, and
                // again when the chat's view is made anew with the ask still up (a turn or fold changes the layout).
                .onChange(of: viewModel.askRaised(in: currentThread?.id), initial: true) { was, asked in
                    if asked { showE2EEDegradedAlert = true } else if was { showE2EEDegradedAlert = false }
                }
                .onChange(of: currentThread?.id, initial: true) {
                    viewModel.dropOrphanedHolds(in: modelContext)
                    viewModel.chatOpened(currentThread, session: confidentialSession, modelContext: modelContext)
                    if !viewModel.askRaised(in: currentThread?.id) { showE2EEDegradedAlert = false }
                }
                .modifier(ChatDeletionEvents(viewModel: viewModel))
                .onChange(of: showE2EEDegradedAlert) { _, shown in
                    if !shown { viewModel.askDismissed(in: currentThread?.id) }
                }
                #if os(iOS) && DEBUG
                // Design-tour routes only, compiled out of Release; the ask's words still come from the session.
                .task { if DesignTour.raisesSendAsk { showE2EEDegradedAlert = true } }
                #endif
                #if TEEMOON_FRAME_LOG && os(iOS)
                // : the send driver, frame-log builds with --uitesting only (SendLagDriver).
                .task { await driveSendLag() }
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
                            state: e2eeRetrying ? .verifying : confidentialSession.chipState,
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
                    if windowLayout.showsChatsButton {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                Haptics.play()
                                showChats.toggle()
                            } label: { Image(systemName: "list.bullet").fontWeight(liftGlyphWeight) }
                        }
                    }
                    #if os(iOS)
                    // Split hides this bar and draws its own band (splitBand); these are the phone's.
                    if !windowLayout.drawsOwnBand {
                        ToolbarItem(placement: .principal) {
                            titleBlock()
                        }
                        ToolbarItem(placement: .topBarTrailing) { settingsButton }
                    }
                    #else
                    if band.showsCompose {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                Haptics.play()
                                currentThread = nil
                                NotificationCenter.default.post(name: .teemoonNewChat, object: nil)
                            } label: { Image(systemName: windowLayout.newChatGlyph).fontWeight(liftGlyphWeight) }
                                .accessibilityLabel("Compose")
                                .accessibilityIdentifier("chat.compose")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { settingsButton }
                    #endif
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
                    guard !isShown else {
                        viewModel.settingsOpened(llm: llm, settings: settings)
                        return
                    }
                    Task { await runPendingSearchRetryIfReady() }
                }
                // Back from the background: an on-device turn cut off while the
                // app was away is re-asked of the same phone model, or not at all.
                // Policy lives on the view-model; the retry goes through the same
                // send gate as any other.
                // A share waiting in the inbox opens after that, in a new chat (docs/SHARE_IN.md).
                .onChange(of: scenePhase, initial: true) { _, phase in
                    viewModel.scenePhaseChanged(active: phase == .active)
                    guard phase == .active else { return }
                    viewModel.appBecameActive()
                    let phoneModel = providerStore.activeProvider?.localModelID
                    if let message = viewModel.interruptedUserMessage(in: currentThread, llm: llm,
                                                                      activeModelID: phoneModel) {
                        retry(from: message, reaskOn: phoneModel)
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
        #if os(iOS)
        // Over the navigation bar too: VoiceOver's sticky theme row swallows every outside tap.
        .overlay { ThemeRowCatcher(model: jumpCharacter) }
        #endif
    }

    private var e2eeAsk: E2EEAsk { viewModel.e2eeAsk(session: confidentialSession, in: currentThread?.id) }

    /// The send gate's system alert (`SendQuestion`). The ask (the trust verdict and a key conversion) is read only while one is due: at rest this
    /// screen never depends on the check's state ( round 2; it was read four times a pass, one of them unused).
    private var e2eeAlertAnchor: some View {
        let ask = showE2EEDegradedAlert ? e2eeAsk : nil
        return SendQuestion(isDue: $showE2EEDegradedAlert, ask: ask, onUnaskable: {
            showE2EEDegradedAlert = false
            viewModel.clearPendingRetry()
            viewModel.askCantBeAsked(in: currentThread, modelContext: modelContext)
        }, answer: { choice, ask in answered(choice, to: ask) })
        .tint(theme.alertTint)
    }

    /// A button of the question `ask`, as it read when it was tapped.
    private func answered(_ choice: E2EESendChoice, to ask: E2EEAsk) {
        if choice == .sendAnyway || choice == .sendSealedUnconfirmed,
           !viewModel.stillAsks(ask, session: confidentialSession, in: currentThread?.id) {
            // The check moved as it was tapped: that was no answer to what is asked now. Once the alert is down, that is asked, or nothing is.
            let tapped = currentThread?.id
            Task {
                guard currentThread?.id == tapped else { return }
                showE2EEDegradedAlert = viewModel.askAgain(in: currentThread, session: confidentialSession, modelContext: modelContext)
            }
            return
        }
        showE2EEDegradedAlert = false
        switch choice {
        case .retryVerification: retryE2EEAndGenerate()
        case .sendAnyway, .sendSealedUnconfirmed: generateBypassing(answering: ask.kind)
        case .dontSend, .wait, .fixKey:
            viewModel.clearPendingRetry()
            viewModel.returnGatedQuestion(currentThread: currentThread, modelContext: modelContext)
            // The draft went back to the composer; the setup's form holds its key.
            if choice == .fixKey { keylessProviderToEdit = providerStore.activeProvider }
        }
    }

    /// "waiting for wi-fi" for a parked phone download, else nil (show progress).
    private var arrivingWaitingLabel: String? {
        guard let localID = providerStore.activeProvider?.localModelID,
              let network = downloader.network(localID) else { return nil }
        return CellularDownloadGate.waitingLabel(network: network, parked: downloader.isParked(localID))
    }

    /// Above the composer: F2's key panel (cloud setup, no key) and the held-send line (phone model arriving).
    /// A property, not inline in `body`: `body` has hit the type-checker's time limit.
    @ViewBuilder private var composerNotices: some View {
        if let provider = keyFixProvider, FirstRunCard.keyPanelShows(card: firstRunCard, inThread: currentThread != nil) {
            KeyFixCardScroll {
                KeyFixCard(kind: .missing, provider: provider,
                           onSaveTapped: { keyFixTap = viewModel.sendTap(providers: providerStore) },
                           onSaved: { resend in
                               withAnimation(.snappy) { keyFixProvider = nil }
                               if viewModel.afterKeySaved(keyFixTap, placeStands: resend) { generate() }
                           },
                           onSomethingElse: { withAnimation(.snappy) { keyFixProvider = nil }; showWhereSheet = true },
                           onClose: { withAnimation(.snappy) { keyFixProvider = nil } })
            }
                .padding(.horizontal)
                .id(provider.id)
                .transition(KeyFixCard.unfold(reduceMotion: reduceMotion))
        }
        let notices = viewModel.readyNotices
        if notices.offerShows(in: currentThread?.id, sceneActive: scenePhase == .active) {
            ReadyNoticeOffer(onAllow: { Task { await notices.allow() } },
                             onNotNow: { withAnimation(.snappy) { notices.notNow() } })
                .padding(.horizontal)
                .transition(.opacity)
        }
        if let thread = currentThread,
           let line = viewModel.heldLine(in: thread, fraction: arrivingModel?.fraction,
                                         activeModelID: providerStore.activeProvider?.localModelID) {
            // The clock badge morphs to a checkmark when the file lands; the percent rolls. "not sent" is the row's.
            HStack(spacing: 4) {
                Image(systemName: FirstRunMotion.heldSymbol(sending: viewModel.isReleasing(in: thread.id)))
                    .contentTransition(.symbolEffect(.replace))
                Text(line).contentTransition(.numericText())
            }
            .animation(.snappy, value: line)
            .font(.caption.monospacedDigit())
            .foregroundStyle(theme.color(\.ink2))
            .textCase(.lowercase)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat.heldLine")
        }
    }

    /// Changes when the active phone model, whether it is still arriving, the holds, or a live turn in any chat change.
    private var heldReleaseKey: String {
        "\(providerStore.activeProvider?.localModelID ?? "")|\(arrivingModel == nil)|\(viewModel.heldRevision)|"
            + (viewModel.generatingThreadID?.uuidString ?? "") + "|\(viewModel.replies.liveRowIDs.count)"
    }

    private func noteLanding(old: String?, new: String?) {
        guard let old, let model = LocalModelCatalog.model(id: old),
              FirstRunMotion.landed(before: .init(model: model, fraction: nil, waiting: nil),
                                    after: new.flatMap(LocalModelCatalog.model(id:)).map { .init(model: $0) },
                                    installed: LocalModelStorage.isInstalled(model)) else { return }
        landings += 1
        withAnimation(.snappy) { chipLanded = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.snappy) { chipLanded = false }
        }
        AccessibilityNotification.Announcement(FirstRunMotion.announceLanded(name: model.displayName.lowercased())).post()
    }

    private func releaseHeldQuestion() {
        guard FirstRunRedesign.isOn, let release = viewModel.takeHeldRelease(
            activeModelID: providerStore.activeProvider?.localModelID,
            installed: { id in LocalModelCatalog.model(id: id).map(LocalModelStorage.isInstalled) ?? false },
            in: modelContext) else { return }
        let prep = viewModel.prepareSend(hasProvider: providerStore.activeProvider != nil, hasKey: activeProviderHasKey,
                                         isDownloading: arrival != nil, trust: confidentialSession.sendPolicy,
                                         requirePrompt: false, hasModel: activeProviderHasModel)
        guard viewModel.releaseMayStart(release, prep: prep) else { return }
        performRetry(from: release.question, release: release)
    }

    /// The empty chat's card: FirstRunCard decides, FirstRunCardView draws.
    private var firstRunCard: FirstRunCard.State {
        FirstRunCard.state(hasSetups: !providerStore.providers.isEmpty, loadFailed: providerStore.loadFailure != nil,
                           arriving: arrivingModel.map { .init(model: $0.model, fraction: $0.fraction,
                                                                waiting: arrivingWaitingLabel) })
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

    /// The phone model the "still downloading" alert is about.
    private var alertModel: (model: LocalModel, fraction: Double?)? {
        retryMissingModel.map { ($0, downloader.progress($0.id)) } ?? arrivingModel
    }

    private var chipSpokenStatus: String? {
        WhereChip.spokenStatus(progress: arrivingAnywhere?.fraction, waiting: arrivingWaitingLabel,
                               needsDownload: arrivingModel != nil && arrivingModel?.fraction == nil)
    }

    private var downloadingAlertMessage: String {
        retryMissingModel.map {
            ChatViewModel.Arrival(name: $0.displayName.lowercased(), fraction: downloader.progress($0.id), kind: .phone)
                .alertMessage
        } ?? arrival?.alertMessage ?? ""
    }

    /// On sheet CLOSE, not on key change: the key is written per keystroke, and a retry mid-paste fires on half a key.
    private func runPendingSearchRetryIfReady() async {
        guard let message = await viewModel.searchRetryAfterSettings(
            thread: { currentThread }, llm: llm, settings: settings, providers: providerStore
        ) else { return }
        retry(from: message)
    }

    /// While a home recheck runs, a second refusal goes straight to the alert (no loop).
    @State private var imageRecheckRunning = false
    /// A send waits for the last reply's stream to end (`sendOnceReplyEnds`).
    @State private var sendWaits = false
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

    #if TEEMOON_FRAME_LOG && os(iOS)
    /// : sends from inside the app, through the same `generate()` as the send button and the return key, so the
    /// 2 s the recorder watches hold no XCUITest query. Frame-log builds launched with --uitesting and
    /// UITEST_SENDLAG only (SendLagDriver.plan); nothing in a shipping build can reach it.
    private func driveSendLag() async {
        guard let plan = SendLagDriver.plan else { return }
        try? await Task.sleep(for: .seconds(3))
        // An attested place is driven once its checks allow a send, as a person would wait for the lock.
        for _ in 0..<120 where confidentialSession.sendPolicy != .allow && providerStore.activeProvider?.capabilities.contains(.attestation) == true {
            try? await Task.sleep(for: .milliseconds(500))
        }
        let photo = await SendLagDriver.cameraPhoto()
        askForKeyboard()
        try? await Task.sleep(for: .seconds(2))
        for step in plan {
            // A send that was asked or refused leaves its alert and draft up: clear them, so one stop is not every
            // later send's. The frame log says which sends went out (drive-sent=0/1).
            showE2EEDegradedAlert = false
            showImagesUnsupportedAlert = false
            viewModel.pendingImages.removeAll()
            if step.newChat {
                currentThread = nil
                NotificationCenter.default.post(name: .teemoonNewChat, object: nil)
                try? await Task.sleep(for: .seconds(1.5))
                askForKeyboard()
                try? await Task.sleep(for: .seconds(1))
            }
            if step.photo {
                let image = await Task.detached { ImageIntake.fromBytes(photo, declared: .jpeg) }.value
                viewModel.pasteImages([image], limit: viewModel.imageLimit)
                try? await Task.sleep(for: .seconds(1.5))
            }
            viewModel.prompt = "question \(step.index)"
            try? await Task.sleep(for: .seconds(1))
            RowFrameLog.sendCase = step.label
            generate()
            RowFrameLog.transcript(viewModel.generatingThreadID == nil ? "drive-unsent" : "drive-sent", "")
            try? await Task.sleep(for: .seconds(step.gap))
        }
        RowFrameLog.sendCase = nil
        SendLagDriver.finished()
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
            case .openWhere: openWhere()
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
        #if TEEMOON_FRAME_LOG
        let begun = CACurrentMediaTime()
        if !reread {
            RowFrameLog.sendTapped("img\(viewModel.pendingImages.count)-n\(currentThread?.messages.count ?? 0)")
        }
        defer { RowFrameLog.transcript("send-sync", "ms=\(Int((CACurrentMediaTime() - begun) * 1000))") }
        #endif
        if llm.replyIsOver { return sendOnceReplyEnds() }
        presentSend(viewModel.prepareSend(
            hasProvider: providerStore.activeProvider != nil,
            hasKey: activeProviderHasKey,
            isDownloading: arrival != nil,
            trust: confidentialSession.sendPolicyAfterConfirmations,
            seesImages: providerStore.activeProvider?.modelSeesImages ?? false,
            canHold: HeldSendStore.canHold(arrival),
            hasModel: activeProviderHasModel
        ), composer: true, again: reread ? nil : { generate(reread: true) }) { performGenerate() }
    }

    /// The reply is over on screen and its turn ends any moment: the send goes right after it, if it is still the same one.
    private func sendOnceReplyEnds() {
        guard !sendWaits, viewModel.canSend else { return }
        sendWaits = true
        let open = currentThread?.id, tap = viewModel.sendTap(providers: providerStore)
        Task {
            await viewModel.replyEnds(llm)
            sendWaits = false
            if currentThread?.id == open, viewModel.tapStands(tap, providers: providerStore) { generate() }
        }
    }

    /// Present the matching alert, or run `ready`. `again`: a confirm/block gate asks near.ai once more first, then
    /// re-reads through it (nil on the re-read): ChatViewModel.refetchBeforeAsk.
    /// `composer`: the send is the composer's (a retry's message is its stored question).
    private func presentSend(_ prep: ChatViewModel.SendPrep, composer: Bool = false, again: (() -> Void)? = nil,
                             ready: () -> Void) {
        switch prep {
        case .blockedEmptyPrompt, .blockedImagesLoading, .blockedTooManyImages: return
        case .blockedImagesUnsupported: recheckHomeImagesThenRefuse()
        case .blockedNoProvider: showNoProviderAlert = true
        case .blockedNoKey:
            // The card asks something new: the composer's keyboard makes room, or a small phone hides its buttons.
            #if os(iOS)
            ComposerTextView.dropKeyboard()
            #endif
            isPromptFocused = false
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy) { keyFixProvider = providerStore.activeProvider }
        case .blockedNoModel:
            // Its own list, to pick from or type into; a computer's models are where's rows. The message stays in the composer.
            guard let provider = providerStore.activeProvider, WhereLocality.of(provider) == .cloud else { return openWhere() }
            modelWhere = provider
        case .blockedDownloading:
            retryMissingModel = nil
            showDownloadingAlert = true
        case .holdUntilDownloaded:
            viewModel.hold(currentThread: &currentThread, modelContext: modelContext,
                           modelID: providerStore.activeProvider?.localModelID ?? "")
        case .confirmE2EE, .blockedE2EE:
            guard let again else { showE2EEDegradedAlert = true; return }
            let tapped = currentThread?.id
            let tap = viewModel.sendTap(providers: providerStore, draft: composer)
            Task {
                switch await viewModel.refetchBeforeAsk(session: confidentialSession, tappedIn: tapped,
                                                        openNow: { currentThread?.id }, tap: tap,
                                                        providers: providerStore) {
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
        let tap = viewModel.sendTap(providers: providerStore)
        Task {
            let sees = await HomeCapabilityRefresh.shared.recheckBeforeRefusing(
                provider, kind: providerStore.storedKind(of: provider),
                adopt: { providerStore.adoptCapabilities(from: $0, forServer: $1) })
            switch viewModel.afterImageRecheck(tap, sees: sees, providers: providerStore) {
            case .send: generate()
            case .refuse: runImageEvent(.sendBlind)
            case .drop: break
            }
            imageRecheckRunning = false
        }
    }

    /// True when no provider is active only so the no-provider case wins.
    private var activeProviderHasKey: Bool {
        providerStore.activeProvider.map { providerStore.hasCredential(for: $0) } ?? true
    }

    private var activeProviderHasModel: Bool {
        providerStore.activeProvider.map { !ChatViewModel.mustRefuseMissingModel(provider: $0) } ?? true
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
        // Re-verify answers a still-checking ask by declining it (F3): a fresh send's question returns to the composer;
        // a held retry stays pending so a later "send anyway" resends it.
        let tapped = viewModel.reverifyTapped(currentThread: currentThread, modelContext: modelContext,
                                              providers: providerStore, session: confidentialSession)
        e2eeRetrying = true
        Task {
            await confidentialSession.reverify()
            e2eeRetrying = false
            // Never read scenePhase here: this view was captured at the tap.
            switch viewModel.afterReverify(tapped, in: currentThread, providers: providerStore,
                                           session: confidentialSession) {
            case .drop: break
            // The pending retry stays in the view model, so a later confirm still targets it.
            case .ask: showE2EEDegradedAlert = true
            case .retry:
                guard let retry = viewModel.pendingRetry else { return }
                viewModel.clearPendingRetry()
                performRetry(from: retry.question, effort: retry.effort)
            case .send: performGenerate()
            }
        }
    }

    /// C1: a message RETRY must pass the same send-gate as a fresh send — the
    /// message row must not be a hole that resends the whole thread into a
    /// compromised/unverified enclave.
    /// Asks the reply's question again at high effort, in place of the reply.
    /// Offered only where the active provider has a higher level to ask for. Read when the menu
    /// opens: a server's kind can be learned (the Where sheet's probe) after the reply was drawn.
    /// Never over a turn under way: one still in a wait, or held back, would be replaced.
    private var canThinkHarder: Bool {
        if let currentThread, viewModel.turnUnderWay(in: currentThread.id) { return false }
        guard let provider = providerStore.activeProvider,
              viewModel.thinkHarderMayAsk(in: currentThread, providers: providerStore) else { return false }
        return ReasoningEffort.canThinkHarder(ReasoningControl.resolve(provider: provider, store: providerStore),
                                              provider: provider)
    }

    private func thinkHarder(_ reply: Message) {
        // Asked again at the tap: the menu may have been open since before the turn started.
        guard let thread = currentThread, !viewModel.turnUnderWay(in: thread.id),
              let question = ChatViewModel.question(answeredBy: reply, in: thread) else { return }
        retry(from: question, effort: .thinkHarder)
    }

    private func retry(from message: Message, effort: ReasoningEffort = .chatDefault, reread: Bool = false,
                       release: ChatViewModel.HeldRelease? = nil, reaskOn: String? = nil) {
        // Read again after a wait: a turn that started in the chat meanwhile is on its way. A release runs in its own chat.
        if reread, !viewModel.retryTapStands(message, open: release == nil ? currentThread : message.thread) { return }
        // A phone-only question goes to its own phone model: the active place's gate has no say in it.
        if release == nil, viewModel.retriesOnPhone(message) {
            if let missing = viewModel.modelMissing(forRetryOf: message) {
                retryMissingModel = LocalModelCatalog.model(id: missing)
                showDownloadingAlert = true
                return
            }
            return performRetry(from: message, effort: effort, reaskOn: reaskOn)
        }
        // No gate, so no "send anyway" or re-verify resend, for a question that may not leave.
        if release == nil, !viewModel.mayLeaveWhileUnreadable(message, local: providerStore.activeProvider?.isLocal == true) {
            return
        }
        let prep = viewModel.prepareSend(
            hasProvider: providerStore.activeProvider != nil,
            hasKey: activeProviderHasKey,
            isDownloading: arrival != nil,
            trust: confidentialSession.sendPolicy,
            requirePrompt: false,
            hasModel: activeProviderHasModel
        )
        if prep == .confirmE2EE || prep == .blockedE2EE {
            viewModel.holdRetryForAlert(message, effort: effort)
        }
        presentSend(prep, again: reread ? nil : {
            retry(from: message, effort: effort, reread: true, release: release, reaskOn: reaskOn)
        }) {
            performRetry(from: message, effort: effort, release: release, reaskOn: reaskOn)
        }
    }

    private func performRetry(from message: Message, acceptedDegrade: Bool = false,
                              effort: ReasoningEffort = .chatDefault, release: ChatViewModel.HeldRelease? = nil,
                              reaskOn: String? = nil) {
        viewModel.retry(
            from: message,
            currentThread: &currentThread,
            modelContext: modelContext,
            settings: settings,
            providers: providerStore,
            session: confidentialSession,
            llm: llm,
            acceptedDegrade: acceptedDegrade,
            effort: effort,
            release: release,
            reaskOn: reaskOn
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

/// The composer row with a short name: + · where · web packed left, send at the edge.
#Preview("Composer row · short name") {
    @FocusState var isPromptFocused: Bool
    let store: ProviderStore = {
        let s = ProviderStore()
        var p = Provider.nearAI
        p.model = "x-ai/grok-4.7"
        s.providers = [p]
        s.currentProviderID = p.id.uuidString
        return s
    }()
    ChatView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused, showChats: .constant(false), showSettings: .constant(false), showSettingsProviders: .constant(false), showSettingsSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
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
    let room: ComposerRoom
    let layout: WindowLayout

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows).first { $0.isKeyWindow }
                rest.measured(frame, safeBottom: window.map { $0.bounds.height - $0.safeAreaInsets.bottom })
                screenWidth = frame.maxX
                room.measured(chat: frame, top: (window?.safeAreaInsets.top ?? 0) + ChatBand.height, layout: layout)
            }
    }
}
#endif

/// 's held send and its landing haptic, outside `ChatView.body` so `body` still type-checks.
private struct HeldSendObservers: ViewModifier {
    let releaseKey: String
    let generatingThreadID: UUID?
    let arrivingModelID: String?
    let landings: Int
    let release: () -> Void
    let settled: () -> Void
    let holdsChanged: () -> Void
    let landed: (String?, String?) -> Void

    func body(content: Content) -> some View {
        content
            // A held question goes by itself when its model's file lands, also after a relaunch.
            .onChange(of: releaseKey, initial: true) { _, _ in release() }
            .onChange(of: generatingThreadID) { _, id in if id == nil { settled() } }
            // HeldSendStops ended holds (it, not this view, hears a stopped download): redraw the lines.
            .onReceive(NotificationCenter.default.publisher(for: .heldSendsChanged)) { _ in holdsChanged() }
            // The weights landed: ONE success, and one sentence for VoiceOver (FirstRunMotion).
            .onChange(of: arrivingModelID) { old, new in landed(old, new) }
            .sensoryFeedback(.success, trigger: landings)
    }
}

/// A chat's delete and its restore (ChatsListView), told to the view model. Its own modifier: inline, the two closures
/// pushed ChatView's modifier chain past the type checker's time limit.
private struct ChatDeletionEvents: ViewModifier {
    let viewModel: ChatViewModel

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .teemoonChatWillDelete)) { note in
                if let id = note.object as? UUID { viewModel.chatDeleted(id) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teemoonChatRestored)) { note in
                if let id = note.object as? UUID { viewModel.chatRestored(id) }
            }
    }
}
