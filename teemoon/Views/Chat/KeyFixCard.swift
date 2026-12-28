//
//  KeyFixCard.swift
//  teemoon
//
//  The fix-it card for a key at send time: under the unsent message (rejected), or over the composer (missing).
//  Layout over KeyFixModel; the host resends in `onSaved`.
//

import SwiftUI

struct KeyFixCard: View {
    @Environment(ProviderStore.self) private var providerStore
    @State private var model: KeyFixModel
    @State private var reveal = KeyReveal()
    @State private var paste = KeyPasteCard(handsTextOn: true)
    @ReadsKeyScreen private var keyScreen
    private var shown: Bool { reveal.shows(on: keyScreen) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The tap on "save and send", before the key is checked.
    var onSaveTapped: (() -> Void)? = nil
    /// The key is saved. True when the send may go: the card's place is still the selected one.
    var onSaved: (Bool) -> Void
    var onSomethingElse: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    init(kind: KeyFixModel.Kind, provider: Provider, onSaveTapped: (() -> Void)? = nil,
         onSaved: @escaping (Bool) -> Void,
         onSomethingElse: (() -> Void)? = nil, onClose: (() -> Void)? = nil) {
        _model = State(initialValue: KeyFixModel(kind: kind, provider: provider))
        self.onSaveTapped = onSaveTapped
        self.onSaved = onSaved
        self.onSomethingElse = onSomethingElse
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "key.fill").font(.caption).foregroundStyle(WarningTone.color)
                Text(model.title).font(.subheadline.weight(.semibold)).textCase(nil)
                Spacer()
                if let onClose {
                    Button { paste.leave(); onClose() } label: { Image(systemName: "xmark").font(.caption) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            Text(model.body).font(.footnote).foregroundStyle(.secondary)
            // At the accessibility sizes the buttons get their own line: beside the field "paste" had no room.
            // One field in either layout, chosen by text size alone, so it keeps the keyboard.
            let row = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout())
            row {
                keyField
                if typeSize.isAccessibilitySize {
                    HStack(spacing: 14) { pasteButton; showButton }
                } else {
                    pasteButton
                    showButton
                }
            }
            // The paste button's height, so the row stays as it is when the button goes.
            .frame(minHeight: typeSize.isAccessibilitySize ? nil : 48)
            .onChange(of: model.key) { paste.fieldChanged() }
            // Scrolled off and back it is masked again.
            .onDisappear { reveal.hideAll() }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
            KeyPasteSaid(paste: paste, identifier: "keyFix").font(.footnote)
            if model.rejected {
                Text(model.rejectedLine).font(.caption).foregroundStyle(.red).textCase(nil)
                    .transition(reduceMotion ? AnyTransition.opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if let line = model.refusedLine {
                Text(line).font(.caption).foregroundStyle(.red).textCase(nil).accessibilityIdentifier("keyFix.refused")
            }
            if let page = model.keyPage {
                Link(destination: page) {
                    Label(model.keyPageLabel, systemImage: "arrow.up.right.square").font(.footnote)
                }
            }
            Text(model.trustLine).font(.caption2).foregroundStyle(.secondary).textCase(nil)
            // Side by side only where both labels are whole; never a truncated or shrunk one.
            ViewThatFits(in: .horizontal) {
                HStack {
                    saveButton
                    Spacer()
                    somethingElseButton
                }
                VStack(alignment: .leading, spacing: 14) {
                    saveButton
                    somethingElseButton
                }
            }
        }
        .textCase(.lowercase)
        .sensoryFeedback(.success, trigger: model.saves)
        .sensoryFeedback(.error, trigger: model.rejections)
        .modifier(KeyFixShake(count: model.rejections, reduceMotion: reduceMotion))
        .animation(.snappy, value: model.rejected)
        .animation(.snappy, value: model.rejections)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        // Without it the card's identifier replaces the ones of its field and buttons.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.kind == .rejected ? "keyFix.rejected" : "keyFix.missing")
    }

    private var keyField: some View {
        Group {
            if shown {
                TextField("api key", text: $model.key).textContentType(.none)
            } else {
                SecureField("api key", text: $model.key).textContentType(.oneTimeCode)
            }
        }
        .autocorrectionDisabled()
        #if !os(macOS)
        .autocapitalization(.none)
        #endif
        #if os(iOS)
        .keyboardType(.asciiCapable)
        #endif
        // The key as it is: the card draws its own words in lower case.
        .textCase(nil)
        .submitLabel(.send)
        .onSubmit(saveAndSend)
        .accessibilityIdentifier("keyFix.field")
    }

    @ViewBuilder private var pasteButton: some View {
        if model.key.isEmpty {
            KeyPasteBeside(paste: paste, identifier: "keyFix") { model.paste($0) }
        }
    }

    private var showButton: some View {
        Button { reveal.toggle(on: keyScreen) } label: {
            Image(systemName: shown ? "eye.slash" : "eye").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(shown ? "hide the key" : "show the key")
        .accessibilityIdentifier("keyFix.showKey")
    }

    private var saveButton: some View {
        HStack {
            Button(KeyAddCopy.saveAndSendAgain, action: saveAndSend)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSave)
                .accessibilityIdentifier("keyFix.save")
            // Keeps its room while hidden: the buttons must not restack when a check starts.
            ProgressView().controlSize(.small)
                .opacity(model.checking ? 1 : 0)
                .accessibilityHidden(!model.checking)
        }
    }

    @ViewBuilder private var somethingElseButton: some View {
        if model.offersSomethingElse, let onSomethingElse {
            Button(KeyAddCopy.sendWithSomethingElse) { paste.leave(); onSomethingElse() }
                .font(.footnote)
                .accessibilityIdentifier("keyFix.somethingElse")
        }
    }

    private func saveAndSend() {
        onSaveTapped?()
        Task { if await model.save(into: providerStore) { onSaved(model.resendStands) } }
    }

    /// The card's way of folding out of / back into the unsent message (MOTION.md §5).
    static func unfold(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.92, anchor: .top).combined(with: .opacity)
    }
}

/// As tall as the card; where the keyboard leaves less, the card scrolls. The composer under it must never give way.
struct KeyFixCardScroll<Card: View>: View {
    @ViewBuilder var card: Card
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            card.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: true)
        .frame(maxHeight: height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// One small horizontal shake per rejection; none with Reduce Motion.
struct KeyFixShake: ViewModifier, Animatable {
    var count: Int
    var reduceMotion: Bool
    var animatableData: CGFloat

    init(count: Int, reduceMotion: Bool) {
        self.count = count
        self.reduceMotion = reduceMotion
        animatableData = CGFloat(count)
    }

    func body(content: Content) -> some View {
        content.offset(x: reduceMotion ? 0 : 6 * sin(animatableData * .pi * 3))
    }
}
