//
//  ComputerSetupTests.swift
//  teemoonTests
//
//  "connect a computer": "what's running on it?" sets the port, shown behind the address and used even when the engine
//  row was never touched; one connect; when nothing answers, what to check. No network scanning: teemoon only asks the
//  host typed. A server with no models says so, offers "download a model to this computer", and says why save is grey.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct ComputerSetupTests {
    private func computerForm() -> AddEditProviderModel {
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .computer)
        form.loadInitialValues()
        return form
    }

    // MARK: 2a

    @Test func theEnginesAndTheirPorts() {
        #expect(ComputerEngine.allCases == [.ollama, .lmStudio, .llamaCpp, .other])
        #expect(ComputerEngine.allCases.map(\.label) == ["ollama", "lm studio", "llama.cpp", "other"])
        #expect(ComputerEngine.allCases.map(\.port) == [11434, 1234, 8080, nil])
    }

    @Test func aPortIsReadAndReplacedInAnyAddress() {
        #expect(ComputerEngine.port(in: "192.168.1.20") == nil)
        #expect(ComputerEngine.port(in: "192.168.1.20:") == nil, "still being typed")
        #expect(ComputerEngine.port(in: "192.168.1.20:5000/v1") == 5000)
        #expect(ComputerEngine.port(in: "[fe80::1]") == nil)
        #expect(ComputerEngine.adding(port: 11434, to: "192.168.1.20") == "192.168.1.20:11434")
        #expect(ComputerEngine.adding(port: 1234, to: "192.168.1.20:11434/v1") == "192.168.1.20:1234/v1")
        #expect(ComputerEngine.adding(port: nil, to: "192.168.1.20:11434") == "192.168.1.20")
        #expect(ComputerEngine.adding(port: 11434, to: "[fe80::1]") == "[fe80::1]:11434")
    }

    @Test func pickingAnEngineSwapsThePortShownAndUsed() {
        let form = computerForm()
        #expect(form.engine == .ollama, "the common case")
        #expect(form.endpointPlaceholder == "192.168.1.20:11434")
        form.endpointHost = "192.168.1.20"
        #expect(form.impliedPort == 11434)
        form.pickEngine(.lmStudio)
        #expect(form.impliedPort == 1234)
        #expect(form.fullEndpoint == "http://192.168.1.20:1234")
        form.endpointHost = "192.168.1.20:1234"
        form.pickEngine(.llamaCpp)
        #expect(form.fullEndpoint == "http://192.168.1.20:8080", "one engine's port gives way to the next one's")
        form.endpointHost = "192.168.1.20:5000"
        form.pickEngine(.ollama)
        #expect(form.fullEndpoint == "http://192.168.1.20:5000", "a port of the user's own stays")
        #expect(form.impliedPort == nil)
    }

    /// Another address, engine or scheme is another server: the last one's models must not stay savable.
    @Test func changingTheServerForgetsTheLastOnesModels() {
        let changes: [(AddEditProviderModel) -> Void] = [
            { $0.pickEngine(.lmStudio) }, { $0.pickScheme(.https) }, { $0.endpointHost = "10.0.0.9"; $0.endpointEdited("10.0.0.9") },
        ]
        for change in changes {
            let form = connectedEmpty(.ollama)
            form.fetchedModels = [KnownModel(id: "a", displayName: "a", vendor: "", price: "")]
            form.model = "a"
            #expect(form.canSave)
            change(form)
            #expect(form.conn == .idle && form.fetchedModels.isEmpty && !form.canSave)
        }
    }

    /// protects: B7, the port shown is the port used, also when the engine row was never touched. It was dropped:
    /// "192.168.1.20" was asked on port 80 and read as "nothing answered".
    @Test func theEnginesPortIsUsedWhenOnlyAHostIsTyped() {
        let form = computerForm()
        form.endpointHost = "192.168.1.20"
        #expect(form.fullEndpoint == "http://192.168.1.20:11434")
        #expect(form.savedEndpoint == "http://192.168.1.20:11434/v1/chat/completions")
        form.endpointHost = "192.168.1.20/v1"
        #expect(form.fullEndpoint == "http://192.168.1.20:11434/v1")
        form.endpointHost = "192.168.1.20:5000"
        #expect(form.fullEndpoint == "http://192.168.1.20:5000", "a typed port wins")
        form.scheme = .https
        form.endpointHost = "box.example.ts.net"
        #expect(form.fullEndpoint == "https://box.example.ts.net", "https is a proxy's address: no port is added")
    }

    // MARK: 2c

    @Test func whenNothingAnswersTheChecklistNamesTheAddress() throws {
        let form = computerForm()
        form.endpointHost = "192.168.1.20"
        form.conn = .failed(.nothingListening)
        let help = try #require(form.nothingAnswered)
        #expect(help.title == "no reply from 192.168.1.20:11434")
        #expect(help.steps == ["is Ollama running?", "is this phone on the same Wi-Fi?",
                               "Ollama needs OLLAMA_HOST=0.0.0.0 to answer other devices."])
        form.conn = .failed(.offline)
        #expect(form.nothingAnswered != nil)
    }

    @Test func otherFailuresKeepTheirOwnLine() {
        let form = computerForm()
        form.endpointHost = "192.168.1.20:11434"
        for kind: EndpointModelCatalog.FailureKind in [.unauthorized, .httpBlocked, .noModelsEndpoint, .forbidden] {
            form.conn = .failed(kind)
            #expect(form.nothingAnswered == nil, "\(kind)")
        }
        form.conn = .connected
        #expect(form.nothingAnswered == nil)
        let cloud = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .cloudKey)
        cloud.endpointHost = "api.example.com/v1"
        cloud.conn = .failed(.nothingListening)
        #expect(cloud.nothingAnswered == nil, "a cloud endpoint is not a computer on your wi-fi")
    }

    // MARK: 3a

    private func connectedEmpty(_ kind: LocalServerKind) -> AddEditProviderModel {
        let form = computerForm()
        form.name = "box"
        form.endpointHost = "192.168.1.20:11434"
        form.localKind = kind
        form.fetchedModels = []
        form.model = ""
        form.conn = .connected
        return form
    }

    @Test func anOllamaWithNoModelsSaysSoAndWhySaveIsGrey() {
        let form = connectedEmpty(.ollama)
        #expect(form.connectedLine == "connected to ollama. no models found yet.")
        #expect(form.offersServerDownload)
        #expect(!form.isValid, "save is grey")
        #expect(form.whySaveIsGrey == "add a model first, then save.")
    }

    @Test func onceAModelIsPickedSaveIsExplainedNoMore() {
        let form = connectedEmpty(.ollama)
        form.fetchedModels = [KnownModel(id: "gemma4:e4b", displayName: "gemma4:e4b", vendor: "", price: "")]
        form.model = "gemma4:e4b"
        #expect(form.connectedLine == "connected to ollama.")
        #expect(form.whySaveIsGrey == nil)
        #expect(form.isValid)
    }

    /// Pulling onto the computer is ollama's /api/pull; lm studio has none, so no row is offered for it.
    @Test func lmStudioWithNoModelsIsNamedButOffersNoPull() {
        let form = connectedEmpty(.lmStudio)
        #expect(form.connectedLine == "connected to lm studio. no models found yet.")
        #expect(!form.offersServerDownload)
        #expect(form.whySaveIsGrey == "add a model first, then save.")
    }

    /// The download row lives in the model section, which the add-a-computer form shows (scope .full).
    @Test func theAddFlowHasTheDownloadRow() {
        #expect(computerForm().scope == .full)
        let keyOnly = AddEditProviderModel(mode: .add, scope: .serverAndKey, startsCustom: true, customStart: .cloudKey)
        keyOnly.localKind = .ollama
        keyOnly.conn = .connected
        #expect(!keyOnly.offersServerDownload, "a key-only screen shows no model section")
    }
}
