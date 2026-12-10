//
//  ProviderConnectionSection.swift
//  teemoon
//
//  Name / endpoint (+ lock chip) / api key, with saved-endpoint suggestions and
//  the "get {vendor} api key" CTA. Also home of the scheme chip.
//

import SwiftUI

struct ProviderConnectionSection: View {
    @Bindable var form: AddEditProviderModel
    var endpointFocused: FocusState<Bool>.Binding
    @FocusState private var keyFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            TextField("label", text: $form.name)
                .textCase(.lowercase)
                .autocorrectionDisabled()

            HStack(spacing: 8) {
                SchemeChipView(scheme: $form.scheme)
                TextField("api.example.com/v1", text: $form.endpointHost)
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
            }
            if !form.endpointHost.trimmingCharacters(in: .whitespaces).isEmpty && form.fullEndpointURL == nil {
                Text("that doesn't look like a valid url")
                    .font(.caption).foregroundStyle(.red)
            }
            // Autocomplete from previously-saved endpoints.
            if endpointFocused.wrappedValue {
                ForEach(form.endpointSuggestions) { sug in
                    Button {
                        form.applySuggestion(sug)
                        Haptics.play()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(sug.hostPath).tint(.primary).textCase(.lowercase)
                            Spacer()
                        }
                    }
                    #if os(macOS)
                    .buttonStyle(.borderless)
                    #endif
                }
            }

            if form.showKeyField {
                HStack {
                    Group {
                        if form.showAPIKey {
                            TextField(text: $form.apiKey, prompt: keyPrompt, axis: .vertical) { Text("api key") }
                                .lineLimit(1...4)
                                .textContentType(.none)
                        } else {
                            // A SecureField is treated as a login password by iOS
                            // (isSecureTextEntry) regardless of textContentType, which
                            // triggers Passwords autofill/save. `.oneTimeCode` reclassifies
                            // it as an OTP field → no password autofill. teemoon stores the
                            // key in its own keychain, so this is purely cosmetic.
                            SecureField(text: $form.apiKey, prompt: keyPrompt) { Text("api key") }
                                .textContentType(.oneTimeCode)
                        }
                    }
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .autocapitalization(.none)
                    #endif
                    if form.keyFieldError != nil {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("provider.keyFieldErrorMark")
                    }
                    if !form.apiKey.isEmpty {
                        Button { form.copyKey() } label: {
                            Image(systemName: form.apiKeyCopied ? "checkmark" : "square.on.square")
                                .foregroundStyle(.secondary)
                        }
                        #if os(macOS)
                        .buttonStyle(.borderless)
                        #endif
                    }
                    Button { form.showAPIKey.toggle() } label: {
                        Image(systemName: form.showAPIKey ? "eye.slash" : "eye").foregroundStyle(.secondary)
                    }
                    #if os(macOS)
                    .buttonStyle(.borderless)
                    #endif
                }
                .focused($keyFocused)
                // The refusal lands ON this row — red prompt, mark, one shake,
                // focus — and its sentence in the section footer. Nothing is
                // inserted into the list, so the form does not jump.
                // Reduce Motion: no shake; the red prompt and the mark say it.
                .modifier(ShakeEffect(animatableData: reduceMotion ? 0 : CGFloat(form.keyFocusRequest)))
                .animation(.linear(duration: 0.4), value: form.keyFocusRequest)
                .onChange(of: form.keyFocusRequest) { _, _ in keyFocused = true }

                // WHERE TO GET THE VALUE, next to the field asking for it.
                //
                // This used to live only in the preset section, which renders on
                // `!isEditing, initialPreset == nil, !startsCustom` — so it was
                // there when you added a provider from Settings and picked a
                // tile, and GONE when Where sent you here with the preset
                // already chosen. That is the common path: the sheet is titled
                // "add near.ai key", shows a key field, and offered no way to
                // go get one.
                //
                // Beside the field rather than in the picker, so it appears
                // once and always in the same place.
                //
                // Gated on the FIELD BEING EMPTY, not on adding. "No key → show
                // me how to get one" is the real rule, and `!isEditing` only
                // approximated it: a saved provider whose key was removed —
                // `remove key` is a first-class action on the cloud-key screen —
                // opens in edit mode with an empty field and would have been
                // offered nothing. With a key present the identity tile's
                // quieter "{vendor} console" takes over, which is the right
                // destination by then: billing and usage, not signup.
                if form.apiKey.trimmingCharacters(in: .whitespaces).isEmpty,
                   let url = form.providerConsoleURL {
                    Link(destination: url) {
                        InkIconLabel("get \(form.consoleDisplayName) api key", systemImage: "arrow.up.right.square")
                            .textCase(.lowercase)
                    }
                    .foregroundStyle(.tint)
                }
            }
        } footer: {
            connectionFooter
        }
    }

    /// Placeholder in the field's own colour until a save is refused, then red.
    private var keyPrompt: Text {
        let prompt = Text(form.apiKeyPlaceholder)
        return form.keyFieldError == nil ? prompt : prompt.foregroundColor(.red)
    }

    @ViewBuilder
    private var connectionFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Arriving with the preset chosen hides the preset section and,
            // with it, the description that section's footer shows — including
            // brave's line that it needs a different key than the grounding
            // api. Said here instead, beside the field it is about.
            if let description = form.initialPreset?.presetDescription {
                Text(description)
            }
            if form.scheme == .http {
                Text("http is unencrypted — use only on a trusted network")
            }
            // WHERE THE SECRET GOES, said at the moment it is pasted.
            //
            // The screen asked for an api key and named no destination, which on a
            // BYOK app is the one question worth answering unprompted. Every clause is
            // checked against `Keychain.swift` rather than reassuring by default:
            //
            //   "ios keychain"      kSecClassGenericPassword, service ai.teemoon.apikeys
            //   "not in teemoon's
            //    own files"         nothing writes it to ConfigStore or UserDefaults;
            //                       the config file stores a Server, never a secret
            //   "sent only to X"    it is attached as the auth header for requests to
            //                       this endpoint and nowhere else
            //
            // Deliberately NOT claimed: "never leaves this device". The item is
            // `kSecAttrAccessibleAfterFirstUnlock` without `ThisDeviceOnly`, so it is
            // absent from iCloud Keychain (nothing sets `kSecAttrSynchronizable`) but
            // CAN come back from an encrypted device backup. That is a defensible
            // default — restoring a phone keeps your keys — and it is not the same
            // sentence, so it doesn't get said.
            if let error = form.keyFieldError {
                Text(error)
                    .textCase(.lowercase)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("provider.keyFieldError")
            } else if form.showKeyField {
                Text("the key is stored in the ios keychain, not in teemoon's own files\(form.keyDestinationClause).")
            }
            if form.awaitingFirstModel {
                Text("waiting for the endpoint to answer — teemoon picks a model from what it serves, and saves once it has one.")
            }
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

/// One horizontal shake per increment of `animatableData` — the row-level
/// "no" Apple's password fields give, for a save refused on this field.
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(
            translationX: 8 * sin(animatableData * .pi * 3), y: 0))
    }
}
