//
//  WindowLayout.swift
//  teemoon
//
//   A2 (docs/design/35-duo-a2/A2-README.md): the window's shell and how the chat's pickers present in it.
//  Views switch on these answers; none of them reads the size class itself.
//

import SwiftUI

enum WindowLayout: Equatable {
    /// Today's phone layout: the chat full width, the chats list in a sheet behind the leading button.
    case stack
    /// Sidebar and chat in a NavigationSplitView; the system's sidebar button folds the list away.
    case split

    /// Two columns need a window this large on its shorter side. A large iPhone on its side is regular width too, but
    /// about 440 short: it keeps the phone's one column and its sheets, so a turn rebuilds nothing. The Duo open is 669.
    static let splitFromShortSide: CGFloat = 600

    /// The one place that decides; everything wide (sidebar, inspector, message row, settings' columns, the chat's width)
    /// asks the layout, never the size class. `window`: the whole window, never less its safe areas: a keyboard is one.
    static func resolve(horizontalSizeClass: UserInterfaceSizeClass?, window: CGSize, device: DeviceLayout) -> WindowLayout {
        switch device {
        case .mac, .vision: return .split
        case .phone, .pad, .unknown:
            return horizontalSizeClass == .regular && min(window.width, window.height) >= splitFromShortSide ? .split : .stack
        }
    }

    /// The sidebar's width: Messages' 375 from a 900 pt window (the Duo unfolded is 951), android's 320 below ( call 3).
    static func sidebarWidth(window: CGFloat) -> CGFloat { window >= wideSidebarFrom ? 375 : 320 }
    static let wideSidebarFrom: CGFloat = 900

    /// The widest the transcript and the message box run in a chat `column` wide, their side margins included; nil: the
    /// phone, no cap at all. The one source for both (ChatColumn).
    func chatWidth(column: CGFloat) -> CGFloat? {
        guard self == .split else { return nil }
        return column > ChatColumn.fullUpTo ? ChatColumn.outer(column) : .infinity
    }

    /// The chat bar's leading button that opens the chats sheet; split has the system sidebar button instead.
    var showsChatsButton: Bool { self == .stack }
    /// The chats list's own close button: it is a sheet only in stack.
    var chatsListShowsClose: Bool { self == .stack }
    var newChatGlyph: String { self == .split ? "square.and.pencil" : "plus" }

    /// Split draws its own 58 pt band in both columns (SplitBand): the system bar stays 54 whatever its items. The
    /// phone keeps the system bar.
    var drawsOwnBand: Bool { self == .split }
    /// The transcript runs under the system's bar, which UIKit counts into its inset; our band is not counted, so in
    /// split the transcript starts below it or the first question sits under the band.
    var transcriptRunsUnderTopBar: Bool { !drawsOwnBand }
    /// Split's search is our own field at the sidebar's foot, the list fading out above it: the system's search item
    /// stays at the sidebar's top on iPadOS 27. The phone's sheet keeps the system search on top.
    var sidebarSearchAtFoot: Bool { self == .split }

    enum ChatsReveal: Equatable { case sheet, sidebar }
    /// "show chats" from import or the exposure filter: open the sheet, or unfold the sidebar.
    var chatsReveal: ChatsReveal { self == .split ? .sidebar : .sheet }

    /// Trust is a page-sized sheet at regular width so the ladder gets the window's height; stack keeps its sheet.
    var trustSheetIsPage: Bool { self == .split }

    /// V2: where in a trailing inspector, model info and attach off their controls, settings as two columns.
    var wherePresentation: WherePresentation {
        #if os(macOS)
        .sheet // macOS hangs its own popover off the chip and never folds its sidebar for it
        #else
        self == .split ? .inspector : .sheet
        #endif
    }
    /// The trust view ("who can read this?") shares where's column at regular width (parity with Android's inspector).
    var trustPresentation: WherePresentation { wherePresentation }
    var modelDetailPresentation: AnchoredPresentation { self == .split ? .popover : .sheet }
    var attachPresentation: AnchoredPresentation { self == .split ? .popover : .sheet }
    var settingsPresentation: SettingsPresentation {
        #if os(iOS)
        self == .split ? .columns : .sheet
        #else
        .sheet // two columns are a full-screen cover, which macOS and visionOS lack
        #endif
    }
}

/// A window's size before its content is laid out once: its scene's, so the first frame has the right layout.
enum WindowSize {
    @MainActor static var ofScene: CGSize {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState != .background } ?? scenes.first
        return scene?.coordinateSpace.bounds.size ?? .zero
        #else
        return .zero   // macOS and visionOS always split
        #endif
    }
}

/// The transcript and the message box follow the space (the maintainer, 2026-12-27; before it a fixed 720): all of the
/// column up to 1000 pt, then 85 % of it, at most 1100. Never narrower than at 1000, or a window made wider would make
/// the text narrower.
enum ChatColumn {
    static let margin: CGFloat = 24
    static let fullUpTo: CGFloat = 1000
    static let share: CGFloat = 0.85
    static let most: CGFloat = 1100

    /// The text's own width.
    static func content(_ column: CGFloat) -> CGFloat {
        guard column > fullUpTo else { return max(0, column - 2 * margin) }
        return max(fullUpTo - 2 * margin, min(column * share, most))
    }

    static func outer(_ column: CGFloat) -> CGFloat { min(column, content(column) + 2 * margin) }
}

/// How the where picker is up: the phone's sheet, or a trailing inspector at regular width (Messages' chat info).
enum WherePresentation: Equatable {
    case sheet, inspector

    var closeGlyph: String { self == .inspector ? "xmark.circle.fill" : "xmark" }
    /// Only the sheet's close is a toolbar item; the inspector's is InspectorHeader, in its own content.
    var closeInToolbar: Bool { self == .sheet }
}

/// Split's sidebar: what is on screen, and what the person (or where's fold) last chose for it. The split view writes its
/// own collapsed state into `shown` while a turn to portrait takes it away; the next landscape puts `chosen` back (
/// 3e, TurnTwiceUITests). Never read `chosen` from `shown`.
struct SidebarColumns: Equatable {
    var shown: NavigationSplitViewVisibility
    private(set) var chosen: NavigationSplitViewVisibility

    init(_ columns: NavigationSplitViewVisibility) { shown = columns; chosen = columns }

    mutating func choose(_ columns: NavigationSplitViewVisibility) { chosen = columns; shown = columns }

    mutating func layoutChanged(to layout: WindowLayout) {
        if layout == .split { shown = chosen }
    }
}

/// The open chat and the sidebar's highlighted row.
enum SidebarSelection {
    /// The list's selection once the open chat changes: split highlights the open chat (a new chat joins the list
    /// highlighted); the phone's sheet keeps whatever it had.
    static func after<ID: Equatable>(openChanged open: ID?, selected: ID?, layout: WindowLayout) -> ID? {
        layout == .split ? open : selected
    }

    /// Whether a selection change opens the chat. Split: only when it isn't the open one, since following the open
    /// chat writes the selection too. Stack: always, so a tap on the open chat's row still closes the sheet.
    static func opens<ID: Equatable>(selected: ID?, open: ID?, layout: WindowLayout) -> Bool {
        layout == .stack || selected != open
    }
}

extension EnvironmentValues {
    @Entry var windowLayout: WindowLayout = .stack
    /// The window's width, safe areas included; 0 before the first measure.
    @Entry var windowWidth: CGFloat = 0
    /// The same without them: what the chat's column measures once the list is hidden.
    @Entry var windowContentWidth: CGFloat = 0
    /// Split's sidebar is up (not folded away by the system's sidebar button); stack always reads true.
    @Entry var sidebarShown: Bool = true
    /// Split's own sidebar button (the system's lives in the hidden bar); the phone has none.
    @Entry var sidebarToggle = SidebarToggle()
}

/// The sidebar's foot field rises over the keyboard only for its own typing; the composer's keyboard leaves it at the
/// foot, as a toolbar stays (round 5: it rode up to y 932 with the composer focused).
enum SidebarSearchKeyboard {
    static func ignoresKeyboard(searchFocused: Bool) -> Bool { !searchFocused }
}

/// Shows or folds split's sidebar; ContentView owns the column visibility.
struct SidebarToggle {
    /// The layout's own: makes room for the inspector, or gives it back.
    var show: (_ shown: Bool) -> Void = { _ in }
    /// The person's: shows the list, and counts in `asks`.
    var ask: () -> Void = {}
    var asks = 0

    /// The button's words, as the system's: the UI tests find it by "sidebar".
    static func label(shown: Bool) -> String { shown ? "Hide Sidebar" : "Show Sidebar" }
    static let glyph = "sidebar.left"
    static let identifier = "duo.sidebarToggle"
}

/// Split's own top band in place of the system's bar, which stays 54 pt whatever its items hold. The phone keeps the
/// system bar; never hide it there.
struct SplitBand<Band: View>: ViewModifier {
    let layout: WindowLayout
    /// "duo.band.sidebar" or "duo.band.chat": the UI tests read the band by it.
    let identifier: String
    @ViewBuilder let band: () -> Band

    func body(content: Content) -> some View {
        if layout.drawsOwnBand {
            // The id sits on a shape at the band's own frame: XCUI reads a .contain group as its children's union.
            let bar = band()
                .padding(.horizontal, ChatBand.edge)
                .frame(maxWidth: .infinity)
                .frame(height: ChatBand.height)
                .background {
                    Rectangle().fill(.clear)
                        .accessibilityElement()
                        .accessibilityIdentifier(identifier)
                }
            #if os(iOS)
            // Our own toggle is in the band; the system's would come back with any bar it finds.
            let bare = content.toolbar(.hidden, for: .navigationBar).toolbar(removing: .sidebarToggle)
            bare.safeAreaBar(edge: .top, spacing: 0) { bar }
            #else
            content
            #endif
        } else {
            content
        }
    }
}

/// The cap alone, for a measure taken inside it; ReadingColumn centres.
struct ChatWidthCap: ViewModifier {
    let width: CGFloat?

    func body(content: Content) -> some View {
        if let width { content.frame(maxWidth: width) } else { content }
    }
}

/// Caps content to the chat's width, centred; no width leaves it untouched.
struct ReadingColumn: ViewModifier {
    let width: CGFloat?

    func body(content: Content) -> some View {
        if let width {
            content.frame(maxWidth: width).frame(maxWidth: .infinity, alignment: .center)
        } else {
            content
        }
    }
}

/// The trust sheet's size at regular width: `.page`, full height and scrolling inside.
struct TrustSheetSizing: ViewModifier {
    let layout: WindowLayout

    func body(content: Content) -> some View {
        if layout.trustSheetIsPage {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}
