//
//  ComposerPanelPolicy.swift
//  teemoon
//
//  What the composer panel's bottom row shows (docs/COMPOSER_PANEL.md). The view draws what this returns.
//

import CoreGraphics
import Foundation

struct ComposerPanelPolicy: Equatable {
    /// `Provider.modelCapabilities?.contains(.tools)`; nil (unknown) is optimistic, as `modelSupportsTools` is.
    var modelTakesTools: Bool?
    /// The where chip carries a status: downloading, waiting for wi-fi, not downloaded.
    var chipHasStatus = false
    var accessibilitySize = false
    /// Developer mode's reasoning level after the where chip's name (docs/COMPOSER_PANEL.md §Developer mode).
    var chipShowsLevel = false

    /// Nothing is set up: the where chip says "choose where" and web can't be tapped.
    var nothingSetUp = false
    /// The chat column is a small phone's (375 pt wide).
    var narrow = false

    /// Below the width of the current standard phones (390 and up); 0 is a column not measured yet.
    static func isNarrow(column: CGFloat) -> Bool { column > 0 && column < 390 }

    var showsWebChip: Bool { modelTakesTools != false }
    /// The status (or developer mode's level) is never cut, so web gives up its word first.
    var webIconOnly: Bool { chipHasStatus || accessibilitySize || chipShowsLevel || (nothingSetUp && narrow) }
    /// On a small phone a chip with a status drops its chevron, so the model's name is whole beside the percent.
    var chipShowsChevron: Bool { !(narrow && chipHasStatus) }
    var chipShowsName: Bool { !accessibilitySize }
    var chipShowsStatus: Bool { chipHasStatus }
    var maxLines: Int { accessibilitySize ? 4 : 6 }
}
