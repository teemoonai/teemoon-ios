//
//  KeyPageControls.swift
//  teemoon
//
//  The system's paste button in the app's colours, and what a screen with a key on it reads to know whether it may show it.
//

import Observation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How often a scene stopped being active. A sheet's `scenePhase` may not say so; the notification does, before the system
/// takes its picture.
@Observable
@MainActor
final class KeyDepartures {
    static let shared = KeyDepartures()
    #if os(macOS)
    static let leaving = NSApplication.willResignActiveNotification
    #else
    static let leaving = UIScene.willDeactivateNotification
    #endif

    private(set) var count = 0

    init(center: NotificationCenter = .default) {
        center.addObserver(forName: Self.leaving, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.left() }
        }
    }

    func left() { count += 1 }
}

/// The state `KeyReveal` is asked with, read in the body that draws the key:
/// `@ReadsKeyScreen private var keyScreen`, then `reveal.shows(on: keyScreen)`.
@propertyWrapper
struct ReadsKeyScreen: DynamicProperty {
    @Environment(\.scenePhase) private var scenePhase
    #if !os(macOS)
    @Environment(\.isSceneCaptured) private var isCaptured
    #else
    private let isCaptured = false
    #endif
    @State private var memory = KeyScreenMemory()

    init() {}

    @MainActor var wrappedValue: KeyScreen {
        memory.screen(isActive: Self.isActive(scenePhase), isCaptured: isCaptured, left: KeyDepartures.shared.count)
    }

    /// `.inactive` is the app switcher's picture: never read "not in the background" as in front.
    static func isActive(_ phase: ScenePhase) -> Bool { phase == .active }
}

#if os(iOS)
/// "Paste", drawn and worded by the system: the app gets the text of that one tap and no keyboard is involved. Its words
/// can't be set, its colours can: the accent pair, which every theme keeps readable (the system wants contrast).
struct KeyPasteButton: UIViewRepresentable {
    let paste: KeyPasteCard
    var identifier = "addKeys.paste"
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    /// The control keeps the colours it is made with: whoever draws the button gives it this as its identity, so another theme
    /// or appearance makes a new one.
    struct Look: Hashable {
        let theme: ThemeID
        let dark: Bool
    }

    /// Plain colours of this appearance, never ones that follow the traits: the control reads them once, on its way into the
    /// window, and one made again in dark came up in light's (filmed 2026-12-26: a near-white button).
    static func colours(_ theme: ThemeTokens, dark: Bool) -> (ink: UIColor, fill: UIColor) {
        let tokens = theme.tokens(dark: dark)
        return (tokens.onAccent.uiColor, tokens.accentFill.uiColor)
    }

    func makeUIView(context: Context) -> KeyPasteHost {
        let colours = Self.colours(theme, dark: colorScheme == .dark)
        let host = KeyPasteHost(ink: colours.ink, fill: colours.fill)
        host.control.accessibilityIdentifier = identifier
        return host
    }

    func updateUIView(_ view: KeyPasteHost, context: Context) {
        view.onPaste = { [weak paste] in paste?.paste($0) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KeyPasteHost, context: Context) -> CGSize? {
        // As wide as the card gives it, and as tall as its word needs at this text size.
        let own = uiView.measured()
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? own.width
        return CGSize(width: max(width, 0), height: max(own.height, 48))
    }
}

/// Takes the paste for the control inside it, and hands what the tap brought to the page: the list may drop this view while the
/// text is still on its way.
final class KeyPasteHost: UIView {
    let control: UIPasteControl
    private var lastMeasured: CGSize = .zero
    var onPaste: (([NSItemProvider]) -> Void)?

    init(ink: UIColor, fill: UIColor) {
        let look = UIPasteControl.Configuration()
        look.displayMode = .labelOnly
        look.cornerStyle = .capsule
        look.baseForegroundColor = ink
        look.baseBackgroundColor = fill
        control = UIPasteControl(configuration: look)
        super.init(frame: .zero)
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.plainText.identifier])
        control.target = self
        control.accessibilityIdentifier = "addKeys.paste"
        control.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        control.frame = bounds
        addSubview(control)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (host: KeyPasteHost, _: UITraitCollection) in
            host.invalidateIntrinsicContentSize()
        }
    }

    /// The control's own size, and never less than its word needs: mounted again, it answers 0 until it has been laid out
    /// (filmed 2026-12-26, a button 0 pt wide).
    func measured() -> CGSize {
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let word = (Self.word as NSString).size(withAttributes: [.font: font])
        let said = [control.sizeThatFits(UIView.layoutFittingExpandedSize), control.intrinsicContentSize]
        func most(_ length: KeyPath<CGSize, CGFloat>, atLeast least: CGFloat) -> CGFloat {
            said.map { $0[keyPath: length] }.filter { $0 < 2_000 }.reduce(least, max).rounded(.up)
        }
        lastMeasured = CGSize(width: most(\.width, atLeast: word.width + 28), height: most(\.height, atLeast: word.height + 14))
        return lastMeasured
    }

    /// The word the system writes on it, as the system writes it.
    private static let word = Bundle(for: UIView.self).localizedString(forKey: "Paste", value: "Paste", table: nil)

    override func layoutSubviews() {
        super.layoutSubviews()
        let before = lastMeasured
        if before != .zero, measured() != before { invalidateIntrinsicContentSize() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { invalidateIntrinsicContentSize() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        itemProviders.contains { !KeyPasteReading.sources($0).isEmpty }
    }

    override func paste(itemProviders: [NSItemProvider]) { onPaste?(itemProviders) }
}
#else
struct KeyPasteButton: View {
    let paste: KeyPasteCard
    var identifier = "addKeys.paste"

    var body: some View {
        PasteButton(payloadType: String.self) { paste.arrived($0.joined(separator: "\n")) }
            .accessibilityIdentifier(identifier)
    }
}
#endif

/// One tap's text, however late. A provider hands its text over when it has it: a text copied on another device is still on
/// its way, and an ask can come back empty or with an error. So the providers are kept, every plain-text form they have is
/// asked for, and one that answers nothing is asked again, until `limits.total`.
/// Only the providers of the tap: never UIPasteboard, which would ask the user whether the app may paste.
/// Never judge this with a late text on the simulator's clipboard (measured 2026-12-26): the clipboard is replaced as the text
/// lands, the tap's providers then answer "no longer available" to every form asked for, and a text view as the button's target
/// or the message box gets nothing either. Hand a late provider to `KeyPasteHost` instead (aLatePasteIsWaitedFor).
@MainActor
final class KeyPasteReading {
    struct Limits {
        var total: Duration = .seconds(15)
        var between: Duration = .milliseconds(500)
    }

    /// A form of the text: the provider's string, or the data of one plain-text type it has.
    enum Source: Equatable, Sendable {
        case string
        case data(type: String)
    }

    /// Held until the end: with them goes what they are still fetching.
    private var providers: [NSItemProvider]
    private let provider: NSItemProvider
    private let limits: Limits
    private var onEnd: ((String?) -> Void)?
    private var loads: [Progress] = []
    private var waits: [Task<Void, Never>] = []

    /// nil: none of them has any text.
    init?(_ providers: [NSItemProvider], limits: Limits) {
        guard let provider = providers.first(where: { !Self.sources($0).isEmpty }) else { return nil }
        self.providers = providers
        self.provider = provider
        self.limits = limits
    }

    nonisolated static func sources(_ provider: NSItemProvider) -> [Source] {
        let types = provider.registeredTypeIdentifiers.filter { UTType($0)?.conforms(to: .plainText) == true }
        return (provider.canLoadObject(ofClass: NSString.self) ? [.string] : []) + types.map { .data(type: $0) }
    }

    /// `onEnd` once, with the text or nil; never after `stop`.
    func start(onEnd: @escaping (String?) -> Void) {
        self.onEnd = onEnd
        let total = limits.total
        waits.append(Task { [weak self] in
            try? await Task.sleep(for: total)
            if !Task.isCancelled { self?.end(nil) }
        })
        for source in Self.sources(provider) { ask(source) }
    }

    func stop() {
        onEnd = nil
        for load in loads { load.cancel() }
        for wait in waits { wait.cancel() }
        loads = []
        waits = []
        providers = []
    }

    private func end(_ text: String?) {
        guard let onEnd else { return }
        stop()
        onEnd(text)
    }

    private func ask(_ source: Source) {
        let answer: @Sendable (String?) -> Void = { [weak self] text in
            Task { @MainActor in self?.answered(source, text) }
        }
        switch source {
        case .string:
            loads.append(provider.loadObject(ofClass: NSString.self) { text, _ in answer(text as? String) })
        case .data(let type):
            loads.append(provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                answer(data.flatMap { Self.text($0, type: type) })
            })
        }
    }

    private func answered(_ source: Source, _ text: String?) {
        guard onEnd != nil else { return }
        // Spaces alone are an answer: there is nothing more to come.
        if let text, !text.isEmpty { return end(text) }
        loads.removeAll { $0.isFinished || $0.isCancelled }
        let between = limits.between
        waits.append(Task { [weak self] in
            try? await Task.sleep(for: between)
            if !Task.isCancelled, let self, self.onEnd != nil { self.ask(source) }
        })
    }

    nonisolated static func text(_ data: Data, type: String) -> String? {
        let wide = type.contains("utf16")
        return String(data: data, encoding: wide ? .utf16 : .utf8) ?? String(data: data, encoding: wide ? .utf8 : .utf16)
    }
}
