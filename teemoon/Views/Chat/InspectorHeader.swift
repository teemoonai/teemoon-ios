//
//  InspectorHeader.swift
//  teemoon
//
//   V2: the trailing inspector's own header at regular width, as android's where column: a circled X at the leading
//  edge and the title. A page pushed inside it draws a header of its own: back, its title and its action.
//

import SwiftUI

/// Draw this inside the inspector's content, never as a toolbar item (PanelPages): the inspector sits in the chat's
/// NavigationStack, whose bar split hides, and a toolbar close there reached the phone's chat bar.
/// Every colour and face here is the theme's (InspectorCloseLook, ThemeTitle): never `.secondary` or a bare `scaledFont`.
struct InspectorHeader: View {
    let pane: InspectorPane
    let onClose: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let look = InspectorCloseLook.of(theme, dark: dark)
        HStack(spacing: ChatBand.gap) {
            Button(action: onClose) {
                Image(systemName: InspectorPane.closeGlyph)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(look.glyph.color, look.disc.color)
                    .scaledFont(size: 22, weight: .regular, relativeTo: .title3)
                    .themeOutline(theme, dark: dark, shape: Circle(), applies: look.ringWidth > 0)
                    .frame(width: ChatBand.item, height: ChatBand.item)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(InspectorPane.closeLabel)
            .accessibilityIdentifier("inspector.close")
            // As the phone sheet's title: the theme's display face and sticker, plain on a trust screen.
            ThemeTitle(text: pane.headerTitle, place: .page)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("inspector.title")
            Spacer(minLength: 0)
        }
        .panelBand()
    }
}

/// The header on top of the inspector's pane, the pane scrolling under it. No fill of its own: the page's ground and
/// pattern run under it (they ignore the safe area) and the system's soft scroll edge keeps rows off the title.
/// On the first page itself, before its `pushedPage(…)`: round those it would stay above the pushed pages' own headers.
struct InspectorHeaderBar: ViewModifier {
    let pane: InspectorPane
    /// False in the phone's sheet, whose bar is the system's.
    let applies: Bool
    let onClose: () -> Void

    func body(content: Content) -> some View {
        if applies {
            #if os(iOS)
            content.safeAreaBar(edge: .top, spacing: 0) { InspectorHeader(pane: pane, onClose: onClose) }
            #else
            content.safeAreaInset(edge: .top, spacing: 0) { InspectorHeader(pane: pane, onClose: onClose) }
            #endif
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// Which pages are open in the inspector's stack; nil elsewhere.
    @Entry var inspectorPages: InspectorPages? = nil
    /// Inside the trailing inspector on iOS, where no system bar shows. A sheet opened from there brings its own stack and
    /// sets this back to false.
    @Entry var inInspector = false
    /// The chat's own theme, for a sheet the panel opens; nil elsewhere.
    @Entry var inspectorChatTheme: ThemeTokens? = nil
}

@MainActor @Observable
final class InspectorPages {
    private var up: Set<UUID> = []
    var isUp: Bool { !up.isEmpty }
    func set(_ id: UUID, up isUp: Bool) { if isUp { up.insert(id) } else { up.remove(id) } }
}

/// A pushed page's header in the inspector: back, the page's title, its action. Elsewhere nothing: the system's bar.
struct InspectorPageBar<Trailing: View>: ViewModifier {
    let title: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.inInspector) private var inInspector
    @Environment(\.inspectorPages) private var pages
    @PageDismiss() private var dismiss
    @State private var id = UUID()

    func body(content: Content) -> some View {
        #if os(iOS)
        if inInspector {
            content.safeAreaBar(edge: .top, spacing: 0) { header }
                .onAppear { pages?.set(id, up: true) }
                .onDisappear { pages?.set(id, up: false) }
        } else {
            content
        }
        #else
        content
        #endif
    }

    private var header: some View {
        HStack(spacing: ChatBand.gap) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.backward")
                    .scaledFont(size: 18, weight: .medium, relativeTo: .title3)
                    .frame(width: ChatBand.item, height: ChatBand.item)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("back")
            .accessibilityIdentifier("inspector.back")
            ThemeTitle(text: title, place: .page)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("inspector.title")
            Spacer(minLength: 0)
            trailing()
                .buttonStyle(.borderless)
                .fixedSize()
        }
        .panelBand()
    }
}

/// On the content of a sheet a page of the panel opens: a sheet is no pane, so it draws the chat's theme.
struct LeavesInspector: ViewModifier {
    @Environment(\.inspectorChatTheme) private var chat

    func body(content: Content) -> some View {
        if let chat {
            content.tint(chat.accentColor)
                .environment(\.theme, chat)
                .environment(\.inInspector, false)
                .environment(\.inspectorChatTheme, nil)
                .environment(\.panelBack, nil)
        } else {
            content
        }
    }
}

private extension View {
    /// SplitBand's own measures: the X or back, the title and the action stand on the line of the list's and the chat's
    /// buttons, the title as far from its button as "chats" is, at every text size (DuoInspectorCloseUITests).
    func panelBand() -> some View {
        padding(.horizontal, ChatBand.edge)
            .frame(maxWidth: .infinity)
            .frame(height: ChatBand.height)
    }
}

extension View {
    func leavesInspector() -> some View { modifier(LeavesInspector()) }

    /// Every page pushed in the where or trust stack takes this, or it has no way back in the inspector
    /// (InspectorPageTests). `trailing`: the page's own bar action.
    func inspectorPage<Trailing: View>(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing) -> some View {
        modifier(InspectorPageBar(title: title, trailing: trailing))
    }

    func inspectorPage(_ title: String) -> some View {
        inspectorPage(title) { EmptyView() }
    }
}

/// A list's search: the system's in its bar; in the inspector, which shows none, a field under the page's header.
struct InspectorSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    @Environment(\.inInspector) private var inInspector
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        #if os(iOS)
        if inInspector {
            content.safeAreaBar(edge: .top, spacing: 0) { field }
        } else {
            content.searchable(text: $text, prompt: Text(prompt))
        }
        #else
        content.searchable(text: $text, prompt: Text(prompt))
        #endif
    }

    #if os(iOS)
    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.color(\.ink2)).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("inspector.search")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.color(\.ink2))
                    .accessibilityLabel("clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: SidebarSearchLook.height)
        .background(RoundedRectangle(cornerRadius: SidebarSearchLook.height / 2, style: .continuous)
            .fill(SidebarSearchLook.fill(theme, dark: scheme == .dark).color))
        .padding(.horizontal, SidebarSearchLook.side)
        .padding(.bottom, SidebarSearchLook.below)
    }
    #endif
}
