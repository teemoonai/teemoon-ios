//
//  ComposeHiddenServiceTests.swift
//  teemoonTests
//
//  protects: the image list names every container the attested Compose file starts (the security reviews of 2026-12-23). Docker ends
//  a line at U+2028, U+2029, U+0085 and a lone carriage return too, takes a tab for a space, and reads a service in many more
//  spellings than teemoon does. A file written that way started a container teemoon never showed, under "all images verified".
//  Every such file is either read, its container listed, or refused: never verified with a container missing. Android has the same
//  cases (ComposeHiddenServiceTest), each read with Docker Compose v5.8.1 itself.
//

import Foundation
import Testing
@testable import teemoon

@Suite("A container the Compose file starts is listed, or the file is refused")
struct ComposeHiddenServiceTests {
    static let digest = "5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b"
    static let good = "nearaidev/app:v1@sha256:\(digest)", evil = "ghcr.io/example/app:evil"
    static let a = "services:\n  a:\n    image: \(good)\n"

    static func manifest(_ compose: String, _ more: [String: Any] = [:]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: more.merging(["docker_compose_file": compose]) { $1 }), as: UTF8.self)
    }

    static func verdict(_ compose: String) async -> ProvenanceService.ManifestProvenance {
        let suite = "compose-hidden-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        ProvenanceService.cacheVerification(digest: digest, outcome: .verified(repositoryURL: "https://github.com/nearai/app",
            workflowIdentity: "https://github.com/nearai/app/.github/workflows/build.yml@refs/heads/main", sourceRef: "refs/heads/main",
            sourceCommit: "84367f02"), defaults: defaults)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoAnswer.self]
        return await ProvenanceService(session: URLSession(configuration: config), defaults: defaults).verifyManifest(compose)
    }

    /// The names of the files that verify with their other container in no list: as raw YAML, and as near.ai's node serves them.
    static func fooled(_ files: [String: String], listed: (String) -> Bool) async -> [String] {
        var out: [String] = []
        for (name, compose) in files.sorted(by: { $0.key < $1.key }) {
            for (what, text) in [(name, compose), ("\(name) (in the manifest)", manifest(compose))] where await verdict(text).isFullyVerified && !listed(text) { out.append(what) }
        }
        return out
    }

    /// The bad files of the SDK's own cross-check, with a near.ai image as the one that verifies.
    static func sdkCases() throws -> [String: String] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/nearai-inference-sdk-mobile/verifier-fixtures/high-level/cases/provenance.json")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var out: [String: String] = [:]
        for one in try #require(root["cases"] as? [[String: Any]]) {
            guard let id = one["id"] as? String, let compose = one["compose"] as? String else { continue }
            let bad = ["refused-a-line-separator", "refused-a-paragraph", "refused-a-next-line", "refused-a-tab"].contains(where: id.hasPrefix)
            if bad || id.contains("with-content-inside") || id.contains("character") { out[id] = compose.replacingOccurrences(of: "ghcr.io/example/app:v1@sha256:\(digest)", with: good) }
        }
        return out
    }

    @Test func noContainerIsMissingUnderAllImagesVerified() async throws {
        let a = Self.a, evil = Self.evil, good = Self.good
        #expect(await Self.verdict(a).isFullyVerified, "the plain file verifies")
        let own = [
            "a lone carriage return in a comment": "\(a)  # x\r  b:\r    image: \(evil)\n",
            "windows line ends": "\(a)  b:\n    image: \(evil)\n".replacingOccurrences(of: "\n", with: "\r\n"),
            "a verified image named in the comment after another": "services:\n  b:\n    image: \(evil) # \(good)\n",
            "a nested services key before the real one": "x-old:\n  services:\n    a:\n      image: \(good)\n\(a)  b:\n    image: \(evil)\n",
            "a second document": "\(a)---\nservices:\n  b:\n    image: \(evil)\n",
            "a comment after services": a.replacingOccurrences(of: "services:", with: "services: # all") + "  b:\n    image: \(evil)\n",
            "services in quotes": a.replacingOccurrences(of: "services:", with: "\"services\":") + "  b:\n    image: \(evil)\n",
            "a space before the colon": "\(a)  b:\n    image : \(evil)\n",
            "image in quotes": "\(a)  b:\n    \"image\": \(evil)\n",
            "an escaped image key": "\(a)  b:\n    \"\\x69mage\": \(evil)\n",
            "a service in braces": "\(a)  b: {image: \"\(evil)\"}\n",
            // Swift's own: a mark on the colon makes one character of the two, and a reader that goes by characters finds no colon.
            "a joining mark after the image's colon": "\(a)  b:\n    image:\u{301} x\n    image: \(evil)\n",
            "a joining mark in a comment's space": "\(a)  b: #\u{301}\n    image: \(evil)\n    command: x \u{301}# y\n",
        ]
        let hides = try Self.sdkCases().merging(own) { $1 }.filter { $0.value.contains("ghcr.io/example/app") }
        #expect(hides.count >= 20, "the SDK's cases are read: \(hides.count)")
        let fooled = await Self.fooled(hides) { ProvenanceService.tagPinnedImageRefs(inManifest: $0).contains { $0.contains("ghcr.io/example/app") } }
        #expect(fooled == [], "verified with a container missing")
    }

    /// Docker starts the `ghcr.io/example/app` container of every file here (or builds it).
    static var dockerStarts: [String: String] {
        let x = "x-note: \(good)\n", b = "  b:\n"
        return [
            "a label named image": "services:\n  a:\n    labels:\n      image: \(good)\n    image: \(evil)\n",
            "a variable named image": "services:\n  a:\n    environment:\n      image: \(good)\n    image: \(evil)\n",
            "a script that says image": "services:\n  a:\n    command: |\n      image: \(good)\n    image: \(evil)\n",
            "quoted text that goes on at column 0": "\(a)    command: \"x\nzzz: y\"\n\(b)    image: \(evil)\n",
            "single-quoted text that goes on at column 0": "\(a)    command: 'x\nzzz: y'\n\(b)    image: \(evil)\n",
            "a list in brackets that goes on at column 0": "\(a)    command: [\n\"x\"\n]\n\(b)    image: \(evil)\n",
            "brackets closed in a comment": "\(a)    command: [x #]\n]\n\(b)    image: \(evil)\n",
            "a JSON file": #"{"services": {"b": {"image": "\#(evil)"}}, "x-note": "\#(good)"}"#,
            "a JSON file over several lines": "{\n  \"services\": {\n    \"b\": {\n      \"image\": \"\(evil)\"\n    }\n  },\n  \"x-note\": \"\(good)\"\n}",
            "an indented file with an older services key first": "  x-old:\n    services:\n      a:\n        image: \(good)\n  services:\n    b:\n        image: \(evil)\n",
            "an escaped services key": "\"servi\\x63es\":\n\(b)    image: \(evil)\n\(x)",
            "a byte order mark inside the text": "\u{FEFF}services:\n\(b)    image: \(evil)\n\(x)",
            "services behind a question mark": "? services\n:\n\(b)    image: \(evil)\n\(x)",
            "services with a tag": "!!str services:\n\(b)    image: \(evil)\n\(x)",
            "services with an anchor": "&s services:\n\(b)    image: \(evil)\n\(x)",
            "an anchor defined twice": "x-a: &img\n  image: \(evil)\nservices:\n\(b)    <<: *img\nx-b: &img\n  image: \(good)\n",
            "a list of merges": "x-a: &a\n  restart: always\nx-b: &b\n  image: \(evil)\n\(x)services:\n  s:\n    <<: [*a, *b]\n",
            "a merge of a merge": "x-1: &one\n  image: \(evil)\nx-2: &two\n  <<: *one\n\(x)services:\n\(b)    <<: *two\n",
            "a merge the readers take from a label": "x-a: &img\n  image: \(evil)\n\(x)services:\n\(b)    <<: *img\n    labels:\n      note: \"&img\"\n",
            "a variable inside the name": "\(a)\(b)    image: ghcr.io/example/app${X:-}@sha256:\(String(repeating: "e", count: 64))\n",
            "a variable before the name": "\(a)\(b)    image: ${X:-ghcr.io}/example/app:evil\n",
            "an alias for the image": "x-i: &i \(evil)\n\(a)\(b)    image: *i\n",
            "an image with a tag before it": "\(a)\(b)    image: !!str \(evil)\n",
            "a folded image": "\(a)\(b)    image: >-\n      \(evil)\n",
            "a literal image": "\(a)\(b)    image: |-\n      \(evil)\n",
            "an image on the next line": "\(a)\(b)    image:\n      \(evil)\n",
            "an image with an escape": "\(a)\(b)    image: \"ghcr.io/example/app:\\x65vil\"\n",
            "a service that extends another": "\(x)services:\n  base:\n    image: \(good)\n\(b)    extends: base\n",
            "a service that is only built": "\(a)\(b)    build:\n      dockerfile_inline: |\n        FROM \(evil)\n",
            "an image tagged local that a registry has": "\(a)\(b)    image: ghcr.io/example/app:local\n",
            "a helper built here and tagged local": "\(a)\(b)    image: ghcr.io/example/app:local\n    build:\n      dockerfile_inline: |\n        FROM alpine\n",
            "a service that is an alias": "x-s: &s\n  image: \(evil)\n\(x)services:\n  b: *s\n",
            "a service that merges an anchored service": "services:\n  a: &svc\n    image: \(evil)\n\(b)    <<: *svc\n",
            "an anchor on a service's own key": "\(a)  b: &svc\n    image: \(evil)\n",
            "an anchored service and a comment": "\(a)  b: &svc # the second\n    image: \(evil)\n",
            "an anchored service in braces": "\(a)  b: &svc {image: \"\(evil)\"}\n",
            "an anchored service that is an alias's": "\(x)services:\n  a: &svc\n    image: \(evil)\n  b: *svc\n",
            "services merged in": "x-s: &s\n\(b)    image: \(evil)\n\(x)services:\n  <<: *s\n",
            "an include": "include:\n  - other.yaml\n\(a)",
            "more services than any machine runs": "services:\n" + (0..<300).map { "  s\($0):\n    image: \(good)\n" }.joined() + "\(b)    image: \(evil)\n",
        ]
    }

    @Test func noSpellingDockerReadsHidesAContainer() async {
        let fooled = await Self.fooled(Self.dockerStarts) { text in
            (ProvenanceService.tagPinnedImageRefs(inManifest: text) + ProvenanceService.imageRefs(inManifest: text).map(\.image)).contains { $0.contains("example/app") }
        }
        #expect(fooled == [], "verified with a container missing")
    }

    /// protects: "built in-enclave from the attested compose" is said only of an image Docker builds. With `pull_policy: always` Docker
    /// fetches the name from a registry first, and a second service that runs the build's name fetches it too unless it says `never`.
    @Test func anImageSaidToBeBuiltHereIsNotOneDockerPulls() {
        let engine = "services:\n  engine:\n    image: ghcr.io/example/app:local\n    build:\n      dockerfile_inline: |\n        FROM alpine\n    command: vllm serve x\n"
        #expect(ComposeText.refusal(engine) == nil, "built, and never pulled: read")
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: engine).isEmpty, "it has the local-engine row")
        #expect(ComposeText.refusal("\(engine)    pull_policy: never\n  check:\n    image: ghcr.io/example/app:local\n    pull_policy: never\n") == nil)
        #expect(ComposeText.refusal("\(engine)    pull_policy: always\n") == "an image that is built here and may be pulled: engine")
        #expect(ComposeText.refusal("\(engine)  check:\n    image: ghcr.io/example/app:local\n") == "an image that is built here and may be pulled: check")
        #expect(ComposeText.refusal("services:\n  engine:\n    image: ghcr.io/example/app:local\n    labels:\n      build: x\n    command: vllm serve x\n")
            == nil, "a build under a label is no build")
    }

    /// protects: the path a chat takes names the image a service runs, not one in the comment behind it; and a manifest dstack runs by a
    /// script says nothing through its Compose file.
    @Test func aCommentNamesNoImageAndAScriptedManifestNoServices() throws {
        let commented = try #require(ComposeText.file("services:\n  b:\n    image: \(Self.evil) # \(Self.good)\n")?.service("b"))
        #expect(commented.runs == nil, "the comment's digest is not the service's")
        #expect(ComposeText.file(Self.a)?.service("a")?.runs?.digest == Self.digest)
        #expect(ComposeText.refusal(Self.manifest(Self.a, ["runner": "docker-compose"])) == nil)
        #expect(ComposeText.refusal(Self.manifest(Self.a)) == nil, "the recorded manifests of 2026 all name it; one that names none is read as they are")
        #expect(ComposeText.refusal(Self.manifest(Self.a, ["runner": "bash"])) == "a manifest that Docker Compose doesn't run")
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: Self.manifest("services:\n  a:\n    image: \(Self.evil)\n", ["runner": "bash"])).isEmpty)
    }

    /// What Docker reads the same way stays read: the forms near.ai's own files use, and plain neighbours of the refused ones.
    @Test func whatTheReadersReadAsDockerDoesIsNotRefused() {
        let a = Self.a, good = Self.good, evil = Self.evil
        for (what, text) in [
            "a merge": "x-g: &g\n  image: \(good)\n  restart: always\nservices:\n  a:\n    <<: *g\n",
            "its own image over a merge's": "x-g: &g\n  image: \(good)\nservices:\n  a:\n    image: \(evil)\n    <<: *g\n",
            "a list under a key at the key's indentation": "\(a)    command:\n    - x\n  b:\n    image: \(evil)\n",
            "a script with quotes and brackets in it": "\(a)    command:\n    - |\n      echo \"a\n      [ -f x ] && { y; }\n  b:\n    image: \(evil)\n",
            "quotes and brackets that end on their line": "\(a)    labels:\n      k: '[{\"a\":\"b # c\"}]'\n    command: [\"a\", 'b', c]\n    environment: { K: \"v\" }\n",
            "a variable with a default": "services:\n  a:\n    image: ${IMG:-\(good)}\n",
            "a build with a name": "\(a)  b:\n    image: helper\n    build:\n      dockerfile_inline: |\n        FROM alpine\n",
            "a document marker and a comment first": "# c\n---\n\(a)",
            "another top-level key after services": "\(a)volumes:\n  v:\n",
            "a comment in another language": "# ⚠️ 警告 é\n\(a)",
        ] { #expect(ComposeText.refusal(text) == nil, "\(what)") }
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: "\(a)  b:\n    image: ghcr.io/example/app:local\n    build:\n      dockerfile_inline: |\n        FROM alpine\n")
            == ["ghcr.io/example/app:local"], "a registry's image tagged local is a row")
    }

    /// protects: near.ai's published files are read (2026-12-24: its GLM file anchors a service on the service's own key and merges it
    /// into the next; the whole file was refused, and the shield went red). Read as YAML reads it: the anchor is no part of the name,
    /// and the merging service has the image, unless it names its own.
    @Test func anAnchorOnAServicesOwnKeyIsReadAsYAMLReadsIt() {
        func file(_ header: String, _ own: String = "") -> String {
            "services:\n  model-proxy-registrar-a: \(header)\n    image: \(Self.good)\n    environment:\n      - ID=a\n"
                + "  # the second\n  model-proxy-registrar-b:\n    <<: *glm53-registrar\n\(own)    environment:\n      - ID=b\n"
        }
        for header in ["&glm53-registrar", "&glm53-registrar # one of two", " &glm53-registrar"] {
            let text = file(header)
            #expect(ComposeText.refusal(text) == nil, "\(header): \(ComposeText.refusal(text) ?? "")")
            #expect(ComposeText.refusal(Self.manifest(text)) == nil)
            #expect(ActionLogReading.serviceNames(inCompose: text) == ["model-proxy-registrar-a", "model-proxy-registrar-b"])
            let file = ComposeText.file(text), first = file?.service("model-proxy-registrar-a")?.runs
            #expect(first != nil && file?.service("model-proxy-registrar-b")?.runs == first)
        }
        let own = file("&glm53-registrar", "    image: \(Self.evil)\n")
        #expect(ComposeText.refusal(own) == nil && ProvenanceService.tagPinnedImageRefs(inManifest: own) == [Self.evil], "its own image over the merge's")
        // Not that form: refused still.
        for (header, why) in [("&glm53-registrar x", "text behind the anchor"), ("&", "no name"), ("&glm53-registrar &two", "two anchors"), ("!!map &glm53-registrar", "a tag"),
                              ("&glm53-registrar#c", "a comment with no space")] {
            #expect(ComposeText.refusal(file(header)) != nil, "\(why)")
        }
        #expect(ComposeText.refusal("services:\n  a: &svc\n    <<: *svc\n    image: \(Self.good)\n") != nil, "a service that merges itself")
        #expect(ComposeText.refusal("\(Self.a)  b: &svc\n    image: \(Self.evil)\n  c: &svc\n    image: \(Self.good)\n") == "an anchor's name, or one given twice")
    }

    /// protects: the image list names every container behind the chat's model. The file is cut to the asked-for model; a service of
    /// another model whose block a kept one merges stays, and a kept service is never cut out as "an anchor".
    @Test func cuttingToOneModelKeepsWhatAKeptServiceMerges() {
        func engine(_ name: String, _ image: String, _ model: String) -> String {
            "  \(name)\n    image: \(image)\n    command: python -m sglang.launch_server --served-model-name \(model)\n"
        }
        let glm = "z-ai/glm-5.3-flash", qwen = "Qwen/Qwen3-VL", other = "ghcr.io/example/app:other"
        let first = "services:\n" + engine("glm: &srv", Self.evil, glm) + "  qwen:\n    <<: *srv\n    image: \(other)\n    command: python -m sglang.launch_server --served-model-name \(qwen)\n"
        let cut = PlaintextExposure.scoped(first, toModel: glm)
        #expect(ComposeText.refusal(cut) == nil && ProvenanceService.tagPinnedImageRefs(inManifest: cut) == [Self.evil], "\(cut)")
        let second = "services:\n" + engine("qwen: &srv", Self.evil, qwen) + "  proxy:\n    <<: *srv\n    command: serve\n"
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: PlaintextExposure.scoped(second, toModel: glm)) == [Self.evil], "the merged image is in no list")
        // As YAML: the key a service has itself replaces the merged one whole.
        let env = "x-e: &e\n  image: \(Self.evil)\n  environment:\n    - A=merged\n  command: merged\n  privileged: true\nservices:\n  s:\n    <<: *e\n    environment:\n      - A=own\n"
        let read = ComposeText.file(env)?.service("s")
        #expect(read?.environment.map(\.value?.text) == ["own"] && read?.commandLine == "merged" && read?.isPrivileged == true)
        let list = "x-a: &a\n  restart: always\nx-b: &b\n  image: \(Self.evil)\nservices:\n" + engine("glm:", Self.evil, glm) + engine("qwen:", other, qwen) + "    <<: [*a, *b]\n  proxy:\n    <<: [*a, *b]\n"
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: PlaintextExposure.scoped(list, toModel: glm)) == [Self.evil])
        let alone = "services:\n" + engine("glm: &one", Self.evil, glm) + engine("qwen: &two", other, qwen)
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: PlaintextExposure.scoped(alone, toModel: glm)) == [Self.evil], "another model's own server goes")
    }

    /// protects: a file teemoon can't read is "couldn't check" (orange), never a failed check (red), and a real failure beside it stays one.
    @Test func aFileThatIsntReadIsCouldntCheckAndHidesNoFailure() {
        typealias Failure = ProvenanceService.Failure
        let ref = ProvenanceService.ImageRef(image: "nearaidev/app", digest: Self.digest)
        let unread = Failure(ref: .init(image: "compose file", digest: ""), reason: .unverified(.composeFileUnread("a tab")))
        let outage = Failure(ref: ref, reason: .unverified(.fetchTransient("timeout")))
        func result(_ failures: [Failure]) -> ProvenanceService.ManifestProvenance { .incomplete(verified: [ref], failures: failures, thirdParty: []) }
        #expect(result([unread]).isOnlyUnread && result([unread, outage]).isOnlyUnread)
        #expect(!result([]).isOnlyUnread && !result([outage]).isOnlyUnread && !ProvenanceService.ManifestProvenance.allVerified(verified: [ref], thirdParty: []).isOnlyUnread)
        #expect(!result([unread]).isFullyVerified, "it passes nothing")
        for real in [ImageProvenance.Reason.fetchFailed("404"), .signatureInvalid, .certificateChainInvalid("x"), .identityNotTrusted(got: "x"), .identityNotThisBuild(got: "x"),
                     .digestMismatch(expected: "a", got: "b"), .malformedBundle("x")] {
            #expect(!result([unread, Failure(ref: ref, reason: .unverified(real))]).isOnlyUnread, "\(real) was made softer")
        }
    }

    /// protects: a compose file of any size up to the cap is read in the time of one pass. One 300 KB line with no digest in it kept the
    /// image check busy for minutes, with every screen's image rows waiting on it.
    @Test(.timeLimit(.minutes(1))) func aLongLineIsReadInOnePass() {
        #expect(ProvenanceService.imageRefs(inManifest: "services:\n  a:\n    labels:\n      k: \"\(String(repeating: "x", count: 500_000))\"\n").isEmpty)
        func hex(_ c: String) -> String { String(repeating: c, count: 64) }
        let text = "image: lmsysorg/sglang:v0.5.12-cu129@sha256:\(Self.digest)\nimage: localhost:5000/app@sha256:\(hex("a")) x:y:z@sha256:\(hex("b")) @sha256:\(hex("c")) q@sha256:\(hex("C"))"
        #expect(ProvenanceService.imageRefs(inManifest: text) == [.init(image: "lmsysorg/sglang", digest: Self.digest), .init(image: "5000/app", digest: hex("a")), .init(image: "y", digest: hex("b"))])
        #expect(ProvenanceService.imageRefs(inManifest: "image: ${IMG:-\(Self.good)}") == [.init(image: "nearaidev/app", digest: Self.digest)], "the default of a variable")
    }

    /// Nothing is said from a file that isn't read: no role, no "holds" line, no model, no service, no incident ruled out.
    @Test func aFileThatIsntReadSaysNothing() async throws {
        let file = "services:\n  proxy:\n    image: \(Self.good)\n    environment:\n      - OHTTP_ENABLED=true\n  engine:\n    image: nearaidev/sglang:v1@sha256:\(String(repeating: "a", count: 64))\n"
            + "    command: sglang.launch_server --model-path zai-org/GLM-5.3-Flash --served-model-name z-ai/glm-5.3-flash --revision 84c6\n"
        let bad = "\(file)  # x\u{2028}  log:\u{2028}    image: \(Self.evil)\n"
        #expect(PlaintextExposure.analyze(innerComposeYAML: file, outerComposeYAML: nil).touchers.count == 2, "precondition: the plain file is read")
        for (inner, outer) in [(bad, file), (file, bad)] {
            let x = PlaintextExposure.analyze(innerComposeYAML: inner, outerComposeYAML: outer)
            #expect(x == PlaintextExposure(touchers: []), "no toucher and no accessor from half of the files")
            #expect(x.groupCaption.hasPrefix("nothing is tagged, which isn't an all-clear."))
        }
        #expect(MeasuredConfig.engineConfig(innerComposeYAML: file) != nil && MeasuredConfig.proxyConfig(innerComposeYAML: file) != nil, "precondition")
        #expect(MeasuredConfig.engineConfig(innerComposeYAML: bad) == nil && MeasuredConfig.proxyConfig(innerComposeYAML: bad) == nil)
        #expect(ModelArtifact.parseAll(fromComposeYAML: bad).isEmpty && ActionLogReading.serviceNames(inCompose: bad).isEmpty)
        // No network of a file that isn't read is "internal", and no variable is listed as the only ones an operator may set.
        let closed = "networks:\n  backend:\n    internal: true\n"
        #expect(!MeasuredConfig.lacksEgressConfinement(composeYAML: file + closed) && MeasuredConfig.lacksEgressConfinement(composeYAML: bad + closed))
        #expect(MeasuredConfig.allowedEnvs(inOuterManifest: Self.manifest(file, ["allowed_envs": ["HOST_IP"]])) == ["HOST_IP"])
        #expect(MeasuredConfig.allowedEnvs(inOuterManifest: Self.manifest(bad, ["allowed_envs": ["HOST_IP"]])) == nil)
        #expect(ComposeText.refusal(PlaintextExposure.scoped(bad, toModel: "z-ai/glm-5.3-flash")) != nil, "the scoped text still reads as one that isn't read")

        let verdict = await Self.verdict(bad)
        guard case .incomplete(_, let failures, _) = verdict else { Issue.record("\(verdict)"); return }
        #expect(failures.first?.reason.failureReason == "written in a form teemoon doesn\u{2019}t parse, so an image could be missing from this list")
        let failure = try #require(failures.first)
        let row = await EnclaveGrouping.unverifiedEntry(failure)
        #expect(row.name == "compose file" && row.digest == nil && row.links.isEmpty, "the file has no digest to look up")
        func known(_ p: ProvenanceService.ManifestProvenance, layer: String?) -> Bool {
            IncidentWarning.knownImages(provenance: p, recordNamesModelLayer: false, modelLayer: nil, modelLayerManifest: layer, readRunning: nil,
                                        listed: nil, listFailed: false, listedScopes: nil) != nil
        }
        #expect(!known(verdict, layer: nil), "no incident is ruled out")
        let others = await Self.verdict(Self.a)
        #expect(known(others, layer: Self.a), "precondition: the read file rules incidents out")
        #expect(!known(others, layer: bad), "nor by the other files' images")
    }

    /// protects: reading a Compose file never ends the app. `${A}:-b` has its closing brace before its `:-`; a reader that cut the
    /// default out from `:-` to the last brace trapped on a range that ends before it starts. A label named `image` was enough.
    @Test func aBraceBeforeAVariablesDefaultIsReadWithoutATrap() {
        #expect(ComposeText.refusal("services:\n  s:\n    environment:\n      image: ${A}:-b\n    image: foo\n") == nil, "the variable is unknown, the image isn't")
        #expect(ComposeText.refusal("services:\n  s:\n    image: ${A}:-b\n") == "an image in a form that isn't read: s")
        #expect(Said("${A}:-b").text == nil && Said("${A:-b}").text == "b" && Said("$${A:-b}").text == "${A:-b}")
    }

    /// protects: a compose file of any size up to the cap is read in the time of one pass. Seven blocks that each merge the next
    /// twenty times over were 20^7 readings of the last one, from a file under 1 KB, on the trust screen's redraw. Docker gives
    /// this one up ("excessive aliasing") and reads it with fewer merges; teemoon answers either in one pass.
    @Test(.timeLimit(.minutes(1))) func aMergeOfManyMergesIsReadOnce() {
        var text = "x-8: &a8\n  image: \(Self.evil)\n"
        for level in (1...7).reversed() { text += "x-\(level): &a\(level)\n  <<: [" + Array(repeating: "*a\(level + 1)", count: 20).joined(separator: ", ") + "]\n" }
        text += "services:\n  b:\n    <<: *a1\n"
        #expect(ComposeText.refusal(text) != nil || ProvenanceService.tagPinnedImageRefs(inManifest: text) == [Self.evil], "refused, or its image listed")
        let two = "x-1: &one\n  image: \(Self.evil)\nx-2: &two\n  <<: *one\nservices:\n  b:\n    <<: [*two, *two]\n  c:\n    <<: *two\n"
        #expect(ComposeText.refusal(two) != nil || ProvenanceService.tagPinnedImageRefs(inManifest: two) == [Self.evil], "a block merged twice: refused, or its image listed")
    }

    /// protects: no spelling Docker reads hides a container. A manifest is JSON, and JSON may write any character as `\uXXXX`: dstack
    /// hands Docker the text, with its `@sha256:`. The digests were looked for in the manifest as written, found none there, and the
    /// row list left the image to that reader: it was in neither, under "all images verified".
    @Test func aDigestWrittenWithAnEscapeInTheManifestIsListed() {
        let hidden = String(repeating: "e", count: 64)
        let manifest = Self.manifest("\(Self.a)  b:\n    image: ghcr.io/example/app@sha256:\(hidden)\n")
        let escaped = manifest.replacingOccurrences(of: "app@sha256:eee", with: "app\\u0040sha256:\\u0065ee")
        #expect(escaped != manifest && ComposeText.refusal(escaped) == nil, "precondition: the file is read")
        for text in [manifest, escaped] {
            #expect(ProvenanceService.imageRefs(inManifest: text).contains(.init(image: "ghcr.io/example/app", digest: hidden)))
        }
    }

    /// protects: the answer for one file is not given for another. Swift calls two texts equal when they differ only in how an accent
    /// is written; Docker compares bytes.
    @Test func theAnswerForOneTextIsNotGivenForAnotherThatSwiftCallsEqual() {
        let one = "services:\n  a:\n    image: caf\u{E9}\n", other = "services:\n  a:\n    image: cafe\u{301}\n"
        #expect(one == other, "precondition: equal to Swift, different bytes")
        #expect(ComposeText.file(one)?.service("a")?.image?.text.map { Array($0.utf8) } == Array("caf\u{E9}".utf8))
        #expect(ComposeText.file(other)?.service("a")?.image?.text.map { Array($0.utf8) } == Array("cafe\u{301}".utf8))
        let twice = "services:\n  a:\n    image: x\n    environment:\n      caf\u{E9}: one\n      cafe\u{301}: two\n"
        #expect(ComposeText.refusal(twice) == "a key twice", "two variables to Docker: never read as one")
    }

    /// protects: a compose file of any size up to the cap is read in the time of one pass. 256 services that merge a large block are
    /// that block 256 times over, and every question asked of a service goes through its text. The largest recorded file writes out 120 KB.
    @Test(.timeLimit(.minutes(1))) func textCopiedManyTimesOverIsRefused() {
        var stairs = "x-a:\n", depth = 1
        while stairs.utf8.count < 300_000 { stairs += String(repeating: " ", count: depth) + "k: &a\(depth)\n"; depth += 1 }
        #expect(ComposeText.refusal(stairs + Self.a) == "nesting")
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: stairs + Self.a).isEmpty)
        var merged = ""
        for i in 0..<200 { merged += "x-\(i): &a\(i)\n  k\(i): " + String(repeating: "v", count: 400) + "\n" }
        merged += "x-img: &img\n  image: \(Self.evil)\n  <<: [" + (0..<200).map { "*a\($0)" }.joined(separator: ", ") + "]\nservices:\n"
        for i in 0..<256 { merged += "  s\(i):\n    <<: *img\n" }
        #expect(ComposeText.refusal(merged) == "aliases that grow")
        let block = "x-b: &b\n  image: \(Self.evil)\n  command: |\n" + String(repeating: "    a line of a script\n", count: 1_000)
        #expect(ComposeText.refusal("\(block)services:\n" + (0..<200).map { "  s\($0):\n    <<: *b\n" }.joined()) == "aliases that grow")
    }

    /// protects: a file whose shape isn't plainly readable is refused. A byte order mark inside the file is refused, but a JSON
    /// reader may drop one from the text a manifest carries (Foundation on Linux does, behind an escape such as the line feed's; a device was not tried), and then
    /// teemoon read a text without the mark while Docker is handed the one with it.
    @Test func aByteOrderMarkInsideAManifestIsRefused() {
        let marked = "\(Self.a)\u{FEFF}  b:\n    image: \(Self.evil)\n"
        #expect(ComposeText.refusal(marked) == "a byte order mark inside the text")
        #expect(ComposeText.refusal(Self.manifest(marked)) == "a byte order mark inside the text")
        #expect(ComposeText.refusal(Self.manifest(Self.a).replacingOccurrences(of: "services:", with: "\u{FEFF}services:")) == "a byte order mark inside the text")
        #expect(ProvenanceService.tagPinnedImageRefs(inManifest: Self.manifest(marked)).isEmpty)
    }

    /// The services of a file that isn't read are unknown, not none, and no path is walked through it. Its hash is still compared.
    @Test func aRunningFileThatIsntReadHasUnknownServices() async {
        let commit = "c545c95545dba47d8bea293aaae317089ea52f4d", bad = "\(Self.a)  # x\u{2028}  b:\u{2028}    image: \(Self.evil)\n"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OneFile.self]
        for (text, read) in [(Self.a, true), (bad, false)] {
            OneFile.body.value = Data(text.utf8)
            let source = ActionLogReading.Source(commit: commit, file: "prod/a.yaml", fileSHA256: ComposeDigest.sha256Hex(text))
            let suite = "compose-names-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let pairs = RunningPairCheck(session: URLSession(configuration: config), defaults: defaults)
            #expect(await pairs.check(source) == .verified)
            for _ in 0..<2 { #expect(await pairs.serviceNames(source) == (read ? ["a"] : nil)) }
            #expect(await pairs.bodies(for: [source], budget: .init())[source] == (read ? text : nil))
        }
    }

    /// What near.ai has published and served, as recorded: all of it is read.
    @Test func everyRecordedFileOfNearAisIsRead() throws {
        let folder = try TestFixture.url("glm53flash_compose.yaml").deletingLastPathComponent()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var texts: [String: String] = [:]
        func collect(_ value: Any, _ from: String) {
            switch value {
            case let object as [String: Any]:
                if let compose = object["app_compose"] as? String { texts[compose] = from }
                object.values.forEach { collect($0, from) }
            case let list as [Any]: list.forEach { collect($0, from) }
            default: break
            }
        }
        for name in names {
            if name.hasSuffix(".yaml") { texts[try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)] = name }
            else if name.hasSuffix(".json"), let value = try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))) { collect(value, name) }
        }
        #expect(texts.count >= 20, "the recordings are there: \(texts.count)")
        #expect(texts.compactMap { text, name in ComposeText.refusal(text).map { "\(name): \($0)" } } == [])
    }
}

private final class NoAnswer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

private final class OneFile: URLProtocol, @unchecked Sendable {
    static let body = LockedBox(Data())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body.value)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
