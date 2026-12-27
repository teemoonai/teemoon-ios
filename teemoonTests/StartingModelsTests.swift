//
//  StartingModelsTests.swift
//  teemoonTests
//
//  The model a new setup starts on (the maintainer, 2026-12-27), from conformance/startingmodels.json, which Android reads too:
//  by the rule itself, by the key form and by autodetect.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("The starting models")
struct StartingModelsTests {
    /// Models near.ai set up with its list loaded: see `NearAIModelCatalog.tierListSeen`.
    init() { NearAIModelCatalog.seeTierListForTests() }

    struct Table: Decodable {
        let providers: [Row]
        let cases: [Case]
        struct Row: Decodable {
            let provider: String
            let endpoint: String
            let preferred: String
            let otherwise: String
            let sealedOnly: Bool

            func fallback() throws -> ModelDefaultRule {
                switch otherwise {
                case "mostExpensive": return .mostExpensive(e2eeOnly: sealedOnly)
                case "strongestOpenWeight": return .strongestOpenWeight
                default: throw Unknown(name: otherwise)
                }
            }
        }
        struct Case: Decodable {
            let name: String
            let provider: String
            let preferred: String?
            let list: [Listed]
            let expect: String
            struct Listed: Decodable { let id: String; let price: String?; let openWeights: Bool? }
            var models: [KnownModel] {
                list.map { (row: Listed) -> KnownModel in
                    var model = KnownModel(id: row.id, displayName: row.id, vendor: "v", price: row.price ?? "")
                    model.openWeights = row.openWeights
                    return model
                }
            }
        }
    }
    struct Unknown: Error { let name: String }

    private func readTable() throws -> Table {
        try JSONDecoder().decode(Table.self, from: TestFixture.conformance("startingmodels.json"))
    }

    private func preset(_ row: Table.Row) throws -> Provider {
        try #require(Provider.presets.first { $0.endpoint == row.endpoint }, "\(row.provider)")
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func thePresetsStartOnTheTablesModels() throws {
        let rows = try readTable().providers
        #expect(rows.map(\.provider) == ["near.ai", "fireworks", "nvidia"])
        for row in rows {
            let place = try preset(row), otherwise = try row.fallback()
            #expect(place.model == row.preferred, "\(row.provider): before a list is read")
            #expect(place.defaultModelRule == ModelDefaultRule.preferring(row.preferred, otherwise: otherwise), "\(row.provider)")
            if row.sealedOnly { #expect(NearAIModelCatalog.classify(row.preferred) == .teeOwn, "\(row.provider): not sealed") }
        }
        // The others are as they were.
        #expect(Provider.grok.defaultModelRule == .first && Provider.anthropic.defaultModelRule == .first)
        #expect(Provider.openRouter.defaultModelRule == .strongestOpenWeight && Provider.braveAnswers.defaultModelRule == .fixed("brave"))
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theRulePicksTheTablesModel() throws {
        let table = try readTable()
        #expect(!table.cases.isEmpty)
        for c in table.cases {
            let row = try #require(table.providers.first { $0.provider == c.provider })
            let rule = ModelDefaultRule.preferring(c.preferred ?? row.preferred, otherwise: try row.fallback())
            #expect(rule.resolve(from: c.models) == c.expect, "\(c.name)")
        }
    }

    // MARK: - The key form

    private func openForm(_ mode: AddEditProviderModel.Mode, listing models: [KnownModel]) -> AddEditProviderModel {
        let form = AddEditProviderModel(mode: mode)
        form.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .connected(models) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        return form
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theKeyFormStartsOnTheTablesModel() async throws {
        let table = try readTable()
        for c in table.cases where c.preferred == nil {
            let row = try #require(table.providers.first { $0.provider == c.provider })
            let form = openForm(.add, listing: c.models)
            form.apply(preset: try preset(row))
            #expect(form.model == row.preferred, "\(c.name): before the list")
            form.apiKey = "k"
            await form.probe()
            #expect(form.model == c.expect, "\(c.name)")
        }
    }

    /// protects: a saved setup keeps its model, and so does a pick made in the form, whatever the provider starts on now.
    @Test func aSavedModelAndAPickStay() async {
        let models = ["deepseek-ai/DeepSeek-V4.1-Flash-1214", "z-ai/glm-5.3-flash"]
            .map { KnownModel(id: $0, displayName: $0, vendor: "", price: "") }
        var saved = Provider.nearAI
        saved.id = UUID()
        saved.model = "z-ai/glm-5.3-flash"
        let edit = openForm(.edit(saved), listing: models)
        edit.loadInitialValues()
        edit.apiKey = "k"
        await edit.probe()
        #expect(edit.model == "z-ai/glm-5.3-flash")

        let add = openForm(.add, listing: models)
        add.apply(preset: .nearAI)
        await add.probe()
        add.model = "z-ai/glm-5.3-flash"
        await add.probe()
        #expect(add.model == "z-ai/glm-5.3-flash")
    }

    // MARK: - Autodetect

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func aFoundKeyStartsOnTheTablesModel() async throws {
        for c in try readTable().cases where c.provider == "near.ai" && c.preferred == nil {
            let models = c.models
            let store = ProviderStore(inMemory: true)
            let m = AddKeysModel(http: HostKeyWire(AddKeysModelTests.allWork))
            m.providerStore = store
            m.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .connected(models) })
            m.paste("NEAR_AI_API_KEY=\(AddKeysModelTests.near)\n")
            await m.checkAll()
            for _ in 0..<500 where m.rows.contains(where: { $0.list == .asking }) { try await Task.sleep(for: .milliseconds(2)) }
            #expect(m.rows.map { m.startingModel($0)?.id } == [c.expect], "\(c.name)")
            #expect(store.providers.isEmpty)
        }
    }
}
