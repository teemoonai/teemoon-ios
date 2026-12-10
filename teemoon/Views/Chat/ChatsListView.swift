//
//  ChatsListView.swift
//  teemoon
//
//  Created by Jordan Singer on 10/5/24.
//

import StoreKit
import SwiftData
import SwiftUI

// MARK: - Date Bucketing

enum DateBucket: String, CaseIterable {
    case today = "today"
    case yesterday = "yesterday"
    case earlierThisWeek = "earlier this week"
    case earlier = "earlier"

    static func bucket(for date: Date) -> DateBucket {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return .today }
        if cal.isDateInYesterday(date) { return .yesterday }
        let weekAgo = cal.date(byAdding: .day, value: -7, to: cal.startOfDay(for: .now))!
        if date >= weekAgo { return .earlierThisWeek }
        return .earlier
    }
}

private struct FirstWordsRequest: Equatable {
    let searching: Bool
    let generation: Int
}

private struct BucketedSection: Identifiable {
    let title: String
    let rows: [ChatListTitleSearch.Row<Thread>]
    var id: String { title }
}

// MARK: - ChatListRow

struct ChatListRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let thread: Thread
    let bucket: DateBucket
    /// `snippet()` output for the passage that matched, when this row is a
    /// search result. nil in the ordinary list, which shows the assistant
    /// preview instead.
    var matchSnippet: String? = nil
    /// The title with its matched run delimited, when the search matched it.
    var markedTitle: String? = nil
    /// 4A: the orange capsule, while the warning runs; never on an unmarked chat.
    var exposed = false

    private var title: String {
        ThreadListTitle.text(title: thread.title,
                             messages: thread.sortedMessages.lazy.map { (role: $0.role, content: $0.content) })
    }

    private var preview: String? {
        thread.sortedMessages.last(where: { $0.role == .assistant && !$0.content.isEmpty })?.content
    }

    private var compactTime: String {
        let date = thread.timestamp
        switch bucket {
        case .today:
            return date.formatted(date: .omitted, time: .shortened)
        case .yesterday:
            return date.formatted(date: .omitted, time: .shortened)
        case .earlierThisWeek:
            let formatter = DateFormatter()
            formatter.dateFormat = "EEE"
            return formatter.string(from: date)
        case .earlier:
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // At the accessibility sizes the date goes under the title, or a long first word breaks mid-word.
            let titleLine = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
            titleLine {
                Text(markedTitle.map {
                    ChatSearchHighlight.attributed($0)
                } ?? AttributedString(title))
                    .themeBodyFont(size: ControlMetrics.sidebarTitleSize)
                    .foregroundStyle(.primary)
                    .lineLimitGrowing(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(compactTime)
                    .monospacedDigit()
                    .themeBodyFont(size: ControlMetrics.sidebarDateSize)
                    .foregroundStyle(theme.color(\.ink2))
            }
            // A search result shows WHY it matched. The ordinary list shows the
            // last assistant reply — the old behaviour, unchanged when the
            // search box is empty.
            if let matchSnippet {
                // Centred, not verbatim: SQLite's window is measured in tokens
                // and this label is measured in lines, so a late match gets
                // truncated away. See ChatSearchHighlight.centred.
                Text(ChatSearchHighlight.attributed(ChatSearchHighlight.centred(matchSnippet)))
                    .themeBodyFont(size: ControlMetrics.sidebarPreviewSize)
                    .foregroundStyle(theme.color(\.ink2))
                    .lineLimitGrowing(2)
            } else if let preview, !preview.isEmpty {
                Text(preview)
                    .themeBodyFont(size: ControlMetrics.sidebarPreviewSize)
                    .foregroundStyle(theme.color(\.ink2))
                    .lineLimitGrowing(1)
            }
            if exposed { ExposureCapsule() }
        }
    }
}

/// A date bucket's or the results' header.
struct ChatListSectionHeader: View {
    let title: String
    let poster: PosterStyle?

    var body: some View {
        if let poster {
            // the section as a poster banner, square
            Text(title).font(poster.face(20)).foregroundStyle(poster.faceCaption.ink.color)
                .padding(.horizontal, 10).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(poster.faceCaption.fill.color)
                .textCase(nil)
        } else {
            Text(title).listSectionHeader()
        }
    }
}

// MARK: - ChatsListView

struct ChatsListView: View {
    @Environment(AppSettings.self) private var settings
    private var poster: PosterStyle? { Themes.of(settings.appTheme).poster }
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) var dismiss
    @Binding var currentThread: Thread?
    @FocusState.Binding var isPromptFocused: Bool
    @Environment(\.modelContext) var modelContext
    @Query(sort: \Thread.timestamp, order: .reverse) var threads: [Thread]
    @State var search = ""
    /// True only after the index DECLINED to answer (nil hits) — the sole
    /// state in which the in-memory fallback scan may run.
    @State private var indexUnavailable = false
    /// Ranked hits from the FTS index, or nil when the index could not answer.
    ///
    /// nil is NOT "no matches" — it means fall back to the in-memory filter
    /// below. Showing an empty list would state that the user's history does
    /// not contain the term, which on a missing or still-reconciling index is
    /// simply false.
    @State private var searchHits: [ChatSearchResult]?
    /// The query `searchHits` answers. Results outlive the query that produced
    /// them by a debounce interval, and rendering them against a NEWER query is
    /// how a row appears whose term is nowhere in the thread and whose snippet
    /// highlights a word the user is no longer looking for.
    @State private var hitsQuery = ""
    /// A never-renamed chat's first words, for title matches; rebuilt by `refreshFirstWords`, never in body.
    @State private var firstWords = ChatListFirstWords()
    @State var selection: Thread?
    /// Non-nil while the confirmation for a destructive delete is up.
    @State private var threadPendingDeletion: Thread?
    /// The chat whose rename sheet is up.
    @State private var threadRenaming: Thread?
    @Environment(ExposureWatch.self) private var exposureWatch: ExposureWatch?
    /// Chat filter B: the active filter's id; the menu and the search token change it (ChatFilterBar).
    @State private var activeFilterID: String?
    @State private var confirmDeleteExposed = false
    #if os(macOS)
    /// Driven by Edit ▸ find (⌘F).
    @FocusState private var isSearchFocused: Bool
    #endif

    @Environment(\.requestReview) private var requestReview

    var body: some View {
        let sections = bucketedSections
        let bar = filterBar
        NavigationStack {
            ZStack {
                List(selection: $selection) {
                    #if os(macOS)
                    Section {} // adds some space below the search bar on mac
                    #endif
                    // the active filter's approved qualifier and link, word for word; kept nothing, they are the result
                    if let qualifier = bar.qualifier {
                        let result = bar.emptyResult(threads, id: \.id)
                        Section {
                            VStack(alignment: .leading, spacing: result ? 8 : 4) {
                                Text(qualifier).font(result ? Font.body : Font.footnote)
                                    .foregroundStyle(result ? AnyShapeStyle(theme.color(\.ink)) : AnyShapeStyle(.secondary))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("threads.filterQualifier")
                                    .accessibilityAction(named: ChatFilterCopy.removeFilter) { activeFilterID = nil }
                                if let link = bar.link {
                                    // the incident sheet's link colour, underlined (android 11e7d36c); a List draws a bare Link in ink
                                    Link(destination: link.url) { Text(link.label).underline() }
                                        .font(result ? Font.body.weight(.semibold) : Font.footnote.weight(.medium))
                                        .foregroundStyle(LiftTone.of(IncidentSheetColors.link(theme, dark: scheme == .dark)))
                                        .accessibilityIdentifier("threads.filterLink")
                                }
                            }
                            .padding(.vertical, result ? 6 : 0)
                            .accessibilityElement(children: .contain)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: TrustUi112Layout.chipsSide,
                                                      bottom: 8, trailing: TrustUi112Layout.chipsSide))
                        }
                    }
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.rows, id: \.chat.id) { row in
                                let thread = row.chat
                                ChatListRow(thread: thread,
                                            bucket: DateBucket.bucket(for: thread.timestamp),
                                            matchSnippet: row.snippet,
                                            markedTitle: row.markedTitle,
                                            exposed: bar.showsExposureBadges && exposure.badge(thread.id, filtering: false))
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        // The swipe ROUTES THROUGH the same
                                        // confirmation as every other door:
                                        // there is no trash and no undo (see
                                        // the delete-key comment below), so a
                                        // full swipe must not be the one
                                        // unconfirmed way to lose a chat.
                                        Button(role: .destructive) {
                                            threadPendingDeletion = thread
                                        } label: {
                                            Label("delete", systemImage: "trash")
                                        }
                                        .tint(.red)
                                    }
                                    // rename, then delete through its confirm (android 25e438ac's row menu)
                                    .contextMenu {
                                        Button { threadRenaming = thread } label: {
                                            Label(ChatRename.title, systemImage: "pencil")
                                        }
                                        Button(role: .destructive) { threadPendingDeletion = thread } label: {
                                            #if os(macOS)
                                            Text("delete…")
                                            #else
                                            Label("delete", systemImage: "trash")
                                            #endif
                                        }
                                    }
                                    .tag(thread)
                                    #if os(iOS)
                                    .modifier(PosterListRow(squared: poster != nil))
                                    #endif
                            }
                        } header: {
                            ChatListSectionHeader(title: section.title, poster: poster)
                        }
                    }
                    // 4A: a separate, deliberate action, offered only while filtered, behind a confirm.
                    if bar.deleteOffered, !exposedIDs.isEmpty {
                        Section {
                            Button(ExposureFilterCopy.deleteThese, role: .destructive) { confirmDeleteExposed = true }
                                .frame(maxWidth: .infinity)
                                .accessibilityIdentifier("threads.deleteExposed")
                        }
                    }
                }
                .onChange(of: selection) {
                    setCurrentThread(selection)
                }
                #if os(macOS)
                // THE DELETE KEY, AND THE CONFIRMATION THAT HAS TO COME WITH IT.
                //
                // Selecting a row in a Mac sidebar and pressing ⌫ deletes it —
                // Notes, Mail, Finder, Photos. teemoon offered no keyboard route
                // at all; the only way to remove a chat was right-click ▸ delete.
                //
                // The two arrive TOGETHER on purpose. `deleteThread` calls
                // `modelContext.delete` and there is no trash, no undo, and no
                // export — the conversation is gone from the device. Adding a
                // one-keystroke path to that without asking would not be polish,
                // it would be a new way to lose data, and the apps this imitates
                // all have somewhere to recover from. Until teemoon does, the
                // question is the safety net.
                //
                // The context-menu item routes through the same confirmation and
                // gained its ellipsis, which is what "…" means in a Mac menu:
                // this opens something before it acts.
                .onDeleteCommand {
                    guard let selection else { return }
                    threadPendingDeletion = selection
                }
                #endif
                .alert(
                    "delete this chat?",
                    isPresented: Binding(
                        get: { threadPendingDeletion != nil },
                        set: { if !$0 { threadPendingDeletion = nil } }
                    ),
                    presenting: threadPendingDeletion
                ) { thread in
                    Button("delete", role: .destructive) {
                        deleteThread(thread)
                        threadPendingDeletion = nil
                    }
                    Button("cancel", role: .cancel) { threadPendingDeletion = nil }
                } message: { _ in
                    Text("this conversation is removed from this device. it cannot be undone.")
                }
                .sheet(item: $threadRenaming) { RenameChatSheet(thread: $0) }
                .confirmationDialog(ExposureFilterCopy.deleteTitle(exposedIDs.count), isPresented: $confirmDeleteExposed,
                                    titleVisibility: .visible) {
                    Button(ExposureFilterCopy.delete, role: .destructive) { deleteExposed(exposedIDs) }
                    Button(ExposureFilterCopy.cancel, role: .cancel) {}
                } message: {
                    Text(ExposureFilterCopy.deleteMessage(exposedIDs.count))
                }
                #if os(iOS)
                .modifier(PosterListStyle(squared: poster != nil))
                #elseif os(macOS) || os(visionOS)
                .listStyle(.sidebar)
                #endif
                .themePage()
                #if os(iOS)
                // the token's own .accessibilityAction never reaches VoiceOver; the field carries it
                .background(SearchFieldActions(actions: bar.active == nil ? [] : [
                    .init(name: ChatFilterCopy.removeFilter) { activeFilterID = nil }]))
                #endif
                // Filtered with nothing marked, the qualifier's empty state answers; "no results" would overclaim.
                if sections.isEmpty, !(bar.active != nil && search.isEmpty) {
                    ContentUnavailableView {
                        Label(threads.count == 0 ? "no chats yet" : "no results", systemImage: "message")
                    }
                }
            }
            .themeNavigationTitle("chats", place: .chatsList)
                .task {
                    // Restore the sheet's last query — @State dies with the
                    // sheet on iPhone; the session's search should not.
                    // Hits are fetched BEFORE the query is exposed: a
                    // non-empty `search` with no hits yet is what sent the
                    // old body down the full-store fallback scan.
                    guard search.isEmpty else { return }
                    let restored = ChatListSearchMemory.shared.query
                    guard !restored.isEmpty else { return }
                    let hits = await ChatSearchService.shared.search(
                        restored, granularity: .threads, limit: 500)
                    searchHits = hits
                    indexUnavailable = hits == nil
                    hitsQuery = restored
                    search = restored
                }
                .task(id: search) { await runSearch(search) }
                .task(id: threads.count) { exposureWatch?.refresh(context: modelContext) }
                // Q1: the expert row's way in opens filtered; on iPad the list is already up.
                .onAppear { if exposureWatch?.takeOpenFiltered() == true { activeFilterID = ExposureFilter.chatFilterID } }
                .onChange(of: exposureWatch?.openFilteredRequested) { _, requested in
                    if requested == true, exposureWatch?.takeOpenFiltered() == true { activeFilterID = ExposureFilter.chatFilterID }
                }
                // an active filter that left the list resets it to none (ChatFilters.resolve)
                .onChange(of: bar.activeID) { _, now in if now == nil { activeFilterID = nil } }
                .onChange(of: search) { _, now in ChatListSearchMemory.shared.query = now }
                .task(id: FirstWordsRequest(searching: !search.isEmpty, generation: firstWords.generation)) {
                    await refreshFirstWords()
                }
                .onChange(of: threads.count) { firstWordsStoreChanged() }
                .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
                    .receive(on: DispatchQueue.main)) { _ in firstWordsStoreChanged() }
            #if os(iOS) || os(visionOS)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $search, tokens: filterTokens, prompt: "search") { filterToken($0) }
            #elseif os(macOS)
                .searchable(text: $search, tokens: filterTokens, placement: .sidebar, prompt: "search") { filterToken($0) }
                // ⌘F lands here. The command is declared in the App scene, which
                // cannot reach this view's focus state, so it arrives by
                // notification — the same route File ▸ New Chat uses.
                .searchFocused($isSearchFocused)
                .onReceive(NotificationCenter.default.publisher(for: .teemoonFocusSearch)) { _ in
                    isSearchFocused = true
                }
            #endif
                .toolbar {
                    #if os(iOS) || os(visionOS)
                    if DeviceLayout.current == .phone {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(action: { dismiss() }) {
                                Image(systemName: "xmark")
                            }
                            .sheetControl()
                        }
                    }

                    if bar.buttonShown {
                        ToolbarItem(placement: .topBarTrailing) { filterMenu(bar) }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: {
                            selection = nil
                            // create new thread
                            setCurrentThread(nil)
                            // Same notification the Mac + / ⌘N path posts, so
                            // the composer draft (private to ChatView) clears.
                            NotificationCenter.default.post(name: .teemoonNewChat, object: nil)

                            // ask for review if appropriate
                            requestReviewIfAppropriate()
                        }) {
                            Image(systemName: "plus")
                        }
                        .keyboardShortcut("N", modifiers: [.command])
                        #if os(visionOS)
                            .buttonStyle(.bordered)
                        #endif
                    }
                    #elseif os(macOS)
                    if bar.buttonShown {
                        ToolbarItem(placement: .primaryAction) { filterMenu(bar) }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: {
                            selection = nil
                            // create new thread
                            setCurrentThread(nil)

                            // ...and empty the composer, which this button could
                            // not do on its own: the draft is private state
                            // inside ChatView. File ▸ New Chat is documented as
                            // having "the same effect" as this button, and that
                            // was true — both carried the old draft into the new
                            // chat. Posting the same notification is what makes
                            // the claim hold.
                            NotificationCenter.default.post(name: .teemoonNewChat, object: nil)

                            // ask for review if appropriate
                            requestReviewIfAppropriate()
                        }) {
                            Label("new", systemImage: "plus")
                        }
                        .keyboardShortcut("N", modifiers: [.command])
                    }
                    #endif
                }
        }
        #if !os(visionOS)
        .tint(Themes.of(settings.appTheme).accentColor)
        .modifier(ThemeMotionScope())
        .environment(\.theme, Themes.of(settings.appTheme))
        #endif
        .appTextSize(settings.appFontSize)
    }

    private var exposure: ExposureFilter.State { exposureWatch?.state ?? .none }

    /// The marked chats still in the store: what "delete these chats" deletes.
    private var exposedIDs: Set<UUID> { exposure.marked.intersection(threads.map(\.id)) }

    /// B: the list's filters; the exposure filter is the only one.
    private var filterBar: ChatFilterBar { ChatFilterBar(filters: [exposure.chatFilter()], activeID: activeFilterID) }

    /// The active filter narrows the list, and search works inside it.
    private var listed: [Thread] { filterBar.listed(threads, id: \.id) }

    /// The search field's token is the active filter; the field handing back none removes it.
    private var filterTokens: Binding<[ChatFilterBar.Token]> {
        Binding(get: { filterBar.tokens }, set: { activeFilterID = filterBar.activeID(afterTokens: $0) })
    }

    private func filterToken(_ token: ChatFilterBar.Token) -> some View {
        // UIKit draws the token from the label and the icon as a template: a foregroundStyle here never reaches it
        Label {
            Text(token.label)
        } icon: {
            if token.warn { Image(systemName: "exclamationmark.triangle.fill") }
        }
    }

    /// B's button: shown while any filter is offered, filled while one is on; its menu is "all", then each filter and count.
    private func filterMenu(_ bar: ChatFilterBar) -> some View {
        Menu {
            // toggles, not a Picker: a Picker's row drops its second Text, so the count never showed (pm 2026-12-07)
            ForEach(bar.menu) { item in
                Toggle(isOn: Binding(get: { item.checked }, set: { on in if on { activeFilterID = bar.picking(item.id) } })) {
                    // a menu row reads its label's Texts as title then subtitle, and its Image as the icon
                    Text(item.label)
                    if let count = item.count { Text("\(count)") }
                    if item.warn { Image(systemName: "exclamationmark.triangle.fill") }
                }
                .accessibilityIdentifier("threads.filterMenu." + (item.id ?? "all"))
            }
        } label: {
            Image(systemName: bar.buttonTinted ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        // "all" first as the kit orders it, even where the list's sheet sits low and the menu opens upward
        .menuOrder(.fixed)
        .accessibilityLabel(ChatFilterCopy.button)
        .accessibilityIdentifier("threads.filterButton")
        .accessibilityAddTraits(bar.buttonTinted ? .isSelected : [])
    }

    /// nil while the index has not answered the first query: show the list
    /// unfiltered. Never scan messages here — that was the measured 0.8s
    /// freeze in body (hangstacks 2026-08-30). Stale ranked hits order the
    /// rows until fresh ones land; their snippets wait for the fresh query.
    private var searchRows: [ChatListTitleSearch.Row<Thread>]? {
        let hits: [(threadID: UUID, snippet: String?)]
        if let searchHits {
            let fresh = hitsQuery == search
            hits = searchHits.map { ($0.threadID, fresh ? $0.snippet : nil) }
        } else if indexUnavailable {
            hits = fallbackHits
        } else {
            return nil
        }
        let firstWords = firstWords.titles
        return ChatListTitleSearch.rows(listed, id: \.id,
                                        title: { ChatListTitleSearch.searchTitle(stored: $0.title,
                                                                                 firstUserText: firstWords[$0.id]) },
                                        query: search, hits: hits)
    }

    private func firstWordsStoreChanged() {
        if firstWords.noticesChange(searching: !search.isEmpty) { firstWords.storeChanged() }
    }

    /// Off the main thread: 500 chats × 40 messages is ~165 ms (PerformanceBenchmarks).
    private func refreshFirstWords() async {
        guard firstWords.needsRefresh(searching: !search.isEmpty) else { return }
        let generation = firstWords.generation
        let built = await ChatListFirstWords.build(container: modelContext.container)
        guard !Task.isCancelled else { return }
        firstWords.store(built, builtAt: generation)
    }

    /// The degraded path when the index cannot answer: faults every message of
    /// every thread, so it never runs while the index can. Each row carries an
    /// excerpt so it still shows why it matched.
    private var fallbackHits: [(threadID: UUID, snippet: String?)] {
        listed.compactMap { thread in
            guard thread.messages.contains(where: {
                $0.content.localizedCaseInsensitiveContains(search)
            }) else { return nil }
            return (thread.id, ChatSearchHighlight.excerpt(matching: search,
                                                           in: thread.sortedMessages.map(\.content)))
        }
    }

    /// Debounced so a fast typist runs one query, not one per keystroke. The
    /// query itself is ~1 ms; this is about not thrashing SwiftData and the
    /// main thread behind it.
    private func runSearch(_ query: String) async {
        guard !query.isEmpty else { searchHits = nil; indexUnavailable = false; return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        // 500, not 100: presence beats a tidy count. A thread whose only
        // match is buried in one long reply ranks LAST under bm25's length
        // normalization, and a 100-thread cut made it vanish entirely.
        let hits = await ChatSearchService.shared.search(query, granularity: .threads, limit: 500)
        guard !Task.isCancelled else { return }
        searchHits = hits
        indexUnavailable = hits == nil
        hitsQuery = query
    }

    private var bucketedSections: [BucketedSection] {
        // A search is a RANKED list — bm25 order is the product, and
        // regrouping it into date buckets buried the best match under weak
        // recent ones. Buckets are for browsing; they return the moment the
        // query clears.
        if !search.isEmpty {
            let rows = searchRows ?? listed.map { .init(chat: $0, markedTitle: nil, snippet: nil) }
            return rows.isEmpty ? [] : [BucketedSection(title: "results", rows: rows)]
        }
        var grouped: [DateBucket: [ChatListTitleSearch.Row<Thread>]] = [:]
        for thread in listed {
            let bucket = DateBucket.bucket(for: thread.timestamp)
            grouped[bucket, default: []].append(.init(chat: thread, markedTitle: nil, snippet: nil))
        }
        return DateBucket.allCases.compactMap { bucket in
            guard let rows = grouped[bucket], !rows.isEmpty else { return nil }
            return BucketedSection(title: bucket.rawValue, rows: rows)
        }
    }

    func requestReviewIfAppropriate() {
        if settings.numberOfVisits - settings.numberOfVisitsOfLastRequest >= 5 {
            requestReview() // can only be prompted if the user hasn't given a review in the last year, so it will prompt again when apple deems appropriate
            settings.numberOfVisitsOfLastRequest = settings.numberOfVisits
        }
    }

    private func deleteThread(_ thread: Thread) {
        if let currentThread = currentThread {
            if currentThread.id == thread.id {
                setCurrentThread(nil)
            }
        }
        // Drop the index rows now rather than after the delay below: the id is
        // already known, and the search field must not offer a row that is on
        // its way out.
        ChatSearchService.shared.didDeleteThread(thread.id)
        Task { await LiteRTTransport.forgetKeptConversations() }
        StoreCompaction.requestAfterDelete()
        // Adding a delay fixes a crash on iOS following a deletion
        let delay = DeviceLayout.current == .phone ? 1.0 : 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // Delete means delete: the messages cascade app-side — a bare
            // `delete(thread)` here NULLIFIED them into invisible orphans.
            // See ThreadDeletion.
            ThreadDeletion.delete(thread, in: modelContext)
        }
    }

    /// Each chat goes as a single delete does: the open chat is let go and the index rows dropped first.
    private func deleteExposed(_ ids: Set<UUID>) {
        activeFilterID = nil
        let container = modelContext.container
        Task {
            await ExposureDelete.run(ids, tellOpen: { id in
                if currentThread?.id == id { currentThread = nil }
                ChatSearchService.shared.didDeleteThread(id)
            }, settle: DeviceLayout.current == .phone ? .seconds(1) : .zero,
               delete: { ExposureDelete.delete($0, in: container) })
            await LiteRTTransport.forgetKeptConversations()
            StoreCompaction.requestAfterDelete()
            exposureWatch?.refresh(context: modelContext)
        }
    }

    private func setCurrentThread(_ thread: Thread? = nil) {
        // Opened from a live search: hand the matching message to the
        // transcript, so it lands ON the passage the snippet promised
        // instead of at the bottom of the thread.
        if let thread, hitsQuery == search,
           let hit = searchHits?.first(where: { $0.threadID == thread.id }) {
            let content = thread.messages.first { $0.id == hit.messageID }?.content ?? ""
            TranscriptDeepLink.shared.deposit(
                threadID: thread.id,
                messageID: hit.messageID,
                fraction: TranscriptDeepLink.matchFraction(snippet: hit.snippet,
                                                           content: content))
        }
        currentThread = thread
        #if os(iOS)
        dismiss()
        #endif
        Haptics.play()
    }
}

#Preview {
    @FocusState var isPromptFocused: Bool
    let container = try! ModelContainer(for: Thread.self, Message.self, ImageAttachment.self,
                                        configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    // An image-first chat, an image-only chat and an ordinary one: no row may be blank.
    for turns in [[(Role.user, ""), (.assistant, "A red bicycle."), (.user, "what colour is the bell?")],
                  [(Role.user, ""), (.assistant, "A red bicycle.")],
                  [(Role.user, "What should I see in Lisbon?"), (.assistant, "Start at Belém.")]] {
        let thread = Thread()
        container.mainContext.insert(thread)
        for (offset, turn) in turns.enumerated() {
            let message = Message(role: turn.0, content: turn.1, thread: thread)
            message.timestamp = thread.timestamp.addingTimeInterval(Double(offset))
            container.mainContext.insert(message)
        }
    }
    return ChatsListView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused)
        .environment(AppSettings())
        .modelContainer(container)
}

/// The row in search-result mode. It needs a live FTS index to reach in the
/// app, so this feeds it `snippet()`-shaped strings directly — including the
/// partial-word case the trailing `*` produces, which is the one that would
/// look wrong if the delimiters were parsed sloppily.
#Preview("search results") {
    let open = ChatSearchIndex.highlightOpen
    let close = ChatSearchIndex.highlightClose
    let thread = Thread()
    return List {
        Section("results") {
            ChatListRow(thread: thread, bucket: .today,
                        matchSnippet: "…booked the \(open)appliance\(close) repair for Tuesday…")
            ChatListRow(thread: thread, bucket: .yesterday,
                        matchSnippet: "\(open)Applianc\(close)es were delivered before the \(open)applianc\(close)e fitter arrived…")
            ChatListRow(thread: thread, bucket: .earlier,
                        matchSnippet: "no delimiters in this one at all")
            // THE SUSPECTED FAILURE: snippet() returns up to 18 tokens, but the
            // row is lineLimit(2). When the match lands late in that window it
            // is truncated off-screen and the row reads as an unhighlighted,
            // unrelated result — while the STRING is perfectly correct, which is
            // why every string-level test passes.
            ChatListRow(thread: thread, bucket: .today,
                        matchSnippet: "…the engineer confirmed the parts were ordered and the warranty covers labour but not call-out fees so the \(open)appliance\(close)…")
        }
    }
    .environment(AppSettings())
    .modelContainer(for: [Thread.self, Message.self, ImageAttachment.self], inMemory: true)
}

/// 4A: two sealed near.ai chats inside the 6–8 november window carry the capsule; the third doesn't.
#Preview("exposure filter") {
    @Previewable @FocusState var isPromptFocused: Bool
    let container = try! ModelContainer(for: Thread.self, Message.self, ImageAttachment.self,
                                        configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let inWindow = ISO8601DateFormatter().date(from: "2026-11-07T10:00:00Z")!
    for (title, sealed) in [("lisbon trip", true), ("tax letter", true), ("bread recipe", false)] {
        let thread = Thread()
        thread.title = title
        container.mainContext.insert(thread)
        for (offset, role) in [Role.user, .assistant].enumerated() {
            let message = Message(role: role, content: role == .user ? title : "an answer about \(title).", thread: thread)
            message.timestamp = inWindow.addingTimeInterval(Double(offset))
            message.isE2EE = sealed
            container.mainContext.insert(message)
        }
    }
    let watch = ExposureWatch(audit: previewIncidentAudit())
    watch.refresh(context: container.mainContext)
    return ChatsListView(currentThread: .constant(nil), isPromptFocused: $isPromptFocused)
        .environment(AppSettings())
        .environment(watch)
        .modelContainer(container)
}
