//
//  ChatListThemeTests.swift
//  teemoonTests
//
//  The chats list is themed as settings is (themes apply to every view, pm 2026-11-30; the maintainer 2026-12-06: "the settings
//  view is fully themed but the chat list looks half themed"). Every shown theme, light and dark, and the largest text
//  size: a row's title in the theme's body font at a settings row label's weight, its preview and date in the theme's
//  secondary ink, and the section header in settings' header style.
//  The fonts are measured as the width a line takes (AppFontsTests' measure); the inks on the rendered pixels.
//  TEST_RUNNER_TEEMOON_RENDER_OUT=<dir> also writes the list and settings for each theme (ChatListRenderTests).
//

#if os(iOS)

import SwiftData
import SwiftUI
import Testing
import UIKit
import XCTest
@testable import teemoon

@MainActor
@Suite("Chat list is themed as settings")
struct ChatListThemeTests {
    struct Case: CustomStringConvertible {
        let theme: ThemeTokens
        let dark: Bool
        let size: DynamicTypeSize
        var scheme: ColorScheme { dark ? .dark : .light }
        var description: String { "\(theme.id.rawValue) \(dark ? "dark" : "light") \(size)" }
    }

    /// Every shown theme in light and dark at the default size; mochi and teemoon at the largest.
    static let cases: [Case] = Themes.shown.flatMap { t in [false, true].map { Case(theme: t, dark: $0, size: .large) } }
        + [Case(theme: Themes.mochi, dark: false, size: .accessibility5),
           Case(theme: Themes.teemoon, dark: true, size: .accessibility5)]

    private static var keep: [ModelContainer] = []
    private static let short = "two days in lisbon"
    private static let long = "two days in lisbon, then a slow week walking the coast"

    private func thread(_ title: String, reply: String? = nil) -> ChatThread {
        let c = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                    configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c)
        let t = ChatThread(); t.title = title; c.mainContext.insert(t)
        if let reply {
            c.mainContext.insert(Message(role: .user, content: title, thread: t))
            let m = Message(role: .assistant, content: reply, thread: t); m.timestamp = Date().addingTimeInterval(1)
            c.mainContext.insert(m)
        }
        return t
    }

    /// Under the root's fonts as ContentView sets them, in the case's theme, scheme and size.
    private func rooted(_ v: some View, _ c: Case) -> some View {
        v.modifier(AppFonts(theme: c.theme, design: .standard, width: .standard))
            .environment(\.theme, c.theme).environment(\.colorScheme, c.scheme).environment(\.dynamicTypeSize, c.size)
            .environment(AppSettings(defaults: UserDefaults(suiteName: "chat-list-theme")!))
    }

    private func width(_ v: some View, _ c: Case) -> CGFloat {
        UIHostingController(rootView: rooted(v.fixedSize(), c)).sizeThatFits(in: CGSize(width: 8000, height: 4000)).width
    }

    /// A settings row label's font at the row title's size: the theme's body font, or the system's, regular.
    @ViewBuilder private func expectedTitle(_ s: String, _ c: Case) -> some View {
        let size = ControlMetrics.sidebarTitleSize
        if let body = c.theme.type.body {
            Text(s).font(body.font(size: size, relativeTo: ScaledText.nearestStyle(to: size)))
        } else {
            Text(s).scaledFont(size: size)
        }
    }

    /// The date column cancels out: two titles' rows differ by exactly what the two titles differ by in the right font.
    @Test func theRowTitleIsInTheBodyFontAtTheSettingsLabelsWeight() {
        for c in Self.cases {
            let row = { (s: String) in width(ChatListRow(thread: thread(s), bucket: .earlier), c) }
            let got = row(Self.long) - row(Self.short)
            let want = width(expectedTitle(Self.long, c), c) - width(expectedTitle(Self.short, c), c)
            #expect(abs(got - want) < 0.75, "\(c): the title is not in the theme's body font: \(got) vs \(want)")
        }
    }

    /// A search result's matched words are bold in the theme's body font too (the maintainer 2026-11-12: a match must show).
    @Test func aTitlesMatchStillShowsBold() {
        let marked = "\(ChatSearchIndex.highlightOpen)two days in lisbon\(ChatSearchIndex.highlightClose)"
        for c in Self.cases {
            let t = thread(Self.short)
            let plain = width(ChatListRow(thread: t, bucket: .earlier), c)
            let bold = width(ChatListRow(thread: t, bucket: .earlier, markedTitle: marked), c)
            #expect(bold > plain + 1, "\(c): the matched words are not drawn bold: \(bold) vs \(plain)")
        }
    }

    /// The header is settings' own header style, whatever the section.
    @Test func theSectionHeaderIsSettingsHeaderStyle() {
        for c in Self.cases {
            for title in ["today", "earlier this week", "results"] {
                let got = width(ChatListSectionHeader(title: title, poster: nil), c)
                let settings = width(Text(title).textCase(.lowercase).modifier(LiftSectionLabel()), c)
                #expect(abs(got - settings) < 0.5, "\(c) \"\(title)\": \(got) vs settings' \(settings)")
            }
        }
    }

    /// The preview line and the date take the theme's ink2, in dark as in light.
    @Test func thePreviewAndDateAreInTheSecondaryInk() throws {
        for c in Self.cases where c.size == .large {
            let tokens = c.theme.tokens(dark: c.dark)
            let row = ChatListRow(thread: thread("lisbon", reply: "start in alfama in the morning"), bucket: .earlier)
                .padding(12).background(tokens.ground.uiColor.swiftUI)
            let r = ImageRenderer(content: rooted(row.fixedSize(), c))
            r.scale = 3
            let image = try #require(r.uiImage)
            let lines = InkLines(ContrastPixels(image), ground: tokens.ground.hex)
            try #require(lines.lines.count == 2, "\(c): \(lines.lines.count) lines of ink, not the title and the preview")
            let ink2 = tokens.ink2.hex
            let preview = lines.strongest(in: lines.lines[1], columns: nil)
            #expect(RenderedContrast.channelDelta(preview, ink2) <= 12,
                    "\(c): preview \(RenderedContrast.hex(preview)), ink2 \(RenderedContrast.hex(ink2))")
            let date = lines.strongest(in: lines.lines[0], columns: lines.lastCluster(in: lines.lines[0], gap: 7 * 3))
            #expect(RenderedContrast.channelDelta(date, ink2) <= 12,
                    "\(c): date \(RenderedContrast.hex(date)), ink2 \(RenderedContrast.hex(ink2))")
        }
    }
}

/// A rendered row's ink: its lines (pixel rows with ink, split at blank rows) and a line's clusters of columns.
private struct InkLines {
    let px: ContrastPixels
    let ground: UInt32
    var lines: [Range<Int>] = []

    init(_ px: ContrastPixels, ground: UInt32) {
        self.px = px; self.ground = ground
        var start: Int?
        for y in 0..<px.h {
            let ink = (0..<px.w).contains { RenderedContrast.channelDelta(px[$0, y], ground) > 40 }
            if ink, start == nil { start = y }
            if !ink, let s = start { lines.append(s..<y); start = nil }
        }
        if let s = start { lines.append(s..<px.h) }
    }

    func inkColumns(_ rows: Range<Int>) -> [Int] {
        (0..<px.w).filter { x in rows.contains { RenderedContrast.channelDelta(px[x, $0], ground) > 40 } }
    }

    /// The columns of the line's last run of ink after a gap wider than `gap` pixels.
    func lastCluster(in rows: Range<Int>, gap: Int) -> Range<Int> {
        let cols = inkColumns(rows)
        guard var start = cols.first, let end = cols.last else { return 0..<0 }
        for (a, b) in zip(cols, cols.dropFirst()) where b - a > gap { start = b }
        return start..<(end + 1)
    }

    /// The pixel standing furthest from the ground: a glyph's full-coverage ink.
    func strongest(in rows: Range<Int>, columns: Range<Int>?) -> UInt32 {
        var best = ground, delta = -1
        for y in rows { for x in columns ?? 0..<px.w {
            let d = RenderedContrast.channelDelta(px[x, y], ground)
            if d > delta { delta = d; best = px[x, y] }
        } }
        return best
    }
}

private extension UIColor {
    var swiftUI: Color { Color(uiColor: self) }
}

/// Not a gate: the chats list and settings, hosted as the sheet is, per shown theme in light and dark and mochi at the
/// largest size, written as PNGs for the side-by-side. Skips unless TEEMOON_RENDER_OUT is set
/// (xcodebuild: TEST_RUNNER_TEEMOON_RENDER_OUT=<dir>).
@MainActor
final class ChatListRenderTests: XCTestCase {
    private func thread(_ title: String, _ answer: String, in c: ModelContainer, ago: TimeInterval) {
        let t = ChatThread(); t.title = title; c.mainContext.insert(t)
        for (i, (role, text)) in [(Role.user, title), (.assistant, answer)].enumerated() {
            let m = Message(role: role, content: text, thread: t); m.timestamp = Date().addingTimeInterval(-ago + Double(i))
            c.mainContext.insert(m)
        }
        t.timestamp = Date().addingTimeInterval(-ago)
    }

    func testRenderChatListAndSettings() throws {
        guard let dir = ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"] else {
            throw XCTSkip("a render tool: set TEEMOON_RENDER_OUT")
        }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let runs = Themes.shown.flatMap { t in [false, true].map { (t, $0, DynamicTypeSize.large) } }
            + [(Themes.mochi, false, DynamicTypeSize.accessibility5)]
        for (theme, dark, size) in runs {
            let h = ContrastHost(theme: theme, dark: dark, size: size)
            let c = h.container()
            for (i, (title, answer)) in [("two days in lisbon", "Start in Alfama in the morning, before it gets busy."),
                                         ("a weeknight dinner with chickpeas", "About three days in a covered container."),
                                         ("how to repot a monstera", "Pick a pot one size up, with a drainage hole."),
                                         ("planning a slow walking trip", "Start in Porto and walk south.")].enumerated() {
                thread(title, answer, in: c, ago: [60, 90_000, 260_000, 900_000][i])
            }
            let suffix = "\(theme.id.rawValue)_\(dark ? "dark" : "light")\(size == .large ? "" : "_ax5")"
            let height: CGFloat = size == .large ? 874 : 1800
            for (name, frame) in [("chatlist", h.host(h.env(RenderListHost(), c), height: height)),
                                  ("settings", h.host(h.env(RenderSettingsHost(), c), height: height))] {
                let url = out.appendingPathComponent("\(name)_\(suffix).png")
                try frame.image.pngData()?.write(to: url)
                print("[render] \(url.path)")
            }
        }
        ContrastHost.retire()
    }
}

private struct RenderListHost: View {
    @FocusState var focused: Bool
    var body: some View { ChatsListView(currentThread: .constant(nil), isPromptFocused: $focused) }
}

private struct RenderSettingsHost: View {
    var body: some View {
        SettingsView(currentThread: .constant(nil), openToProviders: .constant(false), openToSearch: .constant(false))
    }
}

#endif
