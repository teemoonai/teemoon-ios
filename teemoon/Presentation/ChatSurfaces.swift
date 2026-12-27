//
//  ChatSurfaces.swift
//  teemoon
//
//   V2: how the chat's pickers present at regular width, and the room they leave. Views switch on these answers;
//  none of them reads the size class itself. Compact keeps today's sheets.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A picker hung off the control that opened it at regular width; the phone's sheet otherwise.
enum AnchoredPresentation: Equatable { case sheet, popover }

/// Settings: the phone's sheet, or the window as two columns (category list | page) at regular width.
enum SettingsPresentation: Equatable {
    case sheet, columns

    /// Two columns show the page beside the list, with no back chevron; the sheet pushes it.
    var pushesPages: Bool { self == .sheet }

    /// How a category row navigates: the sheet's stack only takes view-destination links.
    var rowLink: SettingsRowLink { self == .sheet ? .destination : .value }
}

/// `.value` selects the page in two columns' `List(selection:)`; `.destination` pushes in the sheet's stack.
enum SettingsRowLink: Equatable {
    case destination, value
}

/// Keep one "is it up" flag per picker and draw it on the one surface the layout routes it to, so a size-class change
/// moves an open picker instead of closing it. Never keep a flag per surface.
/// What the trailing inspector shows at regular width: where or the trust view, one at a time in one column.
enum InspectorPane: Equatable {
    case whereList, trust

    /// The pane up, or nil with the inspector closed. Trust wins if both flags were ever set.
    static func shown(whereOpen: Bool, trustOpen: Bool) -> InspectorPane? {
        trustOpen ? .trust : (whereOpen ? .whereList : nil)
    }

    /// The pane to build inside `.inspector`, nil for none. Compact builds nothing: the content's toolbar reaches the
    /// chat's bar even with the inspector down (ChatSurfacesTests).
    static func content(layout: WindowLayout, whereOpen: Bool, trustOpen: Bool) -> InspectorPane? {
        guard layout.wherePresentation == .inspector else { return nil }
        return shown(whereOpen: whereOpen, trustOpen: trustOpen) ?? .whereList
    }

    /// The flags after opening `pane`: the other pane closes, so the column swaps its content.
    static func open(_ pane: InspectorPane) -> (whereOpen: Bool, trustOpen: Bool) {
        (pane == .whereList, pane == .trust)
    }

    /// The header's title beside the X, the same words as the phone sheet's bar.
    var headerTitle: String { self == .whereList ? "where" : "who can read this?" }
    static let closeGlyph = WherePresentation.inspector.closeGlyph
    static let closeLabel = "close"
}

/// The inspector's circled X in the theme: the phone where sheet's close (SheetControlDisc: the theme's card with its
/// ink on a dark ground of its own, a white glass disc in light, the system's raised grey on the default's black), plus
/// the theme's outline round the disc where its controls are outlined. Never `.secondary`: it is the system's in dark.
enum InspectorCloseLook {
    struct Look: Equatable {
        let glyph: LiftRGB
        let disc: LiftRGB
        let ring: LiftRGB
        /// 0: no ring (the default theme).
        let ringWidth: CGFloat
    }

    /// Main actor: SheetControlDisc is a ViewModifier, so its rule is.
    @MainActor static func of(_ theme: ThemeTokens, dark: Bool) -> Look {
        let t = theme.tokens(dark: dark)
        let disc = SheetControlDisc.tint(theme, dark: dark) ?? (dark ? t.raised : t.card)
        return Look(glyph: t.ink, disc: disc, ring: t.outline, ringWidth: theme.shape.outlineWidth)
    }
}

enum SurfaceRoute {
    static func shows<Route: Equatable>(_ open: Bool, route: Route, as surface: Route) -> Bool {
        open && route == surface
    }
}

/// Settings' categories, in the list's order.
enum SettingsPage: Hashable, CaseIterable {
    case appearance, chats, search, places, credits

    /// The page two columns open on: the deep link's, else the first. Never an empty page beside the list.
    static func initial(openToSearch: Bool, openToProviders: Bool) -> SettingsPage {
        if openToSearch { return .search }
        if openToProviders { return .places }
        return .appearance
    }
}

/// Where as a trailing inspector at regular width: Messages' chat info, measured at 1376 pt.
enum WhereInspector {
    static let width: CGFloat = 390
    /// The chat beside the inspector never goes narrower; below it the sidebar folds.
    static let minChat: CGFloat = 400

    /// Where and trust's surface. On a phone whose chat would stay under its floor beside the inspector even with the
    /// list hidden (the Duo open and upright, 669 pt): the sheet, as before the inspector. `content`: the window inside its safe areas; 0 is unmeasured.
    static func route(layout: WindowLayout, phone: Bool, content: CGFloat) -> WherePresentation {
        let route = layout.wherePresentation
        guard route == .inspector, phone, content > 0, content - width < minChat else { return route }
        return .sheet
    }

    /// Whether sidebar, chat and inspector don't fit side by side. Decided from the window, never the chat's measured
    /// column: an inspector drawn over the chat leaves that column wide. 0 is unmeasured, never narrow.
    static func foldsSidebar(window: CGFloat, content: CGFloat? = nil, sidebarShown: Bool) -> Bool {
        guard sidebarShown, window > 0 else { return false }
        return (content ?? window) - WindowLayout.sidebarWidth(window: window) - width < minChat
    }

    /// What the inspector's place in the window asks for next.
    enum Step: Equatable {
        /// Nothing to show.
        case down
        /// The sidebar goes first; the inspector waits, or the system lays it over the chat and dims it. One already up
        /// stays up: its pages hold what was typed.
        case foldSidebar
        /// The sidebar is going, or the window is not measured yet. Never for longer than `patience`.
        case wait
        case present
        /// The person asked for the list beside an open inspector that leaves it no room: the list wins.
        case yieldToSidebar
    }

    /// A tap ends with the inspector up after this, whatever the measures say.
    static let patience: TimeInterval = 0.7

    struct Room: Equatable {
        /// Where or trust is asked for, on the inspector's route.
        let open: Bool
        let window: CGFloat
        /// The window inside its safe areas: 84 pt less on the Duo. The column is measured there too.
        let content: CGFloat
        /// The chat's measured column.
        let column: CGFloat
        let sidebarShown: Bool
        /// How often the person has asked for the list (SidebarToggle.asks). Never told from `sidebarShown` alone: the
        /// split view brings the list back by itself while a window turns, and that closed the picker (2026-12-27).
        var listAsks = 0
    }

    /// Whether the inspector went down because the person dismissed it. Not while the window is changing, nor while the list
    /// stands in its way: then the system did. `scene`: the window's width now, which may be ahead of `window`; 0 unknown.
    static func downByPerson(scene: CGFloat, window: CGFloat, listInTheWay: Bool, sinceWindowChanged: TimeInterval) -> Bool {
        !listInTheWay && sinceWindowChanged > 1 && (scene == 0 || abs(scene - window) < 1)
    }

    /// `presented`: the inspector is up already, so the column no longer says whether the sidebar has gone.
    /// `pageUp`: a form or found keys are open in it, and the list never closes those.
    static func step(from old: Room, to now: Room, presented: Bool, pageUp: Bool = false) -> Step {
        guard now.open else { return .down }
        guard now.window > 0, now.content > 0, now.column > 0 else { return .wait }
        if foldsSidebar(window: now.window, content: now.content, sidebarShown: now.sidebarShown) {
            return presented && now.listAsks != old.listAsks && !pageUp ? .yieldToSidebar : .foldSidebar
        }
        if presented || now.sidebarShown || now.column >= now.content - 1 { return .present }
        return .wait
    }

    /// A sidebar the user hid stays hidden when the inspector closes.
    static func restoresSidebar(foldedByInspector: Bool) -> Bool { foldedByInspector }

    /// ~400 ms, decelerating, no overshoot (Material's decelerate curve).
    static let slideDuration: TimeInterval = 0.4
    static let slideCurve = (x1: 0.0, y1: 0.0, x2: 0.2, y2: 1.0)
    static var slide: Animation {
        .timingCurve(slideCurve.x1, slideCurve.y1, slideCurve.x2, slideCurve.y2, duration: slideDuration)
    }
}
