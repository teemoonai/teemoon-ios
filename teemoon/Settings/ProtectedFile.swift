//
//  ProtectedFile.swift
//  teemoon
//
//  A small file of user data at the chat store's protection class, out of backups. Never write user data to
//  UserDefaults instead (a backed-up plist); SystemPromptStorageTests and SealedModelsStorageTests pin it.
//

import Foundation

struct ProtectedFile: Sendable {
    enum Read: Equatable { case absent, data(Data), unreadable }

    let url: URL
    /// Tests only: throws, or returns the bytes that land instead (a torn write).
    var writeFault: (@Sendable (Data) throws -> Data)?

    init(url: URL, writeFault: (@Sendable (Data) throws -> Data)? = nil) {
        self.url = url
        self.writeFault = writeFault
    }

    /// `.unreadable` is not `.absent`: a locked device cannot open a `.completeUnlessOpen` file it did not keep open.
    func read() -> Read {
        do {
            return .data(try Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return .absent
        } catch {
            return FileManager.default.fileExists(atPath: url.path) ? .unreadable : .absent
        }
    }

    /// Atomic, the chat store's class (`.completeUnlessOpen`, see `TeemoonApp.hardenFile`), then out of backups:
    /// the atomic rename drops the flag, so it is set after every write.
    func write(_ data: Data) throws {
        let bytes = try writeFault?(data) ?? data
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try target.setResourceValues(values)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
