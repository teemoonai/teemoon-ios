//
//  ChatBand.swift
//  teemoon
//
//  The chat column's top bar at regular width ( calls 2 and 6): what sits in it, and how wide the title may be so
//  the trailing settings button keeps its place on the band's line.
//

import CoreGraphics

struct ChatBand: Equatable {
    enum Item: Equatable { case chats, sidebar, compose, settings }
    /// The sidebar's part of the band, android's order: toggle and "chats" leading, then filter and compose trailing.
    enum SidebarItem: Equatable { case toggle, title, filter, compose }

    let layout: WindowLayout
    let sidebarShown: Bool

    /// The top band in both columns, and how far any bar item's centre may sit off the band's line.
    static let height: CGFloat = 58
    static let lineTolerance: CGFloat = 0.5
    /// A bar button's room: the bar's edge margin, a 44 item, 8 between items, 12 before the title.
    static let edge: CGFloat = 16
    static let item: CGFloat = 44
    static let gap: CGFloat = 8
    static let titleGap: CGFloat = 12

    /// Our leading items. Split's sidebar holds its toggle and compose while it is up; folded, both join the chat's.
    var leading: [Item] {
        switch layout {
        case .stack: [.chats]
        case .split: sidebarShown ? [] : [.sidebar, .compose]
        }
    }

    /// The sidebar's band; the filter only while one is offered.
    static func sidebar(filterShown: Bool) -> (leading: [SidebarItem], trailing: [SidebarItem]) {
        ([.toggle, .title], filterShown ? [.filter, .compose] : [.compose])
    }

    /// Settings is the chat bar's trailing item in both layouts; never a lone button under the status bar.
    var trailing: [Item] { [.settings] }

    var showsCompose: Bool { leading.contains(.compose) }

    /// One side's room for `count` buttons and the gap to the title.
    static func reserve(_ count: Int) -> CGFloat {
        count == 0 ? edge : edge + CGFloat(count) * item + CGFloat(count - 1) * gap + titleGap
    }

    /// The title's widest in split: centred, so both sides keep the larger group's room. A title wider than this
    /// pushed settings out of the bar (the Duo reference, 2026-12-18). nil: stack keeps `ChatTitleSlot`.
    func titleSlot(column: CGFloat) -> CGFloat? {
        guard layout == .split else { return nil }
        let side = max(Self.reserve(leading.count), Self.reserve(trailing.count))
        let width = column - 2 * side
        return width > 0 ? width : nil
    }

    /// The band's items laid out in a column of `column` points, each centred on `line`: leading from the leading
    /// edge, trailing from the trailing edge, the title centred and no wider than its slot.
    func frames(column: CGFloat, title: CGFloat, line: CGFloat) -> [(name: String, frame: CGRect)] {
        func box(_ x: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: line - h / 2, width: w, height: h) }
        var out: [(String, CGRect)] = []
        var x = Self.edge
        for item in leading { out.append(("\(item)", box(x, Self.item, Self.item))); x += Self.item + Self.gap }
        var trailingX = column - Self.edge
        for item in trailing.reversed() {
            trailingX -= Self.item
            out.append(("\(item)", box(trailingX, Self.item, Self.item)))
            trailingX -= Self.gap
        }
        let width = min(title, titleSlot(column: column) ?? title)
        out.append(("title", box((column - width) / 2, width, 44)))
        return out
    }
}
