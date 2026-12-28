//
//  PlatformChrome.swift
//  teemoon
//
//  SwiftUI chrome — list styling, toolbar placement — that iOS names and macOS
//  either names differently or does not have. Each entry states what the macOS
//  behaviour actually is, so a reader never has to guess whether a difference
//  was intended.
//

import SwiftUI
import UniformTypeIdentifiers

/// THE DEVICE, WHICH THE SHIPPED COPY CALLS "your phone" ON A MAC.
///
/// The trust ladder is the product's central claim, and six of its strings named
/// the wrong machine — "readable only here, on your phone", "before anything
/// leaves your phone". On a Mac that is not a tone problem, it is false.
///
/// TWO OPERATIONS, NOT ONE SUBSTITUTION. This is the part worth reading before
/// adding copy:
///
///   - `boundary` is a TOKEN. "before anything leaves **this Mac**" — Apple's
///     register is "this Mac", not "your Mac".
///   - the deictic case is a DELETION. "readable only here" is already complete
///     on every platform; "only here, on this Mac" says *here* twice.
///
/// So a blind find-and-replace of the noun would produce correct-sounding,
/// slightly wrong English. The call sites differ deliberately.
enum DeviceNoun {
    /// The machine, named — for boundary claims about what leaves it.
    static var boundary: String {
        #if os(macOS)
        "this Mac"
        #else
        "your phone"
        #endif
    }

    /// The machine, possessive — "your phone couldn't confirm…".
    static var subject: String {
        #if os(macOS)
        "this Mac"
        #else
        "your phone"
        #endif
    }
}

/// UIKit COLOUR NAMES THAT macOS DOES NOT HAVE.
///
/// `Color(.systemGroupedBackground)` and `Color(.separator)` are UIKit colours.
/// On macOS `.separator` resolves to `SeparatorShapeStyle` — not a `Color` — and
/// `.systemGroupedBackground` does not resolve at all. Between them they were
/// the last compile errors keeping the trust ladder off the Mac, which is a
/// thin reason for a platform to ship without its central proof surface.
enum PlatformTone {
    static var separator: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color(.separator)
        #endif
    }

    static var secondaryGroupedBackground: Color {
        #if os(macOS)
        Color(nsColor: .underPageBackgroundColor)
        #else
        Color(.secondarySystemGroupedBackground)
        #endif
    }

    /// A card on a plain (systemBackground) screen: grey in light mode, raised in dark.
    static var secondaryBackground: Color {
        #if os(macOS)
        Color(nsColor: .underPageBackgroundColor)
        #else
        Color(.secondarySystemBackground)
        #endif
    }

    static var groupedBackground: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(.systemGroupedBackground)
        #endif
    }
}

/// COPY, ON EITHER PLATFORM.
///
/// `UIPasteboard` is why two of the trust-ladder files were gated to iOS. The
/// ladder is a proof surface — every digest, key and script has to be copyable,
/// or it is a picture of evidence rather than evidence — so this exists to stop
/// that requirement from being a reason the whole screen is iOS-only.
enum Clipboard {
    static func copy(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }

    /// How long a copied credential stays on the pasteboard.
    static let sensitiveLifetime: TimeInterval = 120

    /// COPY A CREDENTIAL. Not the same operation as `copy`, and it must not
    /// share its implementation.
    ///
    /// `UIPasteboard.general.string = key` is a Handoff broadcast. The general
    /// pasteboard is the Universal Clipboard: the value leaves the device over
    /// the network to every Mac and iPad signed into the same Apple Account
    /// and sits there, in the clear, until something else is copied — which on
    /// a rarely-used iPad can be days. An API key that the user typed into a
    /// SecureField, and that the app otherwise keeps in the Keychain, should
    /// not be the one thing that walks off the device.
    ///
    /// Two bounds, both cheap:
    /// - `.localOnly` keeps it on THIS device — no Universal Clipboard, no
    ///   Handoff. Pasting into another app here, which is the entire point of
    ///   a copy button, still works.
    /// - `.expirationDate` clears it after two minutes, so a key does not
    ///   outlive the paste it was copied for.
    ///
    /// The single choke point for both key-copy call sites (provider editor,
    /// search settings). New credential copies go through here.
    static func copySensitive(_ string: String) {
        #if os(macOS)
        // No public opt-out of Universal Clipboard on macOS. `ConcealedType` is
        // the cross-app convention (password managers set it) that tells
        // clipboard-history utilities not to record the value.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .init("org.nspasteboard.ConcealedType"))
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: string]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(sensitiveLifetime)
            ]
        )
        #endif
    }
}

/// Where the model chip is, for copy that sends people to it: inside the message box on iOS (the one-panel composer),
/// still above the field on macOS.
enum ModelChipCopy {
    static var switchMidChat: String {
        #if os(macOS)
        "to switch model mid-chat, \(PointerVerb.act) the model chip above the message field"
        #else
        "to switch model mid-chat, \(PointerVerb.act) the model chip in the message box"
        #endif
    }
    static var settingsFooter: String { "manage hosts and keys here. \(switchMidChat)." }
}

/// Instruction copy names the gesture through this, never a literal "tap": nobody taps a Mac.
enum PointerVerb {
    /// "tap" / "click"
    static var act: String {
        #if os(macOS)
        "click"
        #else
        "tap"
        #endif
    }

    /// "double tap" / "double-click"
    static var actTwice: String {
        #if os(macOS)
        "double-click"
        #else
        "double tap"
        #endif
    }
}

/// CONTROL SIZE, WHICH IS SET BY THE POINTING DEVICE AND NOT BY TASTE.
///
/// Every number on the iOS side of this was chosen for a fingertip. A finger has
/// a contact patch about 44pt across and cannot see what it is covering, so iOS
/// controls are large and generously spaced. A pointer is one pixel, is visible
/// at all times, and is driven by an arm resting on a desk — so Mac controls are
/// smaller, denser, and set in smaller type. Shipping the phone's metrics to a
/// Mac does not read as "spacious", it reads as an app built for something else.
///
/// This is the specific thing that made teemoon's Mac window read as a port even
/// after the menus, keyboard and window chrome were right: a 44pt model chip and
/// 15.5pt sidebar rows next to a 13pt system font.
///
/// Reference points, measured against Apple's own apps rather than invented:
/// Mail and Notes set sidebar row titles at 13pt with an 11pt preview line;
/// standard Mac push buttons and pills are 28pt tall (`.regular` control size).
enum ControlMetrics {
    /// Height of a pill-shaped control — the Where chip, the web-search chip.
    static var pillHeight: CGFloat {
        #if os(macOS)
        28
        #else
        34   // the composer panel's row height (docs/COMPOSER_PANEL.md); the row keeps 44 hit areas
        #endif
    }

    /// The largest text size those pills grow to: two share one row, and past this the model's name truncates to a letter.
    static let pillLargestTextSize: DynamicTypeSize = .xxxLarge

    /// Horizontal padding inside those pills.
    static var pillHorizontalPadding: CGFloat {
        #if os(macOS)
        10
        #else
        14
        #endif
    }

    /// Sidebar row: the conversation's first line.
    static var sidebarTitleSize: CGFloat {
        #if os(macOS)
        13
        #else
        15.5
        #endif
    }

    /// Sidebar row: the reply preview under it.
    static var sidebarPreviewSize: CGFloat {
        #if os(macOS)
        11.5
        #else
        13.5
        #endif
    }

    /// Sidebar row: the date on the trailing edge.
    static var sidebarDateSize: CGFloat {
        #if os(macOS)
        11
        #else
        12
        #endif
    }

    // MARK: - Where sheet rows
    //
    // The sheet kept phone metrics after the rest of the app moved, and it was
    // not only a look. The sheet is 560pt; at phone row heights its content runs
    // to 606pt, so `add a cloud key` sat entirely below the fold — measured at
    // zero points visible, reachable only by scrolling a sheet that gives no
    // sign there is anything under it.
    //
    // Shrinking the rows is therefore both the design fix and the overflow fix.

    /// Where-sheet row: the model or action name.
    static var sheetRowTitleSize: CGFloat {
        #if os(macOS)
        13
        #else
        16
        #endif
    }

    /// The fixed line box that keeps a row from resizing mid-download.
    static var sheetRowTitleLineHeight: CGFloat {
        #if os(macOS)
        17
        #else
        21
        #endif
    }

    /// Where-sheet row: the metadata line under the title.
    static var sheetRowCaptionSize: CGFloat {
        #if os(macOS)
        11.5
        #else
        13
        #endif
    }

    /// Minimum height of that single-line caption box.
    static var sheetRowCaptionLineHeight: CGFloat {
        #if os(macOS)
        14
        #else
        17
        #endif
    }

    /// `ready now` / `get`. A Mac section header is small, semibold and
    /// letterspaced — not a 15pt bold line the size of the rows beneath it.
    static var sheetSectionHeaderSize: CGFloat {
        #if os(macOS)
        11
        #else
        15
        #endif
    }
}

extension ToolbarItemPlacement {
    /// The leading slot of the navigation bar (iOS) / window toolbar (macOS).
    ///
    /// `.topBarLeading` is unavailable on macOS — a compile error, since there
    /// is no top bar to be leading in. `.navigation` is the AppKit equivalent:
    /// the leading region of the window toolbar, where a close or back control
    /// belongs.
    ///
    /// This exists as a placement rather than a `#if` at the call site so the
    /// iOS value stays literally `.topBarLeading` — unchanged, not approximated
    /// by something that merely lands in the same place today. The trailing
    /// counterpart can follow the same shape if a `.topBarTrailing` site ever
    /// needs to build on macOS; every one of them is inside `#if os(iOS)` today.
    static var barLeading: ToolbarItemPlacement {
        #if os(macOS)
        return .navigation
        #else
        return .topBarLeading
        #endif
    }
}

extension View {
    /// The grouped-list look teemoon's settings, sheets and model browsers use.
    ///
    /// `.insetGrouped` is unavailable on macOS — a hard compile error, not a
    /// style that silently falls back. `.inset` is the closest AppKit-backed
    /// equivalent: inset rows with the same section grouping, minus the rounded
    /// card iOS draws around each group.
    ///
    /// Deliberately NOT `.sidebar`, even though `ChatsListView` maps to that.
    /// The chat list is genuinely a sidebar on a Mac — a persistent navigation
    /// column — so it gets sidebar affordances on purpose, and it keeps its own
    /// explicit `#if`. These lists are CONTENT, and styling them as sidebars
    /// would give settings rows selection highlighting they should not have.
    func groupedListStyle() -> some View {
        #if os(macOS)
        return listStyle(.inset)
        #else
        return listStyle(.insetGrouped)
        #endif
    }

    /// Tighten the gap below a section, where the platform can express it.
    ///
    /// `listSectionSpacing` is iOS-only. macOS grouped lists do not run the
    /// oversized inter-section gap this exists to correct, so the honest macOS
    /// behaviour is to leave the default alone rather than approximate it with
    /// manual padding that would then be wrong in the other direction.
    func compactSectionSpacing() -> some View {
        #if os(macOS)
        return self
        #else
        return listSectionSpacing(.compact)
        #endif
    }
}

/// Our grouped pages stand on the theme's ground: in light always (#F5F4F2 for the default, android groupedBackground, not
/// the system's cool #F2F2F7), in dark for a theme of its own (mochi's plum). The default's dark keeps the system
/// grounds, so a sheet keeps its elevated pair. The row panels stay the system's. Never on a system sheet's own chrome.
/// `pattern`: the theme's tiled pattern too, full bleed under the bars (a page of ours: 2026-11-30, "every view is
/// themed except trust surfaces"); never a placed element (the palm is the chat's), never on a trust surface.
struct ThemeGroupedGround: ViewModifier {
    var pattern = false
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.inInspector) private var inInspector

    static func ground(_ theme: ThemeTokens, dark: Bool) -> LiftRGB? { dark && theme.isDefault ? nil : theme.tokens(dark: dark).ground }

    func body(content: Content) -> some View {
        if inInspector {
            // The trailing panel is a pane beside the chat, as the list is: its tone in both appearances.
            content.modifier(PaneGround(pattern: pattern))
        } else {
            page(content)
        }
    }

    private func page(_ content: Content) -> some View {
        let ground = Self.ground(theme, dark: colorScheme == .dark)
        return content
            .scrollContentBackground(ground != nil ? .hidden : .automatic)
            .background {
                ZStack {
                    ground?.color ?? .clear
                    if pattern { ThemePattern(tiledOnly: true) }
                }
                .ignoresSafeArea()
            }
    }
}

/// The sheet's own ground under a page of ours: the page's ground, never the system's white or black. While a sheet
/// grows or shrinks as a page slides, its pages are laid out at one height and the sheet is at another: the strip
/// between shows the sheet's own ground. A colour, never a view: a view is laid out with the pages and leaves the strip.
struct ThemeSheetGround: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.inInspector) private var inInspector

    func body(content: Content) -> some View {
        if inInspector {
            content // the panel is no sheet: PanelRoot draws its ground
        } else {
            content.presentationBackground(
                ThemeGroupedGround.ground(theme, dark: colorScheme == .dark)?.color ?? PlatformTone.groupedBackground)
        }
    }
}

/// A pane beside a screen at regular width (the chats sidebar, the settings list, the trailing panel's pages): the
/// environment's pane theme (PaneTone) drawn from its token in both appearances, never the default's system black, and
/// under the column's bar.
struct PaneGround: ViewModifier {
    /// False on a trust page, which draws none.
    var pattern = true
    @Environment(\.theme) private var theme
    @Environment(\.inInspector) private var inInspector

    func body(content: Content) -> some View {
        let ground = theme.color(\.ground)
        let page = content
            .scrollContentBackground(.hidden)
            .background { ZStack { ground; if pattern { ThemePattern(tiledOnly: true) } }.ignoresSafeArea() }
        #if os(iOS)
        // The panel has no stack of its own: there this would be the chat's.
        if inInspector { page } else { page.containerBackground(ground, for: .navigation) }
        #else
        page
        #endif
    }
}

/// The hairline at a pane's edge toward the chat, one pixel wide; draws nothing where the two tones part the panes by
/// themselves (SidebarPaneLook.divider, nil in every theme today).
struct PaneHairline: View {
    /// The chat's theme, not the pane's.
    let chat: ThemeTokens
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let divider = SidebarPaneLook.divider(chat, dark: scheme == .dark) {
            Rectangle()
                .fill(divider.color)
                .frame(width: SidebarPaneLook.dividerWidth / max(displayScale, 1))
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}

#if os(iOS)
/// The split view's own divider: 1 pt between its columns, outside the list's view and the chat's alike, one grey in every
/// theme (#E7E7E8, #2A2A2C) and with no setting for it. The pane's tone parts the two by itself (PaneTone), as at the
/// panel's edge, so a strip of that tone lies over it, on top of the split view. Only at rest: it goes the moment the list
/// does and comes back once the slide is over, never riding along. Where a system draws no divider it is 1 pt more of list.
struct ListEdgeCover: ViewModifier {
    static let width: CGFloat = 1

    let shown: Bool
    /// The list column's trailing edge on screen; 0 before it is measured.
    let edge: CGFloat
    /// The chat's theme.
    let chat: ThemeTokens
    @State private var atRest = true

    func body(content: Content) -> some View {
        content
            .overlay {
                if shown, atRest, edge > 0 {
                    GeometryReader { window in
                        Rectangle()
                            .fill(PaneTone.theme(chat, beside: .chat).color(\.ground))
                            .frame(width: Self.width)
                            .offset(x: edge - window.frame(in: .global).minX)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.identity)
                }
            }
            .onChange(of: shown) { _, _ in atRest = false }
            .task(id: shown) {
                guard !atRest else { return }
                try? await Task.sleep(for: .seconds(PaneSlide.length))
                if !Task.isCancelled { atRest = true }
            }
    }
}
#endif

/// A card's fill: in the trailing panel the pane's own card (PaneTone.card), since the system's greys sit darker than a
/// theme's dark pane; anywhere else exactly what it was.
struct PaneCardFill: ShapeStyle {
    var elsewhere: Color = PlatformTone.secondaryGroupedBackground

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.inInspector
            ? PaneTone.card(environment.theme, dark: environment.colorScheme == .dark).color : elsewhere
    }
}

/// A grouped list's or form's rows in the trailing panel take the same card; nil elsewhere keeps the system's. On
/// sections, never on one with a clear row of its own.
struct PaneRows: ViewModifier {
    @Environment(\.inInspector) private var inInspector
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.listRowBackground(inInspector ? PaneTone.card(theme, dark: scheme == .dark).color : nil)
    }
}

/// A sheet's close or cancel control (kit `contrast.sheetControl`): on a theme's own dark ground the system glass reads
/// 1.50-1.53:1, neither a surface tone nor an edge, so there it is the theme's card glass with the theme's ink. Pinned by
/// SheetControlContrastTests.
struct SheetControlDisc: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    /// The disc's tint, or nil for the system's glass (light, and the default's dark on the system's grounds).
    static func tint(_ theme: ThemeTokens, dark: Bool) -> LiftRGB? {
        dark && ThemeGroupedGround.ground(theme, dark: true) != nil ? theme.tokens(dark: true).card : nil
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if let tint = Self.tint(theme, dark: colorScheme == .dark) {
            content.buttonStyle(SheetControlStyle(card: tint.color, ink: theme.tokens(dark: true).ink.color))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// The ink goes on the label itself: glassProminent picks its own label colour (black on a dark card) over any
/// foregroundStyle set outside the style.
private struct SheetControlStyle: PrimitiveButtonStyle {
    let card: Color, ink: Color

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) { configuration.label.foregroundStyle(ink) }
            .buttonStyle(.glassProminent).tint(card)
    }
}
#endif

extension View {
    /// A sheet's close or cancel button in its bar.
    func sheetControl() -> some View { modifier(SheetControlDisc()) }

    /// The theme's ground only: trust surfaces (the ladder, verification) and the sources sheet.
    func themeGroupedGround() -> some View { modifier(ThemeGroupedGround()) }
    /// The ground of a sheet whose pages are `themePage`s (where, settings): opaque, the page's own.
    func themeSheetGround() -> some View { modifier(ThemeSheetGround()) }
    /// A page of ours (the chats list, settings and its pages, where, rename, the model browser): ground and tiled pattern.
    func themePage() -> some View { modifier(ThemeGroupedGround(pattern: true)) }
    /// A regular-width pane's own tone: set `\.theme` to `PaneTone.theme(_:beside:)` outside this.
    func paneGround() -> some View { modifier(PaneGround()) }
    /// Every section of a page the trailing panel shows (PanelToneTests).
    func paneRows() -> some View { modifier(PaneRows()) }
}
