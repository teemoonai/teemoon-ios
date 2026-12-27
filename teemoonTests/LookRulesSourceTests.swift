//
//  LookRulesSourceTests.swift
//  teemoonTests
//
//  The 1.2.0 look's colour roles that a value test can't see, read from the sources (2026-11-29, the design-system
//  picks; android a dev commit, a dev commit, a dev commit, a dev commit, a dev commit at a dev commit).
//

import Foundation
import Testing

struct LookRulesSourceTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appending(component: "teemoon")

    private static func lines(_ path: String) throws -> [String] {
        try String(contentsOf: root.appending(path: path), encoding: .utf8).components(separatedBy: "\n")
    }

    private static func allSources() throws -> [(String, [String])] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100, "did not find the app sources at \(root.path)")
        return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
    }

    /// A selected check is ink everywhere (pick 6, android a dev commit): never the tint or the accent.
    @Test func aSelectedCheckIsInk() throws {
        var offenders: [String] = []
        for (name, lines) in try Self.allSources() {
            for (i, line) in lines.enumerated() where line.contains(#"Image(systemName: "checkmark")"#) {
                let next = lines[i..<min(i + 3, lines.count)].joined(separator: " ")
                if next.contains(".foregroundStyle(.tint)") || next.contains(".foregroundStyle(Color.accentColor)") { offenders.append("\(name):\(i + 1)") }
            }
        }
        #expect(offenders.isEmpty, "a tinted selected check → \(offenders)")
    }

    /// Row icons are plain ink; an action row keeps its tinted title (pick 4, the maintainer; android a dev commit).
    @Test func rowIconsAreInk() throws {
        var offenders: [String] = []
        for (name, lines) in try Self.allSources() {
            for (i, line) in lines.enumerated() where line.contains("glyphTint: Color.accentColor") || line.contains("glyphTint: .tint") {
                offenders.append("\(name):\(i + 1)")
            }
        }
        #expect(offenders.isEmpty, "a tinted row glyph → \(offenders)")
        let row = try Self.lines("Views/Where/WhereRow.swift").joined(separator: "\n")
        #expect(row.contains("var glyphTint: Color = .primary"), "a where row's glyph defaults to the ink")
    }

    /// Non-trust warnings draw the warning role, not the system orange (pick 5, android a dev commit).
    @Test func nonTrustWarningsDrawTheWarningRole() throws {
        let files = ["Views/Chat/DebugComponents.swift", "Views/Chat/RequestDebugView.swift", "Views/Chat/ErrorMessageView.swift",
                     "Views/Settings/DownloadingModelRow.swift", "Views/Settings/ModelDetailView.swift",
                     "Views/Where/WhereRow.swift", "Views/Settings/ModelBrowserView.swift"]
        var offenders: [String] = []
        for f in files {
            for (i, line) in try Self.lines(f).enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                && (line.contains("(.orange") || line.contains("Color.orange") || line.contains(", .orange)") || line.contains("? .orange")) {
                offenders.append("\(f):\(i + 1)")
            }
        }
        #expect(offenders.isEmpty, "the system orange as a warning → \(offenders)")
    }

    /// The request card's E2EE, encrypted and on-the-wire marks are the verified green, never the system green
    /// (android a dev commit: a claim the session established takes trust.ok).
    @Test func theRequestCardsSealedMarksAreTheVerifiedGreen() throws {
        var offenders: [String] = []
        for f in ["Views/Chat/DebugComponents.swift", "Views/Chat/RequestDebugView.swift"] {
            for (i, line) in try Self.lines(f).enumerated() where line.contains("(.green)") || line.contains("tint: .green") {
                offenders.append("\(f):\(i + 1)")
            }
        }
        #expect(offenders.isEmpty, "the system green on the request card → \(offenders)")
    }

    /// Chrome is ink in light and dark (pick 1, android a dev commit): the composer's + and the web chip when on.
    @Test func chromeIsInk() throws {
        let composer = try Self.lines("Views/Chat/ChatComposer.swift")
        let plus = try #require(composer.firstIndex { $0.contains(#"Image(systemName: "plus")"#) })
        #expect(!composer[plus...plus + 2].joined().contains("accentColor"), "the + is ink in dark too")
        let chip = try Self.lines("Views/Chat/WebSearchChip.swift").filter { $0.contains("case .on:") }
        #expect(chip.count == 2 && chip.allSatisfy { !$0.contains("accentColor") }, "the web chip on is ink: \(chip)")
    }
}
