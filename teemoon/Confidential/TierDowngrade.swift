//
//  TierDowngrade.swift
//  teemoon
//
//  Ask before the first plain send to a near.ai model a send once went to sealed (docs/TIER_DOWNGRADE.md, 1.1.0
//  audit LOW). Model ids only, no SwiftData change; stored in a `ProtectedFile`, out of backups (audit 1.1.1 B1, pm).
//

import Foundation
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "trust")

/// The near.ai model ids a request went out sealed to. Ids only: no content, key or chat. They live in a `ProtectedFile`
/// (`nearai-sealed-models.json`); `nearai.sealedModels` in UserDefaults only holds ids the file can't take yet.
/// Never drop an id on a failure: a missing id silently skips a downgrade ask. SealedModelsStorageTests pins it.
struct SealedModels: Sendable {
    /// `.unreadable` is never "nothing was sealed": the gate asks.
    enum Read: Equatable { case ids(Set<String>), unreadable }

    static let key = "nearai.sealedModels"
    static let app = SealedModels(defaults: .standard,
                                  file: ProtectedFile(url: URL.applicationSupportDirectory.appending(path: "nearai-sealed-models.json")))
    let defaults: UserDefaults
    let file: ProtectedFile
    /// The whole set once the file has been read; copies share it (session, TEE context, provider store).
    private let memory = Memory()

    init(defaults: UserDefaults, file: ProtectedFile) { self.defaults = defaults; self.file = file }

    var read: Read { memory.locked { loaded().map(Read.ids) ?? .unreadable } }

    /// Best known ids, for tests and logs; the gate reads `read`.
    var ids: Set<String> { memory.locked { loaded() ?? fallback } }

    /// Launch: merge the UserDefaults ids into the file and remove the key once the file reads back the union.
    func moveOutOfDefaults() { memory.locked { _ = loaded() } }

    /// A sealed request to `modelID` reached the wire (rule 1); a later downgrade asks again (rule 4).
    func arm(_ modelID: String) { update { $0.insert(modelID.lowercased()) } }

    /// "send without encryption": the consent is the removal, so later plain sends to it don't ask (rule 3).
    func accept(_ modelID: String) { update { $0.remove(modelID.lowercased()) } }

    /// "delete provider" for near.ai.
    func clear() {
        memory.locked {
            memory.ids = []
            file.remove()
            defaults.removeObject(forKey: Self.key)
        }
    }

    private var fallback: Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    private func update(_ change: (inout Set<String>) -> Void) { memory.locked { updateLocked(change) } }

    private func updateLocked(_ change: (inout Set<String>) -> Void) {
        guard var ids = loaded() else {
            // The file can't be read, so it can't be rewritten without losing ids: the change waits in UserDefaults.
            var pending = fallback
            change(&pending)
            setFallback(pending)
            return
        }
        change(&ids)
        memory.ids = ids
        persist(ids)
    }

    /// nil while the file can't be read (or decoded); else file ∪ UserDefaults, which is then written back.
    private func loaded() -> Set<String>? {
        if let ids = memory.ids { return ids }
        let onDisk: Set<String>
        switch file.read() {
        case .absent: onDisk = []
        case .unreadable: return nil
        case .data(let data):
            guard let decoded = try? JSONDecoder().decode([String].self, from: data) else { return nil }
            onDisk = Set(decoded)
        }
        let pending = fallback
        let ids = onDisk.union(pending)
        memory.ids = ids
        if !pending.isEmpty { persist(ids) }
        return ids
    }

    /// The key goes only once the file reads back `ids`; otherwise the key holds all of them.
    private func persist(_ ids: Set<String>) {
        do {
            if ids.isEmpty { file.remove() } else { try file.write(JSONEncoder().encode(ids.sorted())) }
            guard ids.isEmpty ? file.read() == .absent : file.read() == .data(try JSONEncoder().encode(ids.sorted())) else {
                file.remove()   // a torn file would read as unreadable forever; the key holds every id
                throw CocoaError(.fileWriteUnknown)
            }
            defaults.removeObject(forKey: Self.key)
        } catch {
            logger.error("sealed-model list write failed: \(error.localizedDescription, privacy: .public)")
            setFallback(ids)
        }
    }

    private func setFallback(_ ids: Set<String>) {
        if ids.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(ids.sorted(), forKey: Self.key) }
    }

    /// Arms come from the transport off the main actor: every read-modify-write holds the lock.
    private final class Memory: @unchecked Sendable {
        private let lock = NSRecursiveLock()
        var ids: Set<String>?
        func locked<T>(_ body: () -> T) -> T { lock.withLock(body) }
    }
}

enum TierDowngrade {
    /// Rule 2: near.ai, no `.attestation` now, and once sealed (or the list can't be read). Never for any other provider.
    static func owed(provider: Provider?, sealed: @autoclosure () -> SealedModels.Read) -> Bool {
        guard let provider, provider.isNearAI, !provider.capabilities.contains(.attestation) else { return false }
        switch sealed() {
        case .ids(let ids): return ids.contains(provider.model.lowercased())
        case .unreadable: return true   // can't read the list: ask, never send plain
        }
    }

    /// Card tier-downgrade-ask v4, approved 2026-11-19: the model is named once, in the title. Don't reword without the maintainer.
    static func title(model: String) -> String { "\(model) isn't end-to-end encrypted anymore" }
    static let message = "near.ai now lists it as running outside its own enclaves, so this message would reach near.ai over ordinary TLS. your earlier messages to it were sealed."
}

extension ConfidentialSession {
    /// Rule 2: the active near.ai model was sent to sealed and now reads third-party or proxied.
    var sealedModelWentPlain: Bool { TierDowngrade.owed(provider: activeProvider, sealed: sealedModels.read) }

    /// The approved sheet, or nil when no downgrade ask is owed. The view shows this before `E2EEAsk.make`.
    var e2eeAskTierDowngrade: E2EEAsk? {
        guard sealedModelWentPlain, let provider = activeProvider else { return nil }
        let name = ModelCatalog.compactName(forID: provider.model)
        return E2EEAsk(title: TierDowngrade.title(model: name), message: TierDowngrade.message,
                       choices: [.sendAnyway, .dontSend], kind: .tierDowngrade)
    }
}
