//
//  CloudKeyProviderPickerView.swift
//  teemoon
//
//  "add cloud key": the paste card, then the providers, a custom server last. One screen from every door (start here, the where
//  sheet, settings, whose own page has the card already). The next step is pushed, never stacked as a second sheet.
//

import SwiftUI

struct CloudKeyProviderPickerView: View {
    /// The where sheet's "show only" filters, carried into the key form's model browser.
    private let browseFilters: ModelBrowserQuery.Filter
    /// As a sheet's first screen it needs its own way out; pushed, it has the back button.
    private let showsCancel: Bool

    private enum Destination: Hashable {
        case custom
        case preset(UUID)
    }

    @Environment(ProviderStore.self) private var providerStore
    @PageDismiss() private var dismiss
    @State private var destination: Destination?
    @State private var addWatch = AddedSetupWatch()
    /// nil from places & keys, which has the card itself.
    @State private var paste: KeyPasteCard?

    init(browseFilters: ModelBrowserQuery.Filter = [], showsCancel: Bool = false, showsPaste: Bool = true) {
        self.browseFilters = browseFilters
        self.showsCancel = showsCancel
        _paste = State(initialValue: showsPaste ? KeyPasteCard() : nil)
    }

    var body: some View {
        let offered = providerStore.presetsWithoutKey()
        Form {
            Group {
                if let paste { KeyPasteSection(paste: paste) }
                Section {
                    if offered.isEmpty {
                        Text("every provider here already has a key — change one from its own row in places & keys.")
                            .foregroundStyle(.secondary).textCase(.lowercase)
                    }
                    ForEach(offered) { preset in
                        row(.preset(preset.id), glyph: WhereLocality.cloud.systemImage, title: preset.name.lowercased(),
                            e2ee: preset.claimsEndToEndEncryption,
                            caption: WhereProviderPresentation.presetCaption(for: preset))
                    }
                    row(.custom, glyph: "network", title: KeyAddCopy.customTitle, caption: SetupCopy.customCaption, keepsCase: true)
                        .accessibilityIdentifier("addKey.custom")
                } header: {
                    // Under the paste card's note: the room a header has under a card.
                    if paste != nil { Text(KeyAddCopy.orPick).listSectionHeader().padding(.top, 16) }
                }
            }
            .paneRows()
        }
        .formStyle(.grouped)
        .themePage()
        .systemBar { page in
            page
                .navigationTitle("add cloud key")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    if showsCancel {
                        ToolbarItem(placement: .cancellationAction) { Button("cancel") { paste?.leave(); dismiss() }.sheetControl() }
                    }
                }
        }
        .inspectorPage("add cloud key")
        // The next page pops back here on save AND on cancel; a save ends this screen: a new setup from a form, any key from a
        // paste (a replaced one and a web search key make no setup). Before the pages: in the panel it is this page's return.
        .onAppear {
            let addedSetup = addWatch.returned(with: providerStore.providers.map(\.id))
            if paste?.takeSaved() == true || addedSetup { dismiss() }
        }
        .pushedPage(item: $destination) { destination in
            switch destination {
            case .custom:
                AddEditProviderView(mode: .add, startsCustom: true, customStart: .cloudKey,
                                    embedInNavigationStack: false, browseFilters: browseFilters)
            case .preset(let id):
                AddEditProviderView(mode: .add, initialPreset: Provider.presets.first { $0.id == id },
                                    embedInNavigationStack: false, browseFilters: browseFilters)
            }
        }
        .pushesFoundKeys(paste, otherPageIsUp: destination != nil)
    }

    private func row(_ to: Destination, glyph: String, title: String, e2ee: Bool = false,
                     caption: String?, keepsCase: Bool = false) -> some View {
        Button {
            paste?.leave()
            addWatch.leaving(with: providerStore.providers.map(\.id))
            destination = to
        } label: {
            WhereRow(glyph: glyph, title: title, showsE2EETag: e2ee, trailingGlyph: "chevron.right", caption: caption,
                     captionLineLimit: 2, captionKeepsCase: keepsCase)
        }
        .buttonStyle(.plain)
    }
}

#Preview("add cloud key — pick a provider") {
    NavigationStack {
        CloudKeyProviderPickerView()
            .environment(ProviderStore(inMemory: true))
            .environment(AppSettings())
    }
}
