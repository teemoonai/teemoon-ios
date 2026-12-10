//
//  RowFrameLogReleaseTests.swift
//  teemoonTests
//
//  pm 2026-12-07: after five failed phone traces, a frame recorder for the theme row in DEV installs only. The dev
//  install is a Release build, so "#if DEBUG" would not reach the phone: tools' install-dev.sh passes
//  -DTEEMOON_FRAME_LOG and nothing in the project may define it, so no store build can carry the recorder.
//

import Foundation
import Testing
@testable import teemoon

struct RowFrameLogReleaseTests {
    private static let flag = "TEEMOON_FRAME_LOG"
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// Lines naming the recorder outside an `#if TEEMOON_FRAME_LOG` block.
    static func unguarded(_ source: String) -> [String] {
        var depth: [Bool] = []   // per open #if: is it the flag's
        var out: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("#if") { depth.append(s.contains(flag)); continue }
            if s.hasPrefix("#endif") { _ = depth.popLast(); continue }
            if s.hasPrefix("#else") || s.hasPrefix("#elseif") { if !depth.isEmpty { depth[depth.count - 1] = false }; continue }
            if s.contains("RowFrameLog"), !depth.contains(true) { out.append(s) }
        }
        return out
    }

    @Test func theScannerCatchesALeak() {
        #expect(Self.unguarded("#if TEEMOON_FRAME_LOG\nRowFrameLog.frame()\n#endif").isEmpty)
        #expect(Self.unguarded("RowFrameLog.frame()").count == 1)
        #expect(Self.unguarded("#if TEEMOON_FRAME_LOG\n#else\nRowFrameLog.frame()\n#endif").count == 1)
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func noBuildConfigurationDefinesTheFlag() throws {
        let project = try String(contentsOf: Self.root.appendingPathComponent("teemoon.xcodeproj/project.pbxproj"), encoding: .utf8)
        #expect(!project.contains(Self.flag), "a build configuration defines \(Self.flag): it would ship in the store build")
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func everyUseIsBehindTheFlag() throws {
        let app = Self.root.appendingPathComponent("teemoon")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        var uses = 0
        for f in files {
            let code = try String(contentsOf: f, encoding: .utf8)
            guard code.contains("RowFrameLog") else { continue }
            uses += 1
            #expect(Self.unguarded(code).isEmpty, "\(f.lastPathComponent): \(Self.unguarded(code))")
        }
        #expect(uses >= 3, "the recorder, the row's hook and the glide's hook")
    }

    /// The test build is the Debug configuration: the flag is off here too.
    @Test func thisBuildHasNoRecorder() {
        #if TEEMOON_FRAME_LOG
        Issue.record("the test build compiled the recorder")
        #endif
    }
}
