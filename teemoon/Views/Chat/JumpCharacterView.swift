//
//  JumpCharacterView.swift
//  teemoon
//
//  The jump character as drawn (android JumpCharacter.kt at 87be0217; policy in JumpCharacter.swift): ChatView seats it
//  by its seat, a stander whole on the composer panel's top edge, a peeker half behind the panel. A tap plays the reaction and, while
//  the chat is scrolled up, takes the jump; a long press opens the theme row (ThemeRowView) and a slide re-themes live.
//  At the end a tap opens the same row and it stays (ThemeRowCatcher takes the screen's touches until it closes).
//

#if os(iOS)

import SwiftUI
import UIKit

/// The character and its target in one: the art at `size`, posed by `JumpCharacterModel`, in a `size`-square target
/// (at least 44). The timeline runs unless Reduce Motion holds it still (the idle runs everywhere, pm 2026-12-02).
struct JumpCharacterView: View {
    /// A peeker is drawn behind the panel (`.art`) and touched in front of it (`.target`), so a press on its foot below
    /// the panel's edge holds it (pm 2026-12-06). Exactly one instance per chat takes touches: the haptic and row clock
    /// live there.
    enum Part { case whole, art, target }

    let character: ThemeMascot
    let size: CGFloat
    let model: JumpCharacterModel
    var part: Part = .whole
    /// A tap below the panel's edge is the composer's.
    var focusComposer: (() -> Void)? = nil
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var press: JumpPress?
    @State private var pressX: CGFloat = 0
    /// The panel's top edge on screen.
    @State private var edgeY = CGFloat.infinity

    var body: some View {
        // At rest (JumpCharacterModel.resting) the timeline is paused: an idle chat draws no frames.
        let animating = (JumpCharacterMotion.idles(reduceMotion: reduceMotion) && !model.resting)
            || model.isReacting(at: Date())
        let art = TimelineView(.animation(paused: !animating || model.row != nil || part == .target)) { context in
            let pose = model.pose(character.reaction, at: context.date, reduceMotion: reduceMotion)
            let bob = model.bob(at: context.date, reduceMotion: reduceMotion)
            JumpCharacterArt(character: character, size: size, pose: pose, raster: true)
                .offset(x: pose.dx * size, y: pose.dy * size + bob)
                // the row draws it while open; the target stays for the drag
                .opacity(model.row == nil && part != .target ? 1 : 0)
        }
        .frame(width: JumpCharacterGeometry.target(size), height: JumpCharacterGeometry.height(size, character),
               alignment: .bottom)
        .onAppear { model.wake(now: Date()) }
        .task(id: model.restsAt) {
            try? await Task.sleep(for: .seconds(max(0, model.restsAt.timeIntervalSinceNow)))
            if !Task.isCancelled { model.rest(now: Date()) }
        }
        if part == .art {
            art.allowsHitTesting(false).accessibilityHidden(true)
        } else {
            touched(art)
        }
    }

    private func touched(_ art: some View) -> some View {
        art
        .contentShape(Path(JumpCharacterGeometry.hitArea(size: size, character: character)))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
            edgeY = $0 - JumpCharacterGeometry.sink(size, character)
        }
        .gesture(pressGesture)
        .task(id: press?.start) {
            guard press != nil else { return }
            try? await Task.sleep(for: .seconds(JumpPress.hold))
            if press?.held(at: Date()) == true {
                model.openRow(current: settings.appTheme, character: character, atGlobalX: pressX, reduceMotion: reduceMotion, now: Date())
            }
        }
        // the row's own clock: it takes the finger once the wave settles, and goes once the close has played
        .task(id: model.row?.phase) {
            guard let row = model.row else { return }
            switch row.phase {
            case .opening:
                try? await Task.sleep(for: .seconds(max(0, row.opensAt - model.rowTime(Date()))))
                if !Task.isCancelled { model.rowOpened(now: Date()) }
            case .closing:
                try? await Task.sleep(for: .seconds(max(0, (row.closesAt ?? 0) - model.rowTime(Date()))))
                if !Task.isCancelled { model.rowClosed() }
            case .open: break
            }
        }
        .onChange(of: model.jumpAvailable) { _, _ in model.wake(now: Date()) }
        // ends the reaction
        .task(id: model.reactionStart) {
            guard model.reactionStart != nil else { return }
            try? await Task.sleep(for: .seconds(JumpCharacterMotion.reaction))
            model.settle(now: Date())
        }
        // the row's ticks; Haptics keeps the app's setting, which .sensoryFeedback ignores
        .onAppear { model.onTick = { _ in Haptics.play() } }
        .onDisappear {
            press = nil
            model.cancelRow(switcher: ThemeSwitcher(settings: settings))
        }
        .accessibilityElement()
        .accessibilityLabel(JumpCharacterAccess.label(jumpAvailable: model.jumpAvailable, theme: settings.appTheme))
        .accessibilityValue(model.jumpAvailable ? settings.appTheme.label : "")
        .modifier(JumpActivation(activates: JumpCharacterAccess.activates(jumpAvailable: model.jumpAvailable)) {
            tapCharacter()
        })
        .accessibilityAction(named: Text(verbatim: JumpCharacterAccess.themeActions[0].name)) {
            stepTheme(JumpCharacterAccess.themeActions[0].delta)
        }
        .accessibilityAction(named: Text(verbatim: JumpCharacterAccess.themeActions[1].name)) {
            stepTheme(JumpCharacterAccess.themeActions[1].delta)
        }
        .accessibilityIdentifier("chat.jumpCharacter")
    }

    /// A tap, or a hold then a slide: the row opens on the saved theme; each slot previews its theme with a 0.2 s
    /// crossfade; the lift saves unless the finger is back on the start.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if press?.origin != value.startLocation { press = JumpPress(start: value.time, origin: value.startLocation) }
                press?.moved(to: value.location)
                pressX = value.location.x
                if let id = model.moveRow(to: value.location, now: Date()) {
                    withAnimation(.easeInOut(duration: ThemeRowMotion.themeFade)) { ThemeSwitcher(settings: settings).preview(id) }
                }
            }
            .onEnded { value in
                let release = press?.released(at: value.time) ?? .nothing
                let below = (press?.origin.y ?? 0) > edgeY
                press = nil
                switch release {
                case .tap where below && focusComposer != nil: focusComposer?()
                case .tap: tapCharacter()
                case .row: model.releaseRow(now: Date(), switcher: ThemeSwitcher(settings: settings))
                case .nothing: break
                }
            }
    }

    private func tapCharacter() {
        model.tapCharacter(current: settings.appTheme, character: character, reduceMotion: reduceMotion, now: Date(),
                           switcher: ThemeSwitcher(settings: settings))
    }

    /// A theme action: the neighbour applied, saved and announced.
    private func stepTheme(_ delta: Int) {
        let id = ThemeSwitcher(settings: settings).step(by: delta)
        UIAccessibility.post(notification: .announcement, argument: id.label)
    }
}

/// The character's drawing at `size` in `pose` (its part and, in dark, its glow); the caller places it.
struct JumpCharacterArt: View {
    let character: ThemeMascot
    let size: CGFloat
    var pose = JumpPose()
    /// A bitmap drawn once, for art that moves every frame: a vector Image re-renders its SVG on each new size, scale or
    /// sub-pixel offset (ThemeRowFeelTests).
    var raster = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private func drawing(_ name: String) -> Image {
        if raster, let bitmap = JumpArtRaster.asset(name, dark: colorScheme == .dark, scale: max(displayScale, 1)) {
            return Image(uiImage: bitmap)
        }
        return Image(name)
    }

    var body: some View {
        drawing(character.asset).resizable().scaledToFit()
            .frame(width: size, height: size)
            .background {
                if let glow = character.glow, colorScheme == .dark {
                    Circle().fill(Color(red: glow.color.r, green: glow.color.g, blue: glow.color.b))
                        .frame(width: (character.ink.upperBound - character.ink.lowerBound) * size)
                        .blur(radius: glow.blur * size)
                        .opacity(glow.opacity)
                }
            }
            // the part grows about the foot, turns about its middle
            .overlay {
                if let part = character.part {
                    drawing(part).resizable().scaledToFit()
                        .frame(width: size, height: size)
                        .scaleEffect(pose.partScale, anchor: pose.partScale != 1 ? .bottom : .center)
                        .rotationEffect(.degrees(pose.partRotation))
                        .offset(y: pose.partDy * size)
                        .opacity(pose.partAlpha)
                }
            }
            .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: UnitPoint(x: pose.pivotX, y: pose.pivotY))
            .rotationEffect(.degrees(pose.rotation), anchor: UnitPoint(x: pose.pivotX, y: pose.pivotY))
    }
}

extension EnvironmentValues {
    /// The chat's jump character while its theme has one and decoration is allowed; nil keeps the transcript's plain
    /// jump button.
    @Entry var jumpCharacter: JumpCharacterModel? = nil
}

/// VoiceOver's activation, while `JumpCharacterAccess.activates`.
private struct JumpActivation: ViewModifier {
    let activates: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if activates {
            content.accessibilityAddTraits(.isButton).accessibilityAction(.default) { action() }
        } else {
            content
        }
    }
}

/// The open row's characters, in the composer panel's space (its top-left; y down from the top edge). Drawn behind the
/// panel so it hides what each character hides at home.
struct ThemeRowView: View {
    let model: JumpCharacterModel

    var body: some View {
        if let row = model.row {
            ThemeRowLayers(model: model)
                .frame(width: row.layout.width, height: 0, alignment: .topLeading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .accessibilityIdentifier("chat.themeRow")
        }
    }
}

/// While a row a tap opened is up (`JumpCharacterModel.stickyRowOpen`) every touch on the screen is the row's, with nothing
/// drawn: on a slot it picks, anywhere else it only closes the row. Never let one through to the chat under it.
struct ThemeRowCatcher: View {
    let model: JumpCharacterModel
    @Environment(AppSettings.self) private var settings
    @AccessibilityFocusState private var focus: Int?

    var body: some View {
        if model.stickyRowOpen, let row = model.row {
            GeometryReader { proxy in
                let origin = proxy.frame(in: .global).origin
                ZStack(alignment: .topLeading) {
                    // VoiceOver: each theme its own button over its slot
                    ForEach(0..<row.layout.count, id: \.self) { i in
                        let f = row.layout.slotFrame(i)
                        Color.clear
                            .frame(width: f.width, height: f.height)
                            .position(x: f.midX - origin.x, y: f.midY - origin.y)
                            .accessibilityElement()
                            .accessibilityLabel(Text(verbatim: ThemeRowAccess.labels[i]))
                            .accessibilityAddTraits(i == row.start ? [.isButton, .isSelected] : [.isButton])
                            .accessibilityAction { finish { model.pickInRow(i, now: Date(), switcher: switcher) } }
                            .accessibilityFocused($focus, equals: i)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onEnded { value in
                    finish { model.stickyTouch(at: value.startLocation, now: Date(), switcher: switcher) }
                })
            }
            .ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) {
                finish {
                    model.closeStickyRow(now: Date(), switcher: switcher)
                    return .closed
                }
            }
            .accessibilityIdentifier("chat.themeRow.catcher")
            .onAppear {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
                focus = row.start
            }
        }
    }

    private var switcher: ThemeSwitcher { ThemeSwitcher(settings: settings) }

    /// The touch, with the theme's 0.2 s crossfade (the long press's preview); VoiceOver hears the close and the pick.
    private func finish(_ touch: () -> ThemeRowTouch) {
        let result = withAnimation(.easeInOut(duration: ThemeRowMotion.themeFade)) { touch() }
        guard result != .none else { return }
        var picked: String?
        if case .picked(let id) = result { picked = id.label }
        UIAccessibility.post(notification: .screenChanged, argument: picked)
    }
}

/// The hovered character's name over it and the pick's sparkles, in front of everything.
struct ThemeRowLabelView: View {
    let model: JumpCharacterModel
    @Environment(\.colorScheme) private var scheme
    @State private var labelSize = CGSize(width: 60, height: 24)

    var body: some View {
        if let row = model.row {
            TimelineView(.animation) { context in
                let t = model.rowTime(context.date)
                ZStack(alignment: .topLeading) {
                    if let label = row.label(at: t) {
                        let theme = Themes.shown[label.index], c = theme.tokens(for: scheme)
                        Text(verbatim: theme.id.label)
                            .font(theme.type.display?.font(size: 13, relativeTo: .caption) ?? .caption.bold())
                            .foregroundStyle(c.ink.color)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(c.surface.color, in: Capsule())
                            .overlay(Capsule().strokeBorder(c.panelEdge.color, lineWidth: 2))
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { labelSize = $0 }
                            .scaleEffect(label.scale, anchor: .bottom)
                            .opacity(label.opacity)
                            .offset(x: row.layout.labelX(label.index, labelWidth: labelSize.width),
                                    y: row.layout.labelBottom(label.index) - labelSize.height)
                            .accessibilityIdentifier("chat.themeRow.label")
                    }
                    if case .closing(let pick) = row.phase {
                        let accent = Themes.shown[pick].accentColor
                        ForEach(Array(row.sparkles(at: t).enumerated()), id: \.offset) { _, s in
                            Text(verbatim: s.glyph).font(.system(size: 13)).foregroundStyle(accent)
                                .scaleEffect(s.scale).opacity(s.opacity)
                                .offset(x: row.layout.x(pick) - 6 + s.dx, y: row.layout.rest(pick) - row.layout.size + s.dy)
                        }
                    }
                }
                .frame(width: row.layout.width, height: 0, alignment: .topLeading)
            }
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

#endif

/// Typing in the composer is activity: the resting character starts again (JumpCharacterModel.typed).
/// Reads the draft here, never in ChatView.body: a draft read there re-runs the chat screen on every key.
struct WakesOnTyping: ViewModifier {
    let viewModel: ChatViewModel
    let model: JumpCharacterModel
    func body(content: Content) -> some View {
        content.onChange(of: viewModel.prompt) { model.typed(now: Date()) }
    }
}
