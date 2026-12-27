//
//  KeyPasteCard.swift
//  teemoon
//
//  "autodetect keys": the card with one paste, the same on places & keys and on "add cloud key" (the maintainer, 2026-12-26).
//  What was found opens as a page over the one the card is on (AddKeysView). The pasted text is read here and dropped: only
//  the found keys and the widths of the rest are handed over, once, and never as a navigation value.
//

import SwiftUI

/// One page's paste. The page holds it, not the card: a list drops a row that scrolls away, and the text of a tap may still
/// be on its way then.
@Observable
@MainActor
final class KeyPasteCard {
    enum Phase: Equatable { case ready, reading, nothingArrived, noKeysFound }

    private(set) var phase = Phase.ready
    /// The page with what was found is up.
    var showsFound = false {
        didSet { if !showsFound { found = nil } }
    }
    @ObservationIgnored private var found: KeyPaste.Layout?
    @ObservationIgnored private var savedKeys = false
    /// A leave ended a paste that was still on its way.
    @ObservationIgnored private var cutOff = false
    @ObservationIgnored private var reading: KeyPasteReading?
    /// Bumped by every paste and when the page goes: what lands for an earlier one is nobody's.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private let limits: KeyPasteReading.Limits
    /// Beside a field that knows whose key it takes: the text goes there as it is, and no page opens.
    @ObservationIgnored private let handsTextOn: Bool
    @ObservationIgnored private var text: String?
    /// Goes up with every text to hand on.
    private(set) var landed = 0

    init(limits: KeyPasteReading.Limits = .init(), handsTextOn: Bool = false) {
        self.limits = limits
        self.handsTextOn = handsTextOn
    }

    /// Above this many characters the paste is read off the main thread, so a very long one never freezes the page.
    static let readOffMainAbove = 4_000

    /// A tap on "paste": its text may come late, or not at all.
    func paste(_ providers: [NSItemProvider]) {
        stop()
        cutOff = false
        guard let reading = KeyPasteReading(providers, limits: limits) else { return arrived(nil) }
        self.reading = reading
        phase = .reading
        reading.start { [weak self] text in self?.arrived(text) }
    }

    /// The text of the tap; nil when none came.
    func arrived(_ text: String?) {
        stop()
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .nothingArrived
            return
        }
        if handsTextOn {
            phase = .ready
            self.text = text
            landed += 1
            return
        }
        guard text.count > Self.readOffMainAbove else { return show(KeyPaste.redact(text)) }
        phase = .reading
        let asked = visit
        Task { [weak self] in
            let drawing = await Task.detached(priority: .userInitiated) { KeyPaste.redact(text) }.value
            guard let self, self.visit == asked else { return }
            self.show(drawing)
        }
    }

    /// What was found, once: the page it opens is its only holder.
    func takeFound() -> KeyPaste.Layout? {
        defer { found = nil }
        return found
    }

    /// The text for the field, once.
    func takeText() -> String? {
        defer { text = nil }
        return text
    }

    /// The field has other text now: what is still on its way must not replace it, and there is nothing to say about it.
    func fieldChanged() {
        leave()
        cutOff = false
    }

    /// The user is leaving the page, by a row, a question, a close or a swipe: called in that action itself. A text still on its
    /// way is nobody's, and one that landed in the same moment opens nothing.
    func leave() {
        if phase == .reading { cutOff = true }
        stop()
        phase = .ready
        text = nil
        showsFound = false
    }

    /// The page is going. The page with what was found, coming over it, is no leaving.
    func pageGoes() { if !showsFound { leave() } }

    /// The page is in front again: a drag that was let go, a page over it closed, a question answered. The paste its going ended
    /// is not dropped in silence.
    func pageIsBack() {
        guard cutOff else { return }
        cutOff = false
        phase = .nothingArrived
    }

    /// While a text is on its way a long press opens no menu: a page would come up under it.
    var allowsMenus: Bool { phase != .reading }

    /// The found page saved a key, a new setup or not.
    func saved() { savedKeys = true }

    /// Once, when the page with the card is back.
    func takeSaved() -> Bool {
        defer { savedKeys = false }
        return savedKeys
    }

    private func show(_ drawing: KeyPaste.Layout) {
        guard !drawing.result.found.isEmpty else {
            phase = .noKeysFound
            return
        }
        phase = .ready
        savedKeys = false
        found = drawing
        showsFound = true
    }

    private func stop() {
        visit += 1
        reading?.stop()
        reading = nil
    }
}

extension KeyPasteCard.Phase {
    /// What the card says under its button.
    var said: (title: String, caption: String)? {
        switch self {
        case .ready, .reading: nil
        case .nothingArrived: (KeyAddCopy.nothingArrived, KeyAddCopy.nothingArrivedBody)
        case .noKeysFound: (KeyAddCopy.noKeysFound, KeyAddCopy.noKeysFoundBody)
        }
    }
}

/// The card, as a section of the page's form.
struct KeyPasteSection: View {
    let paste: KeyPasteCard
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(KeyAddCopy.autodetectBody).font(.subheadline).foregroundStyle(theme.color(\.ink2))
                    .fixedSize(horizontal: false, vertical: true)
                KeyPasteTap(paste: paste)
                if let said = paste.phase.said {
                    TwoLineLabel(title: said.title, caption: said.caption)
                        .accessibilityIdentifier(paste.phase == .noKeysFound ? "addKeys.none" : "addKeys.nothingArrived")
                        .transition(.opacity)
                }
            }
            .padding(.vertical, 6)
            .animation(reduceMotion ? nil : .snappy, value: paste.phase)
        } header: {
            Text(KeyAddCopy.autodetectTitle).listSectionHeader()
        } footer: {
            FormNote { Text(KeyAddCopy.autodetectNote) }.textCase(nil)
        }
    }
}

/// The system's paste button, dimmed with a spinner while the text is on its way.
private struct KeyPasteTap: View {
    let paste: KeyPasteCard
    var identifier = "addKeys"
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        button
            .opacity(paste.phase == .reading ? 0.35 : 1)
            .allowsHitTesting(paste.phase != .reading)
            .overlay {
                if paste.phase == .reading { ProgressView().accessibilityIdentifier("\(identifier).reading") }
            }
    }

    private var button: some View {
        #if os(iOS)
        KeyPasteButton(paste: paste, identifier: "\(identifier).paste").id(KeyPasteButton.Look(theme: theme.id, dark: colorScheme == .dark))
        #else
        KeyPasteButton(paste: paste, identifier: "\(identifier).paste")
        #endif
    }
}

/// The same button beside a key's field, as wide as its word. `paste` hands its text on (`handsTextOn`); a paste ends when the
/// button goes, and that is said when it is back.
struct KeyPasteBeside: View {
    let paste: KeyPasteCard
    /// The place it is in, first in its identifiers: "keyFix" makes "keyFix.paste".
    let identifier: String
    let takes: (String) -> Void

    var body: some View {
        KeyPasteTap(paste: paste, identifier: identifier)
            .fixedSize()
            .onChange(of: paste.landed) { if let text = paste.takeText() { takes(text) } }
            .onAppear { paste.pageIsBack() }
            .onDisappear { paste.leave() }
    }
}

/// What a tap beside a field came to, under its row: "nothing arrived", or nothing.
struct KeyPasteSaid: View {
    let paste: KeyPasteCard
    let identifier: String

    var body: some View {
        if let said = paste.phase.said {
            TwoLineLabel(title: said.title, caption: said.caption)
                .accessibilityIdentifier("\(identifier).nothingArrived")
                .onAppear { AccessibilityNotification.Announcement("\(said.title). \(said.caption)").post() }
        }
    }
}

private struct PushesFoundKeys: ViewModifier {
    @Bindable var paste: KeyPasteCard
    let otherPageIsUp: Bool
    @Environment(\.keyPasteDoor) private var door

    func body(content: Content) -> some View {
        content
            .onAppear { door?.paste = paste }
            #if !os(macOS)
            .background { AsThePageGoes(goes: { paste.pageGoes() }, isBack: { paste.pageIsBack() }).accessibilityHidden(true) }
            #endif
            .onDisappear { paste.pageGoes() }
            .pushedPage(isPresented: $paste.showsFound) { AddKeysView(paste: paste) }
            // Behind the actions, which call `leave` themselves.
            .onChange(of: otherPageIsUp) { _, isUp in if isUp { paste.leave() } else { paste.pageIsBack() } }
            .onChange(of: paste.phase) { _, phase in
                if let said = phase.said { AccessibilityNotification.Announcement("\(said.title). \(said.caption)").post() }
            }
    }
}

#if !os(macOS)
/// Says that the page is going as it starts to: back, a swipe back, the sheet swiped down or closed. `onDisappear` comes only
/// once it has gone. And that it is in front again, after a drag that was let go too.
private struct AsThePageGoes: UIViewControllerRepresentable {
    let goes: () -> Void
    let isBack: () -> Void

    final class Watch: UIViewController {
        var goes: (() -> Void)?
        var isBack: (() -> Void)?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            goes?()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isBack?()
        }
    }

    func makeUIViewController(context: Context) -> Watch { Watch() }
    func updateUIViewController(_ watch: Watch, context: Context) {
        watch.goes = goes
        watch.isBack = isBack
    }
}
#endif

/// For a close button outside the page with the card: in two columns, settings' own stands beside it.
@MainActor
final class KeyPasteDoor {
    weak var paste: KeyPasteCard?
    func closes() { paste?.leave() }
}

extension EnvironmentValues {
    @Entry var keyPasteDoor: KeyPasteDoor? = nil
}

extension View {
    /// On the page that has the card: opens what a paste found, and ends a paste when the page is left. `otherPageIsUp`: the
    /// page has opened one of its own.
    /// nil: this page has no card, for good.
    @ViewBuilder
    func pushesFoundKeys(_ paste: KeyPasteCard?, otherPageIsUp: Bool) -> some View {
        if let paste { modifier(PushesFoundKeys(paste: paste, otherPageIsUp: otherPageIsUp)) } else { self }
    }
}
