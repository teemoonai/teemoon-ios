//
//  RequestDebugView.swift
//  teemoon

import SwiftUI

/// Solid fill, not material. `.ultraThinMaterial` (even over a plate)
/// still composites a frame late inside `UIHostingConfiguration`, so
/// type painted first and the fill second. An opaque surface is one paint.
///
/// SECONDARY, not `background`. `PlatformColors.background` is
/// `systemBackground`, which is the colour the transcript itself is drawn
/// on — in dark mode both are pure black, so the card lost its edges and
/// read as a black slab rather than a panel (the 0.5pt stroke is not
/// enough on its own). `secondaryBackground` is the raised-surface colour
/// the rest of the app already uses (`MessageView`, `WebSearchOffer`,
/// `ChatView`) and it stays one opaque paint, so the paint-order fix above
/// is untouched.
///
/// Light (1.1.2 light polish, android 1c1a0262; the maintainer 2026-11-28 "Park themes, fix light", variant "1 white card"): a
/// white card on the grey ground, with a 1 pt edge when `edge` (the error card keeps its own orange one).
extension View {
    func debugCardSurface(cornerRadius: CGFloat = 12, edge: Bool = false) -> some View {
        modifier(DebugCardSurface(cornerRadius: cornerRadius, edge: edge))
    }
}

private struct DebugCardSurface: ViewModifier {
    let cornerRadius: CGFloat
    let edge: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let light = LiftStyle.current(colorScheme) != nil
        content
            .background(shape.fill(light ? theme.light.card.color : PlatformColors.secondaryBackground))
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.light.panelEdge.color, lineWidth: 1).opacity(light && edge ? 1 : 0))
    }
}

// MARK: - RequestDebugView

/// Shown in the conversation when developer mode is enabled, after every successful generation.
/// Identical layout to ErrorMessageView but with neutral styling — not error-framed.
struct RequestDebugView: View {
    let info: LastRequestDebugInfo
    /// The chat's title request (docs/CHAT_TITLES.md "Honesty"): one collapsed row at the card's bottom, its own data,
    /// never the turn's.
    var titleRequest: LastRequestDebugInfo? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    private var light: Bool { LiftStyle.current(colorScheme) != nil }

    /// Full debug dump copied to the clipboard. Credentials keep less here
    /// than on screen — see `DebugHeaderRedaction`.
    var debugText: String {
        var parts: [String] = []
        // The FULL id here, unlike the header — a pasted card is read away from the
        // app, where `accounts/fireworks/models/deepseek-v4-flash` is the only form
        // that can be pasted back into a request.
        parts.append("=== \(info.providerName)\(info.modelID.isEmpty ? "" : " \(info.modelID)") Debug ===")
        if let speed = info.speedLine { parts.append(speed) }
        if let timing = info.timingLine { parts.append(timing) }
        if let prefill = info.prefillSummary { parts.append(prefill) }
        if let phases = info.phases?.line { parts.append(phases) }
        if let effort = info.effortLine { parts.append(effort) }
        parts.append(contentsOf: info.imageLines)
        if let url = info.url {
            parts.append("\n--- URL ---\n\(DebugHeaderRedaction.copyURLString(url.absoluteString))")
        }
        if let headers = info.requestHeaders, !headers.isEmpty {
            parts.append("\n--- Headers ---\n\(DebugHeaderRedaction.copyHeaderBlock(headers))")
        }
        if let body = info.requestBodyJSON {
            parts.append("\n--- Request Body ---\n\(info.isE2EEActive ? compactRequestBody(body) : body)")
        }
        for (i, tc) in info.toolCalls.enumerated() {
            var sig = toolCallSignature(name: tc.name, arguments: tc.arguments, result: tc.result)
            if let sub = toolCallSubtitle(name: tc.name, arguments: tc.arguments) { sig += " \(sub)" }
            let label = info.toolCalls.count > 1 ? "\(sig) \(i + 1)" : sig
            if let json = sourcesJSONString(tc.result) {
                parts.append("\n--- Tool: \(label) · Response JSON ---\n\(json)")
            }
            parts.append("\n--- Tool: \(label) · Response for LLM ---\n\(tc.result)")
        }
        if let response = info.responseBody, !response.isEmpty { parts.append("\n--- Response ---\n\(response)") }
        if let titleRequest { parts.append("\n" + RequestDebugView(info: titleRequest).debugText.replacingOccurrences(of: " Debug ===", with: " title request ===")) }
        return DebugHeaderRedaction.scrubStoredSecrets(parts.joined(separator: "\n"))
    }

    private var headerGlyph: some View {
        Image(systemName: "hammer.fill")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    private var headerProvider: some View {
        // Light: the card's title, in the label ink.
        Text(info.providerName)
            .font(light ? .system(.caption, design: .default) : .caption)
            .fontWeight(light ? .semibold : .medium)
            .foregroundStyle(light ? AnyShapeStyle(theme.light.ink.color) : AnyShapeStyle(.secondary))
    }

        // The model as SENT, in the id's own spelling — `deepseek-v4-flash`,
        // not the catalogue's `DeepSeek V4 Flash`. A debug card should print
        // what went on the wire, and that difference is one of the things you
        // open this card to check.
        //
        // Container prefix dropped (`accounts/fireworks/models/…`), because it
        // names the hosting account and the url row above already says which
        // host answered; kept whole it would eat the header.
        //
        // This row exists because the header named the provider RECORD's
        // label, which is auto-generated as "<provider> <model>" when a key is
        // saved and never refreshed — so it kept naming the model the key was
        // added with, on the one surface whose job is to say what was sent.
        // NOT on-device, where the header would print the model twice.
        // `Provider.local` names the record after the model it wraps
        // (`Provider.local` → `name: model.displayName`), so the first token
        // is already "gemma 4 e2b" — and the second copy was the useless
        // half: the repo id's tail is `-it-litert-lm`, a tuning marker plus
        // a file format plus a runtime, middle-truncated into
        // "gemma-4…tert-lm". `compactName` can't rescue that either; it
        // peels build words from cloud ids and has never heard of litert.
        //
        // Nothing is lost — an on-device provider IS one model (they all
        // share the literal endpoint "on-device"), the `on-device` token
        // right after says where it ran, and the full repo id is in the
        // request body below and in the copied text.
    /// `idealWidth` lets the one-line layout count the id as short when choosing; laid out, it takes what is left.
    @ViewBuilder
    private func headerModelID(idealWidth: CGFloat?) -> some View {
        if !info.modelID.isEmpty, info.url != nil {
            Text(ModelCatalog.displayName(forID: info.modelID))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 0, idealWidth: idealWidth, maxWidth: idealWidth == nil ? nil : .infinity,
                       alignment: .leading)
        }
    }

    /// "HTTP 200" (or "on-device": nothing was sent anywhere, `url == nil` is exactly the local case) and the seal.
    private var headerStatus: some View {
        HStack(spacing: 6) {
            Text(info.url == nil ? "on-device" : "HTTP 200")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(light ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            if info.isE2EEActive {
                Text("E2EE")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(teeVerified)
                    .accessibilityIdentifier("chat.debugCard.e2ee")
            }
        }
        .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row. Its short tokens never break; the model id gives way, truncated in the middle, and only when
            // the tokens themselves don't fit (the largest sizes) does the row stack (Android broke "HTTP 200" a letter
            // per line on a long near.ai id, 2026-11-13; RequestCardHeaderUITests).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    headerGlyph
                    headerProvider.fixedSize()
                    headerModelID(idealWidth: 60)
                    headerStatus
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) { headerGlyph; headerProvider.fixedSize(); headerStatus }
                    headerModelID(idealWidth: nil)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) { headerGlyph; headerProvider.lineLimit(1) }
                    HStack(spacing: 6) { headerStatus }
                    headerModelID(idealWidth: nil)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let url = info.url {
                InlineDebugRow(label: "url", value: url.absoluteString, scrollable: true)
            }
            if let timing = info.cardTimingLine {
                Divider().padding(.horizontal, 12)
                // Timing chain, then effort and cache (the maintainer). It wraps to a second line
                // rather than truncating. ON-DEVICE the speed row leads in the SAME Text,
                // so both rows share one scale.
                Text(info.speedLine.map { "\($0)\n\(timing)" } ?? timing)
                    .modifier(DebugText(.stats))
                    .lineLimit(info.speedLine == nil ? 2 : 3)
                    .accessibilityIdentifier("chat.debugCard.timing")
                    .minimumScaleFactor(0.75)
                    // Without this the hosting cell proposes one line's height
                    // and the second row is swallowed into a "…" (seen in a render).
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                // Its own line: prefill is a second measurement, not a seventh part.
                if let prefill = info.prefillSummary {
                    Text(prefill)
                        .modifier(DebugText(.stats))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                }
            }
            if !info.imageLines.isEmpty {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(info.imageLines, id: \.self) { line in
                        Label(line, systemImage: "photo.badge.exclamationmark")
                            .font(.system(.caption2, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .accessibilityIdentifier("chat.debugCard.images")
            }
            // Loud, and above the request: the answer above this card may be a
            // reply to a question the server threw away, and nothing else on
            // screen would say so.
            if let budget = info.promptBudget, budget.looksTruncated {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 2) {
                    Label("context truncated", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    Text("server evaluated \(budget.evaluated) of ~\(budget.sentEstimate) input tokens — it dropped the front of the prompt (system prompt and question first). raise its context window; ollama: OLLAMA_CONTEXT_LENGTH")
                        .font(.system(.caption2, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(WarningTone.color)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            if let headers = info.requestHeaders, !headers.isEmpty {
                CollapsibleDebugRow(label: "headers (\(headers.count))", content: DebugHeaderRedaction.headerBlock(headers))
            }
            if let body = info.requestBodyJSON {
                if info.isE2EEActive {
                    EncryptedBodyDebugRow(content: body, sealed: info.sealedBodyJSON)
                } else {
                    CollapsibleDebugRow(label: "request body", content: body)
                }
            }
            if !info.toolCalls.isEmpty {
                ForEach(Array(info.toolCalls.enumerated()), id: \.offset) { i, tc in
                    let sig = toolCallSignature(name: tc.name, arguments: tc.arguments, result: tc.result)
                    let callLabel = "tool: \(sig)"
                    ToolCallDebugRow(
                        label: callLabel,
                        subtitle: toolCallSubtitle(name: tc.name, arguments: tc.arguments),
                        rawJSON: sourcesJSONString(tc.result),
                        // Bounded — the full payload stays on the copy path.
                        // Mounting a whole unbounded tool result here is what
                        // blanked the screen (see ToolCallRecord.displayCap).
                        processedForLLM: tc.displayResult
                    )
                }
            }
            if let responseContent = info.responseBody, !responseContent.isEmpty {
                CollapsibleDebugRow(label: "response", content: responseContent)
            }
            if let titleRequest {
                TitleRequestDebugRow(info: titleRequest)
            }
        }
        .fontDesign(.monospaced)
        .debugCardSurface(edge: true)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 0.5)
                .opacity(light ? 0 : 1)
        )
        // Combined label is just "build " to XCUI (the material card reads
        // as an Image). Stamp E2EE here so a UI test can see the seal
        // without walking children the container hides.
        .accessibilityValue(info.isE2EEActive ? "E2EE" : "not-e2ee")
        .contextMenu {
            Button {
                #if os(iOS) || os(visionOS)
                UIPasteboard.general.string = debugText
                #elseif os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(debugText, forType: .string)
                #endif
            } label: {
                Label("copy debug info", systemImage: "square.on.square")
            }
        }
    }
}

/// Formats a tool call header. For web_search the query is omitted (shown as subtitle instead).
/// - Single string field: `name("value")`
/// - web_search: `web_search · fresh:pd · mode:strict · n:10 · fetched:7`
/// - Fallback: `name({...})`
func toolCallSignature(name: String, arguments: String, result: String = "") -> String {
    guard let data = arguments.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return "\(name)(\(arguments))" }

    // web_search is matched BEFORE the single-field shorthand. Every argument
    // but `query` is optional, so the shorthand used to catch exactly those
    // calls where the model happened to pass nothing else — rendering two
    // identical searches in two different formats within one card, one with the
    // query inline and one (`web_search · n:5 -> 4`) with no query at all.
    if name == "web_search" {
        var parts: [String] = [name]
        if let freshness = json["freshness"] as? String { parts.append("fresh:\(freshness)") }
        if let mode = json["contextThresholdMode"] as? String, mode != "balanced" { parts.append("mode:\(mode)") }
        if let count = json["count"] as? Int, count != 20 { parts.append("n:\(count)") }
        let fetched = BraveWebSearchTool.parseSources(from: result).count
        let base = parts.joined(separator: " · ")
        return fetched > 0 ? "\(base) -> \(fetched)" : base
    }

    if json.count == 1, let value = json.values.first as? String {
        return "\(name)(\"\(value)\")"
    }

    return "\(name)(\(arguments))"
}

/// Returns the always-visible subtitle for a tool call row, if any.
/// For web_search: the full query string, untruncated.
///
/// Falls back to the raw arguments when there is no `query` to show. The header
/// omits the query for every web_search row, so without a fallback a call the
/// model emitted without one — the shape that also fails `@Generable` decoding —
/// renders as a row with no identifying text anywhere.
func toolCallSubtitle(name: String, arguments: String) -> String? {
    guard name == "web_search" else { return nil }
    guard let data = arguments.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let query = json["query"] as? String
    else { return arguments.isEmpty ? nil : arguments }
    return "\"\(query)\""
}

/// Reconstructs the Brave API response shape from parsed tool result text.
/// Returns nil if no SOURCE blocks are found.
/// Wraps in `{"grounding":{"generic":[...]}}` to mirror the actual API structure.
private func sourcesJSONString(_ result: String) -> String? {
    let sources = BraveWebSearchTool.parseSources(from: result)
    guard !sources.isEmpty else { return nil }
    let generic: [[String: String]] = sources.map {
        ["url": $0.url, "title": $0.title, "snippet": $0.snippet]
    }
    let wrapper: [String: Any] = ["grounding": ["generic": generic]]
    guard let data = try? JSONSerialization.data(withJSONObject: wrapper, options: [.prettyPrinted, .sortedKeys]),
          let str = String(data: data, encoding: .utf8) else { return nil }
    return str
}

/// Returns a pretty-printed version of `string` if it is valid JSON, otherwise returns it unchanged.
func prettyJSONString(_ string: String) -> String {
    guard let data = string.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data),
          let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
          let result = String(data: pretty, encoding: .utf8)
    else { return string }
    return result
}

/// Produces a compact version of a JSON request body by truncating hex ciphertext values.
/// Long hex strings (≥ 64 chars) are replaced with `"ab01…ef99" (341 bytes, encrypted)`.
func compactRequestBody(_ json: String) -> String {
    json.replacing(/"[0-9a-f]{64,}"/) { match in
        let hex = match.output.dropFirst().dropLast() // strip quotes
        let byteCount = hex.count / 2
        return "\"\(hex.prefix(8))…\(hex.suffix(8))\" (\(byteCount) bytes, encrypted)"
    }
}

// MARK: - Preview

/// A CLOUD request, which is why there is no `load` on the header — that figure is
/// on-device only.
///
/// Named for a provider teemoon actually ships. This said "OpenAI" against an
/// `api.openai.com` url, which is not in `Provider.presets` and never was on this
/// branch, so the one preview of this card described a configuration the app cannot
/// produce.
#Preview("Request Debug View") {
    ScrollView {
        RequestDebugView(info: LastRequestDebugInfo(
            providerName: "grok",
            modelID: "grok-4.3",
            url: URL(string: "https://api.x.ai/v1/chat/completions"),
            requestHeaders: [
                "Authorization": "Bearer xai-abc123def456",
                "Content-Type": "application/json"
            ],
            requestBodyJSON: """
            {
              "messages" : [
                { "role" : "system", "content" : "You are a helpful assistant." },
                { "role" : "user", "content" : "What is the weather and top news today?" }
              ],
              "model" : "grok-4.3",
              "stream" : true,
              "tools" : [
                { "function" : { "description" : "Search the web", "name" : "web_search" }, "type" : "function" }
              ]
            }
            """,
            responseBody: "The weather today in San Francisco is 62°F with partly cloudy skies.",
            toolCalls: [
                // Two shapes of the same tool: `query` alone, and `query` plus
                // optionals. They must render the same way — see
                // ToolCallDebugRowFormatTests.
                ToolCallRecord(name: "web_search", arguments: "{\"query\":\"weather today San Francisco\"}",
                               result: "<source index=\"1\"><url>https://sfgate.com/weather</url><title>SF Weather</title><content>62°F, partly cloudy skies in San Francisco.</content></source><source index=\"2\"><url>https://weather.com/sf</url><title>Weather.com SF</title><content>Expect partly cloudy skies with a high of 65°F.</content></source>"),
                ToolCallRecord(name: "web_search", arguments: "{\"query\":\"top news headlines July 28 2026\",\"freshness\":\"pd\",\"count\":5}",
                               result: "<source index=\"1\"><url>https://reuters.com/top</url><title>Reuters Top News</title><content>Markets closed mixed ahead of the central bank meeting.</content></source><source index=\"2\"><url>https://apnews.com/top</url><title>AP Top Headlines</title><content>Storm system moves east overnight.</content></source>"),
                // The row that blanked the screen (2026-08-26): an oversized
                // tool result mounted whole swung the transcript tail by
                // thousands of points, and the expanded row must render the
                // TRAILER, not the text. Keep this fixture huge.
                ToolCallRecord(name: "web_search", arguments: "{\"query\":\"deep research sweep\",\"count\":50}",
                               result: (1...80).map { n in
                                   "<source index=\"\(n)\"><url>https://example.com/page-\(n)</url><title>Result \(n)</title><content>Result \(n): a long extracted passage that runs on for a while so the combined payload is tens of thousands of characters.</content></source>"
                               }.joined(separator: "\n"))
            ],
            threadID: UUID(),
            totalDuration: 4.137,
            timeToFirstToken: 0.821,
            outputTokens: 312,
            isE2EEActive: false,
            teeVerification: .verified(.init(signingAddress: "0x4a8b3f2e9d1c7a"))
        ))
        .padding()
    }
}

/// The 4096-default failure: the numbers are the ones measured against Ollama
/// 0.32.4 running gemma4:latest, where a grounded bodega turn came back having
/// evaluated 392 of ~4,500 input tokens and the model answered a question it
/// could no longer see.
#Preview("Context truncated") {
    ScrollView {
        RequestDebugView(info: LastRequestDebugInfo(
            providerName: "ringzero",
            modelID: "gemma4:latest",
            url: URL(string: "https://ringzero.tailnet-name.ts.net:11434/v1/chat/completions"),
            requestHeaders: ["Content-Type": "application/json"],
            requestBodyJSON: "{ \"model\" : \"gemma4:latest\" }",
            responseBody: "AI is rapidly transforming healthcare across multiple domains…",
            toolCalls: [
                ToolCallRecord(name: "web_search", arguments: "{\"query\":\"what is an nyc city bodega\"}",
                               result: "<source index=\"1\"><url>https://en.wikipedia.org/wiki/Bodega</url><title>Bodega</title><content>A small owner-operated convenience store.</content></source>")
            ],
            threadID: UUID(),
            totalDuration: 65.1,
            timeToFirstToken: 50.5,
            outputTokens: 1110,
            promptBudget: PromptBudget(sentEstimate: 4_500, evaluated: 392),
            isE2EEActive: false,
            teeVerification: nil
        ))
        .padding()
    }
}

/// ON-DEVICE. `url == nil` is what makes a request on-device (there is no
/// endpoint). The stats are two rows at one size: the speed row leads, then the
/// chain without its rate — a screenshot of this card is how a phone's speed gets
/// reported, and Android prints the same two rows. NO engine load on the card:
/// the engine is built when the model is chosen, not per message (user, 2026-10-15).
/// A THINKING model on a warm machine — the card that prompted the question
/// of why a warm model took six seconds.
///
/// Every figure is measured against that server (2026-07-30, `gemma4:e4b` resident):
/// first delta on the wire at 0.6s, first VISIBLE character at 5.1s after 824
/// characters of reasoning, 124 tokens total for a two-word reply. The old chain read
/// `ttft 6.3s · gen 0.1s · 1874tok/s`, which described a machine that does not exist;
/// `think` names the wait, and the rate is over the window the tokens were actually
/// produced in.
#Preview("Request Debug View — thinking model") {
    ScrollView {
        RequestDebugView(info: LastRequestDebugInfo(
            providerName: "ringzero",
            modelID: "gemma4:e4b",
            url: URL(string: "https://ringzero.tailnet-name.ts.net:11434/v1/chat/completions"),
            requestHeaders: ["Content-Type": "application/json"],
            requestBodyJSON: "{ \"model\" : \"gemma4:e4b\", \"stream\" : true }",
            responseBody: "Ho.",
            toolCalls: [],
            threadID: UUID(),
            totalDuration: 6.4,
            timeToFirstToken: 6.3,
            thinkingTime: 4.5,
            outputTokens: 124,
            isE2EEActive: false,
            teeVerification: nil
        ))
        .padding()
    }
}

#Preview("Request Debug View — on-device, cold") {
    ScrollView {
        RequestDebugView(
            info: LastRequestDebugInfo(
                // What production ACTUALLY passes: `canonicalName(for:)` falls back
                // to the record's name, and `Provider.local` names the record after
                // the model — so this is "gemma 4 e2b", never a place like "on this
                // phone". This preview said the latter, which is why it did not show
                // the model printing twice; a preview that invents a string the app
                // can't produce is the same trap an earlier commit fixed for "OpenAI".
                providerName: "gemma 4 e2b",
                modelID: "google/gemma-4-e2b-it-litert-lm",
                url: nil,
                requestHeaders: nil,
                requestBodyJSON: """
                {
                  "messages" : [
                    { "role" : "user", "content" : "Summarize this in one line." }
                  ],
                  "model" : "google/gemma-4-e2b-it-litert-lm",
                  "stream" : true
                }
                """,
                responseBody: "A short summary, generated entirely on the phone.",
                toolCalls: [],
                threadID: UUID(),
                totalDuration: 4.412,
                timeToFirstToken: 3.402,
                outputTokens: 24,
                engineTimings: EngineTimings(prefillTokens: 212, prefillRate: 610, decodeRate: 52),
                onDeviceRun: OnDeviceRun(backend: "gpu", speculative: true),
                isE2EEActive: false,
                teeVerification: nil
            )
        )
        .padding()
    }
}

#Preview("E2EE Request Debug View") {
    ScrollView {
        RequestDebugView(info: LastRequestDebugInfo(
            providerName: "near.ai",
            modelID: "z-ai/glm-5.2",
            url: URL(string: "https://cloud-api.near.ai/v1/chat/completions"),
            requestHeaders: [
                "Authorization": "Bearer ••••••••",
                "Content-Type": "application/json",
                "X-Signing-Algo": "ed25519",
                "X-Encryption-Version": "4",
                "X-Client-Pub-Key": "25a56ed8edcd075800b3e46bc51db79ccf639feee3a21f7ae6a05eb6d3a8fcb1",
                "X-Model-Pub-Key": "40ef1aadbb12f26cf4c2d499b9e7a7b043da4388200715abed573fa135a561bb",
                "Accept": "text/event-stream"
            ],
            requestBodyJSON: """
            {
              "encrypted_request" : "d4c3153f80e220012744ec19b710052211e0ff5df190b2d031227907536a2f75815e89c4e24a45745d8aee8e0ad290c15d3427db4a607739be16c597a62e9461cf3a9f3691f288e756e7755e2bbbd62f6f091d59dd2cc63384e73e07825384fddc24c83e53b7431c65011a372b782d918bb72d92840e7bfc70bfbb27d2cd021dd3082ab5db7a6d71661d88f0dd689fcce41452a4a73a1f54a46520d88fe55aa3b2965e754f63ddb314e9db2ff7adb5df90f5895fa1957d1235de47f7f4feffcb209beaec892df003792e85d2c8e2d7bb53d72dc211f32253cc9aed88321458060b3326b2b1d866ee7beed82906429d6022ad971f3943cceaa841bf291945c7709dab68368f7525e0f5a2283dbe6ddaceffdeba299fd988de694d3bcc48cf61d88fe809691fa9cb95b789141e22aab1740ba788dfaf6c8769707132d6ea3ed5988ff06dd2e3251e43f0ce2d7ae5b3c57f34142918bfa1c0a0725597f100d85acb040075aee1a46c2552a5347276e34ea31cb1ea0911c2504914dd8a9872381774747a0a616a0c346d93c21be2c34fa99194db2b126247ec93e436266bc716c0390d06559bfa8f4c85d718cf22db827845bcbc1894bba063b7d89ec4e4921005484702a77dea50ccf7cb2b22c62ed1335956a82fe5a5f60df23ee0c386e43060474be53dc510968aee058fa2ec32e193e514a13e3e27cc057d2cc3cdda607aba48fe549b76802e12124e174e6e8ce395a64af318adace552182774175b56bb7ae2c455b89a69ef648cf32a69a7b216ee2e4612ff21e0f6752923714cebdf8defa4d3aae4d4ab5f3606",
              "model" : "z-ai/glm-5.2",
              "stream" : true
            }
            """,
            responseBody: "The model returned an encrypted response.",
            toolCalls: [],
            threadID: UUID(),
            totalDuration: 2.341,
            timeToFirstToken: 0.612,
            outputTokens: 187,
            isE2EEActive: true,
            teeVerification: .verified(.init(signingAddress: "0x4a8b3f2e9d1c7a"))
        ))
        .padding()
    }
}
