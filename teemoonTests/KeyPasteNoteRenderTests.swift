//
//  KeyPasteNoteRenderTests.swift
//  teemoonTests
//
//  protects: the note under the paste card is a footer, not a row (stills of 2026-12-26: full ink, and in mochi dark at row
//  size). On both pages that have the card, in every shown theme, light and dark: the theme's secondary ink, footnote size.
//  And "or pick a provider" stands as far under it as a header stands under a card.
//  The model browser's star note is one too (seen 2026-12-27 in mochi light: as large and dark as a model's name).
//

#if os(iOS)
import SwiftUI
import XCTest
@testable import teemoon

@MainActor
final class KeyPasteNoteRenderTests: XCTestCase {
    override func tearDown() {
        ContrastHost.retire()
        super.tearDown()
    }

    /// The first and last row (pt) with ink in a node's frame: more than halfway from its ground to its strongest colour.
    private static func letters(_ px: ContrastPixels, _ frame: CGRect, _ s: CGFloat) -> (top: CGFloat, bottom: CGFloat)? {
        let box = px.clamp(PixelBox(x0: Int(frame.minX * s), y0: Int(frame.minY * s), x1: Int(frame.maxX * s), y1: Int(frame.maxY * s)))
        let ground = px.mode(box)
        let rows = (box.y0..<box.y1).map { y in (box.x0..<box.x1).map { RenderedContrast.channelDelta(px[$0, y], ground) }.max() ?? 0 }
        guard let most = rows.max(), most > 0, let first = rows.firstIndex(where: { $0 * 2 > most }),
              let last = rows.lastIndex(where: { $0 * 2 > most }) else { return nil }
        return (CGFloat(box.y0 + first) / s, CGFloat(box.y0 + last + 1) / s)
    }

    /// The first column (pt) with ink in a node's frame.
    private static func left(_ px: ContrastPixels, _ frame: CGRect, _ s: CGFloat) -> CGFloat? {
        let box = px.clamp(PixelBox(x0: Int(frame.minX * s), y0: Int(frame.minY * s), x1: Int(frame.maxX * s), y1: Int(frame.maxY * s)))
        let ground = px.mode(box)
        let columns = (box.x0..<box.x1).map { x in (box.y0..<box.y1).map { RenderedContrast.channelDelta(px[x, $0], ground) }.max() ?? 0 }
        guard let most = columns.max(), most > 0, let first = columns.firstIndex(where: { $0 * 2 > most }) else { return nil }
        return CGFloat(box.x0 + first) / s
    }

    /// `tallest`: from the first letter's top to the last one's foot. `under`: a row's text the note starts level with.
    private func check<Page: View>(_ name: String, note words: String = KeyAddCopy.autodetectNote, tallest: CGFloat = 34,
                                   under row: String? = nil, headerUnderNote: Bool, _ page: () -> Page) throws {
        for theme in Themes.shown {
            for dark in [false, true] {
                let h = ContrastHost(theme: theme, dark: dark, size: .large), at = "\(name), \(h.name)"
                let frame = h.host(h.env(NavigationStack { page() }, h.container()))
                let note = try XCTUnwrap(frame.nodes.first { $0.label == words }, "\(at): no note").frame

                let px = ContrastPixels(frame.image), s = ContrastHost.scale, tokens = theme.tokens(dark: dark)
                let box = px.clamp(PixelBox(x0: Int(note.minX * s), y0: Int(note.minY * s), x1: Int(note.maxX * s), y1: Int(note.maxY * s)))
                let ground = px.mode(box)
                var ink = ground
                for y in box.y0..<box.y1 {
                    for x in box.x0..<box.x1 where RenderedContrast.channelDelta(px[x, y], ground) > RenderedContrast.channelDelta(ink, ground) {
                        ink = px[x, y]
                    }
                }
                let toSecondary = RenderedContrast.channelDelta(ink, tokens.ink2.hex), toFull = RenderedContrast.channelDelta(ink, tokens.ink.hex)
                XCTAssertLessThan(toSecondary, toFull, "\(at): \(RenderedContrast.hex(ink)), secondary is \(RenderedContrast.hex(tokens.ink2.hex))")

                // The letters, not the nodes: a footer's and a header's node is its whole cell, padding and all, and they touch.
                // Two lines of footnote are about 30 pt from the first letter's top to the last one's foot, at row size 38.
                let letters = try XCTUnwrap(Self.letters(px, note, s), "\(at): the note has no letters")
                XCTAssertLessThanOrEqual(letters.bottom - letters.top, tallest, "\(at): the note is larger than a footnote")

                if let row {
                    let text = try XCTUnwrap(frame.nodes.first { $0.label.lowercased() == row }, "\(at): no \(row)").frame
                    let start = try XCTUnwrap(Self.left(px, text, s)), noteStart = try XCTUnwrap(Self.left(px, note, s))
                    XCTAssertEqual(noteStart, start, accuracy: 3, "\(at): the note does not start level with the rows")
                }

                guard headerUnderNote else { continue }
                let header = try XCTUnwrap(frame.nodes.first { $0.label.lowercased() == KeyAddCopy.orPick }, "\(at): no header").frame
                let gap = try XCTUnwrap(Self.letters(px, header, s), "\(at): the header has no letters").top - letters.bottom
                XCTAssertTrue((24...44).contains(gap), "\(at): \(gap) pt between the note and the header")
            }
        }
    }

    /// One line of footnote; at row size it takes two.
    func testTheModelBrowsersStarNote() throws {
        try check("model browser", note: KeyAddCopy.starNote, tallest: 20, under: "3 models", headerUnderNote: false) {
            ModelBrowserView(selectedModel: .constant("a1"), door: Self.starred, embedsNavigationStack: false)
        }
    }

    /// A starred row with a price, one without a star, and one with no price.
    static let starred = ModelBrowserDoor(
        title: "mistral",
        models: [KnownModel(id: "a1", displayName: "model a1", vendor: "lab one", price: "$1.05/$3.10", contextWindow: "256K"),
                 KnownModel(id: "b2", displayName: "model b2", vendor: "lab one", price: "$0.20/$0.60", contextWindow: "128K"),
                 KnownModel(id: "c3", displayName: "model c3", vendor: "lab one", price: "")],
        stars: ModelStars.Hooks(isStarred: { $0 == "a1" }, canToggle: { $0 != "a1" }, toggle: { _ in }))

    func testPlacesAndKeys() throws { try check("places & keys", headerUnderNote: false) { PlacesKeysHubView() } }
    func testAddCloudKey() throws { try check("add cloud key", headerUnderNote: true) { CloudKeyProviderPickerView() } }
}
#endif
