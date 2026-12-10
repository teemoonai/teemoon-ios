//
//  SystemPromptFile.swift
//  teemoon
//
//  The user's system prompt at rest: a `ProtectedFile` beside the chat store.
//  Never put it back in UserDefaults (a backed-up plist); SystemPromptStorageTests pins it.
//

import Foundation

struct SystemPromptFile {
    enum Read: Equatable { case absent, text(String), unreadable }

    let file: ProtectedFile
    /// Tests only: throws, or returns the bytes that land instead of the text (a torn write).
    var writeFault: ((String) throws -> String)?

    var url: URL { file.url }

    init(url: URL) { file = ProtectedFile(url: url) }

    static let app = SystemPromptFile(url: URL.applicationSupportDirectory.appending(path: "system-prompt.txt"))

    func read() -> Read {
        switch file.read() {
        case .absent: .absent
        case .unreadable: .unreadable
        case .data(let data): String(data: data, encoding: .utf8).map(Read.text) ?? .unreadable
        }
    }

    func write(_ text: String) throws {
        try file.write(Data((try writeFault?(text) ?? text).utf8))
    }

    func remove() { file.remove() }
}
