//
//  ProviderCatalogAdapterTests.swift
//  teemoonTests
//
//  The model catalogue's generic helpers (vendor, slug, formatting) and Brave Answers, which has no /models endpoint.
//

import Foundation
import Testing
@testable import teemoon

// MARK: - Catalog-generic helpers

@Suite("ModelCatalog — vendor, slug, formatting")
struct ModelCatalogTests {

    /// Bug 4, half one: a namespace-less id used to become its OWN vendor
    /// ("Grok-4.3"), so every Grok model got a section to itself.
    @Test func vendorComesFromTheFamilyWhenThereIsNoNamespace() {
        #expect(ModelCatalog.vendorLabel(forID: "grok-4.3") == "xAI")
        #expect(ModelCatalog.vendorLabel(forID: "grok-4.20-0309-reasoning") == "xAI")
        #expect(ModelCatalog.vendorLabel(forID: "qwen3.5:4b") == "Qwen")       // ollama-style tag
        #expect(ModelCatalog.vendorLabel(forID: "gemma-3-4b-it") == "Google")  // llama.cpp-style
        #expect(ModelCatalog.vendorLabel(forID: "totally-unknown-model") == "Other")
    }

    /// Bug 4, half two: Fireworks ids are `accounts/{account}/models/{slug}`, so
    /// the namespace is a hosting account. Only a catalogue that KNOWS that opts
    /// into the family lookup — the generic label keeps namespace authority.
    @Test func familyLookupIsOptInForContainerNamespaces() {
        #expect(ModelCatalog.vendorLabel(forID: "accounts/fireworks/models/kimi-k2p6") == "Accounts")
        #expect(ModelCatalog.familyVendor(forID: "kimi-k2p6") == "Moonshot")
        #expect(ModelCatalog.familyVendor(forID: "gpt-oss-120b") == "OpenAI")
        #expect(ModelCatalog.familyVendor(forID: "nemotron-3-ultra") == "NVIDIA")
        #expect(ModelCatalog.familyVendor(forID: "glm-5p2") == "Z.ai")
        #expect(ModelCatalog.familyVendor(forID: "totally-unknown-model") == nil)
    }

    /// A real namespace still wins — near.ai ids must label exactly as before.
    /// Load-bearing: `differentVendor` compares these labels to catch a node
    /// serving a different model than the one requested, so a shared family
    /// keyword must NOT collapse `QuantTrio/GLM-5.1-AWQ` into `zai-org/…`.
    @Test func namespaceStillWinsForNearAIStyleIDs() {
        #expect(ModelCatalog.vendorLabel(forID: "zai-org/GLM-5.1-FP8") == "Z.ai")
        #expect(ModelCatalog.vendorLabel(forID: "deepseek-ai/DeepSeek-V4-Flash") == "DeepSeek")
        #expect(ModelCatalog.vendorLabel(forID: "moonshotai/kimi-k2.6") == "Moonshot")
        #expect(ModelCatalog.vendorLabel(forID: "openai/gpt-oss-120b") == "OpenAI")
        #expect(ModelCatalog.vendorLabel(forID: "mystery/model") == "Mystery")
        #expect(ModelCatalog.vendorLabel(forID: "") == "Other")
        #expect(NearAIModelCatalog.differentVendor("QuantTrio/GLM-5.1-AWQ", "zai-org/GLM-5.1-FP8"))
    }

    @Test func slugDropsQuantSuffixesIncludingNVFP4() {
        #expect(ModelCatalog.slug("accounts/fireworks/models/nemotron-3-ultra-nvfp4") == "nemotron-3-ultra")
        #expect(ModelCatalog.slug("zai-org/GLM-5.1-FP8") == "glm-5.1")
    }

    /// A hand-written catalogue name, made to read like the rows around it.
    ///
    /// Fireworks' `displayName` field is the only one written per model, and its
    /// three styles were visible as three kinds of row in one list. The near.ai
    /// column is the reference in each case.
    @Test func productNameReadsLikeTheRestOfTheCatalogue() {
        // The vendor the section header already prints, dropped — what's left
        // still names the family, so nothing is lost.
        #expect(ModelCatalog.productName("OpenAI gpt-oss-20b", vendor: "OpenAI") == "gpt oss 20b")
        // And a precision suffix with it: this row rendered "nvidia nemotron 3
        // ultra n…", truncating the model out of its own name.
        #expect(ModelCatalog.productName("NVIDIA Nemotron 3 Ultra NVFP4", vendor: "NVIDIA")
                == "Nemotron 3 Ultra")
        // NOT dropped when the vendor word is also the family word — "V4 Flash"
        // names nothing, and near.ai renders this exact model "deepseek v4 flash".
        #expect(ModelCatalog.productName("DeepSeek-V4-Flash", vendor: "DeepSeek") == "DeepSeek V4 Flash")
        #expect(ModelCatalog.productName("Minimax M3", vendor: "MiniMax") == "Minimax M3")
        // A name that was already in the house style is left exactly alone.
        #expect(ModelCatalog.productName("Kimi K2.7 Code", vendor: "Moonshot") == "Kimi K2.7 Code")
        #expect(ModelCatalog.productName("GLM 5.2", vendor: "Z.ai") == "GLM 5.2")
        // Case is the ROW's business (`.textCase(.lowercase)`), so it survives here.
        #expect(ModelCatalog.productName("Qwen3p7 Plus", vendor: "Qwen") == "Qwen3p7 Plus")
        // Never peels to nothing, however build-word-ish the name is.
        #expect(ModelCatalog.productName("instruct", vendor: "Other") == "instruct")
    }

    /// Every Fireworks model teemoon knows about has a price — and this test cannot
    /// prove that for the ones it doesn't.
    ///
    /// Worth being precise, because the obvious question is why a fixture-based suite missed a
    /// priceless row. `inkling` came back from the LIVE control plane on device
    /// (2026-07-30) and rendered with a context window and no rate.
    /// `fireworksRowsGainTheContextTheSnapshotNeverHad` asserts every row has a
    /// price and passed anyway — it runs against a capture from 2026-07-25, and a
    /// frozen capture cannot contain a model added upstream afterwards. No unit test
    /// can: the only thing that sees new models is the catalog generator's
    /// read-only verifier, which reports live serverless models missing from this
    /// table and needs `FIREWORKS_API_KEY`, so it runs by hand rather than in CI.
    ///
    /// What IS testable is the table itself, and the shape of the fix: a rate published only on a model's page, not
    /// in the pricing table a refresh reads (inkling then; minimax-m3p1-flash since inkling's deprecation, 2026-11-07).
    @Test func everyKnownFireworksModelHasAPrice() {
        for id in KnownModel.fireworksPrices.keys {
            #expect(!FireworksAdapter.price(forID: id).isEmpty)
        }
        // A model-page-only rate.
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/minimax-m3p1-flash")
                == "$0.15/$0.60")
        // Slug matching still carries a namespace or quant change over.
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/minimax-m3p1-flash-fp8")
                == "$0.15/$0.60")
        // A model nobody has priced yet is EMPTY, never a wrong number borrowed
        // from a neighbour — the invariant that makes a blank row the honest state.
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/not-a-model").isEmpty)
    }

    /// A DATED SNAPSHOT keeps its family's price.
    ///
    /// Reported from the device: the Where chip showed no price at all for
    /// `deepseek-v4-flash-0731`. Fireworks republishes a family under a release
    /// date, and that id matches neither the table's key nor its slug —
    /// `ModelCatalog.slug` peels precision and quant markers and nothing else.
    ///
    /// The rate is not inferred: Fireworks lists the dated form at the same
    /// rate as the undated entry. The mechanism is pinned against a family that
    /// ships undated (glm-5p2).
    ///
    /// The incident family regressed a second way on 2026-08-31: the fleet
    /// refresh dropped the undated `deepseek-v4-flash` and `deepseek-v4-pro`
    /// keys, so the fallback had nothing to inherit from and both dated rows
    /// went blank again for a month. Those dated ids were keyed in full until
    /// Fireworks took them off serverless (2026-10-15); a dated id that is
    /// still served must be keyed in full the same way, never left to inherit.
    @Test func aDatedSnapshotInheritsItsFamilysPrice() {
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/glm-5p3-0731")
                == "$1.40/$4.40")
        // Longer date forms too — Fireworks has used both.
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/glm-5p3-20260731")
                == "$1.40/$4.40")
        // A dated snapshot of something NOT in the table stays blank. The
        // stripping must not become a way to borrow a neighbour's number.
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/mystery-model-0731").isEmpty)
        // A dated id that is still served is keyed in full and keeps its own row.
        #expect(FireworksAdapter.price(forID: "accounts/fireworks/models/deepseek-v4p1-flash-1017")
                == "$0.30/$1.20")
    }

    @Test func priceAndContextFormatting() {
        #expect(ModelCatalog.priceLabel(inputPerMillion: 1.25, outputPerMillion: 2.5) == "$1.25/$2.50")
        #expect(ModelCatalog.priceLabel(inputPerMillion: 2, outputPerMillion: 6) == "$2.00/$6.00")
        #expect(ModelCatalog.priceLabel(inputPerMillion: nil, outputPerMillion: 6) == "")
        #expect(ModelCatalog.contextLabel(1_048_576) == "1M")     // not "1.0M"
        #expect(ModelCatalog.contextLabel(1_100_000) == "1.1M")
        #expect(ModelCatalog.contextLabel(202_752) == "202k")
        #expect(ModelCatalog.contextLabel(0) == "")
        #expect(ModelCatalog.contextLabel(nil) == "")
    }

    /// Not every provider uses 401 for a bad key: xAI answers HTTP 400 with
    /// "Incorrect API key provided" (verified live 2026-07-26), which on status
    /// alone reads as `.offline` — "couldn't reach that endpoint" — and sends
    /// the user to check their network instead of their key.
    @Test func badKeyIsRecognizedFromTheBodyWhenTheStatusLies() {
        let xai = Data(#"{"code":"invalid-argument","error":"Incorrect API key provided. You can obtain an API key from https://console.x.ai."}"#.utf8)
        #expect(EndpointModelCatalog.failureKind(forStatus: 400, body: xai) == .unauthorized)
        #expect(EndpointModelCatalog.failureKind(forStatus: 400, body: nil) == .offline)

        // A 400 about something OTHER than credentials must stay generic — a
        // body-sniffing rule that over-fires would send users to re-enter a key
        // that was never the problem.
        let shapeError = Data(#"{"error":{"detail":"messages: List should have at most 1 item"}}"#.utf8)
        #expect(EndpointModelCatalog.failureKind(forStatus: 400, body: shapeError) == .offline)

        // Statuses that are already unambiguous keep their meaning.
        #expect(EndpointModelCatalog.failureKind(forStatus: 401, body: nil) == .unauthorized)
        #expect(EndpointModelCatalog.failureKind(forStatus: 402, body: xai) == .paymentRequired)
        #expect(EndpointModelCatalog.failureKind(forStatus: 200, body: nil) == nil)
    }

    /// Routing is by host, and only the hosts we have a richer catalogue for.
    @Test func sourceResolvesByHost() {
        #expect(EndpointModelCatalog.Source.resolve(host: "cloud-api.near.ai") == .nearAI)
        #expect(EndpointModelCatalog.Source.resolve(host: "api.x.ai") == .xAI)
        #expect(EndpointModelCatalog.Source.resolve(host: "api.fireworks.ai") == .fireworks)
        #expect(EndpointModelCatalog.Source.resolve(host: "my-mac.tailnet-name.ts.net") == .generic)
        #expect(EndpointModelCatalog.Source.resolve(host: nil) == .generic)
        // Not a suffix match on a lookalike domain.
        #expect(EndpointModelCatalog.Source.resolve(host: "api.x.ai.evil.com") == .generic)
    }
}

// MARK: - Brave (no /models endpoint)

@Suite("Brave Answers provider")
struct BraveProviderTests {

    /// Brave has no model list, so the add-provider screen used to jump straight
    /// to "connected" without touching the network — a wrong key only surfaced
    /// when the first message failed. It now has an endpoint to verify against.
    /// OpenRouter has one too: its public list answers 200 to any bearer.
    @Test func onlyBraveAndOpenRouterHaveAKeyValidationEndpoint() {
        #expect(Provider.braveAnswers.keyValidationEndpoint == .braveSearch)
        #expect(Provider.openRouter.keyValidationEndpoint == .openRouter)
        for preset in Provider.presets where ![Provider.braveAnswers.id, Provider.openRouter.id].contains(preset.id) {
            #expect(preset.keyValidationEndpoint == nil)
        }
    }

    /// A plan without the AI-answers option returns HTTP 400 with the reason in
    /// `error.detail` — it must reach the user verbatim, not as a bare "HTTP 400".
    @Test func planNotSubscribedErrorIsSurfacedVerbatim() {
        let body = """
        {"type":"ErrorResponse","error":{"id":"x","status":400,
         "detail":"The option is not subscribed in the plan.",
         "meta":{"component":"authentication"},"code":"OPTION_NOT_IN_PLAN"}}
        """
        let message = apiErrorMessage(from: body, httpStatus: 400, provider: "Brave Answers")
        #expect(message.contains("The option is not subscribed in the plan."))
    }

    /// A request with no `X-Subscription-Token` header (the app sends none when
    /// the stored key is empty) is a 422 whose `msg` is just "Field required";
    /// the field is only in `loc`. Recorded live 2026-09-05. The card must
    /// name the header, or the tester reads it as a malformed body.
    @Test func missingSubscriptionTokenNamesTheHeader() {
        let body = """
        {"error":{"code":"VALIDATION","detail":"Unable to validate request parameter(s)",
         "meta":{"errors":[{"input":null,"loc":["header","x-subscription-token"],
         "msg":"Field required","type":"missing"}]},"status":422},"type":"ErrorResponse"}
        """
        let message = apiErrorMessage(from: body, httpStatus: 422, provider: "brave answers")
        #expect(message == "brave answers (http 422): Unable to validate request parameter(s) — Field required (header x-subscription-token)")

        let bodyField = """
        {"error":{"code":"VALIDATION","detail":"Unable to validate request parameter(s)",
         "meta":{"errors":[{"loc":["body","messages",0,"content"],"msg":"Field required","type":"missing"}]},"status":422}}
        """
        #expect(apiErrorMessage(from: bodyField, httpStatus: 422, provider: "brave answers")
                .hasSuffix("Field required (body.messages.0.content)"))
    }

    /// Brave answers directly — it publishes no model list, so the add-provider
    /// screen must not offer one (`.fixed` rule ⇒ connection check, not picker).
    @Test func braveHasAFixedModelAndNoBrowsableCatalogue() {
        #expect(Provider.braveAnswers.defaultModelRule == .fixed("brave"))
        #expect(Provider.braveAnswers.supportsModelBrowsing == false)
        #expect(!Provider.braveAnswers.capabilities.contains(.modelBrowsing))
    }
}

// MARK: - Brave Answers wire format

/// Brave interleaves `<citation>{…}</citation>` and a trailing
/// `<usage>{…}</usage>` into the assistant's `content`, so teemoon rendered raw
/// JSON (and base64 favicon URLs) inside the prose. Fixture is the real
/// assembled content of a live streamed answer to "capital of france"
/// (2026-07-25, brave-pro, `enable_citations: true`).
@Suite("Brave Answers content format")
struct BraveAnswersFormatTests {

    private func liveAnswer(file: String = #filePath) throws -> String {
        return try TestFixture.string("brave_answers_content.txt", file: file)
    }

    @Test func realAnswerSplitsIntoProseAndSources() throws {
        let raw = try liveAnswer()
        #expect(raw.contains("<citation>"))     // fixture really is the raw form
        #expect(raw.contains("<usage>"))

        let (visible, sources) = BraveAnswersFormat.split(raw)
        #expect(!visible.contains("<citation>"))
        #expect(!visible.contains("<usage>"))
        #expect(!visible.contains("X-Request-Total-Cost"))
        #expect(!visible.contains("imgs.search.brave.com"))   // base64 favicon URLs
        #expect(visible.hasPrefix("**Paris** is the capital"))
        // The prose is a fraction of the payload — that is how much JSON was
        // being rendered into the message.
        #expect(visible.count < raw.count / 4)

        #expect(sources.count >= 5)
        #expect(sources.contains { $0.url == "https://en.wikipedia.org/wiki/Paris" })
        let wiki = try #require(sources.first { $0.url.contains("wikipedia") })
        #expect(wiki.domain == "en.wikipedia.org")
        #expect(!wiki.snippet.isEmpty)
        #expect(wiki.title.isEmpty)             // Brave sends none; the row shows the domain
        #expect(Set(sources.map(\.url)).count == sources.count)   // deduplicated
    }

    /// `split` runs on every streaming delta, so a block that hasn't closed yet
    /// must be withheld — otherwise the user watches `{"start_index": 58, "e`
    /// type across the screen before it vanishes.
    @Test func partialBlocksAreWithheldWhileStreaming() {
        #expect(BraveAnswersFormat.split("Paris is the capital.<cit").visible
                == "Paris is the capital.")
        #expect(BraveAnswersFormat.split("Paris is the capital.<").visible
                == "Paris is the capital.")
        #expect(BraveAnswersFormat.split(#"Paris.<citation>{"start_index": 6, "url": "https://ex"#).visible
                == "Paris.")
        #expect(BraveAnswersFormat.split("Paris.<usage>{\"X-Request").visible == "Paris.")
        // A "<" that can't begin a block is ordinary text and must survive.
        #expect(BraveAnswersFormat.split("2 < 3 is true").visible == "2 < 3 is true")
        #expect(BraveAnswersFormat.split("use <b>bold</b>").visible == "use <b>bold</b>")
    }

    @Test func textBetweenBlocksIsJoinedAndUsageIsNotASource() {
        let raw = #"One.<citation>{"start_index": 4, "url": "https://a.example/x", "snippet": "s"}</citation> Two."#
            + #"<usage>{"X-Request-Total-Cost": 0.05}</usage>"#
        let (visible, sources) = BraveAnswersFormat.split(raw)
        #expect(visible == "One. Two.")
        #expect(sources.map(\.url) == ["https://a.example/x"])
        #expect(sources.first?.domain == "a.example")
    }

    /// Every other provider streams plain content — the split must be a no-op
    /// for text with no blocks (it runs per delta on the shared path).
    @Test func plainAnswersPassThroughUnchanged() {
        let plain = "Here is a normal answer with a [link](https://example.com) and math: 2<3."
        let (visible, sources) = BraveAnswersFormat.split(plain)
        #expect(visible == plain)
        #expect(sources.isEmpty)
    }

    private static let citation = #"<citation>{"start_index": 5, "end_index": 5, "number": 1, "url": "https://a.example/x", "snippet": "a \"q\" } <usage> </citation> é"}</citation>"#
    private static let usage = #"<usage>{"X-Request-Requests": 1, "X-Request-Total-Cost": 5.48e-2}</usage>"#

    /// protects: wherever a chunk ends, no byte of a block is shown, no word is held back but a tail that can still become one,
    /// and what was shown stays shown.
    @Test func aBlockIsWithheldFromEveryChunkBoundary() {
        let raw = "Paris." + Self.citation + " Yes, 2 < 3." + Self.usage + " Done."
        let whole = "Paris. Yes, 2 < 3. Done."
        #expect(BraveAnswersFormat.split(raw).visible == whole)
        #expect(BraveAnswersFormat.split(raw, isFinal: true).visible == whole)
        #expect(BraveAnswersFormat.split(raw, isFinal: true).sources.map(\.url) == ["https://a.example/x"])
        var shown = ""
        for end in raw.indices {
            let now = BraveAnswersFormat.split(String(raw[..<end])).visible
            #expect(whole.hasPrefix(now) && now.hasPrefix(shown), "cut before \(raw[end...].prefix(12))")
            shown = now
        }
    }

    /// protects: a block cut off at the end of the reply is dropped; the words before it, and a tag with no body, are not.
    @Test func aBlockCutOffAtTheEndIsDropped() {
        for block in [Self.citation, Self.usage] {
            let tag = block.prefix { $0 != "{" }
            for end in block.indices {
                let cut = String(block[..<end])
                #expect(BraveAnswersFormat.split("Paris." + cut, isFinal: true).visible == (cut.count > tag.count ? "Paris." : "Paris." + cut), "\(cut)")
            }
        }
    }

    private struct Shared: Decodable {
        struct Case: Decodable { let name: String; let text: String; let split: String; let sources: [String] }
        let cases: [Case]
    }

    /// protects: only Brave's own blocks go, an answer that speaks of the tags keeps every word, and Android reads the same
    /// (conformance/bravesplit.json; its `saved` parts are Android's alone).
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theSharedCasesSplitAsWritten() throws {
        let cases = try JSONDecoder().decode(Shared.self, from: TestFixture.conformance("bravesplit.json")).cases
        #expect(!cases.isEmpty)
        for c in cases {
            let (visible, sources) = BraveAnswersFormat.split(c.text, isFinal: true)
            #expect(visible == c.split, "\(c.name)")
            #expect(sources.map(\.url) == c.sources, "\(c.name)")
            var shown = ""
            for end in c.text.indices {
                let now = BraveAnswersFormat.split(String(c.text[..<end])).visible
                #expect(c.split.hasPrefix(now) && now.hasPrefix(shown), "\(c.name)")
                shown = now
            }
        }
    }
}
