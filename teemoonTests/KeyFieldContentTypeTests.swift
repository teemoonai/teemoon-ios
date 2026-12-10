//
//  KeyFieldContentTypeTests.swift
//  teemoonTests
//
//  An API key field is not a login password: `.password` makes iOS offer Passwords' save and fill on it. Every key field
//  uses `.oneTimeCode`, as the provider key field does (pm 2026-12-03: the Brave search key field used `.password`).
//

import Foundation
import Testing

struct KeyFieldContentTypeTests {
    @Test func noKeyFieldIsTypedAsALoginPassword() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon")
        var hits: [String] = []
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (i, line) in text.components(separatedBy: "\n").enumerated() where line.contains(".textContentType(.password)") {
                hits.append("\(url.lastPathComponent):\(i + 1)")
            }
        }
        #expect(hits.isEmpty, "key fields typed as a login password: \(hits)")
    }
}
