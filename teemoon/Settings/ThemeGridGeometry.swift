//
//  ThemeGridGeometry.swift
//  teemoon
//
//  Settings → appearance opens on the theme grid (the maintainer's pick "A", 2026-12-01; android ThemeGrid.kt at a dev commit).
//  Plain data: the grid's measures, its columns and its cells. ThemeGridView draws them; ThemeGridTests pins them.
//

import CoreGraphics
import SwiftUI

/// A miniature draws the chat at `miniWidth` × `miniHeight` at the default text size and scales it to its cell, so the
/// columns follow how small that picture gets against the reader's text size: the chat's 17 pt body, scaled, must read
/// at `minBodyPoints` × the text scale or more (android's rule and numbers). Two columns, else one capped at `oneColumnMax`.
enum ThemeGridGeometry {
    static let miniWidth: CGFloat = 360
    static let miniHeight: CGFloat = 470
    /// The page's margin each side of the grid: on iOS the form's own row margin.
    static let side: CGFloat = 16
    static let gap: CGFloat = 12
    static let rowGap: CGFloat = 16
    static let bodyPoints: CGFloat = 17
    static let minBodyPoints: CGFloat = 6
    static let maxColumns = 2
    /// One column: no wider than this, centred (a full-width chat per theme made the page thousands of points tall).
    static let oneColumnMax: CGFloat = 300
    static let ring: CGFloat = 1
    static let selectedRing: CGFloat = 3
    static let corner: CGFloat = 14

    /// The grid's own width on a page `page` wide.
    static func room(page: CGFloat) -> CGFloat { page - 2 * side }
    static func cellWidth(room: CGFloat, columns: Int) -> CGFloat { (room - gap * CGFloat(columns - 1)) / CGFloat(columns) }
    static func scale(cell: CGFloat) -> CGFloat { cell / miniWidth }
    /// A text scale under 1 never adds columns.
    static func reads(cell: CGFloat, textScale: CGFloat) -> Bool {
        bodyPoints * scale(cell: cell) >= minBodyPoints * max(textScale, 1) - 0.0001
    }
    static func columns(room: CGFloat, textScale: CGFloat) -> Int {
        stride(from: maxColumns, through: 2, by: -1).first { reads(cell: cellWidth(room: room, columns: $0), textScale: textScale) } ?? 1
    }
    static func columns(page: CGFloat, textScale: CGFloat) -> Int { columns(room: room(page: page), textScale: textScale) }
    /// The miniature's width in a grid of `columns`.
    static func miniWidth(room: CGFloat, columns: Int) -> CGFloat {
        let cell = cellWidth(room: room, columns: columns)
        return columns == 1 ? min(cell, oneColumnMax) : cell
    }

    /// The body's size at `size` over its size at the default (17 pt): iOS's text scale, android's font scale.
    static func textScale(_ size: DynamicTypeSize) -> CGFloat {
        let body: CGFloat = switch size {
        case .xSmall: 14
        case .small: 15
        case .medium: 16
        case .large: 17
        case .xLarge: 19
        case .xxLarge: 21
        case .xxxLarge: 23
        case .accessibility1: 28
        case .accessibility2: 33
        case .accessibility3: 40
        case .accessibility4: 47
        case .accessibility5: 53
        @unknown default: 17
        }
        return body / bodyPoints
    }
}

/// One theme in the grid: VoiceOver reads `label` with the system's "selected".
struct ThemeGridItem: Equatable, Identifiable {
    let id: ThemeID
    let name: String
    let selected: Bool
    var label: String { ThemeCopy.a11y(name) }
    var identifier: String { "theme.grid.\(id.rawValue)" }
}

enum ThemeGrid {
    /// Every theme the build shows, in `Themes.shown`'s order; `selected` alone is selected.
    static func items(selected: ThemeID, themes: [ThemeTokens] = Themes.shown) -> [ThemeGridItem] {
        themes.map { ThemeGridItem(id: $0.id, name: $0.id.label, selected: $0.id == selected) }
    }

    static func rows(_ items: [ThemeGridItem], columns: Int) -> [[ThemeGridItem]] {
        let n = max(columns, 1)
        return stride(from: 0, to: items.count, by: n).map { Array(items[$0..<min($0 + n, items.count)]) }
    }

    /// A tap applies the theme at once and saves it; there is no save button.
    @MainActor static func pick(_ id: ThemeID, settings: AppSettings) { settings.appTheme = id }
}

/// The appearance page, top to bottom: the grid, then mode (its modifier, with no heading), then font.
enum AppearanceSection: CaseIterable {
    case theme, mode, font
    static let order: [AppearanceSection] = [.theme, .mode, .font]
}
