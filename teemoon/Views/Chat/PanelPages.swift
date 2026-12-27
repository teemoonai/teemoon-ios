//
//  PanelPages.swift
//  teemoon
//
//  Pages in the trailing panel (where, trust) without a navigation stack. The panel is laid out inside the chat's
//  NavigationStack, which takes over every push, bar title and bar button in it, through a hosting controller of its own too:
//  a key form covered the whole window (2026-12-27, twice). So in the panel nothing touches a stack or a bar:
//  - `pushedPage(item:)` or `(isPresented:)`, never `navigationDestination`: the page takes the place of the one under it,
//    in the column. The one under it is taken down and keeps what its view holds (`@State`: a form's model, a search).
//  - `@PageDismiss`, never `\.dismiss`, which there is the chat's.
//  - `systemBar { }` round every title and toolbar, which the panel leaves out: its headers are InspectorHeader's.
//  - `PageStack`, never `NavigationStack`, round the first page.
//  Everywhere else each of them is exactly the system's. InspectorPageTests scans every file the panel can reach.
//

import SwiftUI

extension EnvironmentValues {
    /// Closes the panel's top page; nil on its first page and outside the panel.
    @Entry var panelBack: PanelBack? = nil
}

struct PanelBack {
    let close: @MainActor () -> Void
}

/// Closes the page it is read in: the panel's own way back there, the system's dismiss anywhere else.
@propertyWrapper
struct PageDismiss: DynamicProperty {
    @Environment(\.dismiss) private var system
    @Environment(\.panelBack) private var back

    init() {}

    var wrappedValue: Action { Action(back: back, system: system) }

    struct Action {
        let back: PanelBack?
        let system: DismissAction

        @MainActor func callAsFunction() {
            if let back { back.close() } else { system() }
        }
    }
}

/// The stack round a surface's first page; in the panel none.
struct PageStack<Root: View>: View {
    @ViewBuilder let root: () -> Root
    @Environment(\.inInspector) private var inInspector

    var body: some View {
        if inInspector { root() } else { NavigationStack { root() } }
    }
}

/// What a page gives the system's bar (its title, its buttons, how it shows); left out in the panel.
struct SystemBar<Page: View, Barred: View>: View {
    let page: Page
    @ViewBuilder let bar: (Page) -> Barred
    @Environment(\.inInspector) private var inInspector

    var body: some View {
        if inInspector { page } else { bar(page) }
    }
}

private struct ItemPage<Item: Hashable, Page: View>: ViewModifier {
    @Binding var item: Item?
    let page: (Item) -> Page
    @Environment(\.inInspector) private var inInspector

    func body(content: Content) -> some View {
        if inInspector {
            if let up = item {
                page(up).id(Self.identity(of: up)).environment(\.panelBack, PanelBack { item = nil })
            } else {
                content
            }
        } else {
            content.navigationDestination(item: $item, destination: page)
        }
    }

    /// A page for each item: one that changes straight to another gets a new page, or a key typed for one provider would
    /// stand under the next one's title. The item's own id where it has one, so a setup edited while its form is up keeps it.
    static func identity(of item: Item) -> AnyHashable {
        if let item = item as? any Identifiable { return ownID(item) }
        return AnyHashable(item)
    }

    /// Generic, so the item's own `id` is read: on `any Identifiable` the compiler finds only the one classes get.
    private static func ownID<Own: Identifiable>(_ item: Own) -> AnyHashable { AnyHashable(item.id) }
}

private struct FlagPage<Page: View>: ViewModifier {
    @Binding var isPresented: Bool
    let page: () -> Page
    @Environment(\.inInspector) private var inInspector

    func body(content: Content) -> some View {
        if inInspector {
            if isPresented {
                page().environment(\.panelBack, PanelBack { isPresented = false })
            } else {
                content
            }
        } else {
            content.navigationDestination(isPresented: $isPresented, destination: page)
        }
    }
}

extension View {
    /// A page over this one. Order matters in the panel: what belongs to the page under it (its header, `onAppear`,
    /// `onDisappear`, `task`) goes before this; what must go on watching while the page is up (`onChange`, alerts) after it.
    func pushedPage<Item: Hashable, Page: View>(item: Binding<Item?>, @ViewBuilder _ page: @escaping (Item) -> Page) -> some View {
        modifier(ItemPage(item: item, page: page))
    }

    func pushedPage<Page: View>(isPresented: Binding<Bool>, @ViewBuilder _ page: @escaping () -> Page) -> some View {
        modifier(FlagPage(isPresented: isPresented, page: page))
    }

    func systemBar<Barred: View>(@ViewBuilder _ bar: @escaping (Self) -> Barred) -> some View {
        SystemBar(page: self, bar: bar)
    }
}

/// The panel's content: the pane's theme and ground edge to edge, the hairline toward the chat, and its pages' own ways.
struct PanelRoot: ViewModifier {
    let pages: InspectorPages
    /// The chat's theme.
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let pane = PaneTone.panel(theme)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .tint(pane.accentColor)
            .environment(\.theme, pane)
            .environment(\.inspectorChatTheme, theme)
            .environment(\.inInspector, true)
            .environment(\.inspectorPages, pages)
            .background { pane.color(\.ground).ignoresSafeArea() }
            .overlay(alignment: .leading) { PaneHairline(chat: theme) }
    }
}
