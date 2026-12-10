//
//  RenameRenderTests.swift — renders the rename sheet to PNG beside android's rename-variants sheets (02_sheet-empty,
//  03_sheet-text; the field now opens on the shown title, selected: pm 2026-11-30). A tool, not a gate: no asserts, and it skips unless TEEMOON_RENDER_RENAME=1 (xcodebuild:
//  TEST_RUNNER_TEEMOON_RENDER_RENAME=1, TEST_RUNNER_TEEMOON_RENDER_OUT=<dir>). The sheet's content is drawn in place at the
//  medium detent over a plain ground: no keyboard, no grabber, and the bar's glass pills do not capture.
//

#if os(iOS)
import SwiftData
import SwiftUI
import XCTest
@testable import teemoon

@MainActor
final class RenameRenderTests: XCTestCase {
    private static var keep: [ModelContainer] = []

    private var outDir: URL {
        ProcessInfo.processInfo.environment["TEEMOON_RENDER_OUT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rename-ios")
    }

    static let firstWords = "what should i pack for a weekend in lisbon in march?"

    private func thread(_ title: String?, firstWords: String? = RenameRenderTests.firstWords) -> ChatThread {
        let c = try! ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                    configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.keep.append(c)
        let t = ChatThread(); t.title = title; c.mainContext.insert(t)
        if let firstWords { c.mainContext.insert(Message(role: .user, content: firstWords, thread: t)) }
        return t
    }

    private func shoot(_ name: String, _ thread: ChatThread, dark: Bool, size: DynamicTypeSize = .large) throws {
        // In place at the medium detent: a presented sheet captures with its rows and text in different appearances.
        let root = ZStack(alignment: .bottom) {
            Color.gray.opacity(0.3).ignoresSafeArea()
            RenameChatSheet(thread: thread).environment(\.dynamicTypeSize, size)
                .frame(height: 437)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 38, topTrailingRadius: 38))
        }
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<12 { window.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
        let img = UIGraphicsImageRenderer(bounds: window.bounds).image { ctx in window.layer.render(in: ctx.cgContext) }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let url = outDir.appendingPathComponent("\(name).png")
        try img.pngData()?.write(to: url)
        print("[render] \(url.path)")
        window.isHidden = true
    }

    func testRenderSheet() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEEMOON_RENDER_RENAME"] == "1", "a render tool, not a test")
        // open: no stored title, so the field holds the first words, selected; text: a renamed chat; empty: the placeholder
        for (suffix, dark, size) in [("light", false, DynamicTypeSize.large), ("dark", true, .large),
                                     ("dark-largest", true, .accessibility5)] {
            try shoot("02_sheet-open_\(suffix)", thread(nil), dark: dark, size: size)
            try shoot("03_sheet-text_\(suffix)", thread("lisbon weekend"), dark: dark, size: size)
            try shoot("02b_sheet-empty_\(suffix)", thread(nil, firstWords: nil), dark: dark, size: size)
        }
    }
}

#endif
