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

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    NavigationLink(destination: AppearanceSettingsView()) {
                        // one long word: at accessibility sizes it shrinks to fit rather than hyphenating
                        Label {
                            Text("appearance").lineLimit(1).minimumScaleFactor(0.6)
                        } icon: {
                            Image(systemName: "paintpalette")
                        }
                    }

                    NavigationLink(destination: ChatsSettingsView(currentThread: $currentThread)) {
                        Label("chats", systemImage: "message")
                    }

                    NavigationLink(destination: SearchSettingsView()) {
                        Label("search", systemImage: "magnifyingglass")
                    }
                } header: {
                    Text("you")
                        .listSectionHeader()
                }

                Section {
                    NavigationLink(destination: PlacesKeysHubView()) {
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
                    Toggle(isOn: $settings.developerModeEnabled) {
                        Label("developer mode", systemImage: "hammer")
                    }
                    .accessibilityIdentifier("settings.developerMode")

                    NavigationLink(destination: CreditsView()) {
                        Text("credits")
                            .textCase(.lowercase)
                    }
                } header: {
                    Text("app")
                        .listSectionHeader()
                } footer: {
                    SettingsVersionLine()
                }

            }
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
            .toolbar {
                #if os(iOS) || os(visionOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("close settings")
                    .accessibilityIdentifier("settings.close")
                    .sheetControl()
                }
                #elseif os(macOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: { dismiss() }) {
                        Text("close")
                    }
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
