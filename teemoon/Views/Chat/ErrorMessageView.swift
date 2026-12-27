//
//  ErrorMessageView.swift
//  teemoon

import SwiftUI

// MARK: - ErrorMessageView

/// A failed turn's one block: the sentence, its retry, and folded under "details" what went over the wire.
struct ErrorMessageView: View {
    let error: LLMError
    /// The turn's retry, decided by `TurnRetry`; nil: a new key is the way on, or nothing can be asked again.
    var onRetry: (() -> Void)? = nil
    /// "retry on gemma 4 e2b" for a phone-only question.
    var retryLabel: String? = nil
    /// When set, shows a one-tap recovery button. Supplied by the parent only when
    /// the failure looks tool-related (a provider 400 with web-search attached) —
    /// tapping disables web-search grounding and retries. nil → no button. It is a guess: the plain retry stays above it.
    var onDisableWebSearch: (() -> Void)? = nil
    /// Cloud vendor console for 401 (key) / 402 (credits). Resolved by the parent
    /// from the active provider / request host — nil for custom & self-hosted.
    var consoleRecovery: (url: URL, displayName: String)? = nil
    @State private var detailsOpen = false
    @State private var copied = false
    @Environment(\.themeMotion) private var motion

    var sourceLabel: String {
        switch error.source {
        case .provider(let name): return name
        case .braveGrounding: return "brave search"
        }
    }

    /// Contextual outbound action for auth / billing failures only.
    private var consoleAction: (title: String, url: URL)? {
        guard let recovery = consoleRecovery, let status = error.httpStatus else { return nil }
        let name = recovery.displayName
        switch status {
        case 401: return ("manage api key at \(name)", recovery.url)
        case 402: return ("add credits at \(name)", recovery.url)
        default: return nil
        }
    }

    var messageCount: Int {
        guard let history = error.messageHistory,
              let data = history.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return 0 }
        return arr.count
    }

    /// Full debug dump copied to the clipboard on long press.
    ///
    /// Credentials keep less here than on screen — see `DebugHeaderRedaction`.
    var debugText: String {
        var parts: [String] = []
        parts.append("=== \(sourceLabel) Error ===")
        if let status = error.httpStatus { parts.append("HTTP \(status)") }
        parts.append(error.userMessage)
        if let url = error.url {
            parts.append("\n--- URL ---\n\(DebugHeaderRedaction.copyURLString(url.absoluteString))")
        }
        if let headers = error.requestHeaders, !headers.isEmpty {
            parts.append("\n--- Headers ---\n\(DebugHeaderRedaction.copyHeaderBlock(headers))")
        }
        if let body = error.requestBodyJSON { parts.append("\n--- Request Body ---\n\(body)") }
        if let history = error.messageHistory { parts.append("\n--- Message History ---\n\(history)") }
        if let response = error.responseBody, !response.isEmpty { parts.append("\n--- Response ---\n\(response)") }
        if let underlying = error.underlyingError { parts.append("\n--- Underlying Error ---\n\(underlying)") }
        return DebugHeaderRedaction.scrubStoredSecrets(parts.joined(separator: "\n"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(WarningTone.color)
                    .accessibilityHidden(true)
                Text(error.userMessage)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // 401 / 402 → vendor console (keys or credits). Same destinations as
            // provider detail; only shown when the failure makes them relevant.
            //
            // The url is shown, not hidden behind a gesture. These pages sit behind
            // a login, and the browser holding the vendor's cookies is often not the
            // one a tap opens — so the destination is readable, selectable and
            // copyable, to be pasted where the session already lives. A `contextMenu`
            // on the `Link` was tried first and never appeared: the system's own
            // long-press handling for links swallows it.
            if let action = consoleAction {
                VStack(alignment: .leading, spacing: 8) {
                    Link(destination: action.url) {
                        Label(action.title, systemImage: "arrow.up.right.square")
                            .font(.footnote.weight(.medium))
                            .textCase(.lowercase)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    #if os(iOS)
                    // Same pill the attestation rows use, so "copy" behaves the
                    // same way everywhere: middle-truncated display, full value
                    // on the pasteboard, checkmark on success.
                    ValuePill(value: action.url.absoluteString)
                    #endif
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            if let onRetry {
                Button(action: onRetry) {
                    Text(retryLabel ?? ReplyMarkerWords.retry)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(retryLabel ?? ReplyMarkerWords.retry)
                .accessibilityIdentifier("chat.retry")
            }

            // One-tap recovery for a tool-related failure: this model can't use
            // the web-search tool, so turn grounding off and retry without it.
            if let onDisableWebSearch {
                Button(action: onDisableWebSearch) {
                    Label("this model can't search the web — turn off & retry",
                          systemImage: "magnifyingglass")
                        .font(.footnote.weight(.medium))
                        .textCase(.lowercase)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .tint(WarningTone.color)
                #if os(macOS)
                .buttonStyle(.borderless)
                #endif
                .accessibilityIdentifier("chat.error.searchOff")
            }

            Divider().padding(.horizontal, 12)
            HStack(spacing: 0) {
                CardSectionButton($detailsOpen) {
                    HStack {
                        Image(systemName: detailsOpen ? "chevron.down" : "chevron.right")
                            .scaledFont(size: 9)
                            .foregroundStyle(.quaternary)
                        Text("details").modifier(DebugText(.label))
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 12)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(detailsOpen ? "open" : "closed")
                .accessibilityIdentifier("chat.error.details")
                Button(action: copyDebugText) {
                    // The word gives way to the tick in its own room: nothing beside or below it moves.
                    ZStack {
                        Text("copy").foregroundStyle(Color.accentColor).opacity(copied ? 0 : 1)
                        Image(systemName: "checkmark").foregroundStyle(teeVerified).opacity(copied ? 1 : 0)
                    }
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(copied ? "copied" : "copy debug info")
                .accessibilityIdentifier("chat.error.copy")
            }
            if detailsOpen { details }
        }
        .debugCardSurface()
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(WarningTone.color.opacity(0.35), lineWidth: 0.5)
        )
        // Without it the card's identifier replaces the ones of its buttons.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.error")
        .contextMenu {
            Button(action: copyDebugText) {
                Label("copy debug info", systemImage: "square.on.square")
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        InlineDebugRow(label: "from", value: sourceLabel + (error.httpStatus.map { " · http \($0)" } ?? ""))
        if let url = error.url {
            InlineDebugRow(label: "url", value: url.absoluteString)
        }
        if let headers = error.requestHeaders, !headers.isEmpty {
            CollapsibleDebugRow(label: "headers (\(headers.count))", content: DebugHeaderRedaction.headerBlock(headers))
        }
        if let body = error.requestBodyJSON {
            CollapsibleDebugRow(label: "request body", content: body)
        }
        if let history = error.messageHistory {
            let count = messageCount
            CollapsibleDebugRow(label: "message history\(count > 0 ? " (\(count))" : "")", content: history)
        }
        if let response = error.responseBody, !response.isEmpty {
            CollapsibleDebugRow(label: "response", content: response)
        }
    }

    private func copyDebugText() {
        Haptics.play()
        #if os(iOS) || os(visionOS)
        UIPasteboard.general.string = debugText
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(debugText, forType: .string)
        #endif
        withAnimation(motion.swap.animation) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(motion.swap.animation) { copied = false }
        }
    }
}

// MARK: - Preview

#Preview("Error View — busy, with its retry") {
    ScrollView {
        ErrorMessageView(
            error: LLMError(source: .provider(name: "near.ai"),
                            userMessage: BusyCopy.line(status: 429, body: "", provider: "near.ai", nearAI: true) ?? "",
                            httpStatus: 429, url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
                            requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil, responseBody: nil, underlyingError: nil),
            onRetry: {})
        .padding()
    }
}

#Preview("Error View — 401 key") {
    ScrollView {
        ErrorMessageView(
            error: LLMError(
                source: .provider(name: "near.ai glm 5.2"),
                userMessage: LLMError.providerMessage(httpStatus: 401, provider: "near.ai"),
                httpStatus: 401,
                url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
                requestHeaders: [
                    "Authorization": "Bearer sk-abc123def456",
                    "Content-Type": "application/json"
                ],
                requestBodyJSON: "{\n  \"model\" : \"z-ai/glm-5.2\",\n  \"stream\" : true\n}",
                messageHistory: nil,
                responseBody: "{\"error\": {\"message\": \"Invalid API key\", \"type\": \"authentication_error\"}}",
                underlyingError: nil
            ),
            consoleRecovery: Provider.consoleRecovery(
                for: LLMError(
                    source: .provider(name: "near.ai glm 5.2"),
                    userMessage: "",
                    httpStatus: 401,
                    url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
                    requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil,
                    responseBody: nil, underlyingError: nil
                ),
                activeProvider: nil
            )
        )
        .padding()
    }
}

/// The request a keyless Brave Answers setup sends: no auth header, and the
/// server names the header only in `loc`. Built through `ErrorDrainer` so the
/// card shows exactly what the transport produces.
#Preview("Error View — 422 no key header") {
    let body = Data(("{\"model\":\"brave\",\"messages\":[{\"role\":\"user\"," +
        "\"content\":\"What's the best boutique shop in Paris\"}],\"stream\":true," +
        "\"stream_options\":{\"include_usage\":true},\"enable_citations\":true}").utf8)
    var drainer = ErrorDrainer(
        status: 422, providerName: "brave answers",
        requestURL: URL(string: "https://api.search.brave.com/res/v1/chat/completions")!,
        requestHeaders: ["Content-Type": "application/json"], requestBody: body)
    drainer.append(Data(("{\"error\":{\"code\":\"VALIDATION\",\"detail\":\"Unable to validate request parameter(s)\"," +
        "\"meta\":{\"errors\":[{\"input\":null,\"loc\":[\"header\",\"x-subscription-token\"]," +
        "\"msg\":\"Field required\",\"type\":\"missing\"}]},\"status\":422},\"type\":\"ErrorResponse\"}").utf8))
    return ScrollView {
        ErrorMessageView(error: drainer.makeLLMError(underlyingError: nil))
            .padding()
    }
}

#Preview("Error View — 402 credits") {
    ScrollView {
        let err = LLMError(
            source: .provider(name: "near.ai glm 5.2"),
            userMessage: LLMError.providerMessage(httpStatus: 402, provider: "near.ai"),
            httpStatus: 402,
            url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
            requestHeaders: nil,
            requestBodyJSON: nil,
            messageHistory: nil,
            responseBody: "{\"error\":{\"message\":\"Insufficient balance\"}}",
            underlyingError: nil
        )
        ErrorMessageView(
            error: err,
            consoleRecovery: Provider.consoleRecovery(for: err, activeProvider: nil)
        )
        .padding()
    }
}

#Preview("Error View — E2EE not established") {
    ScrollView {
        // The card a send now raises instead of silently transmitting plaintext
        // when an attested provider's E2EE peer can't be established (fail-closed
        // guard in ChatViewModel.generateResponse / HTTPTransport.e2eeSealedBody).
        let err = LLMError(
            source: .provider(name: "near.ai glm 5.2"),
            userMessage: "end-to-end encryption couldn't be set up, so nothing was sent. try again. if it keeps happening, re-verify from the lock icon.",
            httpStatus: nil,
            url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
            requestHeaders: nil,
            requestBodyJSON: nil,
            messageHistory: nil,
            responseBody: nil,
            underlyingError: E2EEError.encryptionFailed
        )
        ErrorMessageView(
            error: err,
            consoleRecovery: Provider.consoleRecovery(for: err, activeProvider: nil)
        )
        .padding()
    }
}

#Preview("Error View — no api key") {
    ScrollView {
        // The card ChatViewModel raises BEFORE attestation when the provider
        // needs a key and none is stored. Built by the send path's own
        // builder so the preview cannot drift from what ships.
        ErrorMessageView(error: ChatViewModel.missingKeyError(for: .nearAI))
            .padding()
    }
}
