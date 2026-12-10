//
//  AppearanceSettingsView.swift
//  teemoon
//
//  Created by Jordan Singer on 10/5/24.
//

import SwiftUI

struct AppearanceSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        Form {
            ForEach(AppearanceSection.order, id: \.self) { section in
                switch section {
                case .theme: themeSection
                case .mode: modeSection
                case .font: fontSection
                }
            }
        }
        .formStyle(.grouped)
        #if TEEMOON_FRAME_LOG
        .onAppear { RowFrameLog.scrolling(true) }
        .onDisappear { RowFrameLog.scrolling(false) }
        #endif
        .themePage()
        .themeNavigationTitle("appearance", place: .appearance)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// The theme grid (the maintainer's pick "A", 2026-12-01): a tap applies the theme. A saved tint reads as its nearest theme.
    @ViewBuilder
    private var themeSection: some View {
        #if os(iOS)
        Section(header: Text(ThemeCopy.theme).modifier(LiftSectionLabel())) {
            ThemeGridView(selected: settings.appTheme) { ThemeGrid.pick($0, settings: settings) }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
        }
        #endif
    }

    /// The theme's modifier: its row alone, with no heading (WORDING GO 2026-12-01 drops the "mode" heading).
    @ViewBuilder
    private var modeSection: some View {
        #if os(iOS)
        @Bindable var settings = settings
        Section {
            Picker(selection: $settings.appColorScheme) {
                ForEach(AppColorScheme.allCases, id: \.rawValue) { option in
                    Text(option.rawValue).tag(option)
                }
            } label: {
                Label("mode", systemImage: "circle.lefthalf.filled")
            }
            .accessibilityIdentifier("appearance.mode")
            .pickerStyle(.navigationLink)
        }
        #endif
    }

    private var fontSection: some View {
        @Bindable var settings = settings
        return Section(header: Text("font").modifier(LiftSectionLabel())) {
            Picker(selection: $settings.appFontDesign) {
                ForEach(AppFontDesign.allCases.sorted(by: { $0.rawValue < $1.rawValue }), id: \.rawValue) { option in
                    Text(String(describing: option).lowercased())
                        .tag(option)
                }
            } label: {
                Label { Text("design") } icon: {
                    Image(systemName: "textformat").foregroundStyle(SettingsMenuPicker.glyphTint)
                }
            }
            .tint(SettingsMenuPicker.valueTint(theme))
            // A menu picker keeps the tint it was drawn with; a new theme redraws it. Not on the form: that rebuilt the
            // grid and scrolled the page to the top on every pick.
            .id(settings.appTheme)

            Picker(selection: $settings.appFontWidth) {
                ForEach(AppFontWidth.allCases.sorted(by: { $0.rawValue < $1.rawValue }), id: \.rawValue) { option in
                    Text(String(describing: option).lowercased())
                        .tag(option)
                }
            } label: {
                Label { Text("width") } icon: {
                    Image(systemName: "arrow.left.and.line.vertical.and.arrow.right").foregroundStyle(SettingsMenuPicker.glyphTint)
                }
            }
            .tint(SettingsMenuPicker.valueTint(theme))
            .disabled(settings.appFontDesign != .standard)
            .id(settings.appTheme)

            #if !os(macOS)
            Picker(selection: $settings.appFontSize) {
                ForEach(AppFontSize.allCases, id: \.rawValue) { option in
                    Text(String(describing: option).lowercased())
                        .tag(option)
                }
            } label: {
                Label("size", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityIdentifier("appearance.size")
            .pickerStyle(.navigationLink)
            #endif
        }
    }
}

#Preview {
    NavigationStack { AppearanceSettingsView() }
        .environment(AppSettings())
}
