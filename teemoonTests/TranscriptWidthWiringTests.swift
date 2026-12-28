//
//  TranscriptWidthWiringTests.swift
//  teemoonTests
//
//  protects: the reader's place through a width change in Release too. 2026-12-27: the wiring sat in an `#if DEBUG`
//  beside the trace's hooks, so tests and Debug builds held the reader and the app people get did not.
//

import Foundation
import Testing
@testable import teemoon

@Suite(.enabled(if: TestFixture.sourceTreeAvailable()))
struct TranscriptWidthWiringTests {
    /// The lines of `source` that a Release build compiles: `#if DEBUG` branches dropped, their `#else` kept.
    static func release(_ source: String) -> [String] {
        var out: [String] = [], stack: [(debug: Bool, live: Bool)] = []
        for line in source.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#if ") {
                let debug = t.contains("DEBUG") && !t.contains("!DEBUG")
                stack.append((debug, !debug))
            } else if t.hasPrefix("#else"), let top = stack.popLast() {
                stack.append((top.debug, top.debug ? true : top.live))
            } else if t.hasPrefix("#endif") {
                _ = stack.popLast()
            } else if stack.allSatisfy(\.live) {
                out.append(line)
            }
        }
        return out
    }

    @Test func theWidthHookIsWiredInRelease() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("teemoon/Views/Chat/TranscriptCollectionView.swift"),
                                encoding: .utf8)
        let lines = Self.release(source)
        #expect(lines.contains { $0.contains("view.willChangeWidth = ") }, "wired in Debug only, or not at all")
        #expect(lines.contains { $0.contains("willChangeWidth?(") }, "never called in Release")
        #expect(lines.contains { $0.contains("func widthWillChange(") })
    }

    @Test func theCheckSeesADebugOnlyLine() {
        let source = "a\n#if DEBUG\nb\n#else\nc\n#endif\n#if os(iOS)\nd\n#if DEBUG\ne\n#endif\n#endif\nf"
        #expect(Self.release(source) == ["a", "c", "d", "f"])
    }
}
