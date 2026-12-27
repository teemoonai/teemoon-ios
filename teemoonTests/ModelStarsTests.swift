//
//  ModelStarsTests.swift
//  teemoonTests
//
//   E2: the model browser as it ships plus a star per row, and the star IS the shipped equipped set ("starred
//  models show in where"). Starring adds to the set without switching the model in use; unstarring removes; the model
//  in use stays starred (the equipped set always holds it). No tick: the chat's chip names the model in use.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("E2 — a star per row is the equipped set")
struct ModelStarsTests {

    let provider = Provider(name: "fireworks", endpoint: "https://api.fireworks.ai/inference/v1", model: "glm-5")
        .equipping("kimi-k2").equipping("glm-5")

    @Test func aRowIsStarredWhenItsModelIsEquipped() {
        #expect(ModelStars.isStarred("glm-5", on: provider))
        #expect(ModelStars.isStarred("kimi-k2", on: provider))
        #expect(!ModelStars.isStarred("qwen3", on: provider))
    }

    @Test func starringAddsWithoutSwitchingTheModelInUse() {
        let starred = ModelStars.toggled("qwen3", on: provider)
        #expect(starred.equipped.contains("qwen3"))
        #expect(starred.model == "glm-5")
    }

    @Test func unstarringRemovesAnotherModel() {
        let unstarred = ModelStars.toggled("kimi-k2", on: provider)
        #expect(!unstarred.equipped.contains("kimi-k2"))
        #expect(unstarred.model == "glm-5")
    }

    @Test func theModelInUseStaysStarred() {
        #expect(!ModelStars.canToggle("glm-5", on: provider))
        #expect(ModelStars.toggled("glm-5", on: provider) == provider)
    }

    @Test func theHooksWriteThroughTheStoreAndReadItBack() {
        let store = ProviderStore(inMemory: true)
        let id = store.addProvider(provider)
        let hooks = ModelStars.hooks(providerID: id, store: store)
        #expect(!hooks.isStarred("qwen3"))
        hooks.toggle("qwen3")
        #expect(hooks.isStarred("qwen3"))
        #expect(store.providers.first { $0.id == id }?.model == "glm-5")
        hooks.toggle("qwen3")
        #expect(!hooks.isStarred("qwen3"))
        #expect(!hooks.canToggle("glm-5"))
    }

    @Test func theBrowsingDoorCarriesNoStarsUntilWhereGivesThem() {
        #expect(ModelBrowserDoor().stars == nil)
        #expect(KeyAddCopy.starNote == "star the models you want to switch between.")
    }
}
