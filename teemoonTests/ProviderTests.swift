import Foundation
import Testing
@testable import teemoon

// MARK: - retired near.ai models

/// near.ai retired GLM-5.2 on 2026-09-11 while it was the shipped default:
/// every 1.0.3 user's near.ai setup pointed at a dead host, and nothing moved
/// it. Given what near.ai serves, a setup on a retired model moves to the
/// preset default; one on a served model is left alone.
@Suite("ProviderStore heals retired near.ai models")
struct RetiredNearAIModelHealingTests {

    /// The preset's default, never the first in a list here: the first one served is the other fallback.
    private static let start = "deepseek-ai/DeepSeek-V4.1-Flash-1214"
    private let served = ["Qwen/Qwen3.8-27B", RetiredNearAIModelHealingTests.start, "deepseek-ai/DeepSeek-V4-Flash"]

    @MainActor private func store(model: String, equipped: [String]? = nil) -> (ProviderStore, Provider) {
        let store = ProviderStore(inMemory: true)
        var p = Provider.nearAI
        p.model = model
        p.equippedModels = equipped
        store.addProvider(p)
        store.currentProviderID = p.id.uuidString
        return (store, p)
    }

    @Test @MainActor func aRetiredModelMovesToThePresetDefault() {
        let (store, p) = store(model: "z-ai/glm-5.2", equipped: ["z-ai/glm-5.2", "Qwen/Qwen3.8-27B"])
        let moved = store.healRetiredNearAIModels(served: served)
        #expect(moved.map(\.id) == [p.id])
        let healed = store.providers.first { $0.id == p.id }
        #expect(healed?.model == Self.start)
        #expect(healed?.equippedModels == ["Qwen/Qwen3.8-27B"])
    }

    @Test @MainActor func aServedModelIsLeftAlone() {
        let (store, p) = store(model: "Qwen/Qwen3.8-27B")
        #expect(store.healRetiredNearAIModels(served: served).isEmpty)
        #expect(store.providers.first { $0.id == p.id }?.model == "Qwen/Qwen3.8-27B")
    }

    @Test @MainActor func nothingMovesWithoutALiveList() {
        let (store, p) = store(model: "z-ai/glm-5.2")
        #expect(store.healRetiredNearAIModels(served: []).isEmpty)
        #expect(store.providers.first { $0.id == p.id }?.model == "z-ai/glm-5.2")
    }

    @Test @MainActor func otherProvidersAreNeverTouched() {
        let store = ProviderStore(inMemory: true)
        var p = Provider.nvidia
        p.model = "z-ai/glm-5.2"   // not near.ai's problem
        store.addProvider(p)
        #expect(store.healRetiredNearAIModels(served: served).isEmpty)
    }

    @Test @MainActor func whenTheDefaultIsGoneTooTheFirstServedModelWins() {
        let (store, p) = store(model: "z-ai/glm-5.2")
        store.healRetiredNearAIModels(served: ["Qwen/Qwen3.8-27B"])
        #expect(store.providers.first { $0.id == p.id }?.model == "Qwen/Qwen3.8-27B")
    }

    // Audit 1.2.0 whole-cut LOW (2026-12-09, also in 1.1.1): a heal off a model the user sent sealed messages to must carry
    // that, so the existing downgrade ask fires if the replacement runs outside near.ai's enclaves (TierDowngrade rule 2).
    @Test(arguments: [("the reviewed successor", ["Qwen/Qwen3.8-27B", RetiredNearAIModelHealingTests.start, "deepseek-ai/DeepSeek-V4.1-Flash-1017"], "deepseek-ai/DeepSeek-V4.1-Flash-1017"),
                      ("the preset default", ["Qwen/Qwen3.8-27B", RetiredNearAIModelHealingTests.start], RetiredNearAIModelHealingTests.start),
                      ("the first served model", ["Qwen/Qwen3.8-27B"], "Qwen/Qwen3.8-27B")])
    @MainActor func aHealOffASealedModelKeepsTheDowngradeAsk(_ c: (String, [String], String)) {
        let sealed = TierDowngradeTests.sealedModels()
        let (store, p) = store(model: "deepseek-ai/DeepSeek-V4-Flash")
        sealed.arm("deepseek-ai/DeepSeek-V4-Flash")
        store.healRetiredNearAIModels(served: c.1, sealed: sealed)
        let healed = store.providers.first { $0.id == p.id }!
        #expect(healed.model == c.2, "\(c.0)")
        // TierDowngrade.owed asks when the active id is in this list and the model has no attestation now
        #expect(sealed.ids.contains(healed.model.lowercased()), "\(c.0): the move dropped the sealed mark, so no ask")
    }

    /// A model never sent sealed gains no mark from a heal.
    @Test @MainActor func aHealOffAPlainModelAddsNoMark() {
        let sealed = TierDowngradeTests.sealedModels()
        let (store, p) = store(model: "z-ai/glm-5.2")
        store.healRetiredNearAIModels(served: served, sealed: sealed)
        let healed = store.providers.first { $0.id == p.id }!
        #expect(!sealed.ids.contains(healed.model.lowercased()))
    }

    // near.ai dropped DeepSeek-V4-Flash (2026-12-04); the gateway's attestation for the old id
    // answers for V4.1-Flash-1017. The heal used to move such a setup to GLM-5.3 Flash and say nothing.
    private let v4 = "deepseek-ai/DeepSeek-V4-Flash", v41 = "deepseek-ai/DeepSeek-V4.1-Flash-1017"

    @Test @MainActor func aRetiredModelWithAReviewedSuccessorMovesToItAndSaysSo() {
        let (store, p) = store(model: v4, equipped: [v4, "Qwen/Qwen3.8-27B"])
        let moved = store.healRetiredNearAIModels(served: ["Qwen/Qwen3.8-27B", Self.start, v41])
        #expect(moved.map(\.id) == [p.id])
        let healed = store.providers.first { $0.id == p.id }
        #expect(healed?.model == v41)
        #expect(healed?.equippedModels == [v41, "Qwen/Qwen3.8-27B"])
        #expect(store.mergeNotice == "deepseek v4 flash is no longer on near.ai, so your near.ai setup now uses deepseek v4.1 flash 1017.")
    }

    @Test @MainActor func aSuccessorNearAIDoesNotServeFallsBackToTheDefaultAndSaysSo() {
        let (store, p) = store(model: v4, equipped: [v4, "Qwen/Qwen3.8-27B"])
        store.healRetiredNearAIModels(served: ["Qwen/Qwen3.8-27B", Self.start])
        let healed = store.providers.first { $0.id == p.id }
        #expect(healed?.model == Self.start)
        #expect(healed?.equippedModels == ["Qwen/Qwen3.8-27B"])
        #expect(store.mergeNotice == "deepseek v4 flash is no longer on near.ai, so your near.ai setup now uses deepseek v4.1 flash 1214.")
    }

    @Test @MainActor func aRetiredModelWithNoSuccessorMovesToTheDefaultAndSaysSo() {
        let (store, _) = store(model: "z-ai/glm-5.2")
        store.healRetiredNearAIModels(served: served)
        #expect(store.mergeNotice == "glm 5.2 is no longer on near.ai, so your near.ai setup now uses deepseek v4.1 flash 1214.")
    }

    @Test @MainActor func aServedModelSaysNothingEvenWhenItsEquippedListIsPruned() {
        let (store, p) = store(model: "Qwen/Qwen3.8-27B", equipped: ["Qwen/Qwen3.8-27B", "z-ai/glm-5.2"])
        #expect(store.healRetiredNearAIModels(served: served).map(\.id) == [p.id])
        #expect(store.providers.first { $0.id == p.id }?.equippedModels == ["Qwen/Qwen3.8-27B"])
        #expect(store.mergeNotice == nil)
    }

    @Test @MainActor func noLiveListMeansNoNotice() {
        let (store, _) = store(model: v4)
        #expect(store.healRetiredNearAIModels(served: []).isEmpty)
        #expect(store.mergeNotice == nil)
    }

    /// The Fireworks path: the "tidied up" banner reads `mergeNotice`, and the text waits on disk until dismissed.
    @Test @MainActor func theNoticeReachesTheBannerAndWaitsOnDiskUntilDismissed() throws {
        let dir = FileManager.default.temporaryDirectory.appending(component: "nearai-notice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func open() -> ProviderStore { ProviderStore(config: ConfigStore(directory: dir, legacy: EmptyLegacyConfig())) }

        let app = open()
        var p = Provider.nearAI
        p.id = UUID()
        p.model = v4
        app.addProvider(p)
        app.healRetiredNearAIModels(served: [v41])
        let said = "deepseek v4 flash is no longer on near.ai, so your near.ai setup now uses deepseek v4.1 flash 1017."
        #expect(app.mergeNotice == said)
        #expect(open().mergeNotice == said)
        #expect(open().providers.first { $0.id == p.id }?.model == v41)

        app.dismissMergeNotice()
        #expect(open().mergeNotice == nil)
    }
}

// MARK: - the add-key picker offers only what still needs a key

/// Settings → add cloud key listed every preset, keyed or not; picking a
/// keyed one silently replaced its key. The picker now asks the store.
@Suite("ProviderStore presets without a key")
struct PresetsWithoutKeyTests {

    /// The simulator's Keychain is real and shared across runs; a key another
    /// test or a live smoke left behind must not decide these.
    @MainActor private func clearKeys(_ store: ProviderStore, _ presets: [Provider]) {
        for p in presets { try? store.setCredential("", forEndpoint: p.endpoint, legacyID: p.id) }
    }

    @Test @MainActor func aKeyedPresetLeavesThePicker() throws {
        let store = ProviderStore(inMemory: true)
        clearKeys(store, [.nearAI, .nvidia, .openRouter])
        let near = Provider.nearAI
        store.addProvider(near)
        try store.setCredential("k-near", forEndpoint: near.endpoint, legacyID: near.id)
        defer { try? store.setCredential("", forEndpoint: near.endpoint, legacyID: near.id) }

        let offered = store.presetsWithoutKey().map(\.id)
        #expect(!offered.contains(Provider.nearAI.id))
        #expect(offered.contains(Provider.nvidia.id))
        #expect(offered.contains(Provider.openRouter.id))
    }

    @Test @MainActor func aSetupWithoutAKeyIsStillOffered() {
        let store = ProviderStore(inMemory: true)
        clearKeys(store, [.grok])
        store.addProvider(Provider.grok)   // exists, no key
        #expect(store.presetsWithoutKey().map(\.id).contains(Provider.grok.id))
    }
}


/// The host rule behind every E2EE claim. `endpoint.contains("near.ai")` was
/// true for hosts near.ai does not run.
@Suite("near.ai host identity")
struct NearAIHostIdentityTests {

    private func provider(_ endpoint: String) -> Provider {
        Provider(name: "p", endpoint: endpoint, model: "z-ai/glm-5.3-flash")
    }

    @Test func realNearAIHostsAreNearAI() {
        #expect(provider("https://cloud-api.near.ai/v1/chat/completions").isNearAI)
        #expect(provider("https://glm-5-3-flash.completions.near.ai/v1").isNearAI)
        #expect(Provider.nearAI.isNearAI)
    }

    @Test func lookAlikeHostsAreNot() {
        #expect(!provider("https://api.linear.ai/v1/chat/completions").isNearAI)
        #expect(!provider("https://near.ai.evil.com/v1/chat/completions").isNearAI)
        #expect(!provider("https://nearsai.example/v1").isNearAI)
    }

    /// A look-alike must not collect the attestation capabilities either — the
    /// tier guess answers `.teeOwn` for ids it does not know.
    @Test func aLookAlikeHostClaimsNoEncryption() {
        let fake = provider("https://api.linear.ai/v1/chat/completions")
        #expect(!fake.capabilities.contains(.endToEndEncryption))
        #expect(!fake.capabilities.contains(.attestation))
    }

    /// Saving mints a fresh UUID, so preset facts have to resolve by endpoint.
    @Test func aSavedSetupKeepsItsPresetRuleAndKeyCheck() {
        var saved = Provider.openRouter
        saved.id = UUID()
        saved.endpoint = Provider.openRouter.endpoint + "/"
        #expect(saved.defaultModelRule == .strongestOpenWeight)
        #expect(saved.keyValidationEndpoint == .openRouter)
    }
}

/// Fireworks took kimi-k2p6 off serverless on 2026-10-15 while it was the
/// shipped default; an earlier commit moved only the preset, so every saved Fireworks
/// setup on it failed its next send until the user picked another model. The
/// user chose "switch and tell": move it to kimi-k3 at launch and say so once,
/// naming the price change (Android matches the string, build 3916).
@Suite("ProviderStore heals retired Fireworks models")
struct RetiredFireworksModelHealingTests {

    private let k2p6 = "accounts/fireworks/models/kimi-k2p6"
    private let k3 = "accounts/fireworks/models/kimi-k3"

    @MainActor private func store(_ base: Provider, model: String, equipped: [String]? = nil) -> (ProviderStore, Provider) {
        let store = ProviderStore(inMemory: true)
        var p = base
        p.id = UUID()
        p.model = model
        p.equippedModels = equipped
        store.addProvider(p)
        return (store, p)
    }

    @Test @MainActor func aSetupOnTheRetiredModelMovesToItsSuccessorAndSaysSo() {
        let (store, p) = store(.fireworks, model: k2p6,
                               equipped: [k2p6, "accounts/fireworks/models/glm-5p3", k3])
        let moved = store.healRetiredFireworksModelsForTesting()
        #expect(moved.map(\.id) == [p.id])
        let healed = store.providers.first { $0.id == p.id }
        #expect(healed?.model == k3)
        // Replaced in place and de-duplicated: k3 was already equipped.
        #expect(healed?.equippedModels == [k3, "accounts/fireworks/models/glm-5p3"])
        #expect(store.mergeNotice == "kimi k2.6 is no longer on fireworks, so your fireworks setup now uses kimi k3 ($3.00/$15.00 per 1M tokens, was $0.95/$4.00).")
    }

    @Test @MainActor func onlyTheEquippedListCanBeHealedToo() {
        let (store, p) = store(.fireworks, model: k3, equipped: [k2p6])
        #expect(store.healRetiredFireworksModelsForTesting().map(\.id) == [p.id])
        #expect(store.providers.first { $0.id == p.id }?.equippedModels == [k3])
        #expect(store.mergeNotice != nil)
    }

    @Test @MainActor func aSetupOnAnotherModelIsUntouchedAndSaysNothing() {
        let (store, p) = store(.fireworks, model: "accounts/fireworks/models/glm-5p3",
                               equipped: ["accounts/fireworks/models/glm-5p3"])
        #expect(store.healRetiredFireworksModelsForTesting().isEmpty)
        #expect(store.providers.first { $0.id == p.id }?.model == "accounts/fireworks/models/glm-5p3")
        #expect(store.mergeNotice == nil)
    }

    @Test @MainActor func theSameIdOnAnotherProviderIsUntouched() {
        let (store, p) = store(.openRouter, model: k2p6, equipped: [k2p6])
        #expect(store.healRetiredFireworksModelsForTesting().isEmpty)
        #expect(store.providers.first { $0.id == p.id }?.model == k2p6)
        #expect(store.mergeNotice == nil)
    }

    /// nemotron-3-super 404s on NVIDIA (2026-10-22); the maintainer picked lightning as the default.
    @Test @MainActor func anNvidiaSetupOnSuperMovesToLightningAndSaysSo() {
        let superID = "nvidia/nemotron-3-super-120b-a12b", lightning = "nvidia/nemotron-3.5-lightning-30b-a3b"
        let (store, p) = store(.nvidia, model: superID, equipped: [superID, "nvidia/nemotron-3-ultra-550b-a55b"])
        #expect(store.healRetiredFireworksModelsForTesting().map(\.id) == [p.id])
        let healed = store.providers.first { $0.id == p.id }
        #expect(healed?.model == lightning)
        #expect(healed?.equippedModels == [lightning, "nvidia/nemotron-3-ultra-550b-a55b"])
        #expect(store.mergeNotice == "nemotron 3 super is no longer on nvidia, so your nvidia setup now uses nemotron 3.5 lightning.")
        #expect(Provider.nvidia.model == lightning, "the preset's default is the successor")
    }

    @Test @MainActor func theNvidiaIdOnAnotherProviderIsUntouched() {
        let superID = "nvidia/nemotron-3-super-120b-a12b"
        let (store, p) = store(.openRouter, model: superID, equipped: [superID])
        #expect(store.healRetiredFireworksModelsForTesting().isEmpty)
        #expect(store.providers.first { $0.id == p.id }?.model == superID)
    }

    @Test func everySuccessorIsPricedAndServedTodayInTheTable() {
        for r in ProviderStore.fireworksRetirements where r.source == .fireworks {
            #expect(KnownModel.fireworksPrices[r.successor] != nil, "\(r.successor) has no price")
            #expect(KnownModel.fireworksPrices[r.retired] == nil, "\(r.retired) is still in the table")
        }
    }
}

/// The audit of build 42: a Siri turn builds its own persisting ProviderStore,
/// so the first launch after the update could be Siri's — the heal ran, the
/// setup moved, and the notice lived and died in a store with no screen. The
/// notice now waits on disk beside the config until the banner is dismissed.
@Suite("ProviderStore keeps a heal notice for the next app open")
struct PendingHealNoticeTests {

    @MainActor @Test func aHealInAnotherStoreIsSaidOnTheNextOpenUntilDismissed() throws {
        let dir = FileManager.default.temporaryDirectory.appending(component: "pending-notice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func open() -> ProviderStore { ProviderStore(config: ConfigStore(directory: dir, legacy: EmptyLegacyConfig())) }

        let setup = open()
        var p = Provider.fireworks
        p.id = UUID()
        p.model = "accounts/fireworks/models/kimi-k2p6"
        setup.addProvider(p)

        // Siri's store: its load heals and persists the move. Nobody sees it.
        let siri = open()
        #expect(siri.providers.first { $0.id == p.id }?.model == "accounts/fireworks/models/kimi-k3")

        // The app opens: nothing left to move, and the notice is still said.
        let app = open()
        #expect(app.mergeNotice == "kimi k2.6 is no longer on fireworks, so your fireworks setup now uses kimi k3 ($3.00/$15.00 per 1M tokens, was $0.95/$4.00).")
        // Opened again before dismissing: said once, not twice.
        #expect(open().mergeNotice == app.mergeNotice)

        app.dismissMergeNotice()
        #expect(open().mergeNotice == nil)
    }
}
