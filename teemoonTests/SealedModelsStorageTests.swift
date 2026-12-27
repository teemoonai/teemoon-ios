//
//  SealedModelsStorageTests.swift
//  teemoonTests
//
//  Audit 1.1.1 B1 (review): the near.ai ids a request went out sealed to sat in UserDefaults, which is in device backups.
//  They now live in `Application Support/nearai-sealed-models.json` (a `ProtectedFile`, the chat store's class, out of
//  backups). An early-1.1.1 install's key is merged in (union) and removed only once the file reads back the union.
//  Dropping an id silently skips a downgrade ask, so every failure keeps the id: a failed write leaves it in the key,
//  and a list that can't be read (a locked, cold start) makes the active plain near.ai model ask, not send plain.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("Sealed-model list at rest (audit 1.1.1 B1)", .serialized)
struct SealedModelsStorageTests {
    private struct DiskFull: Error {}

    private let suite = "b1-sealed-\(UUID().uuidString)"
    private let dir = FileManager.default.temporaryDirectory.appending(path: "b1s-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let model = "z-ai/b1s-\(UUID().uuidString.prefix(8).lowercased())"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var url: URL { dir.appending(path: "Application Support/nearai-sealed-models.json") }

    /// A launch: a new instance on the same defaults and file, with nothing in memory.
    private func launch(_ fault: (@Sendable (Data) throws -> Data)? = nil) -> SealedModels {
        SealedModels(defaults: defaults, file: ProtectedFile(url: url, writeFault: fault))
    }

    private func onDisk() -> Set<String>? {
        guard case .data(let data) = ProtectedFile(url: url).read() else { return nil }
        return (try? JSONDecoder().decode([String].self, from: data)).map(Set.init)
    }

    private func seedFile(_ ids: [String]) throws {
        try ProtectedFile(url: url).write(JSONEncoder().encode(ids))
    }

    /// An early-1.1.1 install: the ids only in UserDefaults.
    private func seedKey(_ ids: [String]) {
        defaults.set(ids, forKey: SealedModels.key)
    }

    private func cleanUp() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func session(tier: NearAIModelCatalog.Confidentiality, sealed: SealedModels) -> ConfidentialSession {
        var provider = Provider.nearAI
        provider.model = model
        NearAIModelCatalog.recordTiers([model: tier])
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let s = ConfidentialSession(providers: store, sealedModels: sealed)
        s.attestationTask?.cancel()
        return s
    }

    @Test func anArmedIdLandsInTheFileAndNotInUserDefaults() throws {
        defer { cleanUp() }
        launch().arm(model)

        #expect(defaults.object(forKey: SealedModels.key) == nil, "UserDefaults holds the id")
        #expect(onDisk() == [model])
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey, .fileProtectionKey])
        #expect(values.isExcludedFromBackup == true, "the list goes into backups")
        let control = dir.appending(path: "control")
        try Data("x".utf8).write(to: control)
        TeemoonApp.hardenFile(at: control)
        if try control.resourceValues(forKeys: [.fileProtectionKey]).fileProtection == .completeUnlessOpen {
            #expect(values.fileProtection == .completeUnlessOpen, "not the chat store's class")
        }
        #expect(launch().read == .ids([model]), "a relaunch lost the id")
    }

    @Test func anEarlyInstallMovesItsIdsOutOfUserDefaultsWithTheUnion() throws {
        defer { cleanUp() }
        try seedFile(["z-ai/in-file"])
        seedKey(["z-ai/in-key", "z-ai/in-file"])

        let sealed = launch()
        sealed.moveOutOfDefaults()

        #expect(onDisk() == ["z-ai/in-file", "z-ai/in-key"], "an id was dropped")
        #expect(defaults.object(forKey: SealedModels.key) == nil, "the UserDefaults copy was kept")
        #expect(sealed.read == .ids(["z-ai/in-file", "z-ai/in-key"]))
        #expect(launch().read == .ids(["z-ai/in-file", "z-ai/in-key"]))
    }

    @Test func anEarlyInstallWithNoFileMovesTheSameWay() {
        defer { cleanUp() }
        seedKey([model])

        launch().moveOutOfDefaults()

        #expect(onDisk() == [model])
        #expect(defaults.object(forKey: SealedModels.key) == nil)
    }

    @Test func aFailedMoveKeepsTheKeyUntilALaterLaunch() {
        defer { cleanUp() }
        seedKey([model])

        let failing = launch { _ in throw DiskFull() }
        failing.moveOutOfDefaults()

        #expect(defaults.stringArray(forKey: SealedModels.key) == [model], "the only copy was removed")
        #expect(failing.read == .ids([model]))
        launch().moveOutOfDefaults()
        #expect(onDisk() == [model])
        #expect(defaults.object(forKey: SealedModels.key) == nil)
    }

    @Test func aMoveThatDoesNotReadBackKeepsTheKey() {
        defer { cleanUp() }
        seedKey([model, "z-ai/other"])

        launch { $0.prefix(5) }.moveOutOfDefaults()

        #expect(Set(defaults.stringArray(forKey: SealedModels.key) ?? []) == [model, "z-ai/other"], "removed on an unverified write")
        launch().moveOutOfDefaults()
        #expect(onDisk() == [model, "z-ai/other"])
        #expect(defaults.object(forKey: SealedModels.key) == nil)
    }

    @Test func anArmWhoseWriteFailsKeepsTheIdInMemoryAndUserDefaults() {
        defer { cleanUp() }
        let failing = launch { _ in throw DiskFull() }

        failing.arm(model)

        #expect(failing.read == .ids([model]), "the arm was lost in memory")
        #expect(defaults.stringArray(forKey: SealedModels.key) == [model], "the arm was lost on relaunch")
        launch().moveOutOfDefaults()
        #expect(onDisk() == [model])
        #expect(defaults.object(forKey: SealedModels.key) == nil)
    }

    /// A locked, cold start: the file exists and can't be opened. Not "never sealed": the plain near.ai model asks.
    @Test func anUnreadableListAsksRatherThanSendingPlain() throws {
        defer { cleanUp() }
        try seedFile(["z-ai/something-else"])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let sealed = launch()
        #expect(sealed.read == .unreadable, "precondition: the file can't be opened")

        let s = session(tier: .teeThirdParty, sealed: sealed)
        #expect(s.sealedModelWentPlain)
        #expect(s.sendPolicy == .confirm)
        #expect(s.e2eeAskTierDowngrade != nil)
        #expect(RequestLLMIntent.refusalDialog(policy: s.sendPolicy, providerIsAttested: false, canSeal: false) != nil,
                "Shortcuts sent plain")
        #expect(!session(tier: .teeOwn, sealed: sealed).sealedModelWentPlain, "an attested model is not this path")
    }

    /// An arm while the list can't be read waits in UserDefaults and joins the file once it can be read.
    @Test func anArmWhileUnreadableIsKeptAndMergedLater() throws {
        defer { cleanUp() }
        try seedFile(["z-ai/in-file"])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)

        launch().arm(model)
        #expect(defaults.stringArray(forKey: SealedModels.key) == [model])

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let unlocked = launch()
        unlocked.moveOutOfDefaults()
        #expect(onDisk() == ["z-ai/in-file", model])
        #expect(unlocked.read == .ids(["z-ai/in-file", model]))
        #expect(defaults.object(forKey: SealedModels.key) == nil)
    }

    @Test func deletingNearAIClearsTheFile() {
        defer { cleanUp() }
        let sealed = launch()
        let store = ProviderStore(inMemory: true)
        store.sealedModels = sealed
        let nearAI = Provider.nearAI
        store.addProvider(nearAI)
        sealed.arm(model)
        seedKey(["z-ai/pending"])
        #expect(FileManager.default.fileExists(atPath: url.path))

        store.removeProvider(nearAI)

        #expect(!FileManager.default.fileExists(atPath: url.path), "delete left the list on disk")
        #expect(defaults.object(forKey: SealedModels.key) == nil)
        #expect(sealed.read == .ids([]))
        #expect(launch().read == .ids([]))
    }
}
