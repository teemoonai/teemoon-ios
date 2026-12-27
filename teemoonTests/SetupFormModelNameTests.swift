//
//  SetupFormModelNameTests.swift
//  teemoonTests
//
//  The key form's model row names its model as the saved list does, from the first frame.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct SetupFormModelNameTests {

    /// protects: the clip of the one-sheet change (2026-12-22). The row first read "glm-5.3-flash", the id's tail,
    /// then changed to "glm 5.3 flash" under the user's eyes when the list answered. A saved list already knows it.
    @Test func theModelRowReadsTheSavedListsNameBeforeAnyAnswer() {
        let lists = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        lists.record([KnownModel(id: "z-ai/glm-5.3-flash", displayName: "GLM 5.3 Flash", vendor: "Z.ai", price: "")],
                     for: .nearAI, apiKey: "")
        let form = AddEditProviderModel(mode: .add)
        form.catalogStore = lists
        form.scheme = .https
        form.endpointHost = "cloud-api.near.ai/v1"
        form.model = "z-ai/glm-5.3-flash"
        #expect(form.fetchedModels.isEmpty)
        #expect(form.startingModelName == "glm 5.3 flash")
    }
}
