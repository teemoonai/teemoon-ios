//
//  ReadyNoticeOffer.swift
//  teemoon
//
//  Above the composer, in the chat whose reply finished while the app was away: one line offering the heads-up
//  (ReadyNoticeCenter.offerShows). Only "allow" raises the system prompt.
//

import SwiftUI

struct ReadyNoticeOffer: View {
    @Environment(\.theme) private var theme
    var onAllow: () -> Void
    var onNotNow: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "bell").font(.caption).foregroundStyle(.secondary)
            Text(ReadyNotice.Words.offerLine)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(ReadyNotice.Words.offerNotNow, action: onNotNow)
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("chat.readyNoticeOffer.notNow")
            Button(ReadyNotice.Words.offerAllow, action: onAllow)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("chat.readyNoticeOffer.allow")
        }
        .textCase(.lowercase)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        // Opaque: the card floats over the transcript (no shelf on iOS); a see-through fill shows its glyphs at the edge.
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            ZStack {
                #if canImport(UIKit)
                shape.fill(theme.groundColor)
                #else
                shape.fill(PlatformColors.background)
                #endif
                shape.fill(PlatformColors.secondaryBackground.opacity(ChatGlassFade.panelFill))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.readyNoticeOffer")
    }
}

#Preview {
    VStack(spacing: 0) {
        Text("(see-through check) ((((((((((((((((((((((").font(.body.monospaced())
        ReadyNoticeOffer(onAllow: {}, onNotNow: {}).padding(.top, -14)
    }
    .padding()
}
