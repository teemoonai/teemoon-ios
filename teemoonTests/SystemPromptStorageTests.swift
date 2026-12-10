//
//  SystemPromptStorageTests.swift
//  teemoonTests
//
//  Audit 1.1.1 B2: the user-edited system prompt sat in UserDefaults — the preferences plist, which goes into
//  device backups and is not at the chat store's protection class. It now lives in `SystemPromptFile`, and a
//  1.1.0 install's copy is moved out of UserDefaults once, removed only after the file reads back the same text.
//  The protection class (`.completeUnlessOpen`, the chat store's) is not observable on the simulator: it reports
//  CompleteUntilFirstUserAuthentication for the prompt file and for a control hardened like the store alike, so the
//  class is asserted only where the control reads `.completeUnlessOpen` (a device).
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Settings — system prompt at rest (audit B2)")
struct SystemPromptStorageTests {
    private struct DiskFull: Error {}

    private let suite = "b2-system-prompt-\(UUID().uuidString)"
    private let dir = FileManager.default.temporaryDirectory.appending(path: "b2-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var file: SystemPromptFile { SystemPromptFile(url: dir.appending(path: "Application Support/system-prompt.txt")) }
    private var plist: URL {
        URL.libraryDirectory.appending(path: "Preferences/\(suite).plist")
    }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: plist)
    }

    /// A 1.1.0 install: the prompt only in UserDefaults, versioning already at 4.
    private func seed110(_ prompt: String) {
        defaults.set(prompt, forKey: UserDefaultsKey.systemPrompt)
        defaults.set(4, forKey: UserDefaultsKey.systemPromptVersion)
        defaults.synchronize()
    }

    /// The plist on disk. Only for a value never written: after a removal, cfprefsd rewrites the file on its own
    /// schedule (1.3 s to over 5 s on the simulator), so a removal is asserted in-process instead.
    private func plistHolds(_ marker: String) -> Bool {
        defaults.synchronize()
        guard let data = try? Data(contentsOf: plist) else { return false }
        let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        return dict?.values.contains { ($0 as? String)?.contains(marker) == true } ?? false
    }

    // (a)
    @Test func anEditLandsInTheProtectedFileAndNotInUserDefaults() throws {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults, promptFile: file)
        let marker = "b2-edit-\(UUID().uuidString)"
        settings.systemPrompt = "speak like \(marker)"

        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil, "UserDefaults still holds the prompt")
        #expect(!plistHolds(marker), "the preferences plist on disk still holds the prompt")
        #expect(file.read() == .text("speak like \(marker)"))
        let values = try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey, .fileProtectionKey])
        #expect(values.isExcludedFromBackup == true, "the prompt file goes into backups")
        // The control is hardened the way the chat store is; where the platform reports its class, ours must match.
        let control = dir.appending(path: "control")
        try Data("x".utf8).write(to: control)
        TeemoonApp.hardenFile(at: control)
        let controlClass = try control.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        print("B2 protection: prompt file \(values.fileProtection?.rawValue ?? "nil"), chat-store control \(controlClass?.rawValue ?? "nil")")
        if controlClass == .completeUnlessOpen {
            #expect(values.fileProtection == .completeUnlessOpen, "not the chat store's class")
        }
        #expect(settings.systemPrompt == "speak like \(marker)")
        #expect(AppSettings(defaults: defaults, promptFile: file).systemPrompt == "speak like \(marker)", "a relaunch lost the edit")
    }

    // (b)
    @Test func a110InstallMovesThePromptOutOfUserDefaults() {
        defer { cleanUp() }
        seed110("a 1.1.0 custom prompt")

        let settings = AppSettings(defaults: defaults, promptFile: file)

        #expect(settings.systemPrompt == "a 1.1.0 custom prompt", "the prompt the app uses changed")
        #expect(file.read() == .text("a 1.1.0 custom prompt"))
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil, "the UserDefaults copy was kept")
        #expect(!defaults.dictionaryRepresentation().values.contains { ($0 as? String) == "a 1.1.0 custom prompt" })
        #expect(AppSettings(defaults: defaults, promptFile: file).systemPrompt == "a 1.1.0 custom prompt")
    }

    @Test func a110InstallOnTheDefaultMovesTheSameWay() {
        defer { cleanUp() }
        seed110(AppSettings.defaultSystemPrompt)

        let settings = AppSettings(defaults: defaults, promptFile: file)

        #expect(settings.systemPrompt == AppSettings.defaultSystemPrompt)
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil)
    }

    // (c)
    @Test func aFailedWriteKeepsTheUserDefaultsCopyUntilALaterLaunchMovesIt() {
        defer { cleanUp() }
        seed110("kept through a full disk")
        var failing = file
        failing.writeFault = { _ in throw DiskFull() }

        let settings = AppSettings(defaults: defaults, promptFile: failing)

        #expect(settings.systemPrompt == "kept through a full disk")
        #expect(defaults.string(forKey: UserDefaultsKey.systemPrompt) == "kept through a full disk", "the only copy was removed")

        let next = AppSettings(defaults: defaults, promptFile: file)
        #expect(next.systemPrompt == "kept through a full disk")
        #expect(file.read() == .text("kept through a full disk"))
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil)
    }

    @Test func aWriteThatDoesNotReadBackKeepsTheUserDefaultsCopy() {
        defer { cleanUp() }
        seed110("kept through a torn write")
        var torn = file
        torn.writeFault = { String($0.prefix(4)) }

        _ = AppSettings(defaults: defaults, promptFile: torn)

        #expect(defaults.string(forKey: UserDefaultsKey.systemPrompt) == "kept through a torn write", "removed on an unverified write")
        let next = AppSettings(defaults: defaults, promptFile: file)
        #expect(next.systemPrompt == "kept through a torn write")
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil)
    }

    @Test func anEditWhoseWriteFailsIsNotLost() {
        defer { cleanUp() }
        var failing = file
        failing.writeFault = { _ in throw DiskFull() }
        let settings = AppSettings(defaults: defaults, promptFile: failing)

        settings.systemPrompt = "typed on a full disk"

        #expect(settings.systemPrompt == "typed on a full disk")
        let next = AppSettings(defaults: defaults, promptFile: file)
        #expect(next.systemPrompt == "typed on a full disk", "the edit was lost")
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil, "the next launch did not move it")
    }

    @Test func anEditWhoseWriteFailsOverAnOlderFileIsNotLost() {
        defer { cleanUp() }
        AppSettings(defaults: defaults, promptFile: file).systemPrompt = "the older prompt"
        var failing = file
        failing.writeFault = { _ in throw DiskFull() }
        let settings = AppSettings(defaults: defaults, promptFile: failing)

        settings.systemPrompt = "the newer prompt"

        #expect(settings.systemPrompt == "the newer prompt")
        #expect(AppSettings(defaults: defaults, promptFile: file).systemPrompt == "the newer prompt", "the older file won")
    }

    // (d)
    @Test func resetRemovesTheFile() {
        defer { cleanUp() }
        let settings = AppSettings(defaults: defaults, promptFile: file)
        settings.systemPrompt = "to be reset"
        #expect(FileManager.default.fileExists(atPath: file.url.path))

        settings.resetSystemPrompt()

        #expect(!FileManager.default.fileExists(atPath: file.url.path), "reset left the custom prompt on disk")
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil)
        #expect(settings.systemPrompt == AppSettings.defaultSystemPrompt)
        #expect(AppSettings(defaults: defaults, promptFile: file).systemPrompt == AppSettings.defaultSystemPrompt)
    }

    @Test func anOldDefaultIsStillReplacedOnAVersionBump() {
        defer { cleanUp() }
        defaults.set("you are a helpful assistant", forKey: UserDefaultsKey.systemPrompt)
        defaults.set(3, forKey: UserDefaultsKey.systemPromptVersion)

        let settings = AppSettings(defaults: defaults, promptFile: file)

        #expect(settings.systemPrompt == AppSettings.defaultSystemPrompt)
        #expect(defaults.object(forKey: UserDefaultsKey.systemPrompt) == nil)
        #expect(defaults.integer(forKey: UserDefaultsKey.systemPromptVersion) == 4)
    }
}
