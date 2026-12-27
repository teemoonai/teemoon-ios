//
//  ChatFilterBarTests.swift
//  teemoonTests
//
//  Chat filter B (the maintainer's pick, "i like B", 2026-12-01 in review; android ChatFilterBarTest at a dev commit): a filter button
//  while any filter shows, tinted while one is active; a menu of "all" then each filter with its count; the active filter
//  as a removable token in the search field, and its approved qualifier at the top of the list.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct ChatFilterBarTests {
    private let t1 = UUID(), t2 = UUID()
    private let now = ISO8601DateFormatter().date(from: "2026-11-26T12:00:00Z")!

    private func named() throws -> ExposureFilter.Named {
        let index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_incidents_39eed56.json")))
        let incidents = ExposureFilter.incidents(AuditIndex(fixedIndex: index, loadedAt: Date()))
        return try #require(ExposureFilter.state(incidents, candidates: [:], nearaiUser: true, now: now).qualifier)
    }

    private func marked() throws -> ExposureFilter.State {
        let n = try named()
        return ExposureFilter.State(byChat: [t1: n, t2: n], qualifier: n, onList: true, reachableFromExpert: true, nearaiUser: true)
    }

    /// A fixture filter (never shipped wording).
    private var other: ChatFilter {
        let t1 = t1
        return ChatFilter(id: "fixture-b", label: "fixture-b", keeps: { $0 == t1 }, count: 1, shownWhen: { _ in true })
    }

    @Test func noFilterShownNoButton() {
        let bar = ChatFilterBar(filters: [ExposureFilter.State.none.chatFilter()], activeID: nil)
        #expect(!bar.buttonShown)
        #expect(bar.token == nil)
        #expect(bar.tokens.isEmpty)
        #expect(bar.qualifier == nil)
    }

    @Test func anIncidentWithMarkedChatsShowsTheButtonUntinted() throws {
        let bar = ChatFilterBar(filters: [try marked().chatFilter()], activeID: nil)
        #expect(bar.buttonShown)
        #expect(!bar.buttonTinted)
        #expect(bar.token == nil, "no filter, no token")
        #expect(!bar.deleteOffered)
    }

    /// The menu: "all" first (checked with no filter), then each shown filter with its count, in order.
    @Test func theMenuListsAllThenTheFilters() throws {
        let bar = ChatFilterBar(filters: [try marked().chatFilter(), other], activeID: nil)
        #expect(bar.menu.map(\.id) == [nil, ExposureFilter.chatFilterID, "fixture-b"])
        #expect(bar.menu.map(\.label) == [ExposureFilterCopy.allChats, IncidentExposureCopy.filterLabel, "fixture-b"])
        #expect(bar.menu.map(\.checked) == [true, false, false])
        #expect(bar.menu.map(\.count) == [nil, 2, 1])
        #expect(bar.menu.map(\.warn) == [false, true, false])
    }

    @Test func anActiveFilterTintsTheButtonAndIsTheToken() throws {
        let state = try marked()
        let bar = ChatFilterBar(filters: [state.chatFilter()], activeID: ExposureFilter.chatFilterID)
        #expect(bar.buttonTinted)
        #expect(bar.token?.id == ExposureFilter.chatFilterID)
        #expect(bar.token?.label == IncidentExposureCopy.filterLabel)
        #expect(bar.token?.warn == true)
        #expect(bar.tokens.map(\.id) == [ExposureFilter.chatFilterID])
        #expect(bar.qualifier == state.qualifier?.qualifier(count: 2), "the approved qualifier, word for word")
        #expect(bar.menu.map(\.checked) == [false, true])
        #expect(bar.deleteOffered)
    }

    /// Audit condition (3): at 0 the active filter's qualifier is the qualified empty state, never a plain "none".
    @Test func anEmptyActiveFilterShowsTheQualifiedEmptyState() throws {
        let n = try named()
        let none = ExposureFilter.State(byChat: [:], qualifier: n, onList: true, reachableFromExpert: true, nearaiUser: true)
        let bar = ChatFilterBar(filters: [none.chatFilter()], activeID: ExposureFilter.chatFilterID)
        #expect(bar.buttonShown, "asked for, the button and token stay")
        #expect(bar.token != nil)
        #expect(bar.qualifier?.hasSuffix("that doesn't mean nothing else was seen.") == true)
        #expect(!bar.deleteOffered, "nothing to delete")
    }

    /// The qualifier ends with the divider's "what happened" to the incident page, with matches or none (2026-12-06).
    @Test func theQualifierEndsWithWhatHappened() throws {
        let n = try named()
        let none = ExposureFilter.State(byChat: [:], qualifier: n, onList: true, reachableFromExpert: true, nearaiUser: true)
        for state in [try marked(), none] {
            let bar = ChatFilterBar(filters: [state.chatFilter()], activeID: ExposureFilter.chatFilterID)
            #expect(bar.link?.label == IncidentExposureCopy.dividerLink)
            #expect(bar.link?.url == n.url)
            #expect(ChatFilterBar(filters: [state.chatFilter()], activeID: nil).link == nil, "no filter on, no qualifier, no link")
        }
    }

    /// 0 chats kept while filtered is a result: the empty state and its link, never the plain "no results".
    @Test func anEmptyActiveFilterIsAResult() throws {
        let n = try named()
        let none = ExposureFilter.State(byChat: [:], qualifier: n, onList: true, reachableFromExpert: true, nearaiUser: true)
        let t3 = UUID()
        let empty = ChatFilterBar(filters: [none.chatFilter()], activeID: ExposureFilter.chatFilterID)
        #expect(empty.emptyResult([t3], id: { $0 }))
        #expect(empty.qualifier == n.qualifier(count: 0))
        #expect(empty.link?.url == n.url)
        #expect(!ChatFilterBar(filters: [try marked().chatFilter()], activeID: ExposureFilter.chatFilterID).emptyResult([t1, t3], id: { $0 }))
        #expect(!ChatFilterBar(filters: [none.chatFilter()], activeID: nil).emptyResult([t3], id: { $0 }), "no filter on")
    }

    @Test func anActiveIDThatLeftTheListIsNone() throws {
        let bar = ChatFilterBar(filters: [try marked().chatFilter()], activeID: "gone")
        #expect(bar.token == nil)
        #expect(!bar.buttonTinted)
        #expect(bar.activeID == nil)
    }

    // ── the menu and the token change the active filter ─────────────────────────────────────────────────────────────

    @Test func pickingFromTheMenuSetsOrClearsTheFilter() throws {
        let bar = ChatFilterBar(filters: [try marked().chatFilter(), other], activeID: nil)
        #expect(bar.picking("fixture-b") == "fixture-b")
        #expect(bar.picking(ExposureFilter.chatFilterID) == ExposureFilter.chatFilterID)
        #expect(bar.picking(nil) == nil, "\"all\" clears it")
        #expect(bar.picking("gone") == nil, "an id not in the list is no filter")
    }

    /// The search field hands back its tokens: none left is no filter (the token was removed); the same token keeps it.
    @Test func removingTheTokenClearsTheFilter() throws {
        let bar = ChatFilterBar(filters: [try marked().chatFilter()], activeID: ExposureFilter.chatFilterID)
        #expect(bar.activeID(afterTokens: []) == nil)
        #expect(bar.activeID(afterTokens: bar.tokens) == ExposureFilter.chatFilterID)
        let cleared = ChatFilterBar(filters: bar.filters, activeID: bar.removingToken())
        #expect(cleared.token == nil && cleared.tokens.isEmpty && !cleared.buttonTinted)
        #expect(cleared.buttonShown, "the button stays while the filter has matches")
    }

    /// Search runs inside the active filter: the list keeps only the filter's chats, in order.
    @Test func theActiveFilterNarrowsTheList() throws {
        let t3 = UUID()
        let bar = ChatFilterBar(filters: [try marked().chatFilter()], activeID: ExposureFilter.chatFilterID)
        #expect(bar.listed([t3, t2, t1], id: { $0 }) == [t2, t1])
        #expect(ChatFilterBar(filters: bar.filters, activeID: nil).listed([t3, t2, t1], id: { $0 }) == [t3, t2, t1])
    }

    /// The marked rows' capsules are hidden while the exposure filter is active: every row is one then.
    @Test func badgesHideWhileTheExposureFilterIsActive() throws {
        let state = try marked()
        #expect(ChatFilterBar(filters: [state.chatFilter()], activeID: nil).showsExposureBadges)
        #expect(!ChatFilterBar(filters: [state.chatFilter()], activeID: ExposureFilter.chatFilterID).showsExposureBadges)
        #expect(ChatFilterBar(filters: [state.chatFilter(), other], activeID: "fixture-b").showsExposureBadges)
    }

    /// Wording go, the maintainer 2026-12-01 in review (features/incident-exposure-filter.md, "WORDING GO 2026-12-01"): both apps.
    @Test func theControlsSayTheApprovedWords() {
        #expect(ChatFilterCopy.button == "filter chats")
        #expect(ChatFilterCopy.removeFilter == "remove filter")
    }
}
