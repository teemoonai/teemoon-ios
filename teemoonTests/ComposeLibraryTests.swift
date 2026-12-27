//
//  ComposeLibraryTests.swift
//  teemoonTests
//
//  protects: every reader of a Compose file asks one parsed file (2026-12-24). The three wrong answers of the readers before it, found
//  on near.ai's recorded files, and the cases both apps hold their reader to (`Fixtures/compose/cases.json`, byte for byte Android's).
//

import Foundation
import Testing
@testable import teemoon

@Suite("A Compose file is read once, as Docker Compose reads it")
struct ComposeLibraryTests {
    /// Each case is read as Docker Compose reads it, or refused in the words both apps have.
    @Test func theSharedCasesAreReadAsWritten() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: TestFixture.data("compose/cases.json")) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(cases.count == 126)
        for one in cases {
            let name = try #require(one["name"] as? String), compose = try #require(one["compose"] as? String), want = try #require(one["teemoon"] as? NSDictionary)
            let said = try #require(try JSONSerialization.jsonObject(with: Data(composeAnswer(compose).utf8)) as? NSDictionary, "\(name)")
            // The two libraries don't stop at the same place.
            if want["refused"] as? String == "a file the library doesn't read" { #expect(said["refused"] != nil, "\(name)") } else { #expect(said == want, "\(name)") }
        }
    }

    /// What stands around the file: dstack's manifest is strict JSON or not read, by one rule on both apps, whatever the platform's own
    /// reader takes. An image only a start script names is in the list.
    @Test func theSharedManifestsAreOpenedAlike() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: TestFixture.data("compose/cases.json")) as? [String: Any])
        let manifests = try #require(root["manifests"] as? [[String: Any]])
        #expect(manifests.count == 35)
        for one in manifests {
            let name = try #require(one["name"] as? String), text = try #require(one["manifest"] as? String), want = try #require(one["want"] as? [String: Any])
            #expect(ComposeText.refusal(text) == want["refused"] as? String, "\(name)")
            #expect(ProvenanceService.imageRefs(inManifest: text).map(\.image) == want["images"] as? [String], "\(name)")
            #expect(ProvenanceService.imageRefs(inManifest: text).filter(\.isScriptOnly).map(\.image) == want["scriptOnly"] as? [String], "\(name)")
            #expect(StartScript.runs(in: text) == want["startScript"] as? Bool, "\(name)")
        }
    }

    /// protects: what Foundation's decoder alone lets pass (2026-12-24): a second member of a name, a comma at the end, a text it takes for
    /// UTF-16. And that an unread value is still held to JSON.
    @Test func aManifestIsJSONEverywhereInIt() throws {
        func opens(_ text: String) -> Bool { (try? StrictJSON.manifest(text)) != nil }
        let file = #""docker_compose_file":"x""#
        for value in ["01", "-01", "-", "1.", "1e", ".5", "+1", "1e99999", "-1e99999", "1e-99999", "-1e-99999", "NaN", "Infinity", "tru", "'a'", "\"\t\"", "\"\n\"", "\"\u{0}\"", #""\ud800""#, #""\udc00""#, #""\x""#, #""\u12""#,
                      "[1,]", "{\"b\":1,}", "[01]", #"{"b":["\ud800"]}"#, #"{"b":1,"b":2}"#, #"[{"b":1,"\u0062":2}]"#] {
            #expect(!opens("{\"a\":\(value),\(file)}"), "\(value)")
        }
        for text in ["{\(file)}\u{0}", "{\(file)} {}", "{\(file),,}", "{//\n\(file)}", "{\"\\u0061\":1,\"a\":2,\(file)}", "{\(file)}".map { "\($0)\u{0}" }.joined()] { #expect(!opens(text), "\(text.debugDescription)") }
        for value in ["0", "-1.5e3", "123456789012345678901234567890", "true", "null", "[]", "{}", "\"\"", #""a:b,}\"c\\""#, #""\u0000\ud83d\ude00""#, #"[{"b":1},{"b":2}]"#] {
            #expect(opens("{\"a\":\(value),\(file)}"), "\(value)")
        }
        #expect(try StrictJSON.manifest("\u{FEFF}{\(file)}") == nil && StrictJSON.manifest("\u{A0}{\(file)}") == nil, "no manifest: read as a Compose file, and refused as one")
        for text in ["\u{FEFF}{\(file)}", "\u{A0}{\(file)}"] { #expect(ComposeText.refusal(text) != nil) }
    }

    private static let digest = String(repeating: "a", count: 64)
    private static let glm = "z-ai/glm-5.3-flash", qwen = "Qwen/Qwen3.8-27B"
    private static let repo = "graphistry/GLM-5.3-Flash-W4AFP8", snapshot = "99f1fa70408c52b007d4fd69e02e5a522422e755", other = "84c6a6aa9497188e15a635ba793b0f95a79b1033"

    /// What the app answers from a file: where a chat goes, who can see it, what an engine is set to. From the security review of
    /// 2026-12-24: a value that isn't known, and a service that only looks like another, never turns an answer to the good side.
    @Test func theSharedQuestionsAreAnsweredAlike() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: TestFixture.data("compose/cases.json")) as? [String: Any])
        let questions = try #require(root["questions"] as? [[String: Any]])
        #expect(questions.count == 194)
        let source = ActionLogReading.Source(commit: "c", file: "prod/a.yaml", fileSHA256: Self.digest)
        for one in questions {
            let name = try #require(one["name"] as? String), compose = try #require(one["compose"] as? String), want = try #require(one["want"] as? [String: Any])
            let file = try #require(ComposeText.file(compose), "\(name)")
            let model = one["model"] as? String, (cut, isCut) = PlaintextExposure.cut(compose, toModel: model)
            var said: [String: Any] = [:]
            for asked in want.keys {
                switch asked {
                case "path":
                    let running = file.services.map { ActionLogReading.RunningService(service: $0.name, source: source, tag: nil, since: nil) }
                    if case .path(let hops) = ChatPath.resolve(host: try #require(one["host"] as? String), running: running, body: { _ in compose }) { said[asked] = hops.map(\.service) }
                    else { said[asked] = "ambiguous" }
                case "engine":
                    let lines = MeasuredConfig.engineConfig(innerComposeYAML: cut, model: model)?.lines ?? []
                    said[asked] = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0.state == .holds ? "holds" : "attention") })
                case "cut": said[asked] = ActionLogReading.serviceNames(inCompose: cut)
                case "capabilities":
                    said[asked] = file.capabilities.mapValues(\.rawValue)
                case "sees": said[asked] = Dictionary(uniqueKeysWithValues: file.exposure.touchers.map { ($0.image, "\($0.role)") })
                case "sees all": said[asked] = file.exposure.isWhole
                case "sees all after the cut": said[asked] = PlaintextExposure.analyze(innerComposeYAML: cut, outerComposeYAML: nil, innerIsCut: isCut).isWhole
                case "base": said[asked] = file.services.reduce(into: [String: Any]()) { $0[$1.name] = $1.base?.name ?? NSNull() }
                case "runs": said[asked] = file.services.reduce(into: [String: Any]()) { $0[$1.name] = $1.runs?.image ?? NSNull() }
                case "proven": said[asked] = ProvenanceService.imageRefs(inManifest: compose).map(\.image)
                case "tag-pinned": said[asked] = ProvenanceService.tagPinnedImageRefs(inManifest: compose)
                default: Issue.record("\(name) asks \(asked)")
                }
            }
            #expect(said as NSDictionary == want as NSDictionary, "\(name): \(said)")
        }
    }

    /// The shared node named the weights by the revision of a download job further down the file: a hash of another repository.
    @Test func theWeightsRevisionIsTheEnginesOwnNotADownloadJobs() throws {
        let file = """
        services:
          engine:
            image: docker.io/nearaidev/sglang@sha256:\(Self.digest)
            command: sglang serve --model-path /root/.cache/huggingface/hub/models--graphistry--GLM-5.3-Flash-W4AFP8/snapshots/\(Self.snapshot) --served-model-name \(Self.glm)
          model-downloader:
            image: ghcr.io/astral-sh/uv@sha256:\(Self.digest)
            command: uvx hf download zai-org/GLM-5.3-Flash --revision \(Self.other)
        """
        let artifact = try #require(ModelArtifact.parse(fromComposeYAML: file, servingModel: Self.glm))
        #expect(artifact.modelPath == Self.repo && artifact.revision == Self.snapshot, "\(artifact)")
    }

    /// A model server whose block has a comment or an empty line in it stayed in the file cut to another vendor's model.
    @Test func anotherVendorsEngineLeavesWithItsComments() {
        func file(_ gap: String) -> String {
            """
            services:
              glm:
                image: docker.io/nearaidev/sglang@sha256:\(Self.digest)
                command: sglang serve --model-path \(Self.repo) --served-model-name \(Self.glm)
              whisper:
                image: vllm-with-audio
            \(gap)    build:
                  dockerfile_inline: |
                    FROM vllm/vllm-openai@sha256:\(String(repeating: "b", count: 64))
                command: vllm serve openai/whisper-large-v3 --served-model-name openai/whisper-large-v3
              proxy:
                image: nearaidev/vllm-proxy-rs@sha256:\(String(repeating: "c", count: 64))
            """
        }
        for gap in ["", "    # decodes audio\n", "\n"] {
            let cut = PlaintextExposure.scoped(file(gap), toModel: Self.glm)
            #expect(ActionLogReading.serviceNames(inCompose: cut) == ["glm", "proxy"], "\(gap.debugDescription)")
            #expect(ProvenanceService.tagPinnedImageRefs(inManifest: cut).isEmpty)
            #expect(!ProvenanceService.imageRefs(inManifest: cut).contains { $0.image == "vllm/vllm-openai" })
        }
    }

    /// The engine behind a proxy that names it in the mapping form of `environment:` had no "runs the model" tag, under a caption that
    /// says untagged images only handle encrypted data.
    @Test func theEngineAProxyNamesInAMappingIsTagged() {
        for environment in ["      OHTTP_ENABLED: \"true\"\n      VLLM_BASE_URL: http://router:8000", "      - OHTTP_ENABLED=true\n      - VLLM_BASE_URL=http://router:8000"] {
            let file = """
            services:
              proxy:
                image: nearaidev/vllm-proxy-rs@sha256:\(Self.digest)
                environment:
            \(environment)
              router:
                image: docker.io/nearaidev/vllm@sha256:\(Self.digest)
                command: [\(Self.repo), --port, "8000"]
            """
            #expect(PlaintextExposure.analyze(modelComposeYAML: file).touchers == [.init(image: "vllm-proxy-rs", role: .e2eeTerminator), .init(image: "vllm", role: .modelServer)])
        }
    }
}
