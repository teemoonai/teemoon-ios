//
//  DebugComponents.swift
//  teemoon

import SwiftUI

// MARK: - CardDisclosure

extension EnvironmentValues {
    /// Called just before the reader opens or closes a section of the card under the chat, with the tapped row's frame in
    /// the card (`CardSpace`): the change of height is then theirs, and the transcript shows the section instead of
    /// following the card to its foot (docs/MOTION.md). Set by the transcript; elsewhere it does nothing.
    @Entry var cardSectionWillToggle: @MainActor (CGRect?) -> Void = { _ in }
}

/// The hosted card's own coordinates: scrolling the chat never changes a frame in them.
enum CardSpace {
    static let name = "transcript.card"
}

/// Opens or closes a section of the request or failure card. A row uses `CardSectionButton`; never toggle a section any
/// other way, or the transcript glides to the card's new foot.
@propertyWrapper
struct CardDisclosure: DynamicProperty {
    @Environment(\.themeMotion) private var motion
    @Environment(\.cardSectionWillToggle) private var willToggle

    init() {}

    @MainActor var wrappedValue: @MainActor (_ open: Binding<Bool>, _ row: CGRect?) -> Void {
        let animation = motion.disclosure.animation, willToggle = self.willToggle
        return { open, row in
            willToggle(row)
            withAnimation(animation) { open.wrappedValue.toggle() }
        }
    }
}

/// A card section's row: the tap opens or closes what is under it.
struct CardSectionButton<Label: View>: View {
    @Binding var isOpen: Bool
    @ViewBuilder let label: () -> Label
    @CardDisclosure private var disclose
    @State private var place = CardRowPlace()

    init(_ isOpen: Binding<Bool>, @ViewBuilder label: @escaping () -> Label) {
        _isOpen = isOpen
        self.label = label
    }

    var body: some View {
        // The whole row, its empty middle too: a plain button takes only what its label draws.
        Button { disclose($isOpen, place.frame) } label: { label().contentShape(Rectangle()) }
            .keepsPlace(in: place)
    }
}

/// Where a row is in its card. A reference: a new frame redraws nothing.
@MainActor final class CardRowPlace {
    var frame: CGRect?
}

private extension View {
    func keepsPlace(in place: CardRowPlace) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CardSpace.name)) } action: { place.frame = $0 }
    }
}

// MARK: - EncryptedBodyDebugRow

/// Collapsible request body row for E2EE requests.
///
/// Shows BOTH bodies when both are known: the plaintext the request was built
/// from, and the sealed bytes that actually left the device. Showing only one
/// is what made this row misleading — it printed the plaintext under a green
/// "encrypted" label, which is the worst available outcome for the one surface
/// whose job is to prove the claim.
///
/// `sealed` defaults to a compact view that truncates hex ciphertext with byte
/// counts; a toggle switches it to the full raw hex.
struct EncryptedBodyDebugRow: View {
    @Environment(\.cardSectionWillToggle) private var willToggle
    @State private var panePicker = CardRowPlace()
    /// The plaintext the request was assembled from.
    let content: String
    /// The bytes that went on the wire. nil when sealing did not change them.
    var sealed: String?
    var initiallyExpanded: Bool = false
    @State private var expanded: Bool
    @State private var showFull = false

    init(content: String, sealed: String? = nil, initiallyExpanded: Bool = false) {
        self.content = content
        self.sealed = sealed
        self.initiallyExpanded = initiallyExpanded
        self._expanded = State(initialValue: initiallyExpanded)
    }

    private func show(full: Bool) {
        guard showFull != full else { return }
        willToggle(panePicker.frame)
        showFull = full
    }

    @ViewBuilder
    private func pane(_ caption: String, _ text: String, tint: Color) -> some View {
        Text(caption)
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.top, 2)
        Text(text)
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
    }

    var body: some View {
        Divider().padding(.leading, 12)
        CardSectionButton($expanded) {
            HStack {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .scaledFont(size: 9)
                    .foregroundStyle(.quaternary)
                Text("request body")
                    .modifier(DebugText(.label))
                Text("encrypted")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(teeVerified)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)

        if expanded {
            HStack(spacing: 0) {
                Button { show(full: false) } label: {
                    Text("compact")
                        .font(.system(.caption2, design: .monospaced, weight: showFull ? .regular : .semibold))
                        .foregroundStyle(showFull ? .secondary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(showFull ? .clear : Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                Button { show(full: true) } label: {
                    Text("full")
                        .font(.system(.caption2, design: .monospaced, weight: showFull ? .semibold : .regular))
                        .foregroundStyle(showFull ? .secondary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(showFull ? Color.secondary.opacity(0.12) : .clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .keepsPlace(in: panePicker)

            // Wire first, then plaintext. The order is the argument: what
            // anyone in the middle gets, and only then what it was made from.
            if let sealed {
                pane("on the wire", showFull ? sealed : compactRequestBody(sealed), tint: teeVerified)
                pane("on this device — never sent in this form", content, tint: WarningTone.color)
            } else {
                Text(showFull ? content : compactRequestBody(content))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
    }
}

// MARK: - ToolCallDebugRow

/// A collapsible row for a single tool call. When expanded it shows two nested
/// subsections: the raw JSON representation and the text sent to the LLM.
struct ToolCallDebugRow: View {
    let label: String
    let subtitle: String?
    let rawJSON: String?
    let processedForLLM: String
    @State private var expanded: Bool
    @State private var rawExpanded = false
    @State private var llmExpanded = false

    init(label: String, subtitle: String? = nil, rawJSON: String?, processedForLLM: String, initiallyExpanded: Bool = false) {
        self.label = label
        self.subtitle = subtitle
        self.rawJSON = rawJSON
        self.processedForLLM = processedForLLM
        self._expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        Divider().padding(.leading, 12)
        CardSectionButton($expanded) {
            HStack {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .scaledFont(size: 9)
                    .foregroundStyle(.quaternary)
                Text(label)
                    .modifier(DebugText(.label))
                    .lineLimitGrowing(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)

        if let subtitle {
            Text(subtitle)
                .modifier(DebugText(.subtitle))
                .padding(.leading, 28)
                .padding(.trailing, 12)
                .padding(.bottom, 4)
        }

        if expanded {
            if let rawJSON {
                Divider().padding(.leading, 24)
                CardSectionButton($rawExpanded) {
                    HStack {
                        Image(systemName: rawExpanded ? "chevron.down" : "chevron.right")
                            .scaledFont(size: 9)
                            .foregroundStyle(.quaternary)
                        Text("raw json")
                            .modifier(DebugText(.label))
                        Spacer()
                    }
                    .padding(.leading, 24)
                    .padding(.trailing, 12)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                if rawExpanded {
                    Text(rawJSON)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(.leading, 24)
                        .padding(.trailing, 12)
                        .padding(.bottom, 6)
                }
            }
            Divider().padding(.leading, 24)
            CardSectionButton($llmExpanded) {
                HStack {
                    Image(systemName: llmExpanded ? "chevron.down" : "chevron.right")
                        .scaledFont(size: 9)
                        .foregroundStyle(.quaternary)
                    Text("processed for llm")
                        .modifier(DebugText(.label))
                    Spacer()
                }
                .padding(.leading, 24)
                .padding(.trailing, 12)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            if llmExpanded {
                Text(processedForLLM)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(.leading, 24)
                    .padding(.trailing, 12)
                    .padding(.bottom, 6)
            }
        }
    }
}

// MARK: - InlineDebugRow

struct InlineDebugRow: View {
    let label: String
    let value: String
    var scrollable: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Divider().padding(.leading, 12)
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .modifier(DebugText(.label))
            // Light wraps the value whole (one line scrolling sideways read as cut); dark keeps its scroll.
            if scrollable && LiftStyle.current(colorScheme) == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(value)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
            } else {
                Text(value)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - CollapsibleDebugRow

struct CollapsibleDebugRow: View {
    let label: String
    let content: String
    @State private var expanded: Bool

    init(label: String, content: String, initiallyExpanded: Bool = false) {
        self.label = label
        self.content = content
        self._expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        Divider().padding(.leading, 12)
        CardSectionButton($expanded) {
            HStack {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .scaledFont(size: 9)
                    .foregroundStyle(.quaternary)
                Text(label)
                    .modifier(DebugText(.label))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)

        if expanded {
            Text(content)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
    }
}

// MARK: - TitleRequestDebugRow

/// The chat's title request inside the turn's card: closed, "title request · 0.5s · 11tok"; open, its own url, timing,
/// headers, body and response. Never merged into the turn's rows.
struct TitleRequestDebugRow: View {
    let info: LastRequestDebugInfo
    @State private var expanded = false

    static func summary(_ info: LastRequestDebugInfo) -> String {
        (["title request"] + [info.totalDuration.map(\.debugFormatted), info.outputTokens.map { "\($0)tok" }].compactMap { $0 })
            .joined(separator: " · ")
    }

    var body: some View {
        Divider().padding(.leading, 12)
        CardSectionButton($expanded) {
            HStack {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .scaledFont(size: 9)
                    .foregroundStyle(.quaternary)
                Text(Self.summary(info))
                    .modifier(DebugText(.label))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.titleRequestRow")
        .accessibilityValue(info.isE2EEActive ? "E2EE" : "not-e2ee")

        if expanded {
            VStack(alignment: .leading, spacing: 0) {
                if let url = info.url {
                    InlineDebugRow(label: "url", value: url.absoluteString, scrollable: true)
                }
                if let timing = info.cardTimingLine {
                    Text(timing)
                        .modifier(DebugText(.stats))
                        .fixedSize(horizontal: false, vertical: true)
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
                if let response = info.responseBody, !response.isEmpty {
                    CollapsibleDebugRow(label: "response", content: response)
                }
            }
            .padding(.leading, 12)
        }
    }
}

// MARK: - Previews

#Preview("E2EE Compact Body") {
    ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            EncryptedBodyDebugRow(
                content: """
                {
                  "messages" : [
                    {
                      "content" : "437bcbd1e9b1889d28c468fe75bd5fff838953bd4f02cedaa5befa29fcf4c018e61af95ba7465764a56c27af92591ae050c4ea428d350ecb3c87df019ddbc29bad23486942f6b96d20bf67af4daa20d205d79a511f04cc6d86c3055bf5b9e18be45c61c9188442522e5d6c459bbafbaca",
                      "role" : "system"
                    },
                    {
                      "content" : "cec2c588a87e71889ee2dc89da572b8590ac69ef2094fb89349765a1670ce23d1d378234fdf39ea4791b941050b6ffe62ebe3cad74fd2352c89ae81a088729f03",
                      "role" : "user"
                    },
                    {
                      "content" : "",
                      "role" : "assistant",
                      "tool_calls" : [
                        {
                          "type" : "function",
                          "function" : {
                            "name" : "891ab5883d36cb984f0fb8110808cfb8c6d2d45678db1e5ef049208b5e58050bdc4c79154138d711f9d0e6f332f8f7c88472757c4cd81c406d9d83e2fe061b38de5f8ee09fd24e14ae87477d62be3f41c464",
                            "arguments" : "d3b9a03a316d9e2846841869cd5dee6b74fab7f1a27ce313919651cddb35b75124af8e0e9d2db3391a8f88e2bddd3a528ca618efb67b7fc978594f15b1b217b603651d4dec08c0689389ce445d8a51736f7243b9b49dd995bbe77c8fe6d053f0aacebcc179b78dbe388d5dbad65a170cee"
                          }
                        }
                      ]
                    }
                  ]
                }
                """,
                initiallyExpanded: true
            )
        }
        .fontDesign(.monospaced)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
        .padding()
    }
}

#Preview("Tool Row Expanded") {
    ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "hammer.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("OpenAI")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                Text("HTTP 200")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ToolCallDebugRow(
                label: "tool: web_search · fresh:pd · n:10 -> 2",
                subtitle: "\"weather today San Francisco\"",
                rawJSON: """
                {
                  "grounding" : {
                    "generic" : [
                      { "url" : "https://sfgate.com/weather", "title" : "SF Weather", "snippet" : "62°F, partly cloudy skies in San Francisco." },
                      { "url" : "https://weather.com/sf",     "title" : "Weather.com SF", "snippet" : "Expect partly cloudy skies with a high of 65°F." }
                    ]
                  }
                }
                """,
                processedForLLM: "SOURCE sfgate.com | https://sfgate.com/weather\nSF Weather\n62°F, partly cloudy skies in San Francisco.\n\n---\n\nSOURCE weather.com | https://weather.com/sf\nWeather.com SF\nExpect partly cloudy skies with a high of 65°F.",
                initiallyExpanded: true
            )
        }
        .fontDesign(.monospaced)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
        .padding()
    }
}

// MARK: - DebugText

/// The developer cards' words (1.1.2 light polish, android 1c1a0262; the maintainer 2026-11-28 "Park themes, fix light", variant
/// "1 white card"): in light, row labels are sans in the label ink and subtitles sans in the secondary, and monospace stays
/// on data only. Dark draws every one as 1.1.1 did. Explicit designs: the card sets `.fontDesign(.monospaced)`.
struct DebugText: ViewModifier {
    enum Role { case label, subtitle, stats }
    let role: Role
    init(_ role: Role) { self.role = role }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let light = LiftStyle.current(colorScheme) != nil
        content
            .font(light && role != .stats ? .system(role == .label ? .caption : .caption2, design: .default,
                                                    weight: role == .label ? .medium : .regular)
                                          : .system(.caption2, design: .monospaced))
            .foregroundStyle(Self.style(role, light: light, theme.light))
    }

    static func style(_ role: Role, light: Bool, _ t: ColorTokens) -> AnyShapeStyle {
        switch (role, light) {
        case (.label, true): AnyShapeStyle(t.ink.color)
        case (.subtitle, true): AnyShapeStyle(t.ink2.color)
        case (.stats, true): AnyShapeStyle(t.ink.opacity(0.78).color)
        case (.label, false), (.stats, false): AnyShapeStyle(.secondary)
        case (.subtitle, false): AnyShapeStyle(.secondary)
        }
    }
}
