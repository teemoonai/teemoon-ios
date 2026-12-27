//
//  StartOverTests.swift
//  teemoonTests
//
//   Play build: settings → start over wipes this app's chats, settings, keychain items and onboarding state and
//  returns it to first launch; "keep downloaded gemma" (on by default) keeps the multi-gigabyte weights. The wipe runs
//  at the next launch, before any store opens, from a marker the row writes. Play only: run with the `teemoon play`
//  scheme (`-only-testing:teemoonTests/StartOverTests`); under `teemoon` this file compiles to nothing.
//

#if PLAY
import Foundation
import Testing
@testable import teemoon

@Suite(.serialized)
struct StartOverTests {
    /// A fake container: Application Support (store, config, model lists, weights), Documents, Caches, tmp, a group.
    private struct Tree {
        let base = FileManager.default.temporaryDirectory.appending(path: "start-over-\(UUID().uuidString)")
        var support: URL { base.appending(path: "Library/Application Support") }
        var weights: URL { support.appending(path: "LocalModels/litert/litert-community/gemma-4-E2B-it-litert-lm") }
        var documents: URL { base.appending(path: "Documents") }
        var caches: URL { base.appending(path: "Library/Caches") }
        var tmp: URL { base.appending(path: "tmp") }
        var group: URL { base.appending(path: "group") }
        var marker: URL { base.appending(path: "Library/teemoon-start-over.json") }

        func make() throws {
            for (dir, file) in [(support, "default.store"), (support, "teemoon-config.json"),
                                (support.appending(path: "ModelLists"), "fireworks.json"),
                                (weights, "gemma-4-E2B-it.litertlm"), (documents, "native.log"),
                                (caches, "img.cache"), (tmp, "staged"), (group, "inbox.json")] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: dir.appending(path: file))
            }
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        func startOver(defaults: UserDefaults, keychain: @escaping () -> Void = {}) -> StartOver {
            StartOver(marker: marker, roots: [support, documents, caches, tmp, group],
                      keptWhenKeepingModels: [support.appending(path: "LocalModels")],
                      defaults: defaults, defaultsDomains: ["start-over-tests"], wipeKeychain: keychain)
        }
    }

    private func defaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "start-over-tests")!
        d.removePersistentDomain(forName: "start-over-tests")
        return d
    }

    @Test func keepingGemmaDeletesEverythingButTheWeights() throws {
        let tree = Tree()
        try tree.make()
        let doomed = StartOver.plan(roots: [tree.support, tree.documents], keep: [tree.support.appending(path: "LocalModels")])
        #expect(Set(doomed.map(\.lastPathComponent)) == ["default.store", "teemoon-config.json", "ModelLists", "native.log"])
        #expect(!doomed.contains { $0.path.contains("LocalModels") })
    }

    @Test func notKeepingGemmaDeletesTheWeightsToo() throws {
        let tree = Tree()
        try tree.make()
        let doomed = StartOver.plan(roots: [tree.support], keep: [])
        #expect(doomed.contains { $0.lastPathComponent == "LocalModels" })
    }

    @Test func theRowOnlyWritesAMarkerAndTheNextLaunchWipes() throws {
        let tree = Tree()
        try tree.make()
        let d = defaults()
        d.set(true, forKey: UserDefaultsKey.developerModeEnabled)
        var keychainWiped = 0
        let startOver = tree.startOver(defaults: d) { keychainWiped += 1 }

        try startOver.request(keepModels: true)
        #expect(tree.exists(tree.marker))
        #expect(tree.exists(tree.support.appending(path: "default.store")), "nothing is deleted while the store is open")

        #expect(startOver.runIfPending())
        #expect(!tree.exists(tree.marker))
        #expect(!tree.exists(tree.support.appending(path: "default.store")), "chats")
        #expect(!tree.exists(tree.support.appending(path: "teemoon-config.json")), "setups")
        #expect(!tree.exists(tree.support.appending(path: "ModelLists")))
        #expect(!tree.exists(tree.documents.appending(path: "native.log")))
        #expect(!tree.exists(tree.caches.appending(path: "img.cache")))
        #expect(!tree.exists(tree.tmp.appending(path: "staged")))
        #expect(!tree.exists(tree.group.appending(path: "inbox.json")), "the share inbox")
        #expect(tree.exists(tree.weights.appending(path: "gemma-4-E2B-it.litertlm")), "kept: keep downloaded gemma was on")
        #expect(d.object(forKey: UserDefaultsKey.developerModeEnabled) == nil, "settings and onboarding state")
        #expect(keychainWiped == 1, "keys")
        #expect(tree.exists(tree.support), "the directories themselves stay; only their contents go")
    }

    @Test func withoutKeepTheWeightsGo() throws {
        let tree = Tree()
        try tree.make()
        let startOver = tree.startOver(defaults: defaults())
        try startOver.request(keepModels: false)
        #expect(startOver.runIfPending())
        #expect(!tree.exists(tree.weights))
    }

    @Test func noMarkerNoWipe() throws {
        let tree = Tree()
        try tree.make()
        var keychainWiped = 0
        let startOver = tree.startOver(defaults: defaults()) { keychainWiped += 1 }
        #expect(!startOver.runIfPending())
        #expect(tree.exists(tree.support.appending(path: "default.store")))
        #expect(keychainWiped == 0)
    }

    @Test func keepIsTheDefault() {
        #expect(StartOver.keepModelsByDefault)
    }
}
#endif
