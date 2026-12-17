//
//  ThemeGridView.swift
//  teemoon
//
//  Settings → appearance opens on the theme grid (the maintainer's pick "A", 2026-12-01 in pm, over a carousel and a live page:
//  pm/evidence/1.2.0-ui/android/appearance-variants/; android ThemeGrid.kt at d36b7a88). Each theme is its chat, drawn
//  with the chat's own parts in that theme and the current mode and scaled down; a tap applies it. ThemeGridGeometry
//  holds the measures and the columns.
//

#if os(iOS)

import SwiftUI

/// The shown themes as a grid of mini chats, `ThemeGridGeometry.columns` across. Each cell is one VoiceOver button,
/// "<name> theme", with the system's "selected" on the one in use; that one has a 3 pt ink ring and a check by its name.
struct ThemeGridView: View {
    let selected: ThemeID
    let onPick: (ThemeID) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The grid's own width, measured: the form's row margin is the page's side.
    @State private var room: CGFloat = 0

    var body: some View {
        let columns = ThemeGridGeometry.columns(room: room > 0 ? room : ThemeGridGeometry.room(page: 402),
                                                textScale: ThemeGridGeometry.textScale(dynamicTypeSize))
        let width = ThemeGridGeometry.miniWidth(room: room > 0 ? room : ThemeGridGeometry.room(page: 402), columns: columns)
        let rows = ThemeGrid.rows(ThemeGrid.items(selected: selected), columns: columns)
        VStack(spacing: ThemeGridGeometry.rowGap) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(alignment: .top, spacing: ThemeGridGeometry.gap) {
                    ForEach(rows[r]) { item in
                        ThemeGridCell(item: item, width: width) { onPick(item.id) }
                    }
                    if rows[r].count < columns { Color.clear.frame(width: width, height: 1) }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appearance.theme")
    }
}

/// One theme: its mini chat in a 14 pt rounded frame, the name under it.
private struct ThemeGridCell: View {
    let item: ThemeGridItem
    let width: CGFloat
    let onPick: () -> Void
    /// The page's theme (the one in use): the ring and the name take its ink.
    @Environment(\.theme) private var page
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = page.tokens(for: scheme)
        let shape = RoundedRectangle(cornerRadius: ThemeGridGeometry.corner, style: .continuous)
        Button(action: onPick) {
            VStack(spacing: 6) {
                ThemeMiniPicture(theme: item.id, width: width)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(item.selected ? ink.ink.color : ink.separator.color,
                                                lineWidth: item.selected ? ThemeGridGeometry.selectedRing : ThemeGridGeometry.ring))
                HStack(spacing: 4) {
                    if item.selected { Image(systemName: "checkmark").fontWeight(.semibold) }
                    Text(item.name).fontWeight(item.selected ? .semibold : .regular)
                }
                .font(.subheadline)
                .foregroundStyle(item.selected ? ink.ink.color : ink.ink2.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // one control: the miniature is a picture, its name and check are in the label
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.label))
        .accessibilityAddTraits(item.selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(item.identifier)
    }
}

/// A mini chat as a picture: drawn once off screen, then shown as an image until something it draws from changes. The
/// live chat scrolled at 1.5 s of dropped frames over six flings (ThemeProofClipUITests.testSixFlingsOverTheThemeGrid); never put it back in the cell.
private struct ThemeMiniPicture: View {
    let theme: ThemeID
    let width: CGFloat
    @Environment(AppSettings.self) private var settings
    @Environment(ProviderStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.legibilityWeight) private var weight
    @Environment(\.displayScale) private var displayScale
    @State private var picture: UIImage?

    private var key: ThemeMiniCache.Key {
        ThemeMiniCache.Key(theme: theme, dark: scheme == .dark, increasedContrast: contrast == .increased,
                           bold: weight == .bold, design: settings.appFontDesign.rawValue,
                           fontWidth: String(describing: settings.appFontWidth), width: width, scale: displayScale)
    }

    var body: some View {
        let key = key
        Group {
            if let picture = picture ?? ThemeMiniCache.images[key] {
                Image(uiImage: picture).resizable().frame(width: width, height: picture.size.height * width / picture.size.width)
            } else {
                ThemeMiniChat(theme: Themes.of(theme), width: width)
            }
        }
        .task(id: key) {
            guard ThemeMiniCache.images[key] == nil else { picture = ThemeMiniCache.images[key]; return }
            picture = nil
            let live = ThemeMiniChat(theme: Themes.of(theme), width: width)
                .environment(settings).environment(store)
                .environment(\.colorScheme, scheme)
            picture = await ThemeMiniCache.draw(key, live, dark: scheme == .dark)
        }
    }
}

/// The pictures, by everything a mini chat draws from. A theme's tokens are fixed per id.
@MainActor
enum ThemeMiniCache {
    struct Key: Hashable {
        let theme: ThemeID
        let dark: Bool
        let increasedContrast: Bool
        let bold: Bool
        let design: String
        let fontWidth: String
        let width: CGFloat
        let scale: CGFloat
    }

    static var images: [Key: UIImage] = [:]

    /// Hosted in the window, out of sight, so glass and the composer's text view draw as on screen and the window's
    /// contrast and bold text reach it.
    static func draw(_ key: Key, _ view: some View, dark: Bool) async -> UIImage? {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return nil }
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        host.safeAreaRegions = []   // the window's insets would push the chat down inside its picture
        host.view.backgroundColor = .clear
        let size = host.sizeThatFits(in: CGSize(width: key.width, height: .greatestFiniteMagnitude))
        host.view.frame = CGRect(origin: CGPoint(x: -4 * window.bounds.width, y: 0), size: size)
        window.addSubview(host.view)
        defer { host.view.removeFromSuperview() }
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(120))   // the prose and the character's art land a pass later
        guard !Task.isCancelled, size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = key.scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        images[key] = image
        return image
    }
}

/// One theme's chat at `ThemeGridGeometry.miniWidth` × `miniHeight` and the default text size, scaled to `width`: the
/// chat's ground and pattern, its bar, the approved preview turn in `MessageView`, the composer panel with its chips, and
/// the theme's character, still. A picture: no hit testing, nothing for VoiceOver, no idle.
struct ThemeMiniChat: View {
    let theme: ThemeTokens
    let width: CGFloat
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme
    /// Its own, never the app's: the composer shows send, not a running reply's stop.
    @State private var generation = ChatGeneration()
    @State private var model = ChatViewModel()
    @FocusState private var focused: Bool
    @State private var turn = [Message(role: .user, content: ThemeCopy.previewAsk),
                               Message(role: .assistant, content: ThemeCopy.previewReply)]

    var body: some View {
        let s = ThemeGridGeometry.scale(cell: width)
        canvas
            // no theme face (the default): 17 pt outright, or the system body followed the page's text size, not this one
            .transformEnvironment(\.font) { if $0 == nil { $0 = .system(size: 17) } }
            .frame(width: ThemeGridGeometry.miniWidth, height: ThemeGridGeometry.miniHeight)
            .environment(\.theme, theme)
            .modifier(ThemeMotionScope())
            .tint(theme.accentColor)
            .modifier(AppFonts(theme: theme, design: settings.appFontDesign, width: settings.appFontWidth))
            .modifier(LiftInk())
            .environment(generation)
            .environment(nil as ComposerFocus?)
            .environment(\.composerGlass, false)
            .dynamicTypeSize(.large)
            .environment(\.sizeCategory, .large)
            .scaleEffect(s, anchor: .topLeading)
            .frame(width: width, height: ThemeGridGeometry.miniHeight * s, alignment: .topLeading)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var canvas: some View {
        VStack(spacing: 0) {
            bar
            VStack(spacing: 0) {
                ForEach(turn) { m in MessageView(message: m, isLLMRunning: false).modifier(TranscriptRowPadding()) }
            }
            Spacer(minLength: 0)
            composer
        }
        .background(ZStack { theme.groundColor; ThemePattern() })
    }

    private var bar: some View {
        HStack {
            BarGlyph(systemImage: "list.bullet")
            Spacer(minLength: 0)
            ThemeTitle(text: "teemoon", place: .chat)
            Spacer(minLength: 0)
            BarGlyph(systemImage: "gear")
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    private var composer: some View {
        let character = theme.jumpCharacter
        let size = character.map { MascotPlacement.size($0) }
        return ChatComposer(viewModel: model, isPromptFocused: $focused, onSend: {},
                            rowChips: AnyView(HStack(spacing: -2) {
                                WhereChip(provider: .nearAI, progress: nil, action: {}, inPanel: true)
                                WebSearchChip(state: .off, action: {})
                            }))
            // a peeker behind the panel, over the ground in the panel's shape under its columns (ChatView.peekerCover)
            .background(alignment: .topTrailing) {
                if let character, let size, character.seat == .peek {
                    RoundedRectangle(cornerRadius: theme.shape.panelRadius, style: .continuous).fill(theme.groundColor)
                        .mask(alignment: .topTrailing) {
                            Rectangle().frame(width: JumpCharacterGeometry.target(size) + 8).padding(.trailing, MascotPlacement.end - 4)
                        }
                }
            }
            .background(alignment: .topTrailing) {
                if let character, let size, character.seat == .peek { seated(character, size: size) }
            }
            .overlay(alignment: .topTrailing) {
                if let character, let size, character.seat == .stand { seated(character, size: size) }
            }
            .padding(.top, character.flatMap { c in size.map { MascotPlacement.reserve($0, c) } } ?? 0)
            .padding([.horizontal, .top])
            .padding(.bottom, 8)
    }

    /// As the chat seats it (ChatView.seated), at rest.
    private func seated(_ character: ThemeMascot, size: CGFloat) -> some View {
        JumpCharacterArt(character: character, size: size)
            .frame(width: JumpCharacterGeometry.target(size), height: JumpCharacterGeometry.height(size, character), alignment: .bottom)
            .padding(.trailing, MascotPlacement.end)
            .offset(y: JumpCharacterGeometry.sink(size, character) - JumpCharacterGeometry.height(size, character))
    }
}

/// The chat bar's round glyph button, drawn.
private struct BarGlyph: View {
    let systemImage: String
    var body: some View {
        let glyph = Image(systemName: systemImage).font(.system(size: 17)).fontWeight(.light).frame(width: 44, height: 44)
        if #available(iOS 26.0, *) {
            glyph.glassEffect(.regular, in: Circle())
        } else {
            glyph.background(Circle().fill(.regularMaterial))
        }
    }
}

#endif
