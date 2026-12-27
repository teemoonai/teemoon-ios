//
//  DuoThemeTests.swift
//  teemoonTests
//
//  protects: the inspector's header takes the theme (the maintainer, 2026-12-20: teemoon, mochi, nap cat, pond, sloth,
//  axolotl and shiba, light and dark).
//
//  The inspector header's circled X was `.secondary` (the system's grey in dark, on a theme's plum or moss ground) and its
//  "where" title a bare 17 pt semibold, which dropped mochi's display face and sticker that the phone's where sheet draws.
//  The X now takes the phone where sheet's close in each theme (SheetControlDisc) and the theme's outline; the title is
//  ThemeTitle, as the sheet's.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Duo — the inspector's header takes the theme")
@MainActor
struct DuoThemeTests {
    static let looks: [(theme: ThemeTokens, dark: Bool)] = Themes.all.flatMap { t in [false, true].map { (t, $0) } }

    /// The X reads on its disc at text contrast in every theme and appearance.
    @Test func theInspectorsXReadsOnItsDiscInEveryTheme() {
        for (theme, dark) in Self.looks {
            let look = InspectorCloseLook.of(theme, dark: dark)
            #expect(look.disc.alpha == 1, "\(theme.id) \(dark): an opaque disc")
            let contrast = LiftRGB.contrast(look.glyph, look.disc)
            #expect(contrast >= 4.5, "\(theme.id) \(dark ? "dark" : "light"): the X is \(contrast):1 on its disc")
        }
    }

    /// The same close the phone's where sheet draws in that theme: its card and ink on a dark ground of its own; a white
    /// disc (the glass's light) in light; the system's raised grey on the default's black.
    @Test func theInspectorsXIsTheWhereSheetsCloseInEachTheme() {
        for (theme, dark) in Self.looks {
            let look = InspectorCloseLook.of(theme, dark: dark)
            let t = theme.tokens(dark: dark)
            #expect(look.glyph == t.ink, "\(theme.id) \(dark)")
            if let sheet = SheetControlDisc.tint(theme, dark: dark) {
                #expect(look.disc == sheet, "\(theme.id) \(dark): the sheet's own disc")
            } else {
                #expect(look.disc == (dark ? t.raised : t.card), "\(theme.id) \(dark)")
            }
        }
        #expect(InspectorCloseLook.of(Themes.mochi, dark: true).disc == Themes.mochi.dark.card)
        #expect(InspectorCloseLook.of(.default, dark: true).disc == LiftRGB(hex: 0x2C2C2E))
    }

    /// The outlined themes ring the disc in their outline at its width; the default draws none.
    @Test func theOutlinedThemesRingTheX() {
        for (theme, dark) in Self.looks {
            let look = InspectorCloseLook.of(theme, dark: dark)
            #expect(look.ringWidth == theme.shape.outlineWidth, "\(theme.id)")
            #expect(look.ring == theme.tokens(dark: dark).outline, "\(theme.id) \(dark)")
            #expect((look.ringWidth > 0) == !theme.isDefault, "\(theme.id): the cute themes are outlined")
        }
    }

    // MARK: words never take a bare scaledFont

    /// The inspector's own views. Trust screens draw no display face by design (they
    /// take the theme's colours only), and the chip names its font deliberately: neither is listed.
    static let files = [
        "teemoon/Views/Chat/InspectorHeader.swift",
        "teemoon/Presentation/ChatSurfaces.swift",
    ]

    static func root(file: String = #filePath) -> URL {
        URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The `.scaledFont(` lines whose view is words: the nearest view above it is a Text or Label, not an Image (a glyph
    /// takes the system's sizes) and not a run of digits (`.monospacedDigit()`: the system's tabular figures).
    static func bareWords(in source: String) -> [Int] {
        let lines = source.components(separatedBy: "\n")
        var out: [Int] = []
        for (i, line) in lines.enumerated() where line.contains(".scaledFont(") {
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { continue }
            var j = i
            var digits = false
            while j >= max(0, i - 10) {
                let above = lines[j]
                if above.contains(".monospacedDigit()") { digits = true }
                if above.contains("Image(") { break }
                if above.contains("Text(") || above.contains("Label(") {
                    if !digits { out.append(i + 1) }
                    break
                }
                j -= 1
            }
        }
        return out
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func noWordsInTheDuoViewsTakeABareScaledFont() throws {
        for file in Self.files {
            let source = try String(contentsOf: Self.root().appendingPathComponent(file), encoding: .utf8)
            let found = Self.bareWords(in: source)
            #expect(found.isEmpty, "\(file): words on a bare scaledFont at lines \(found); take themeBodyFont or ThemeTitle")
        }
    }

    @Test func theScanFindsBareWordsAndSparesGlyphsAndDigits() {
        let source = """
        Text(title)
            .scaledFont(size: 17)
        Image(systemName: "xmark")
            .scaledFont(size: 22)
        Text(price)
            .monospacedDigit()
            .scaledFont(size: 13)
        Text(caption)
            .themeBodyFont(size: 13)
        """
        #expect(Self.bareWords(in: source) == [2])
    }
}
