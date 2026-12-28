import Foundation
import Testing
@testable import teemoon

@Suite("EndpointProbe")
struct EndpointProbeTests {

    private let base = URL(string: "https://example.com/v1")!

    private func request(
        apiKey: String = "",
        userInitiated: Bool = false,
        stickyKind: LocalServerKind = .unknown,
        isSelfHosted: Bool = false,
        currentModel: String = "",
        preferred: String? = nil,
        existing: [KnownModel] = [],
        rule: ModelDefaultRule? = nil,
        currentIsThePresets: Bool = false,
        validation: ProviderKeyValidator.Endpoint? = nil,
        guessesFirst: Bool = true
    ) -> EndpointProbe.Request {
        EndpointProbe.Request(
            baseURL: base,
            host: "example.com",
            apiKey: apiKey,
            authHeaderName: nil,
            isSelfHosted: isSelfHosted,
            stickyKind: stickyKind,
            currentModel: currentModel,
            preferredModel: preferred,
            userInitiated: userInitiated,
            existingModels: existing,
            defaultModelRule: rule,
            currentIsThePresets: currentIsThePresets,
            guessesFirst: guessesFirst,
            keyValidationEndpoint: validation
        )
    }

    private func catalog(
        detect: LocalServerKind = .unknown,
        listed: EndpointModelCatalog.ProbeResult = .failed(.offline),
        loaded: Set<String> = [],
        validate: ProviderKeyValidator.ValidationResult = .otherFailure
    ) -> EndpointProbe.Catalog {
        EndpointProbe.Catalog(
            detectKind: { _ in detect },
            listOllama: { _ in listed },
            listLMStudio: { _ in listed },
            liveCatalog: { _, _, _, _ in listed },
            loadedOllama: { _ in loaded },
            loadedLMStudio: { _ in loaded },
            validateKey: { _, _ in validate }
        )
    }

    /// OpenRouter's /models answers 200 to any bearer, so listing cannot vouch
    /// for a key; a preset with a real key endpoint asks it first, and a
    /// rejection stands even though the list would have "connected".
    @Test func aRejectedKeyIsNotRescuedByAModelListThatIgnoresKeys() async {
        let result = await EndpointProbe.run(
            request(apiKey: "sk-or-v1-bad", userInitiated: true, validation: .openRouter),
            catalog: catalog(listed: .connected([KnownModel(id: "moonshotai/kimi-k3", displayName: "Kimi K3",
                                                             vendor: "Moonshot", price: "")]),
                             validate: .unauthorized)
        )
        #expect(result.outcome == .failed(.unauthorized))
    }

    /// A key endpoint that cannot answer (rate limited, offline) is not a
    /// verdict: the list decides, as it did before.
    @Test func aTransientKeyCheckLetsTheListDecide() async {
        let result = await EndpointProbe.run(
            request(apiKey: "sk-or-v1-good", userInitiated: true, validation: .openRouter),
            catalog: catalog(listed: .connected([KnownModel(id: "moonshotai/kimi-k3", displayName: "Kimi K3",
                                                             vendor: "Moonshot", price: "")]),
                             validate: .rateLimited)
        )
        #expect(result.outcome == .connected)
    }

    @Test func unauthorizedWithoutKeyOnAutomaticProbeIsIdle() async {
        let result = await EndpointProbe.run(
            request(),
            catalog: catalog(listed: .failed(.unauthorized))
        )
        #expect(result.outcome == .idle)
        #expect(result.authNeeded)
    }

    @Test func unauthorizedWithoutKeyOnUserTapIsFailed() async {
        let result = await EndpointProbe.run(
            request(userInitiated: true),
            catalog: catalog(listed: .failed(.unauthorized))
        )
        #expect(result.outcome == .failed(.unauthorized))
        #expect(result.authNeeded)
    }

    @Test func unauthorizedWithKeyIsFailed() async {
        let result = await EndpointProbe.run(
            request(apiKey: "sk-test"),
            catalog: catalog(listed: .failed(.unauthorized))
        )
        #expect(result.outcome == .failed(.unauthorized))
    }

    @Test func timeoutKeepsCachedList() async {
        let cached = [KnownModel(id: "m1", displayName: "m1", vendor: "", price: "")]
        let result = await EndpointProbe.run(
            request(existing: cached),
            catalog: catalog(listed: .failed(.offline))
        )
        #expect(result.outcome == .connected)
        #expect(result.models == cached)
    }

    @Test func fixedPresetWithoutValidationConnectsWhenKeyPresent() async {
        let result = await EndpointProbe.run(
            request(apiKey: "token", rule: .fixed("brave")),
            catalog: catalog()
        )
        #expect(result.outcome == .connected)
        #expect(result.selectedModel == "brave")
        #expect(result.models.isEmpty)
    }

    @Test func fixedPresetWithoutKeyStaysIdle() async {
        let result = await EndpointProbe.run(
            request(rule: .fixed("brave"), validation: .braveSearch),
            catalog: catalog()
        )
        #expect(result.outcome == .idle)
        #expect(result.selectedModel == "brave")
    }

    @Test func stickyKindSkipsDetection() async {
        let listed = EndpointModelCatalog.ProbeResult.connected([
            KnownModel(id: "llama", displayName: "llama", vendor: "", price: "")
        ])
        let result = await EndpointProbe.run(
            request(stickyKind: .ollama, isSelfHosted: true),
            catalog: catalog(detect: .lmStudio, listed: listed)
        )
        #expect(result.kind == .ollama)
        #expect(result.outcome == .connected)
        #expect(result.selectedModel == "llama")
    }

    @Test func preferredModelWinsOnPrefix() async {
        let models = [
            KnownModel(id: "gemma4:e2b", displayName: "e2b", vendor: "", price: ""),
            KnownModel(id: "gemma4:e4b", displayName: "e4b", vendor: "", price: ""),
        ]
        let result = await EndpointProbe.run(
            request(preferred: "gemma4:e2b"),
            catalog: catalog(listed: .connected(models))
        )
        #expect(result.selectedModel == "gemma4:e2b")
        #expect(result.shouldAutofillLabel)
        #expect(result.dismissEndpointFocus)
    }

    /// protects: a cloud server's first model is the user's pick (the maintainer, 2026-12-26). One model is taken, a model already
    /// there stays, and a computer still starts on the first it lists.
    @Test func theFirstOfSeveralIsGuessedOnlyForAComputer() async {
        let models = ["a", "b"].map { KnownModel(id: $0, displayName: $0, vendor: "", price: "") }
        func picked(_ request: EndpointProbe.Request, from list: [KnownModel]) async -> String {
            await EndpointProbe.run(request, catalog: catalog(listed: .connected(list))).selectedModel
        }
        #expect(await picked(request(guessesFirst: false), from: models) == "")
        #expect(await picked(request(guessesFirst: false), from: [models[1]]) == "b")
        #expect(await picked(request(currentModel: "b", guessesFirst: false), from: models) == "b")
        #expect(await picked(request(rule: .first, guessesFirst: false), from: models) == "a")
        #expect(await picked(request(), from: models) == "a")
    }

    /// protects: the starting model goes by the provider's rule, also when the list still has the shipped id; a model a saved setup
    /// has, or the user picked, stays while it is listed.
    @Test func theShippedModelIsTheRulesToKeep() async {
        let models = ["a", "b"].map { KnownModel(id: $0, displayName: $0, vendor: "", price: "") }
        func picked(_ request: EndpointProbe.Request) async -> String {
            await EndpointProbe.run(request, catalog: catalog(listed: .connected(models))).selectedModel
        }
        #expect(await picked(request(currentModel: "b", rule: .first, currentIsThePresets: true)) == "a")
        #expect(await picked(request(currentModel: "b", rule: .first)) == "b")
        #expect(await picked(request(currentModel: "b", rule: .preferring("b", otherwise: .first), currentIsThePresets: true)) == "b")
    }

    @Test func failureMessageNamesUnauthorized() {
        #expect(EndpointProbe.failureMessage(.unauthorized) == "key rejected — check your api key")
    }
}
