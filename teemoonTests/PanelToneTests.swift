//
//  PanelToneTests.swift
//  teemoonTests
//
//  The maintainer, 2026-12-27: at regular width the list on the left and the panel on the right (where, trust and every
//  page in it) both stand apart from the chat, in every theme, light and dark. Measured, not only set: both panes are one
//  tone, at least as far from the chat in L* as teemoon's light and mochi's dark. Cards and text on the panel still read,
//  and a page outside the panel draws what it did.
//

import Foundation
import SwiftUI
import Testing
@testable import teemoon
#if os(iOS)
import UIKit
import XCTest
#endif

struct PanelToneTests {
    struct Case: CustomStringConvertible, Sendable {
        let id: ThemeID
        let dark: Bool
        var theme: ThemeTokens { Themes.of(id) }
        /// The chat's ground, the list's and the panel's.
        var chat: LiftRGB { theme.tokens(dark: dark).ground }
        var list: LiftRGB { PaneTone.theme(theme, beside: .chat).tokens(dark: dark).ground }
        var panel: ColorTokens { PaneTone.panel(theme).tokens(dark: dark) }
        var card: LiftRGB { PaneTone.card(PaneTone.panel(theme), dark: dark) }
        var description: String { "\(id) \(dark ? "dark" : "light")" }
    }

    static let cases = Themes.all.flatMap { theme in [false, true].map { Case(id: theme.id, dark: $0) } }

    private static func hex(_ c: LiftRGB) -> String { String(format: "#%06X", c.hex) }

    /// Prints the table: `[pane-tone] <theme> <light|dark> chat … list … (L* …) panel … (L* …)`.
    @Test func bothPanesStandApartFromTheChatInEveryTheme() {
        #expect(Self.cases.count == ThemeID.allCases.count * 2)
        for c in Self.cases {
            let left = PaneTone.distance(c.chat, c.list), right = PaneTone.distance(c.chat, c.panel.ground)
            print(String(format: "[pane-tone] %@ chat %@ list %@ (L* %.2f) panel %@ (L* %.2f)", c.description,
                         Self.hex(c.chat), Self.hex(c.list), left, Self.hex(c.panel.ground), right))
            #expect(c.list == c.panel.ground, "\(c): the two panes are not one tone")
            #expect(left >= PaneTone.floor(dark: c.dark), "\(c): the list is \(left) L* from the chat")
            #expect(right >= PaneTone.floor(dark: c.dark), "\(c): the panel is \(right) L* from the chat")
        }
    }

    /// The floor is what the two themes the maintainer pointed at have, so it can't drift under them.
    @Test func theFloorIsTeemoonsLightAndMochisDark() {
        for c in [Case(id: .teemoon, dark: false), Case(id: .mochi, dark: true)] {
            let plain = PaneTone.shifted(c.chat, by: PaneTone.step(dark: c.dark))
            #expect(c.list == plain, "\(c): the reference itself moved")
            #expect(abs(PaneTone.distance(c.chat, plain) - PaneTone.floor(dark: c.dark)) < 0.02, "\(c)")
        }
    }

    @Test(arguments: cases)
    func cardsAndTheirTextReadOnThePanel(_ c: Case) {
        let t = c.panel, base = c.theme.tokens(dark: c.dark)
        #expect([t.card, t.raised].contains(c.card), "\(c): a card is one of the theme's own steps")
        let apart = PaneTone.distance(c.card, t.ground)
        #expect(apart >= PaneTone.hairlineBelow, "\(c): the card is \(apart) L* from the panel")
        // At least as clear as the theme's card on the theme's own page, within 8-bit rounding.
        #expect(apart >= PaneTone.distance(base.card, base.ground) - 0.5, "\(c): the card is fainter than on the chat's ground")

        for (place, ground) in [("ground", t.ground), ("card", c.card)] {
            var inks = [("ink", t.ink), ("ink2", t.ink2), ("accent", t.accentText), ("link", t.link)]
            // `.primary` and `.secondary` as LiftInk sets them at the root: the default's inks in light, the system's in dark.
            if c.dark {
                inks.append(("system secondary", LiftRGB(hex: 0xEBEBF5, alpha: 0.6).over(ground)))
            } else {
                inks += [("root ink", ThemeTokens.default.light.ink), ("root ink2", ThemeTokens.default.light.ink2)]
            }
            for (name, ink) in inks {
                let ratio = LiftRGB.contrast(ink, ground)
                #expect(ratio >= 4.5, "\(c): \(name) on the \(place) reads \(ratio):1")
            }
            // The state colours keep their one value on every surface: the default's red is lowest, 4.26:1 on its dark card.
            for (name, ink) in [("ok", t.ok), ("warning", t.warning), ("red", t.red)] {
                let ratio = LiftRGB.contrast(ink, ground)
                #expect(ratio >= 4.25, "\(c): \(name) on the \(place) reads \(ratio):1")
            }
            // The page's title is WCAG's large text.
            #expect(LiftRGB.contrast(t.title, ground) >= 3, "\(c): the title on the \(place)")
        }
    }

    /// The next step up is taken only when the card would melt into the pane.
    @Test func aCardTooCloseToThePaneTakesTheNextStep() {
        var pane = PaneTone.panel(Themes.of(.mochi))
        #expect(PaneTone.card(pane, dark: true) == pane.dark.card)
        pane.dark.card = PaneTone.shifted(pane.dark.ground, by: 2)
        #expect(PaneTone.card(pane, dark: true) == pane.dark.raised)
    }

    @Test(arguments: cases)
    func theAccentOnThePanelIsTheThemesOwn(_ c: Case) {
        #expect(c.panel.accentText == c.theme.accentOnFill(dark: c.dark))
        #expect(c.panel.accentFill == c.theme.accentFill(dark: c.dark))
    }

    #if os(iOS)
    /// Only the panel: with `inInspector` false a card resolves to the colour the call site always drew.
    @Test func aCardOutsideThePanelIsUnchanged() {
        for theme in Themes.all {
            var env = EnvironmentValues()
            env.theme = theme
            #expect(PaneCardFill().resolve(in: env) == PlatformTone.secondaryGroupedBackground, "\(theme.id)")
            #expect(PaneCardFill(elsewhere: PlatformColors.sheetBand).resolve(in: env) == PlatformColors.sheetBand, "\(theme.id)")
        }
    }
    #endif

    // MARK: - wiring

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("teemoon/Views/" + path), encoding: .utf8)
    }

    /// Every page of the panel stands on the pane's ground, and its rows or cards take the pane's.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()), arguments: [
        ("Where/WhereSheetView.swift", ".paneRows()"), ("Where/WhereReasoningBar.swift", ".paneRows()"),
        ("Settings/AddEditProviderView.swift", ".paneRows()"), ("Settings/CloudKeyProviderPickerView.swift", ".paneRows()"),
        ("Settings/ModelBrowserView.swift", ".paneRows()"), ("Settings/ModelDetailView.swift", ".paneRows()"),
        ("Settings/OllamaModelDownloadView.swift", ".paneRows()"), ("Settings/AddKeysView.swift", "PaneCardFill()"),
        ("Chat/TrustLadderView.swift", ".themeGroupedGround()"), ("Chat/TrustLadderSupport.swift", "PaneCardFill()"),
        ("Chat/EnclaveGroupView.swift", "PaneCardFill()"),
    ])
    func everyPageOfThePanelTakesItsTone(file: String, mark: String) throws {
        let text = try source(file)
        #expect(text.contains(mark), "\(file) draws the system's card in the panel")
        if !["Chat/TrustLadderSupport.swift", "Chat/EnclaveGroupView.swift"].contains(file) {
            #expect(text.contains(".themePage()") || text.contains(".themeGroupedGround()"), "\(file) has no ground")
        }
        #expect(!text.contains("(PlatformTone.secondaryGroupedBackground"), "\(file) draws the system's card in the panel")
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func thePanelAndTheListAreWiredToOneRule() throws {
        let panel = try source("Chat/PanelPages.swift")
        #expect(panel.contains("PaneTone.panel(theme)") && panel.contains(".background { pane.color(\\.ground).ignoresSafeArea() }"))
        #expect(try source("Chat/ChatView.swift").contains(".modifier(PanelRoot(pages: inspectorPages))"))
        #expect(try source("Chat/ChatsListView.swift").contains("PaneTone.theme(theme, beside: .chat)"))
    }
}

#if os(iOS)
/// The panel's pages as drawn (test plan Renders): the pane's tone at the top, the side and the foot, the pane's card under
/// a row, in every theme; and the same page outside the panel on the ground it always had.
@MainActor
final class PanelToneRenderedTests: SheetContrastCase {
    private struct Page: View {
        var body: some View {
            PageStack {
                List { Section { Text("panel row").frame(maxWidth: .infinity, alignment: .leading) }.paneRows() }
                    .groupedListStyle()
                    .themeGroupedGround()
                    .systemBar { $0.navigationTitle("page") }
                    .inspectorPage("page")
            }
        }
    }

    private func near(_ a: UInt32, _ b: LiftRGB) -> Bool { RenderedContrast.channelDelta(a, b.hex) <= 2 }

    func testThePanelsGroundAndCardAreDrawn() throws {
        for theme in Themes.all { for dark in [false, true] {
            let h = ContrastHost(theme: theme, dark: dark, size: .large)
            let pane = PaneTone.panel(theme)
            let ground = pane.tokens(dark: dark).ground, card = PaneTone.card(pane, dark: dark)
            let frame = h.host(Page().environment(\.inInspector, true).environment(\.theme, pane), sheet: false, settle: 3)
            let px = ContrastPixels(frame.image)
            let strips = [("top", PixelBox(x0: 0, y0: 0, x1: px.w, y1: 60)),
                          ("side", PixelBox(x0: 0, y0: px.h / 4, x1: 12, y1: px.h * 3 / 4)),
                          ("foot", PixelBox(x0: 0, y0: px.h - 60, x1: px.w, y1: px.h))]
            for (name, box) in strips {
                let drawn = px.mode(box)
                XCTAssertTrue(near(drawn, ground), "\(h.name) \(name): \(RenderedContrast.hex(drawn)), the pane is \(RenderedContrast.hex(ground.hex))")
            }
            let row = try XCTUnwrap(frame.nodes.first { $0.label == "panel row" }, "\(h.name): no row")
            let s = ContrastHost.scale
            let drawn = px.mode(PixelBox(x0: Int(row.frame.minX * s), y0: Int(row.frame.minY * s),
                                         x1: Int(row.frame.maxX * s), y1: Int(row.frame.maxY * s)))
            XCTAssertTrue(near(drawn, card), "\(h.name) row: \(RenderedContrast.hex(drawn)), the card is \(RenderedContrast.hex(card.hex))")
        } }
    }

    func testTheSamePageOutsideThePanelKeepsItsGround() {
        for theme in Themes.all { for dark in [false, true] {
            guard let ground = ThemeGroupedGround.ground(theme, dark: dark) else { continue }
            let h = ContrastHost(theme: theme, dark: dark, size: .large)
            let px = ContrastPixels(h.host(Page(), sheet: false, settle: 3).image)
            let drawn = px.mode(PixelBox(x0: 0, y0: px.h / 4, x1: 12, y1: px.h * 3 / 4))
            XCTAssertTrue(near(drawn, ground), "\(h.name): \(RenderedContrast.hex(drawn)), the page is \(RenderedContrast.hex(ground.hex))")
        } }
    }

    /// Every text of the picker as the panel draws it, measured on the pixels (a report, as the sheets' sweeps are).
    func testWhereInThePanel() {
        sweep("panel-where") { h in
            let store = ProviderStore(inMemory: true)
            store.providers = [.nearAI, .grok]
            store.currentProviderID = Provider.nearAI.id.uuidString
            let page = WhereSheetView(isInstalled: { _ in true }, hasKey: { _ in true }, presentedAs: .inspector, onClose: {})
            return h.host(page.environment(store).environment(\.inInspector, true).environment(\.theme, PaneTone.panel(h.theme)),
                          height: 1400, sheet: false)
        }
    }
}
#endif
