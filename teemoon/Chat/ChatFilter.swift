//
//  ChatFilter.swift
//  teemoon
//
//  The chats list's filters as data (kit conformance/chatfilter.json), and what the list draws of them (chat filter B:
//  a button, its menu, the active filter as a search token). Ports android ChatFilter.kt and ChatFilterBar.kt.
//

import Foundation

/// One way to narrow the chats list. `label` and `qualifier` are approved strings handed in by the filter's owner;
/// the list never composes them, and nothing it draws may say anything about the chats that don't match.
struct ChatFilter {
    /// An approved label and where it opens, drawn after the qualifier.
    struct Link: Equatable {
        let label: String
        let url: URL
    }

    /// Stable: the active filter is kept by id; an id that leaves the list resets it to no filter.
    let id: String
    let label: String
    /// Which chats the filter keeps, by thread id.
    let keeps: (UUID) -> Bool
    /// The filter's own count (the exposure filter's marked chats), not the list's.
    let count: Int
    /// Whether the filter is offered, given whether it is the active one.
    let shownWhen: (_ active: Bool) -> Bool
    /// Drawn at the top of the list while active; at count 0 it is the filter's empty state.
    var qualifier: String? = nil
    /// Ends the qualifier, at any count.
    var link: Link? = nil
    /// Leads with the orange warning triangle.
    var warn = false
    /// While active with a match, the list offers "delete these chats", behind a confirm.
    var offersDeleteAll = false
}

/// The list's side of `ChatFilter`. Pure.
enum ChatFilters {
    static func resolve(_ filters: [ChatFilter], activeID: String?) -> String? {
        activeID.flatMap { id in filters.contains { $0.id == id } ? id : nil }
    }

    static func active(_ filters: [ChatFilter], activeID: String?) -> ChatFilter? {
        resolve(filters, activeID: activeID).flatMap { id in filters.first { $0.id == id } }
    }

    /// The filters offered after "all", in the order given.
    static func shown(_ filters: [ChatFilter], activeID: String?) -> [ChatFilter] {
        let active = resolve(filters, activeID: activeID)
        return filters.filter { $0.shownWhen($0.id == active) }
    }

    static func rowShown(_ filters: [ChatFilter], activeID: String?) -> Bool { !shown(filters, activeID: activeID).isEmpty }

    static func apply<T>(_ threads: [T], active: ChatFilter?, id: (T) -> UUID) -> [T] {
        guard let active else { return threads }
        return threads.filter { active.keeps(id($0)) }
    }
}

/// Approved: the maintainer 2026-12-01 in review ("Yes, both as written"), both apps. Guarded by ChatFilterBarTests.
enum ChatFilterCopy {
    /// The filter button's VoiceOver label.
    static let button = "filter chats"
    /// The token's remove action.
    static let removeFilter = "remove filter"
}

/// What the chats list draws of its filters (B). The view switches on this; it decides nothing itself.
struct ChatFilterBar {
    struct MenuItem: Identifiable, Equatable {
        /// nil is "all".
        let id: String?
        let label: String
        let count: Int?
        let checked: Bool
        let warn: Bool
    }

    /// The active filter in the search field.
    struct Token: Identifiable, Hashable {
        let id: String
        let label: String
        let warn: Bool
    }

    let filters: [ChatFilter]
    let active: ChatFilter?

    init(filters: [ChatFilter], activeID: String?) {
        self.filters = filters
        active = ChatFilters.active(filters, activeID: activeID)
    }

    var activeID: String? { active?.id }
    var buttonShown: Bool { ChatFilters.rowShown(filters, activeID: activeID) }
    var buttonTinted: Bool { active != nil }
    var token: Token? { active.map { Token(id: $0.id, label: $0.label, warn: $0.warn) } }
    var tokens: [Token] { token.map { [$0] } ?? [] }
    var qualifier: String? { active?.qualifier }
    var link: ChatFilter.Link? { active?.qualifier == nil ? nil : active?.link }
    /// The active filter keeps none of `threads`: its qualifier and link are the result, never "no results".
    func emptyResult<T>(_ threads: [T], id: (T) -> UUID) -> Bool {
        active?.qualifier != nil && listed(threads, id: id).isEmpty
    }
    var deleteOffered: Bool { active.map { $0.offersDeleteAll && $0.count > 0 } ?? false }
    /// The exposure capsules on marked rows, hidden while the exposure filter is on (every row is one then).
    var showsExposureBadges: Bool { activeID != ExposureFilter.chatFilterID }

    var menu: [MenuItem] {
        [MenuItem(id: nil, label: ExposureFilterCopy.allChats, count: nil, checked: active == nil, warn: false)]
            + ChatFilters.shown(filters, activeID: activeID).map {
                MenuItem(id: $0.id, label: $0.label, count: $0.count, checked: $0.id == activeID, warn: $0.warn)
            }
    }

    /// The menu's pick: nil ("all") or an id not in the list is no filter.
    func picking(_ id: String?) -> String? { ChatFilters.resolve(filters, activeID: id) }

    /// The search field handed back its tokens: the one left, else no filter.
    func activeID(afterTokens tokens: [Token]) -> String? { ChatFilters.resolve(filters, activeID: tokens.last?.id) }

    func removingToken() -> String? { nil }

    func listed<T>(_ threads: [T], id: (T) -> UUID) -> [T] { ChatFilters.apply(threads, active: active, id: id) }
}
