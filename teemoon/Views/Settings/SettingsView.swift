//
//  SettingsView.swift
//  teemoon
//
//  Created by Jordan Singer on 10/4/24.
//
//  Garage: you (prefs) · places & keys (manage) · app.
//  Daily model switching is the Where chip in chat, not this list.
//

import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ProviderStore.self) private var providerStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var currentThread: Thread?
    /// Deep link from older call sites / UI tests — opens places & keys hub.
    @Binding var openToProviders: Bool
    /// Deep link from the web-answers chip, which names one capability and so
    /// must land on that capability rather than on a settings index.
    @Binding var openToSearch: Bool
    @State private var navigateToPlaces = false
    @State private var navigateToSearch = false
    @State private var pasteDoor = KeyPasteDoor()

    private var placesSummary: String {
        // What the destination can actually show — see `WhereLocality.managed`.
        let n = WhereLocality.managed(in: providerStore.providers).count
        if n == 0 { return "none" }
        return n == 1 ? "1 setup" : "\(n) setups"
    }

    private var placesSummaryText: some View {
        Text(placesSummary)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .textCase(.lowercase)
    }

    /// The phone's sheet, or the window as two columns at regular width ( V2).
    var presentation: SettingsPresentation = .sheet
    /// The page beside the list in two columns.
    @State private var page: SettingsPage?
    @State private var windowWidth: CGFloat = 0

    var body: some View {
        Group {
            switch presentation {
            case .sheet: sheet
            case .columns: columns
            }
        }
        #if !os(visionOS)
        .tint(Themes.of(settings.appTheme).accentColor)
        .modifier(ThemeMotionScope())
        .environment(\.theme, Themes.of(settings.appTheme))
        #endif
        .appTextSize(settings.appFontSize)
        .environment(\.keyPasteDoor, pasteDoor)
    }

    private var sheet: some View {
        NavigationStack {
            Form { sections }
            .formStyle(.grouped)
            .themePage()
            .themeNavigationTitle("settings", place: .settings)
            .navigationDestination(isPresented: $navigateToPlaces) {
                PlacesKeysHubView()
            }
            .navigationDestination(isPresented: $navigateToSearch) {
                // DEEP-LINKED, so it exits with "done" straight back to the
                // thread. The NavigationLink in the list above passes no
                // handler and keeps its back chevron.
                SearchSettingsView(onDone: { dismiss() })
            }
            .onAppear {
                if openToProviders {
                    navigateToPlaces = true
                    openToProviders = false
                }
                if openToSearch {
                    navigateToSearch = true
                    openToSearch = false
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { closeItem }
        }
    }

    /// Category list | page, the selected row highlighted, the page at its stack's root (no back chevron), the X in
    /// the list's bar back to the chat.
    private var columns: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $page) { sections }
                .paneGround()
                .themeNavigationTitle("settings", place: .settings)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { closeItem }
                .toolbar(removing: .sidebarToggle)
                // the list column's own tone of the page beside it; the page keeps the theme's
                .environment(\.theme, PaneTone.theme(Themes.of(settings.appTheme), beside: .settings))
                .navigationSplitViewColumnWidth(WindowLayout.sidebarWidth(window: windowWidth))
        } detail: {
            NavigationStack { pageView(page ?? .appearance) }
                // A new category starts at its own root, not under the last one's pushes.
                .id(page)
        }
        .navigationSplitViewStyle(.balanced)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onAppear {
            page = SettingsPage.initial(openToSearch: openToSearch, openToProviders: openToProviders)
            openToSearch = false
            openToProviders = false
        }
    }

    @ToolbarContentBuilder
    private var closeItem: some ToolbarContent {
        #if os(iOS) || os(visionOS)
        ToolbarItem(placement: .topBarLeading) {
            Button(action: { pasteDoor.closes(); dismiss() }) {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("close settings")
            .accessibilityIdentifier("settings.close")
            .sheetControl()
        }
        #elseif os(macOS)
        ToolbarItem(placement: .cancellationAction) {
            Button(action: { pasteDoor.closes(); dismiss() }) {
                Text("close")
            }
        }
        #endif
    }

    @ViewBuilder
    private func pageView(_ page: SettingsPage) -> some View {
        switch page {
        case .appearance: AppearanceSettingsView()
        case .chats: ChatsSettingsView(currentThread: $currentThread)
        case .search: SearchSettingsView()
        case .places: PlacesKeysHubView()
        case .credits: CreditsView()
        }
    }

    /// The sheet pushes with view-destination links; never a value link there: the pushes of places & keys sit on
    /// top of this row and a value entry under them pops the stack to the root. Two columns select by value.
    @ViewBuilder
    private func pageLink<RowLabel: View>(_ page: SettingsPage, @ViewBuilder label: () -> RowLabel) -> some View {
        switch presentation.rowLink {
        case .destination: NavigationLink { pageView(page) } label: { label() }
        case .value: NavigationLink(value: page) { label() }
        }
    }

    private var developerMode: Binding<Bool> {
        Binding(get: { settings.developerModeEnabled }, set: { settings.developerModeEnabled = $0 })
    }

    /// The list's rows: pushed in the sheet, selected beside the page in two columns. One list for both.
    @ViewBuilder
    private var sections: some View {
                Section {
                    pageLink(.appearance) {
                        // one long word: at accessibility sizes it shrinks to fit rather than hyphenating
                        Label {
                            Text("appearance").lineLimit(1).minimumScaleFactor(0.6)
                        } icon: {
                            Image(systemName: "paintpalette")
                        }
                    }

                    pageLink(.chats) {
                        Label("chats", systemImage: "message")
                    }

                    pageLink(.search) {
                        Label("search", systemImage: "magnifyingglass")
                    }
                } header: {
                    Text("you")
                        .listSectionHeader()
                }

                Section {
                    pageLink(.places) {
                        // Stacked only at accessibility sizes, where side by side breaks the words. Not
                        // ViewThatFits: in a Form row it chose the stacked layout at default size and lost the label.
                        if dynamicTypeSize.isAccessibilitySize {
                            Label {
                                VStack(alignment: .leading) {
                                    Text("places & keys")
                                    placesSummaryText
                                }
                            } icon: {
                                Image(systemName: "key")
                            }
                        } else {
                            HStack {
                                Label("places & keys", systemImage: "key")
                                Spacer()
                                placesSummaryText
                            }
                        }
                    }
                    .accessibilityIdentifier("settings.providers")
                } header: {
                    Text("places & keys")
                        .listSectionHeader()
                } footer: {
                    Text(ModelChipCopy.settingsFooter)
                        .textCase(.lowercase)
                }

                Section {
                    Toggle(isOn: developerMode) {
                        Label("developer mode", systemImage: "hammer")
                    }
                    .accessibilityIdentifier("settings.developerMode")

                    pageLink(.credits) {
                        Text("credits")
                            .textCase(.lowercase)
                    }
                } header: {
                    Text("app")
                        .listSectionHeader()
                } footer: {
                    SettingsVersionLine()
                }

                #if PLAY
                Section {
                    NavigationLink(destination: StartOverView()) {
                        Label("start over", systemImage: "arrow.counterclockwise")
                    }
                    .accessibilityIdentifier("settings.startOver")
                } header: {
                    Text("teemoon play")
                        .listSectionHeader()
                }
                #endif
    }
}

/// The last line of Settings: `AppVersionLine.current`, long-press to copy. Format and dev detection stay in AppVersionLine.
private struct SettingsVersionLine: View {
    @Environment(\.theme) private var theme
    @Environment(\.themeMotion) private var motion
    @State private var copied = false
    private let line = AppVersionLine.current

    var body: some View {
        HStack(spacing: 4) {
            Text(line)
            if copied {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
        .font(.caption)
        .foregroundStyle(theme.color(\.ink2))
        .frame(maxWidth: .infinity, alignment: .center)
        .multilineTextAlignment(.center)
        .padding(.top, 24)
        .contentShape(Rectangle())
        .onLongPressGesture {
            #if os(iOS) || os(visionOS)
            UIPasteboard.general.string = line
            #elseif os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            #endif
            Haptics.play()
            withAnimation(motion.swap.animation) { copied = true }
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                await MainActor.run { withAnimation(motion.swap.animation) { copied = false } }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line)
        .accessibilityHint("long-press to copy")
        .accessibilityIdentifier("settings.versionLine")
    }
}

#Preview {
    let store = ProviderStore(inMemory: true)
    store.providers = [.nearAI, .grok]
    return SettingsView(currentThread: .constant(nil), openToProviders: .constant(false),
                        openToSearch: .constant(false))
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
}

/// V2: settings at regular width, the window as two columns (13" iPad landscape).
#Preview("settings · two columns (V2)", traits: .fixedLayout(width: 1376, height: 1032)) {
    let store = ProviderStore(inMemory: true)
    store.providers = [.nearAI, .grok]
    return SettingsView(currentThread: .constant(nil), openToProviders: .constant(false),
                        openToSearch: .constant(false), presentation: .columns)
        .environment(AppSettings())
        .environment(store)
        .environment(ConfidentialSession(providers: store))
        .environment(\.horizontalSizeClass, .regular)
}
