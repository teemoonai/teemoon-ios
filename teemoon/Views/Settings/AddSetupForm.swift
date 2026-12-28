//
//  AddSetupForm.swift
//  teemoon
//
//  The three add forms: a provider's key, a computer, a custom server. One question each, the rest under "advanced".
//  Where a key goes and the http warning are never under "advanced". Layout over AddEditProviderModel; copy is
//  SetupCopy. The edit form is ProviderConnectionSection.
//

import SwiftUI

struct AddSetupForm: View {
    @Bindable var form: AddEditProviderModel
    var endpointFocused: FocusState<Bool>.Binding
    let onSave: () -> Void
    let downloads: [OllamaDownloadCenter.Download]
    let onCancelDownload: (OllamaDownloadCenter.Download) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        switch form.layout {
        case .key: keySections
        case .computer: computerSections
        case .custom: customSections
        case .edit: EmptyView()
        }
    }

    // MARK: - A provider's key

    @ViewBuilder private var keySections: some View {
        Section {
            KeyFieldRow(form: form, placeholder: SetupCopy.keyPlaceholder, onSave: onSave)
            KeyVerdictRows(form: form, onSave: onSave)
            KeyPageLink(form: form)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                KeyFooter(form: form)
                // The address is under "advanced"; what it means for the key is not.
                if form.scheme == .http {
                    FormNote { Text(SetupCopy.httpWarning) }.accessibilityIdentifier("setup.httpWarning")
                }
            }
        }
        if form.fixedModelID == nil {
            Section {
                Button { Task { await form.openModelBrowser() } } label: {
                    HStack {
                        TwoLineLabel(title: form.startingModelName, caption: SetupCopy.startingModel)
                        Spacer(minLength: 8)
                        if form.conn == .testing, !form.checkingKeyForSave {
                            ProgressView().controlSize(.small)
                        } else if !form.probeBlockedOnMissingKey {
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                .foregroundStyle(theme.color(\.ink3)).accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(form.probeBlockedOnMissingKey || form.conn == .testing)
                .accessibilityIdentifier("setup.model")
            } footer: {
                if form.probeBlockedOnMissingKey {
                    FormNote { Text(SetupCopy.modelsNeedKey) }
                } else if let line = form.modelListFailure {
                    Text(line).foregroundStyle(theme.color(\.warning)).accessibilityIdentifier("setup.modelListFailure")
                }
            }
        }
        AdvancedSection(summary: "label, address", note: SetupCopy.addressNote(form.providerName)) {
            LabelField(form: form)
            // Wraps to as many lines as it needs: an address a key goes to is never cut.
            VStack(alignment: .leading, spacing: 2) {
                TextField(SetupCopy.address, text: $form.fullAddress, axis: .vertical)
                    .modifier(AddressTyping())
                    .focused(endpointFocused)
                    .accessibilityIdentifier("setup.address")
                Text(SetupCopy.address).font(.footnote).foregroundStyle(theme.color(\.ink2)).accessibilityHidden(true)
            }
        }
    }

    // MARK: - A computer

    @ViewBuilder private var computerSections: some View {
        Section {
            Picker(ComputerSetupCopy.engineQuestion,
                   selection: Binding(get: { form.engine },
                                      set: { picked in withAnimation(.snappy) { form.pickEngine(picked) } })) {
                ForEach(ComputerEngine.allCases) { Text($0.label).tag($0) }
            }
            .tint(theme.color(\.ink2))
            .accessibilityIdentifier("provider.engine")
            .sensoryFeedback(.selection, trigger: form.engine)
            AddressRow(form: form, conn: form.shownConn, endpointFocused: endpointFocused)
            EndpointSuggestionRows(form: form, focused: endpointFocused.wrappedValue)
            AddressFailureRow(form: form)
            // Here, not beside the key under "advanced": there the message and its buttons were below the fold.
            KeyVerdictRows(form: form, onSave: onSave)
        } footer: {
            FormNote {
                if let line = form.connectedLine { Text(line).accessibilityIdentifier("setup.connected") }
                if !form.apiKey.isEmpty, !form.keyDestinationHost.isEmpty {
                    Text(form.keyFooter).accessibilityIdentifier("provider.keyTrust")
                }
                if form.scheme == .http { Text(SetupCopy.httpWarning) }
            }
        }
        modelSection
        AdvancedSection(summary: "label, https, api key", note: nil, opens: form.computerNeedsKey || form.keyRejected) {
            LabelField(form: form)
            Toggle(SetupCopy.useHTTPS, isOn: Binding(get: { form.scheme == .https },
                                                     set: { form.pickScheme($0 ? .https : .http) }))
                .tint(theme.color(\.accentFill))
                .accessibilityIdentifier("setup.https")
            KeyFieldRow(form: form, placeholder: SetupCopy.apiKey, caption: form.computerNeedsKey ? nil : SetupCopy.optional,
                        onSave: onSave)
        }
    }

    // MARK: - A custom server

    @ViewBuilder private var customSections: some View {
        Section {
            AddressRow(form: form, conn: form.shownConn, endpointFocused: endpointFocused, caption: SetupCopy.address, connectInline: false)
            EndpointSuggestionRows(form: form, focused: endpointFocused.wrappedValue)
            KeyFieldRow(form: form, placeholder: SetupCopy.keyPlaceholder, caption: SetupCopy.customKeyNote, onSave: onSave)
            KeyVerdictRows(form: form, onSave: onSave)
            ConnectRow(form: form, conn: form.shownConn)
            AddressFailureRow(form: form)
        } footer: {
            FormNote {
                if let line = form.connectedLine {
                    Text(line).accessibilityIdentifier("setup.connected")
                } else {
                    Text(SetupCopy.customNote)
                }
                if !form.keyDestinationHost.isEmpty {
                    Text(form.keyFooter).accessibilityIdentifier("provider.keyTrust")
                }
                if form.scheme == .http { Text(SetupCopy.httpWarning) }
            }
        }
        modelSection
        AdvancedSection(summary: "label, http, api", note: nil) {
            LabelField(form: form)
            Toggle(SetupCopy.useHTTP, isOn: Binding(get: { form.scheme == .http },
                                                    set: { form.pickScheme($0 ? .http : .https) }))
                .tint(theme.color(\.accentFill))
                .accessibilityIdentifier("setup.http")
            if form.showsAPIChoice { APIChoiceRow(form: form) }
        }
    }

    @ViewBuilder private var modelSection: some View {
        if form.typesModelName {
            Section {
                TextField(SetupCopy.modelName, text: $form.model)
                    .modifier(AddressTyping())
                    .accessibilityIdentifier("setup.modelName")
            } header: {
                Text("model")
            } footer: {
                FormNote { Text(SetupCopy.typeModel) }
            }
        } else if form.conn == .connected || !downloads.isEmpty {
            ProviderModelSection(form: form, downloads: downloads, onCancelDownload: onCancelDownload)
        }
    }
}

// MARK: - Rows

/// The small grey lines under a card.
struct FormNote<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .font(.footnote)
            .foregroundStyle(theme.color(\.ink2))
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// The line under a row starts at the row's edge, not at the last text in it.
    func fullRowSeparator() -> some View { alignmentGuide(.listRowSeparatorLeading) { _ in 0 } }
}

/// A title with its small caption, the shape of every row in these forms.
struct TwoLineLabel: View {
    let title: String
    let caption: String
    /// The title is something to do, in the ink of "connect" and "get a key".
    var isAction = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(theme.color(isAction ? \.accentText : \.ink)).fixedSize(horizontal: false, vertical: true)
            // Copy, as written: "API" keeps its capitals.
            Text(caption).font(.footnote).foregroundStyle(theme.color(\.ink2)).fixedSize(horizontal: false, vertical: true).textCase(nil)
        }
        .textCase(.lowercase)
        .accessibilityElement(children: .combine)
    }
}

/// A small neutral button inside a row: connect, try again. `selected`: the chosen one of two.
struct RowPill: View {
    let title: String
    var selected = false
    /// Outlined as the suggested answer.
    var suggested = false
    /// Where it has the line to itself: words too long for one line take more, instead of pushing the page past the screen.
    /// Never beside a field or a text: there it would be squeezed and break inside a word.
    var wraps = false
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    /// A capsule's ends would cut into the corners of several lines.
    private var shape: RowPillShape { RowPillShape(radius: wraps && typeSize.isAccessibilitySize ? 24 : nil) }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.color(selected ? \.onAccent : \.ink).opacity(isEnabled ? 1 : 0.4))
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: !wraps, vertical: true)
                .padding(.vertical, 6).padding(.horizontal, 12)
                .background(shape.fill(theme.color(selected ? \.accentFill : \.fill)))
                .contentShape(shape)
                .overlay { if suggested { shape.strokeBorder(theme.color(\.ink), lineWidth: 1.5) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A capsule, or with `radius` a rounded rectangle.
struct RowPillShape: InsettableShape {
    var radius: CGFloat?
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: inset, dy: inset)
        guard let radius else { return Capsule().path(in: box) }
        return RoundedRectangle(cornerRadius: max(0, radius - inset), style: .continuous).path(in: box)
    }

    func inset(by amount: CGFloat) -> RowPillShape { RowPillShape(radius: radius, inset: inset + amount) }
}

/// The key: dots while it is typed, "sk-9f2…c81a" once it is there, all of it behind the eye.
struct KeyFieldRow: View {
    @Bindable var form: AddEditProviderModel
    let placeholder: String
    var caption: String?
    /// The edit form keeps its copy button.
    var showsCopy = false
    let onSave: () -> Void
    @FocusState private var focused: Bool
    @State private var reveal = KeyReveal()
    @State private var paste = KeyPasteCard(handsTextOn: true)
    @ReadsKeyScreen private var keyScreen
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var shown: Bool { reveal.shows(on: keyScreen) }
    private var masked: Bool { !form.apiKey.isEmpty && !shown && !focused }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // At the accessibility sizes the buttons get their own line, as on the key card at send (KeyFixCard).
            let row = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            row {
                VStack(alignment: .leading, spacing: 2) {
                    field
                    if let caption {
                        Text(caption).font(.footnote).foregroundStyle(theme.color(\.ink2)).textCase(.lowercase)
                    }
                }
                HStack(spacing: 10) { buttons }
            }
            KeyPasteSaid(paste: paste, identifier: "provider")
        }
        // The refusal lands on this row: one shake, and its words in the row below. Reduce Motion: no shake.
        .fullRowSeparator()
        // Scrolled off and back it is masked again.
        .onDisappear { reveal.hideAll() }
        .modifier(ShakeEffect(animatableData: reduceMotion ? 0 : CGFloat(form.keyRejections)))
        .animation(.linear(duration: 0.4), value: form.keyRejections)
        .onChange(of: form.keyFocusRequest) { _, _ in focused = true }
        // The answer lands under this row: the keyboard goes, and the masked key shows which one was asked about.
        .onChange(of: form.checkingKeyForSave) { _, checking in
            if checking {
                focused = false
                paste.fieldChanged()
            }
        }
        .onChange(of: form.apiKey) { paste.fieldChanged() }
    }

    @ViewBuilder private var buttons: some View {
        if !form.apiKey.isEmpty {
            if showsCopy {
                icon(form.apiKeyCopied ? "checkmark" : "square.on.square", "copy the key") { form.copyKey() }
            }
            icon(shown ? "eye.slash" : "eye", shown ? "hide the key" : "show the key") {
                reveal.toggle(on: keyScreen)
            }
            .accessibilityIdentifier("provider.showKey")
        }
        KeyPasteBeside(paste: paste, identifier: "provider") { text in
            form.paste(text)
            focused = false
        }
    }

    private var prompt: Text { Text(placeholder).foregroundStyle(theme.color(\.placeholder)) }

    private var field: some View {
        ZStack(alignment: .leading) {
            Group {
                if shown {
                    TextField(text: $form.apiKey, prompt: prompt, axis: .vertical) { Text(SetupCopy.apiKey) }
                        .lineLimit(1...4)
                        .textContentType(.none)
                } else {
                    // `.oneTimeCode`: a SecureField otherwise offers to save the key as a login password.
                    SecureField(text: $form.apiKey, prompt: prompt) { Text(SetupCopy.apiKey) }
                        .textContentType(.oneTimeCode)
                        .foregroundStyle(masked ? Color.clear : theme.color(\.ink))
                }
            }
            .autocorrectionDisabled()
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.asciiCapable)
            #endif
            .focused($focused)
            .submitLabel(.done)
            .onSubmit(onSave)
            .accessibilityIdentifier("provider.keyField")
            if masked {
                Text(KeyMask.text(form.apiKey))
                    .foregroundStyle(theme.color(\.ink))
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(theme.color(\.ink))
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// One message under the key: refused, or not reached. Tips open under it one by one.
struct KeyVerdictRows: View {
    let form: AddEditProviderModel
    let onSave: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // First: it is about the text of this moment, a refusal about the key still in the field.
        if let error = form.keyFieldError {
            ProblemRow(title: error, tips: [], tint: theme.color(\.red))
                .accessibilityIdentifier("provider.keyFieldError")
        } else if form.keyRejected {
            ProblemRow(title: SetupCopy.rejected(form.providerName), tips: form.rejectedTips,
                       tint: theme.color(\.red))
                .accessibilityIdentifier("provider.keyFieldError")
        } else if form.keyUnchecked {
            ProblemRow(title: SetupCopy.couldNotCheck(form.providerName), tips: [SetupCopy.couldNotCheckBody],
                       tint: theme.color(\.warning), titleInInk: true)
                .accessibilityIdentifier("provider.keyUnchecked")
            // Side by side, the two run off both edges of the smallest phone at the largest text.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                RowPill(title: SetupCopy.tryAgain, action: onSave)
                    .accessibilityIdentifier("provider.checkAgain")
                RowPill(title: SetupCopy.saveUnchecked) { form.skipsKeyCheck = true; onSave() }
                    .accessibilityIdentifier("provider.saveUnchecked")
            }
            .disabled(form.saveButton != .save)
        }
    }
}

/// A problem and what to check, in the row under the field it is about. The tips rise in one by one; under Reduce
/// Motion they are simply there.
struct ProblemRow: View {
    let title: String
    let tips: [String]
    let tint: Color
    var titleInInk = false
    @State private var shown = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(titleInInk ? theme.color(\.ink) : tint)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(tips.enumerated()), id: \.offset) { index, tip in
                    Text(tip)
                        .font(.footnote)
                        .foregroundStyle(theme.color(\.ink2))
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(shown || reduceMotion ? 1 : 0)
                        .offset(y: shown || reduceMotion ? 0 : 6)
                        .animation(.smooth.delay(0.12 + Double(index) * 0.09), value: shown)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .onAppear { shown = true }
        .transition(.opacity)
    }
}

/// "get a near.ai key", the card's one link.
struct KeyPageLink: View {
    let form: AddEditProviderModel
    @Environment(\.theme) private var theme

    var body: some View {
        if let url = form.providerConsoleURL {
            Link(destination: url) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.color(\.ink))
                    Text(SetupCopy.getKey(form.providerName)).foregroundStyle(theme.color(\.accentText))
                }
            }
            .accessibilityIdentifier("provider.getKey")
        }
    }
}

/// Where the key is kept and the one host it goes to; an honest line where no check can prove it.
///
/// Plain strings, read off the form by the section that owns the footer: a footer that read the form itself was not
/// always redrawn, and went on saying "stored" under a key the row above said could not be checked (seen 2 runs in 3).
struct KeyFooter: View {
    let text: String
    let notChecked: String?

    init(form: AddEditProviderModel) {
        text = form.keyFooter
        notChecked = form.notCheckedLine
    }

    var body: some View {
        FormNote {
            Text(text).accessibilityIdentifier("provider.keyTrust")
            if let notChecked { Text(notChecked).accessibilityIdentifier("provider.notChecked") }
        }
    }
}

struct LabelField: View {
    @Bindable var form: AddEditProviderModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(SetupCopy.label, text: $form.name)
                .textCase(.lowercase)
                .autocorrectionDisabled()
                .accessibilityIdentifier("setup.label")
            // An empty field already says "label".
            if !form.name.isEmpty {
                Text(SetupCopy.label).font(.footnote).foregroundStyle(theme.color(\.ink2)).accessibilityHidden(true)
            }
        }
    }
}

/// The address with the engine's port in grey behind it: the port shown is the port asked and saved.
struct AddressRow: View {
    @Bindable var form: AddEditProviderModel
    /// Handed down, not read off `form`: a fast answer while the keyboard and the sheet were moving reached the form but
    /// not this row, which stayed on "connecting" (1 connect in 5).
    let conn: AddEditProviderModel.ConnState
    var endpointFocused: FocusState<Bool>.Binding
    var caption: String?
    var connectInline = true
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // One field in either layout, chosen by text size alone: ViewThatFits swapped it for another one after the first
        // character, and the keyboard went with it.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            address
            if connectInline { ConnectControl(form: form, conn: conn) }
        }
        .fullRowSeparator()
        .animation(reduceMotion ? nil : .snappy, value: conn)
        .onChange(of: conn) { old, new in form.announceConnection(from: old, to: new) }
        .sensoryFeedback(trigger: conn) { old, new in
            FirstRunMotion.probeHaptic(from: old, to: new, asked: form.lastProbeWasAsked)?.feedback
        }
    }

    private var address: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                // The typed text sizes the field, so the port sits right behind it and a long address scrolls inside.
                Text(verbatim: form.impliedPort == nil ? " " : form.endpointHost)
                    .lineLimit(1)
                    .padding(.trailing, 3)
                    .hidden()
                    .frame(maxWidth: form.impliedPort == nil ? .infinity : nil, alignment: .leading)
                    .overlay { hostField }
                if let port = form.impliedPort {
                    Text(verbatim: ":\(port)")
                        .monospacedDigit()
                        .foregroundStyle(theme.color(\.ink2))
                        .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(port)))
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("port \(port)")
                        .accessibilityIdentifier("setup.port")
                    Spacer(minLength: 0)
                }
            }
            if let caption {
                Text(caption).font(.footnote).foregroundStyle(theme.color(\.ink2)).accessibilityHidden(true)
            }
        }
        .frame(minWidth: 150, alignment: .leading)
    }

    private var hostField: some View {
        TextField(text: $form.endpointHost,
                  prompt: Text(form.endpointPlaceholder).foregroundStyle(theme.color(\.placeholder))) { Text(SetupCopy.address) }
            .modifier(AddressTyping())
            .focused(endpointFocused)
            .submitLabel(.go)
            .onSubmit { Task { await form.connect() } }
            .onChange(of: form.endpointHost) { _, new in form.endpointEdited(new) }
            .accessibilityIdentifier("setup.host")
    }
}

/// "connect", then a pulse while the address is asked, then a check in its place.
struct ConnectControl: View {
    let form: AddEditProviderModel
    let conn: AddEditProviderModel.ConnState
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let edge: Alignment = typeSize.isAccessibilitySize ? .leading : .trailing
        ZStack(alignment: edge) {
            if conn == .testing {
                AskingPulse().transition(.identity)
            } else if conn == .connected {
                DrawnCheckmark().foregroundStyle(theme.color(\.ok)).font(.title3)
                    .accessibilityLabel("connected")
            } else {
                RowPill(title: SetupCopy.connect) { Task { await form.connect() } }
                    .disabled(!form.canConnect)
                    .accessibilityIdentifier("setup.connect")
            }
        }
        .frame(minWidth: 72, minHeight: 30, alignment: edge)
    }
}

/// The pulse while an address is asked. Read off the clock, not a repeating symbol effect: a server that answers at
/// once ended the effect as it began, and the pulse stayed drawn where the check belongs.
private struct AskingPulse: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate / 1.2 * 2 * .pi
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(theme.color(\.ink2))
                .opacity(reduceMotion ? 1 : 0.65 + 0.35 * cos(turn))
        }
        .accessibilityElement()
        .accessibilityLabel("connecting")
    }
}

/// The custom form's connect: a row of its own, below the key it may need.
struct ConnectRow: View {
    let form: AddEditProviderModel
    let conn: AddEditProviderModel.ConnState
    @Environment(\.theme) private var theme

    var body: some View {
        Button { Task { await form.connect() } } label: {
            HStack {
                Text(SetupCopy.connect)
                    .foregroundStyle(form.canConnect ? theme.color(\.accentText) : theme.color(\.placeholder))
                Spacer()
                if conn == .testing { ProgressView().controlSize(.small) }
                if conn == .connected { DrawnCheckmark().foregroundStyle(theme.color(\.ok)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!form.canConnect || conn == .testing)
        .accessibilityIdentifier("setup.connect")
    }
}

/// Why the address didn't connect: nothing answered (with what to check), or the server's own reason.
struct AddressFailureRow: View {
    let form: AddEditProviderModel
    @Environment(\.theme) private var theme

    var body: some View {
        if form.addressIsInvalid {
            ProblemRow(title: "that doesn't look like an address", tips: [], tint: theme.color(\.red))
        } else if let help = form.nothingAnswered {
            ProblemRow(title: help.title, tips: help.steps, tint: theme.color(\.red))
                .accessibilityIdentifier("provider.nothingAnswered")
        } else if !form.keyRejected, let line = form.connectionFailure {
            ProblemRow(title: line, tips: [], tint: theme.color(\.red))
                .accessibilityIdentifier("setup.connectionFailure")
        }
    }
}

extension AddEditProviderModel {
    /// VoiceOver's one sentence when a server's answer (or silence) lands.
    func announceConnection(from old: ConnState, to new: ConnState) {
        guard old == .testing, layout == .computer || isSelfHosted else { return }
        let address = fullEndpointURL.flatMap(\.host) ?? endpointHost
        let line: String? = switch new {
        case .connected where !keyUnchecked: FirstRunMotion.announceConnected(address: address, kind: localKind)
        case .failed where nothingAnswered != nil: FirstRunMotion.announceNothingAnswered(address: address)
        default: nil
        }
        if let line { AccessibilityNotification.Announcement(line).post() }
    }
}

/// Addresses already saved that contain what is typed.
struct EndpointSuggestionRows: View {
    let form: AddEditProviderModel
    let focused: Bool

    var body: some View {
        if focused {
            ForEach(form.endpointSuggestions) { suggestion in
                Button {
                    form.applySuggestion(suggestion)
                    Haptics.play()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary)
                        Text(suggestion.hostPath).foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A custom server's api: automatic (with what it found), chat completions, or messages. The pick wins and is saved.
struct APIChoiceRow: View {
    @Bindable var form: AddEditProviderModel

    var body: some View {
        Picker(SetupCopy.apiRow, selection: Binding(get: { form.apiChoice }, set: { form.pickAPI($0) })) {
            Text(SetupCopy.apiAutomatic(found: form.apiFound)).tag(ServerAPI.Choice?.none)
            Text(SetupCopy.apiChatCompletions).tag(ServerAPI.Choice?.some(.chatCompletions))
            Text(SetupCopy.apiMessages).tag(ServerAPI.Choice?.some(.messages))
        }
        .pickerStyle(.menu)
        .textCase(.lowercase)
        .accessibilityIdentifier("setup.api")
    }
}

/// "advanced", closed until tapped.
struct AdvancedSection<Content: View>: View {
    let summary: String
    let note: String?
    /// Turns true when what is inside is needed after all (the computer asked for a key).
    var opens = false
    @ViewBuilder let content: () -> Content
    @State private var open = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            Button {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy) { open.toggle() }
            } label: {
                HStack {
                    if open {
                        Text(SetupCopy.advanced).foregroundStyle(theme.color(\.ink))
                    } else {
                        TwoLineLabel(title: SetupCopy.advanced, caption: summary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.color(\.ink3))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "open" : "closed")
            .accessibilityIdentifier("setup.advanced")
            if open { content() }
        } footer: {
            if open, let note { FormNote { Text(note) } }
        }
        .onChange(of: opens) { _, needed in if needed { withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy) { open = true } } }
    }
}

/// An address or an id: no capitals, no corrections, the url keyboard.
struct AddressTyping: ViewModifier {
    func body(content: Content) -> some View {
        content
            .autocorrectionDisabled()
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .textContentType(.URL)
            #endif
    }
}

/// One horizontal shake per increment: the "no" Apple's password fields give.
struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 3), y: 0))
    }
}
