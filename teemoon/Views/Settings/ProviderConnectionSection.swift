//
//  ProviderConnectionSection.swift
//  teemoon
//
//  A saved setup's name / endpoint (+ lock chip) / api key. Also home of the scheme chip. Offers no saved address:
//  the add forms (AddSetupForm) do.
//

import SwiftUI

struct ProviderConnectionSection: View {
    @Bindable var form: AddEditProviderModel
    var endpointFocused: FocusState<Bool>.Binding
    /// The screen's checked save; dismisses on success.
    var onSave: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme

    var body: some View {
        Section {
            TextField("label", text: $form.name)
                .textCase(.lowercase)
                .autocorrectionDisabled()

            HStack(spacing: 8) {
                SchemeChipView(scheme: $form.scheme)
                TextField(form.endpointPlaceholder, text: $form.endpointHost)
                    .autocorrectionDisabled()
                    .focused(endpointFocused)
                    #if !os(macOS)
                    .keyboardType(.URL)
                    .textContentType(.URL)   // a URL, not a credential — no password autofill
                    .autocapitalization(.none)
                    #endif
                    .onChange(of: form.endpointHost) { _, newValue in
                        form.endpointEdited(newValue)
                    }
                    // Return asks the address, the obvious next step.
                    .submitLabel(.go)
                    .onSubmit { Task { await form.probe(userInitiated: true) } }
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                if let symbol = hostStatusSymbol {
                    Image(systemName: symbol)
                        .foregroundStyle(form.conn == .connected ? AnyShapeStyle(theme.color(\.ok)) : AnyShapeStyle(.secondary))
                        .symbolEffect(.pulse, options: .repeating, isActive: form.conn == .testing && !reduceMotion)
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .animation(.snappy, value: form.conn)
            if !form.endpointHost.trimmingCharacters(in: .whitespaces).isEmpty && form.fullEndpointURL == nil {
                Text("that doesn't look like a valid url")
                    .font(.caption).foregroundStyle(.red)
            }
            if form.showKeyField {
                KeyFieldRow(form: form, placeholder: SetupCopy.keyPlaceholder, showsCopy: true, onSave: onSave)
                KeyVerdictRows(form: form, onSave: onSave)
                if form.apiKey.trimmingCharacters(in: .whitespaces).isEmpty { KeyPageLink(form: form) }
            }
            if form.showsAPIChoice { APIChoiceRow(form: form) }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if form.scheme == .http { Text(SetupCopy.httpWarning) }
                if form.showKeyField { KeyFooter(form: form) }
            }
        }
        // Felt only when the user asked (FirstRunMotion.probeHaptic); one sentence for VoiceOver.
        .sensoryFeedback(trigger: form.conn) { old, new in
            FirstRunMotion.probeHaptic(from: old, to: new, asked: form.lastProbeWasAsked)?.feedback
        }
        .onChange(of: form.conn) { old, new in form.announceConnection(from: old, to: new) }
    }

    /// While a computer's address is asked: a pulse; when it answers: a checkmark in its place.
    private var hostStatusSymbol: String? {
        guard form.isSelfHosted else { return nil }
        switch form.shownConn {
        case .testing: return "antenna.radiowaves.left.and.right"
        case .connected: return "checkmark.circle.fill"
        case .idle, .failed: return nil
        }
    }

}

// MARK: - Scheme chip

struct SchemeChipView: View {
    @Binding var scheme: EndpointScheme

    var body: some View {
        Menu {
            if scheme.isSecure {
                Button {
                    scheme = .http
                } label: {
                    Label("use http (insecure)", systemImage: "lock.open")
                }
            } else {
                Button {
                    scheme = .https
                } label: {
                    Label("switch back to https", systemImage: "lock.fill")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: scheme.isSecure ? "lock.fill" : "lock.open")
                    .scaledFont(size: 10)
                    .foregroundStyle(scheme.isSecure ? .green : .secondary)
                Text("\(scheme.rawValue)://")
                    .scaledFont(size: 14, design: .monospaced)
                    .foregroundStyle(.primary.opacity(0.85))
                Image(systemName: "chevron.up.chevron.down")
                    .scaledFont(size: 9, weight: .semibold)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 9)
            .background(Color(.systemFill), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }
}
