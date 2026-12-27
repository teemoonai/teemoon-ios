//
//  SmallPhoneChipFitTests.swift
//  teemoonTests
//
//  The composer's chips on the smallest supported phone (375 pt), at the default text size.
//  protects: the first-run spec's downloading rule, "never a cut-off name at default text size on the smallest phone".
//

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import teemoon

@MainActor
@Suite("Composer chips on the smallest phone")
struct SmallPhoneChipFitTests {
    /// What ComposerRowLayout leaves the two chips in a 375 pt column: 16 gutters, 4 inside the panel, + and send at
    /// 44, -2 between items; each chip carries 5 of hit area a side.
    private static let room: CGFloat = 375 - 32 - 8 - 88 + 4 - 20 + 2

    private func width(_ view: some View) -> CGFloat {
        UIHostingController(rootView: view.environment(\.dynamicTypeSize, .large).fixedSize())
            .sizeThatFits(in: CGSize(width: 2000, height: 200)).width
    }

    private func needed(_ policy: ComposerPanelPolicy, provider: Provider?, progress: Double?) -> CGFloat {
        width(WhereChip(provider: provider, progress: progress, action: {}, inPanel: true,
                        showsChevron: policy.chipShowsChevron))
            + width(WebSearchChip(state: .off, iconOnly: policy.webIconOnly, action: {}))
    }

    private var narrow: Bool { ComposerPanelPolicy.isNarrow(column: 375) }

    @Test func aDownloadingModelsNameIsWhole() throws {
        for model in LocalModelCatalog.all {
            let policy = ComposerPanelPolicy(modelTakesTools: true, chipHasStatus: true, narrow: narrow)
            let needed = needed(policy, provider: .local(model), progress: 0.99)
            #expect(needed <= Self.room, "\(model.id) needs \(needed) of \(Self.room)")
        }
    }

    @Test func chooseWhereStaysOnOneLine() {
        let policy = ComposerPanelPolicy(modelTakesTools: nil, nothingSetUp: true, narrow: narrow)
        let needed = needed(policy, provider: nil, progress: nil)
        #expect(needed <= Self.room, "needs \(needed) of \(Self.room)")
    }

    @Test func aStandardPhoneKeepsTheChevronAndTheWord() {
        let wide = ComposerPanelPolicy.isNarrow(column: 393)
        #expect(ComposerPanelPolicy(modelTakesTools: true, chipHasStatus: true, narrow: wide).chipShowsChevron)
        #expect(!ComposerPanelPolicy(modelTakesTools: nil, nothingSetUp: true, narrow: wide).webIconOnly)
    }
}
#endif
