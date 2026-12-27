//
//  TierDowngrade.swift
//  teemoon
//
//  Ask before the first plain send to a near.ai model a send once went to sealed (docs/TIER_DOWNGRADE.md, 1.1.0
//  audit LOW). Model ids only, no SwiftData change; stored in a `ProtectedFile`, out of backups (audit 1.1.1 B1, review).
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

    /// "send without encryption": the consent is the removal, so later plain sends to it don't ask (rule 3). It answers
    /// for the model: every setup's `setup:` mark for it goes too, or a stale mark would ask again elsewhere.
    func accept(_ modelID: String) {
        let model = modelID.lowercased()
        update { $0 = $0.filter { $0 != model && !($0.hasPrefix(TierDowngrade.markScheme) && $0.hasSuffix("|" + model)) } }
    }

    /// A deleted near.ai setup that leaves another behind: only its own `setup:` and `accepted:` entries go, never a
    /// model id (D2, the maintainer's call, 2026-12-18). `clear()` is for the last near.ai setup only.
    func dropMarks(ofSetup id: UUID) {
        let prefixes = TierDowngrade.entryPrefixes(id)
        update { $0 = $0.filter { entry in !prefixes.contains { entry.hasPrefix($0) } } }
    }

    /// Two records of one endpoint folded into `survivor`: the loser's entries move with it, never vanish.
    func moveMarks(fromSetup loser: UUID, to survivor: UUID) {
        update { ids in
            for (from, to) in zip(TierDowngrade.entryPrefixes(loser), TierDowngrade.entryPrefixes(survivor)) {
                let moved = ids.filter { $0.hasPrefix(from) }
                ids.subtract(moved)
                ids.formUnion(moved.map { to + $0.dropFirst(from.count) })
            }
        }
    }

    /// "delete provider" for the last near.ai setup.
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
    /// Rule 2: near.ai, no `.attestation` now, and the MODEL is in the sealed record (or the list can't be read), on
    /// any near.ai setup and either wire, whichever setup sealed it (D1, the maintainer's call,
    /// 2026-12-18). A `setup:` mark can add an ask, never remove one. Never for any other provider.
    /// A route ask this setup answered (`accepted:`) is honoured for this setup only.
    static func owed(provider: Provider?, sealed: @autoclosure () -> SealedModels.Read) -> Bool {
        guard let provider, provider.isNearAI, !provider.capabilities.contains(.attestation) else { return false }
        switch sealed() {
        case .ids(let ids):
            let armed = ids.contains(provider.model.lowercased()) || ids.contains(setupMark(for: provider))
            return armed && !(causeIsRoute(provider) && ids.contains(acceptedMark(for: provider)))
        case .unreadable: return true   // can't read the list: ask, never send plain
        }
    }

    /// "send without encryption". On the route ask it is this setup's answer only: the model stays armed for every
    /// other setup (R1, the maintainer's call, 2026-12-18). Never remove the id there: a chat-wire setup
    /// that sealed it would then go plain unasked when near.ai demotes it. On a demotion it removes the id and every
    /// setup's legacy mark for it (rule 3).
    static func accept(_ provider: Provider, sealed: SealedModels) {
        if causeIsRoute(provider) { sealed.arm(acceptedMark(for: provider)) } else { sealed.accept(provider.model) }
    }

    /// Per-setup entries (`setup:<uuid>|<model>`), written by 1.2.2 dev builds only. Extra data under D1: kept right
    /// on merge and delete, never read as "this model needs no ask".
    static func setupMark(for provider: Provider) -> String { markPrefix(provider.id) + provider.model.lowercased() }
    static let markScheme = "setup:"
    static func markPrefix(_ id: UUID) -> String { "\(markScheme)\(id.uuidString.lowercased())|" }
    /// This setup answered the route ask for the model: `accepted:<uuid>|<model>`. Goes with the setup.
    static func acceptedMark(for provider: Provider) -> String { acceptedPrefix(provider.id) + provider.model.lowercased() }
    static func acceptedPrefix(_ id: UUID) -> String { "accepted:\(id.uuidString.lowercased())|" }
    static func entryPrefixes(_ id: UUID) -> [String] { [markPrefix(id), acceptedPrefix(id)] }

    /// The plain send comes from the setup's route (near.ai's /v1/messages), not from near.ai moving the model.
    static func causeIsRoute(_ provider: Provider) -> Bool { provider.isNearAI && !provider.isSealableNearAI }

    /// Approved 2026-12-26. Don't reword without the maintainer.
    static func title(model: String) -> String { "\(model) isn't end-to-end encrypted anymore" }
    /// Without its last sentence when the record can't be read: nothing establishes an earlier sealed send.
    static func message(model: String, recordRead: Bool = true) -> String {
        "near.ai now lists \(model) as running outside its secure enclaves, so near.ai could read new messages."
            + (recordRead ? " earlier messages to \(model) were locked." : "")
    }

    /// Approved 2026-12-26: the same ask when the cause is the setup's route.
    /// Ids trust.tier_downgrade.route_title / route_message / route_sealed_before on both platforms. Never for a model
    /// near.ai moved out of its enclaves. `routeSealedBefore` only when the record was read: unreadable claims nothing.
    static let routeTitle = "send without end-to-end encryption?"
    static let routeMessage = "this setup uses near.ai's Messages API, which isn't end-to-end encrypted. near.ai can read this message."
    static func routeSealedBefore(model: String) -> String { "earlier messages to \(model) were end-to-end encrypted." }
    static func routeBody(model: String, recordRead: Bool) -> String {
        recordRead ? routeMessage + " " + routeSealedBefore(model: model) : routeMessage
    }
}

extension ConfidentialSession {
    /// Rule 2: the active near.ai model was sent to sealed and now reads third-party or proxied.
    var sealedModelWentPlain: Bool { TierDowngrade.owed(provider: activeProvider, sealed: sealedModels.read) }

    /// The approved sheet, or nil when no downgrade ask is owed. The view shows this before `E2EEAsk.make`.
    var e2eeAskTierDowngrade: E2EEAsk? {
        // No plain-send offer while a known mismatch stands (`sendPolicy` blocks).
        guard sealedModelWentPlain, !standingBlock, let provider = activeProvider else { return nil }
        let name = ModelCatalog.compactName(forID: provider.model)
        let recordRead: Bool = { if case .ids = sealedModels.read { return true }; return false }()
        if TierDowngrade.causeIsRoute(provider) {
            return E2EEAsk(title: TierDowngrade.routeTitle, message: TierDowngrade.routeBody(model: name, recordRead: recordRead),
                           choices: [.sendAnyway, .dontSend], kind: .tierDowngrade)
        }
        return E2EEAsk(title: TierDowngrade.title(model: name), message: TierDowngrade.message(model: name, recordRead: recordRead),
                       choices: [.sendAnyway, .dontSend], kind: .tierDowngrade)
    }
}
