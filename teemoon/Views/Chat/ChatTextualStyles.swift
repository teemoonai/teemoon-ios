//
//  ChatTextualStyles.swift
//  teemoon
//
//  The Textual styles both transcripts draw replies with. Apply them through `chatTextualStyles()` only,
//  so the streaming view, the saved row and the tests cannot disagree.
//

import SwiftUI
import Textual

extension View {
    func chatTextualStyles() -> some View {
        self
            .textual.tableStyle(MinimalChatTableStyle())
            .textual.tableCellStyle(MinimalChatTableCellStyle())
            .textual.codeBlockStyle(ChatCodeBlockStyle())
            .textual.paragraphStyle(ChatParagraphStyle())
            .modifier(ChatLinkStyle())
    }
}

/// A reply's links are the accent, underlined (pm 2026-11-29, android 3f2020d6): not Textual's own blue.
struct ChatLinkStyle: ViewModifier {
    @Environment(\.theme) private var theme

    static func style(_ theme: ThemeTokens) -> InlineStyle {
        InlineStyle.default.link(
            .foregroundColor(DynamicColor(light: theme.accentText(dark: false).color,
                                          dark: theme.accentText(dark: true).color)),
            .underlineStyle(.single))
    }

    func body(content: Content) -> some View {
        content.textual.inlineStyle(Self.style(theme))
    }
}

/// Textual's default paragraph (0.23 em between lines, 0.8 em above), with Lift's reply leading in light: 17 / 26.
struct ChatParagraphStyle: StructuredText.ParagraphStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textual.lineSpacing(.fontScaled(Self.lineSpacing(lift: LiftStyle.current(colorScheme))))
            .textual.blockSpacing(.fontScaled(top: 0.8))
    }

    /// SF body at 17 is 20.29 tall; 26 − 20.29 = 5.71, so 0.336 em between lines.
    static func lineSpacing(lift: LiftStyle?) -> CGFloat {
        guard let lift else { return 0.23 }
        return (lift.replyLineHeight - 20.29) / 17
    }
}

/// Textual's default code block with long lines wrapped. Tables keep scrolling: set `.wrap` here, never
/// on the whole transcript.
struct ChatCodeBlockStyle: StructuredText.CodeBlockStyle {
    func makeBody(configuration: Configuration) -> some View {
        StructuredText.DefaultCodeBlockStyle().makeBody(configuration: configuration)
            .textual.overflowMode(.wrap)
    }
}
