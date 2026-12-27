//
//  ChatPathTests.swift
//  teemoonTests
//
//  expected.json chat_path (audit 2026-11-06): the small-models CVM's signed log and running revisions,
//  per host. A Qwen3.8 chat is off FLUX's path, so FLUX's recipe LEAKS pages don't judge it; a FLUX request
//  is on it. Anything unresolvable counts every LEAKS page.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Chat path — per host, from the signed log")
@MainActor
struct ChatPathTests {
    nonisolated static let kit = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance/nearai-trust")

    static func fixture() throws -> (cases: [[String: Any]], actions: [[String: Any]])? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: kit.appendingPathComponent("expected.json"))) as? [String: Any]
        let chatPath = try #require(expected?["chat_path"] as? [String: Any])
        let log = try #require((chatPath["log"] as? [String: Any])?["file"] as? String)
        let actions = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: kit.appendingPathComponent(log))) as? [[String: Any]])
        return (try #require(chatPath["cases"] as? [[String: Any]]), actions)
    }

    nonisolated static func body(_ s: ActionLogReading.Source) -> String? {
        try? String(contentsOf: kit.appendingPathComponent("compose-files/\(s.commit)/\(s.file)"), encoding: .utf8)
    }

    static func running(_ actions: [[String: Any]]) -> [ActionLogReading.RunningService] {
        ActionLogReading.runningServices(actions: actions, servicesIn: ActionLogReadingTests.vendoredServices())
    }

    @Test func eachHostGetsAuditsPath() throws {
        guard let f = try Self.fixture() else { return }
        let running = Self.running(f.actions)
        #expect(f.cases.count == 2)
        for c in f.cases {
            let host = try #require(c["host"] as? String)
            let want = try #require(c["path"] as? [String])
            guard case .path(let hops) = ChatPath.resolve(host: host, running: running, body: Self.body) else {
                Issue.record("\(host): \(ChatPath.resolve(host: host, running: running, body: Self.body))"); continue
            }
            #expect(hops.map(\.service) == want, "\(host)")
            for (hop, key) in zip(hops, ["ingress", "proxy"]) {
                let rev = try #require((c[key] as? [String: Any])?["revision"] as? String)
                #expect(hop.source.fileSHA256.hasPrefix(rev), "\(host) \(key) revision")
            }
            let engines = try #require(c["engines"] as? [[String: Any]])
            for (hop, e) in zip(hops.dropFirst(2), engines) {
                #expect(hop.source.fileSHA256.hasPrefix(try #require(e["revision"] as? String)), "\(host) engine revision")
            }
        }
    }

    @Test func theEngineImageIsItsOwnOrItsBuildsBase() throws {
        guard let f = try Self.fixture() else { return }
        let running = Self.running(f.actions)
        guard case .path(let flux) = ChatPath.resolve(host: "flux2-klein.completions.near.ai", running: running, body: Self.body),
              case .path(let qwen) = ChatPath.resolve(host: "qwen3-8-27b.completions.near.ai", running: running, body: Self.body) else {
            Issue.record("paths didn't resolve"); return
        }
        #expect(flux.last?.image?.digest == "8ece90ad52faa8b56149f0117227d9009db34513213e35990da468aeb6fe0b75", "FLUX's FROM base")
        #expect(qwen.last?.image?.digest.hasPrefix("febfb971") == true)
        #expect(qwen[1].image?.digest.hasPrefix("0be4ee8f") == true, "the proxy image")
    }

    /// The rollup judges a chat by its own path: FLUX's recipe pages count for a FLUX request, not a Qwen chat.
    @Test func aSiblingsLeakDoesNotJudgeThisChat() throws {
        guard let f = try Self.fixture() else { return }
        let running = Self.running(f.actions)
        let flux = ChatPath.resolve(host: "flux2-klein.completions.near.ai", running: running, body: Self.body)
        let qwen = ChatPath.resolve(host: "qwen3-8-27b.completions.near.ai", running: running, body: Self.body)
        let pages = ["320afade84f1606bda2c473ec0d09d3b6cd745038133bf353252f2683cc24eba",
                     "dfac289866183c8fdd21606a0c431f7a5e8b240f2aeeb939461b823aec9541ac",
                     "68b80451c141f21eab9f80302e60f48857ddf2d6304b485327c23abe8c9423b2"]
        let file = "prod/small-models.yaml"
        let key = "\(ProvenanceService.modelComposeRepo)/\(file)"
        let page = { (sha: String) in "manifests/nearai/cvm-compose-files/prod/small-models/sha256-\(sha).md" }
        var classes: [String: String] = [:]
        var exposure: [String: AuditIndex.Exposure] = [:]
        for sha in pages.prefix(2) {
            classes[page(sha)] = "leaks"
            exposure[page(sha)] = .init(summary: "the FLUX service logs every prompt.", scope_kind: "recipe",
                                        services: ["model-sg-flux2-klein-4b-tp1"])
        }
        classes[page(pages[2])] = "private"
        let index = AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil,
                                     manifests: [key: pages], measured: [], os: [], verdicts: nil,
                                     verdictClass: classes, exposure: exposure)
        let audit = AuditIndex(fixedIndex: index)
        let newest = try #require(audit.manifestAuditURL(path: file, fileSHA256: pages[0]))
        let classesFor = { (path: ChatPath.Result) in
            ModelNodeAudit.onPath([newest], trace: .traced(path), runningSources: [], audit: audit).map { audit.verdictClass(for: $0) }
        }
        #expect(!classesFor(qwen).contains(.leaks), "a Qwen3.8 chat isn't judged by FLUX's leak")
        #expect(classesFor(qwen).contains(.privateReview), "its own engine's revision still judges it")
        #expect(classesFor(flux).filter { $0 == .leaks }.count == 2, "320afade and dfac2898 both count for FLUX")
        let unsure = ModelNodeAudit.onPath([], trace: .traced(.ambiguous("no server_name")),
                                           runningSources: running.map(\.source), audit: audit)
        #expect(unsure.filter { audit.verdictClass(for: $0) == .leaks }.count == 2, "ambiguous: every LEAKS page counts")
    }

    @Test func anUnknownHostOrAnOverriddenBackendIsAmbiguous() throws {
        guard let f = try Self.fixture() else { return }
        let running = Self.running(f.actions)
        guard case .ambiguous = ChatPath.resolve(host: "nobody.completions.near.ai", running: running, body: Self.body) else {
            Issue.record("an unknown host resolved"); return
        }
        guard case .ambiguous = ChatPath.resolve(host: "qwen3-8-27b.completions.near.ai", running: running, body: { _ in nil }) else {
            Issue.record("unread files resolved"); return
        }
        let override = """
        services:
          proxy:
            image: proxy
            environment:
              - VLLM_BACKEND_URLS=${VLLM_BACKEND_URLS}
        """
        #expect(ComposeText.file(override)?.service("proxy")?.backendURLs == nil, "an override the log can't show")
        let defaulted = override.replacingOccurrences(of: "${VLLM_BACKEND_URLS}", with: "${VLLM_BACKEND_URLS:-http://e1:8000,http://e2:8000}")
        #expect(ComposeText.file(defaulted)?.service("proxy")?.backendURLs == ["http://e1:8000", "http://e2:8000"])
    }

    /// The same pins as android: underscores and case are kept; only http(s) names a service.
    @Test func aBackendURLNamesItsServiceExactly() {
        #expect(ChatPath.serviceName(fromURL: "http://model_sg_x:8000") == "model_sg_x")
        #expect(ChatPath.serviceName(fromURL: "HTTP://Model.Engine_2.:9000") == "model.engine_2", "as a client asks for it, and Docker answers in any case")
        for nobody in ["http://10.0.0.2:8000", "http://engine.0x1f", "http://[::1]:8000", "http://[engine]:8000", "http://engine..:8000"] { #expect(ChatPath.serviceName(fromURL: nobody) == nil, "\(nobody)") }
        #expect(ChatPath.serviceName(fromURL: "unix:///run/engine.sock") == nil)
    }

    /// protects: a program teemoon names on a chat's path is where the chat goes. A damaged address names no program; one with a user
    /// before the host names the host, as a client reads it.
    @Test func aDamagedBackendAddressMakesThePathUnproven() {
        let source = ActionLogReading.Source(commit: "c", file: "prod/x.yaml", fileSHA256: "f")
        func walk(_ address: String) -> Set<String>? {
            let image = "    image: x/y@sha256:\(String(repeating: "aa", count: 32))\n"
            let compose = "services:\n  nginx:\n\(image)    ports:\n      - \"443:443\"\n    configs:\n      - source: c\n        target: /etc/nginx/conf.d/default.conf\n"
                + "  proxy:\n\(image)    environment:\n      - VLLM_BACKEND_URLS=\(address)\n  router:\n\(image)"
                + "configs:\n  c:\n    content: |\n      server { listen 443 ssl; server_name a.near.ai; location / { proxy_pass http://proxy:8000; } }\n"
            let running = ["nginx", "proxy", "router"].map { ActionLogReading.RunningService(service: $0, source: source, tag: nil, since: nil) }
            return ChatPath.resolve(host: "a.near.ai", running: running) { _ in compose }.services
        }
        for address in ["http://router:8000", "http://router", "https://router:8000/v1", "${URLS:-http://router:8000}", "http://router:8000/v1 # the router", "http://proxy:8000@router:8000", "http://a@router"] {
            #expect(walk(address) == ["nginx", "proxy", "router"], "\(address)")
        }
        for address in ["http://router:80x0", "http://router:8000x", "http://router:x", "http://router:8000:8000", "http://router:-1", "http://router:80 00",
                        "http://router:8000 http://proxy:8000", "http://router:8000;http://proxy:8000", "http://router:8000\\v1",
                        "http://router:8000\u{A0}/v1", "http://router:\u{661}", "http://router /v1", "http://rou ter:8000", "http:/router:8000", "http//router:8000",
                        "http://:8000", "\"http://router:8000/v1\"", "\"http://router:8000\" x", "http://router:8000,http://router:80x0"] {
            #expect(walk(address) == nil, "\(address)")
        }
    }

    /// Where nginx passes a chat for `host`; nil when no server names it, or when it isn't read.
    private static func target(_ conf: String, _ host: String) -> String? {
        if case .to(let target) = NginxText.read(conf, host: host) { target } else { nil }
    }

    @Test func serverNamesMatchExactlyOrByRegex() {
        let conf = """
        server {
            listen 443 ssl http2;
            server_name a.completions.near.ai
                        ~^a-i\\d+\\.completions(-stg)?\\.near\\.ai$;
            location ^~ /metrics { return 404; }
            location / { set $up http://proxy-a:8000; proxy_pass $up; }
        }
        """
        #expect(Self.target(conf, "a.completions.near.ai") == "http://proxy-a:8000")
        #expect(Self.target(conf, "a-i3.completions-stg.near.ai") == "http://proxy-a:8000")
        #expect(Self.target(conf, "b.completions.near.ai") == nil)
    }

    /// nginx's server_name forms (2026-12-12): exact (case-insensitive), `*.suffix`, `.suffix`, `prefix.*`,
    /// and `~regex`, caseless; `_` is no name at all.
    @Test func serverNamesFollowNginxRules() {
        func named(_ name: String, _ host: String) -> Bool {
            Self.target("server { server_name \(name); location / { proxy_pass http://p:8000; } }", host) != nil
        }
        #expect(named("*.example.org", "www.example.org"))
        #expect(named("*.example.org", "a.b.example.org"))
        #expect(!named("*.example.org", "example.org"))
        #expect(named(".example.org", "example.org"))
        #expect(named(".example.org", "www.example.org"))
        #expect(!named(".example.org", "badexample.org"))
        #expect(named("mail.*", "mail.example.com"))
        #expect(!named("mail.*", "webmail.example.com"))
        #expect(named("GLM.Example.org", "glm.example.org"))
        #expect(!named("_", "glm.example.org"))
        #expect(named("~^GLM-\\d+\\.example\\.org$", "glm-5.example.org"))
    }

    /// pack-small-models on main (2026-12-12) names its per-backend hosts with a quoted regex whose `{12}` is part of it.
    @Test func aQuotedRegexNameKeepsItsBraces() {
        let conf = #"""
        server {
            listen 443 ssl http2;
            server_name glm-5-3-flash.completions.near.ai
                        "~^glm-5-3-flash-b[0-9a-f]{12}\.completions(-stg)?\.near\.ai$";
            location / { proxy_pass http://proxy-glm53:8000; }
        }
        """#
        #expect(Self.target(conf, "glm-5-3-flash-b0123456789ab.completions.near.ai") == "http://proxy-glm53:8000")
        #expect(Self.target(conf, "glm-5-3-flash-b0.completions.near.ai") == nil, "{12} is twelve")
    }

    /// nginx picks exact, then the longest leading wildcard, then the longest trailing one, then the first regex.
    @Test func theServerBlockIsChosenAsNginxDoes() {
        func block(_ name: String, _ up: String) -> String { "server { server_name \(name); location / { proxy_pass http://\(up):8000; } }\n" }
        let host = "glm.completions.near.ai"
        let regex = block("~^glm", "by-regex"), trailing = block("glm.completions.*", "by-trailing")
        let shortLead = block("*.near.ai", "by-short-lead"), longLead = block("*.completions.near.ai", "by-long-lead")
        let exact = block(host, "by-exact")
        let target = { (conf: String) in Self.target(conf, host) }
        #expect(target(regex + trailing + shortLead + longLead + exact) == "http://by-exact:8000")
        #expect(target(regex + trailing + shortLead + longLead) == "http://by-long-lead:8000")
        #expect(target(regex + trailing) == "http://by-trailing:8000")
        #expect(target(regex + block("~glm", "second-regex")) == "http://by-regex:8000", "the first regex in file order")
    }

    /// A comment or a quoted string is not nginx syntax: its braces open nothing, its `#` ends nothing.
    @Test func aCommentOrAQuotedBraceOpensNoBlock() {
        let conf = """
        server {
            # don't route a '{' from here
            server_name a.completions.near.ai;
            location = /v1/models { return 200 '{"object":"list"'; }
            location / { proxy_pass http://proxy-a:8000; }
        }
        """
        #expect(Self.target(conf, "a.completions.near.ai") == "http://proxy-a:8000")
    }

    /// The Mac on 2026-12-12 read "no server_name matches" for glm-5-3-flash; that is also what an ingress the log never
    /// attributes looked like. Now the two say different things.
    @Test func anUnattributedIngressThatServesTheHostSaysSo() {
        typealias V = ConformanceExposureScopeVectors
        let w = V.walks[4]
        let result = V.walk(host: w.host, running: w.running, compose: w.compose, source: V.source(V.pack))
        guard case .ambiguous(let why) = result else { Issue.record("resolved"); return }
        #expect(why == "nginx serves \(V.glmHost) but the log attributes no revision to it")
        let nobody = V.walk(host: "nobody.completions.near.ai", running: w.running, compose: w.compose, source: V.source(V.pack))
        #expect(nobody == .ambiguous("no server_name matches nobody.completions.near.ai"))
    }

    /// Audit 1.2.0 (2026-12-09): chat may hit a more specific location than `/`. One that passes requests on makes the
    /// `/` route unproven, so the path is ambiguous; a `return` or a static answer (all the live recipes have) doesn't.
    @Test func anotherLocationThatProxiesMakesThePathUnproven() {
        let staticOnly = """
        server {
            server_name a.completions.near.ai;
            location ^~ /metrics { return 404; }
            location ^~ /v1/metrics { return 404; }
            location = /v1/models { default_type application/json; return 200 '{}'; }
            location / { proxy_pass http://proxy-a:8000; }
        }
        """
        #expect(Self.target(staticOnly, "a.completions.near.ai") == "http://proxy-a:8000")
        let proxied = """
        server {
            server_name a.completions.near.ai;
            location ^~ /v1/chat { proxy_pass http://proxy-b:8000; }
            location / { proxy_pass http://proxy-a:8000; }
        }
        """
        #expect(NginxText.read(proxied, host: "a.completions.near.ai") == .unread("another location in the server block for a.completions.near.ai proxies"))
        #expect(NginxText.read(proxied, host: "b.completions.near.ai") == .notServed, "another host's block")
    }

    /// 1.2.1 (decided 2026-12-09): the walk follows a pd router to the engines its command line names, and each
    /// engine hop wears its OWN attributing revision, not the router's.
    @Test func aRoutersEngineIsAHopOnItsOwnRevision() {
        typealias V = ConformanceExposureScopeVectors
        let compose = V.pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(V.prefill):9100"]"#,
                                 engines: [(V.prefill, V.vllm)])
        let routerRev = ActionLogReading.Source(commit: "r", file: "prod/pd.yaml", fileSHA256: String(repeating: "01", count: 32))
        let engineRev = ActionLogReading.Source(commit: "e", file: "prod/pd.yaml", fileSHA256: String(repeating: "02", count: 32))
        let running = ["nginx", "proxy-glm53", V.router].map {
            ActionLogReading.RunningService(service: $0, source: routerRev, tag: nil, since: nil)
        } + [ActionLogReading.RunningService(service: V.prefill, source: engineRev, tag: nil, since: nil)]
        guard case .path(let hops) = ChatPath.resolve(host: V.glmHost, running: running, body: { _ in compose }) else {
            Issue.record("didn't resolve"); return
        }
        #expect(hops.map(\.service) == ["nginx", "proxy-glm53", V.router, V.prefill])
        #expect(hops.last?.source == engineRev)
        #expect(hops.last?.image?.image == "docker.io/vllm/vllm-openai")
        #expect(hops.allSatisfy { $0.named.isEmpty }, "nothing named is left off the path")
    }

    /// `entrypoint:` is the command line too.
    @Test func anEntrypointNamesEnginesLikeACommand() {
        typealias V = ConformanceExposureScopeVectors
        let compose = V.pdRecipe(command: #"["--prefill", "http://\#(V.prefill):9100"]"#, engines: [(V.prefill, V.vllm)])
            .replacingOccurrences(of: "    command: ", with: "    entrypoint: ")
        let source = ActionLogReading.Source(commit: "c", file: "prod/pd.yaml", fileSHA256: "f")
        let result = V.walk(host: V.glmHost, running: ["nginx", "proxy-glm53", V.router, V.prefill], compose: compose, source: source)
        #expect(result.services == ["nginx", "proxy-glm53", V.router, V.prefill])
    }

    /// A name, on a command line or off it, is matched as a whole token.
    @Test func aServiceNameIsMatchedAsAWholeToken() {
        let router = #"command: ["--prefill", "model-vllm-glm53-a-prefill0:9100", "--decode", "model-vllm-glm53-a-decode0:9110"]"#
        #expect(ChatPath.names("model-vllm-glm53-a-prefill0", in: router))
        #expect(!ChatPath.names("model-vllm-glm53-a-prefill", in: router), "a prefix of another name")
        #expect(!ChatPath.names("glm53-a-prefill0", in: router), "a suffix of another name")
    }

    /// Audit 2026-12-09: names are followed until nothing new appears. A hop names A, A names B, B runs the image.
    @Test func namedServicesAreFollowedTransitively() {
        let source = ActionLogReading.Source(commit: "c", file: "prod/x.yaml", fileSHA256: "f")
        let compose = """
        services:
          router:
            image: docker.io/lmsysorg/sglang-router@sha256:\(String(repeating: "aa", count: 32))
            command: ["--prefill", "mid-router:9100"]
          mid-router:
            image: docker.io/lmsysorg/sglang-router@sha256:\(String(repeating: "aa", count: 32))
            command: ["--prefill", "engine-b:9200"]
          engine-b:
            image: docker.io/nearaidev/sglang@sha256:\(String(repeating: "bb", count: 32))
          unrelated:
            image: docker.io/nearaidev/other@sha256:\(String(repeating: "cc", count: 32))
        """
        let bySource = ["router": source, "mid-router": source, "engine-b": source, "unrelated": source]
        let images = ChatPath.namedImages(from: "router", onPath: ["router"], bySource: bySource, body: { _ in compose })
        #expect(images.compactMap { $0?.image }.sorted() == ["docker.io/lmsysorg/sglang-router", "docker.io/nearaidev/sglang"])
        #expect(!images.contains { $0?.image == "docker.io/nearaidev/other" }, "a service nothing names")
    }
}
