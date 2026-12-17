//
//  ConformanceExposureScopeVectors.swift
//  teemoonTests
//
//  A recipe-scoped image exposure (audits 4fc1876, index.json exposure[<image page>].scoped_by = "recipe"; pm
//  1.1.1-plan 2026-11-22T11:39Z): the leak lives in one program of the image, so the recipe page of the revision that
//  created the path service decides whether it is on this chat's path. Audit's four vectors. Expected outputs are
//  written by hand from the rule, never from the production type.
//

import Foundation
import Testing
@testable import teemoon

struct ExposureScopeVectors: Encodable {
    struct ImagePage: Encodable {
        let image: String
        let digest: String
        let verdictClass: String
        let scope_kind: String
        /// Absent from the JSON when nil, as index.json writes it.
        let scoped_by: String?
    }
    struct RecipePage: Encodable { let verdictClass: String; let services: [String] }
    struct Revision: Encodable {
        let commit: String
        let file: String
        let fileSHA256: String
        /// The revision's gated page; null when the audits have none for it.
        let page: RecipePage?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(commit, forKey: .commit)
            try c.encode(file, forKey: .file)
            try c.encode(fileSHA256, forKey: .fileSHA256)
            try c.encode(page, forKey: .page)
        }
        enum CodingKeys: String, CodingKey { case commit, file, fileSHA256, page }
    }
    struct Expected: Encodable {
        let counted: Bool
        /// The walk's hops, in order, when the case gives a recipe.
        var path: [String]? = nil
    }
    struct ImagePageRef: Encodable { let image: String; let digest: String }
    struct Case: Encodable {
        let number: Int
        let name: String
        let note: String
        let imagePage: ImagePage
        /// The revision that created `service`: its up (or whole-file up) entry in the action log.
        let revision: Revision
        let service: String
        /// The hop's image when it is not the page's image (the chat runs another engine on the same host).
        var pathImage: ImagePageRef? = nil
        /// An off-path service the hop names outside its command line (the walk doesn't follow it), by the image it runs.
        var namedImage: ImagePageRef? = nil
        /// A recipe whose every service runs on `revision`: the path is ChatPath's walk from `host`, not one hop.
        var host: String? = nil
        var compose: String? = nil
        let expected: Expected
    }
    /// ChatPath's walk alone (1.2.1, router engines as hops): `running` services are attributed to one revision whose
    /// file is `compose`; `path` is the hops in walk order, absent when the walk is ambiguous.
    struct Walk: Encodable {
        struct Expected: Encodable { let ambiguous: Bool; var path: [String]? = nil }
        let number: Int
        let name: String
        let note: String
        let host: String
        let running: [String]
        let compose: String
        let expected: Expected
    }
    /// Which sentence the trust sheet and hero quote for a LEAKS rollup (1.2.1, pm 2026-12-11 option b).
    struct Quote: Encodable {
        struct Expected: Encodable { let quotes: String }
        let number: Int
        let name: String
        let note: String
        /// "path" (a resolved walk through `service`) or "ambiguous".
        let chatPath: String
        let imagePage: ImagePage
        let revision: Revision
        let service: String
        let expected: Expected
    }
    let rule: String
    let harness: String
    let cases: [Case]
    let walkRule: String
    let walks: [Walk]
    let quoteRule: String
    /// The kit pins whatever `AmbiguousPathCopy.finding` says (final wording, the maintainer 2026-12-16).
    let ambiguousCopy: String
    let quotes: [Quote]
}

enum ConformanceExposureScopeVectors {
    static let rule = """
        An image page's LEAKS exposure (scope_kind "image") with scoped_by "recipe", and a chat-path service S that \
        runs that image: the image page judges the chat only when the gated page of the recipe revision that created \
        S (the action log's up or whole-file up entry that attributes S: its file and file_sha256) has verdictClass \
        "leaks" AND its exposure lists S in services. When that revision has no gated page, the image page judges the \
        chat (fail toward warning). Several path services on the image: it judges the chat if any one of them makes it. \
        Without scoped_by, the image page judges the chat whenever a path service runs the image (unchanged). \
        A resolved path on which no service runs the image, and no service names an off-path service that runs it \
        outside its command line, drops the recipe-scoped image page (maintainer 2026-12-09); an ambiguous or \
        unknown path still counts it. A pd router's engines are hops (1.2.1): the walk follows them, so each is judged \
        by its own creating revision's recipe page like any other path service.
        """
    static let harness = """
        Build an index with: the image page (images/<image>/sha256-<digest>.md) listed under images, with imagePage's \
        verdictClass and exposure {scope_kind, scoped_by when present}; and, when revision.page is not null, the \
        recipe page (manifests/nearai/cvm-compose-files/<file without .yaml>/sha256-<fileSHA256>.md) listed under \
        manifests, with its verdictClass and exposure {scope_kind "recipe", services}. The chat path is one hop: \
        service on revision, running image@digest. counted is whether the image page is among the pages that judge \
        the chat; it must equal expected.counted. The image page is also one of the enclave's own pages (it came in through \
        the enclave's image rows), and the hop runs pathImage when given, else the page's image; namedImage, when given, \
        is the image of an off-path service the hop names outside its command line. When compose is given, the path is \
        instead the walk (walkRule) from host over compose, every service in it running on revision; expected.path is \
        its hops in order, and counted is read off that path.
        """
    static let walkRule = """
        From host: the ingress (a running service with ports whose nginx config serves host from `location /`; the \
        server block is chosen as nginx does: an exact name, case-insensitive, then the longest `*.suffix` or \
        `.suffix` name, then the longest `prefix.*` name, then the first `~regex` (caseless, quoted or not) in file \
        order; a host only a default_server would take is ambiguous; comments and quoted text are not syntax), its \
        proxy_pass target (the proxy), the proxy's VLLM_BACKEND_URLS / VLLM_BASE_URL services, and so on breadth first. \
        A hop past the proxy with no backend list is a router when its command line (command: or entrypoint:) names \
        services, running or declared in its own file: each one not already on the path is a hop, in the order the \
        command line names them. Every \
        hop must be a running service whose block its attributing revision's file has, or the walk is ambiguous (the \
        ingress included). More than 4 edges from the ingress is ambiguous. A name outside the command line is not \
        walked.
        """
    static let quoteRule = """
        When the rollup is LEAKS, the sheet's audit row and the hero quote the exposure summary of the first leaking \
        page that judges the chat. On a path that is not resolved (ambiguous or unknown), a page whose reach depends \
        on the path (a recipe page with services, or an image page scoped_by "recipe") is never quoted: the first \
        leaking page that does not depend on it is quoted instead, and with none, ambiguousCopy. The colour is \
        unchanged: an unresolved path still counts the page. Harness: the index of a case built as for cases, the \
        path one hop (service on revision, running the page's image) or ambiguous; quotes is "summary" when the \
        rollup's sentence is the image page's summary, "ambiguousCopy" when it is ambiguousCopy. \
        0.3.1 (maintainer 2026-12-16): ambiguousCopy is final and ends "may apply" (was "applies").
        """

    static let sglang = "docker.io/nearaidev/sglang"
    static let sglangDigest = "2321e3c217f0757fe285187d28553183f051b8d1ceccb0deb6a7459c43ed3a45"
    static let qwen36 = "model-sg-qwen36-35b-a3b-fp8-tp1-r1"
    static let flux = "model-sg-flux2-klein-4b-tp1"
    static let scoped = ExposureScopeVectors.ImagePage(image: sglang, digest: sglangDigest, verdictClass: "leaks",
                                                       scope_kind: "image", scoped_by: "recipe")
    /// pack-small-models f4916294 (commit 2a23eb9c): gated LEAKS, exposure-services FLUX only.
    static let pack = ExposureScopeVectors.Revision(
        commit: "2a23eb9c0503d730cb87bf65628a08e0ee8f74b0", file: "prod/pack-small-models.yaml",
        fileSHA256: "f4916294365d6ee89143de1a4838625b96ccc1b682812a19a8642ff857058cf4",
        page: .init(verdictClass: "leaks", services: [flux]))
    /// pack-small-models 4456a75d (commit df023e50), staged on e4b83d92 2026-11-22: no page.
    static let unpaged = ExposureScopeVectors.Revision(
        commit: "df023e50e85f7b7024e6d2c77e23e5f64636f4c2", file: "prod/pack-small-models.yaml",
        fileSHA256: "4456a75dc3d8a0f44bec6507ce2994612aa46fe19cc0adf8a9f4f6cffc8e57ea", page: nil)

    static let cases: [ExposureScopeVectors.Case] = [
        .init(number: 1, name: "qwen-engine-off-the-leak",
              note: "the over-warning seen live: a Qwen engine on the FLUX image, its recipe page names FLUX only",
              imagePage: scoped, revision: pack, service: qwen36, expected: .init(counted: false)),
        .init(number: 2, name: "flux-engine-on-the-leak",
              note: "the recipe page names this service: the image's leak is on the path",
              imagePage: scoped, revision: pack, service: flux, expected: .init(counted: true)),
        .init(number: 3, name: "revision-without-a-page",
              note: "the same service from a revision the audits never read: fail toward warning",
              imagePage: scoped, revision: unpaged, service: qwen36, expected: .init(counted: true)),
        .init(number: 4, name: "no-scoped-by",
              note: "an image page that did not opt in: the leak is wherever the image runs, as before",
              imagePage: .init(image: sglang, digest: sglangDigest, verdictClass: "leaks", scope_kind: "image", scoped_by: nil),
              revision: pack, service: qwen36, expected: .init(counted: true)),
        .init(number: 5, name: "image-off-the-path",
              note: "the host runs the FLUX image, but the chat's only hop runs vLLM: the page came in through the enclave's image rows and judges nothing on this path",
              imagePage: scoped, revision: pack, service: "model-vllm-glm53-pd",
              pathImage: .init(image: "docker.io/vllm/vllm-openai", digest: String(repeating: "ab", count: 32)),
              expected: .init(counted: false)),
        .init(number: 6, name: "image-behind-the-router",
              note: "the chat's last hop names, outside its command line, an off-path service on the image: the walk doesn't follow it, so the page stays",
              imagePage: scoped, revision: unpaged, service: "pd-router-glm53-a",
              pathImage: .init(image: "docker.io/lmsysorg/sglang-router", digest: String(repeating: "cd", count: 32)),
              namedImage: .init(image: sglang, digest: sglangDigest),
              expected: .init(counted: true)),
        .init(number: 7, name: "engine-behind-the-router-off-the-leak",
              note: "a pd router names a Qwen engine on the FLUX image on its command line: the engine is a hop, and its revision's recipe page names FLUX only",
              imagePage: scoped, revision: pack, service: qwen36, host: glmHost,
              compose: pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(qwen36):9100"]"#,
                                engines: [(qwen36, "\(sglang)@sha256:\(sglangDigest)")]),
              expected: .init(counted: false, path: ["nginx", "proxy-glm53", router, qwen36])),
        .init(number: 8, name: "flux-engine-behind-the-router",
              note: "the router's engine is the service the recipe page names: the image's leak is on the path",
              imagePage: scoped, revision: pack, service: flux, host: glmHost,
              compose: pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(flux):9100"]"#,
                                engines: [(flux, "\(sglang)@sha256:\(sglangDigest)")]),
              expected: .init(counted: true, path: ["nginx", "proxy-glm53", router, flux])),
    ]

    static let glmHost = "glm-5-3-flash.completions.near.ai"
    static let router = "pd-router-glm53-a"
    static let prefill = "model-vllm-glm53-a-prefill0"
    static let decode = "model-vllm-glm53-a-decode0"
    static let vllm = "docker.io/vllm/vllm-openai@sha256:\(String(repeating: "ab", count: 32))"

    /// A minimal prefill/decode recipe built for the kit (no live recipe with a pd router is vendored): nginx serves
    /// glmHost to proxy-glm53, whose backend is the router; `command` is the router's command line.
    /// `serverName`, `listen` and `serverExtra` shape nginx's server block for glmHost's chat; `before` is config ahead of it.
    static func pdRecipe(command: String, routerExtra: String = "", engines: [(name: String, image: String)],
                         serverName: String = glmHost, listen: String = "443 ssl", serverExtra: [String] = [],
                         before: [String] = []) -> String {
        var lines = [
            "services:",
            "  nginx:",
            "    image: docker.io/library/nginx@sha256:\(String(repeating: "ee", count: 32))",
            "    ports:",
            "      - \"443:443\"",
            "    configs:",
            "      - source: nginx_conf",
            "        target: /etc/nginx/conf.d/default.conf",
            "  proxy-glm53:",
            "    image: docker.io/nearaidev/vllm-proxy-rs@sha256:\(String(repeating: "dd", count: 32))",
            "    environment:",
            "      - VLLM_BACKEND_URLS=http://\(router):8000",
            "  \(router):",
            "    image: docker.io/lmsysorg/sglang-router@sha256:\(String(repeating: "cd", count: 32))",
            "    command: \(command)",
        ]
        if !routerExtra.isEmpty { lines.append(routerExtra) }
        for e in engines { lines += ["  \(e.name):", "    image: \(e.image)"] }
        lines += [
            "configs:",
            "  nginx_conf:",
            "    content: |",
        ]
        lines += before
        lines += ["      server {", "        listen \(listen);", "        server_name \(serverName);"]
        lines += serverExtra
        lines += [
            "        location / { proxy_pass http://proxy-glm53:8000; }",
            "      }",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static let walks: [ExposureScopeVectors.Walk] = {
        let both = pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(prefill):9100", "--decode", "http://\#(decode):9110"]"#,
                            engines: [(prefill, vllm), (decode, vllm)])
        let all = ["nginx", "proxy-glm53", router, prefill, decode]
        let one = ["nginx", "proxy-glm53", router, prefill]
        let onePrefill = #"["--pd-disaggregation", "--prefill", "http://\#(prefill):9100"]"#
        let mid = "pd-router-glm53-mid"
        let chained = pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(mid):9000"]"#,
                               engines: [(mid, "docker.io/lmsysorg/sglang-router@sha256:\(String(repeating: "cd", count: 32))"), (prefill, vllm)])
            .replacingOccurrences(of: "  \(prefill):\n", with: "    command: [\"--prefill\", \"http://\(prefill):9100\"]\n  \(prefill):\n")
        let envOnly = pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(prefill):9100"]"#,
                               routerExtra: "    environment:\n      - ROUTER_PEER_HINT=\(decode)",
                               engines: [(prefill, vllm), (decode, vllm)])
        return [
            .init(number: 1, name: "router-to-its-engines",
                  note: "the router's command line names a prefill and a decode engine: both are hops, in that order",
                  host: glmHost, running: all, compose: both,
                  expected: .init(ambiguous: false, path: all)),
            .init(number: 2, name: "a-named-engine-without-a-block",
                  note: "the log attributes the decode engine to this revision, but its file has no block for it: nothing says what it runs",
                  host: glmHost, running: all,
                  compose: pdRecipe(command: #"["--pd-disaggregation", "--prefill", "http://\#(prefill):9100", "--decode", "http://\#(decode):9110"]"#,
                                    engines: [(prefill, vllm)]),
                  expected: .init(ambiguous: true)),
            .init(number: 3, name: "router-behind-a-router",
                  note: "the router names a second router, which names the engine: 4 edges from the ingress, the limit",
                  host: glmHost, running: ["nginx", "proxy-glm53", router, mid, prefill], compose: chained,
                  expected: .init(ambiguous: false, path: ["nginx", "proxy-glm53", router, mid, prefill])),
            .init(number: 4, name: "a-name-off-the-command-line-is-not-walked",
                  note: "the router's environment names the decode engine; only the command line routes, so it stays off the path",
                  host: glmHost, running: all, compose: envOnly,
                  expected: .init(ambiguous: false, path: ["nginx", "proxy-glm53", router, prefill])),
            .init(number: 5, name: "the-ingress-the-log-never-attributes",
                  note: "a8a25faab3 on 2026-12-11: the retained log never attributes nginx, so the walk can't start (unchanged)",
                  host: glmHost, running: Array(all.dropFirst()), compose: both,
                  expected: .init(ambiguous: true)),
            .init(number: 6, name: "a-named-engine-the-log-never-attributes",
                  note: "the router names the decode engine its file declares, but the retained log attributes no revision to it: it might run anything",
                  host: glmHost, running: Array(all.dropLast()), compose: both,
                  expected: .init(ambiguous: true)),
            .init(number: 7, name: "a-quoted-regex-name-with-braces",
                  note: "near.ai's per-backend name (pack-small-models on main, 2026-12-12): a quoted regex whose {12} is part of it; a brace in a comment opens nothing",
                  host: "glm-5-3-flash-b0123456789ab.completions.near.ai", running: one,
                  compose: pdRecipe(command: onePrefill, engines: [(prefill, vllm)],
                                    serverName: #"glm-5-3-flash.completions.near.ai "~^glm-5-3-flash-b[0-9a-f]{12}\.completions(-stg)?\.near\.ai$$""#,
                                    serverExtra: ["        # per-backend names: a '{' in a comment opens no block"]),
                  expected: .init(ambiguous: false, path: one)),
            .init(number: 8, name: "a-leading-wildcard-name",
                  note: "*.completions.near.ai serves every name under it, glmHost included",
                  host: glmHost, running: one,
                  compose: pdRecipe(command: onePrefill, engines: [(prefill, vllm)], serverName: "*.completions.near.ai"),
                  expected: .init(ambiguous: false, path: one)),
            .init(number: 9, name: "an-exact-name-beats-an-earlier-regex",
                  note: "nginx picks the exact name over a regex, wherever the regex's block sits in the file",
                  host: glmHost, running: one,
                  compose: pdRecipe(command: onePrefill, engines: [(prefill, vllm)],
                                    before: ["      server {", "        listen 443 ssl;", "        server_name ~^glm-5-3-flash;",
                                             "        location / { proxy_pass http://proxy-other:8000; }", "      }"]),
                  expected: .init(ambiguous: false, path: one)),
            .init(number: 10, name: "a-host-only-a-default-server-takes",
                  note: "no name matches; nginx would hand the request to the default server, which the walk doesn't assume",
                  host: glmHost, running: one,
                  compose: pdRecipe(command: onePrefill, engines: [(prefill, vllm)], serverName: "_",
                                    listen: "443 ssl default_server"),
                  expected: .init(ambiguous: true)),
        ]
    }()

    static let quotes: [ExposureScopeVectors.Quote] = [
        .init(number: 1, name: "ambiguous-path-scoped-page",
              note: "a8a25faab3 on 2026-12-11: the recipe-scoped FLUX finding counts on an ambiguous path, but its sentence is about FLUX",
              chatPath: "ambiguous", imagePage: scoped, revision: pack, service: qwen36,
              expected: .init(quotes: "ambiguousCopy")),
        .init(number: 2, name: "ambiguous-path-unscoped-page",
              note: "an image page that is not scoped leaks wherever its image runs: its sentence applies on any path",
              chatPath: "ambiguous",
              imagePage: .init(image: sglang, digest: sglangDigest, verdictClass: "leaks", scope_kind: "image", scoped_by: nil),
              revision: pack, service: qwen36, expected: .init(quotes: "summary")),
        .init(number: 3, name: "resolved-path-scoped-page",
              note: "a resolved path through the service the recipe page names: the finding is this chat's, quoted",
              chatPath: "path", imagePage: scoped, revision: pack, service: flux,
              expected: .init(quotes: "summary")),
    ]

    static func exposureScope() -> ExposureScopeVectors {
        ExposureScopeVectors(rule: rule, harness: harness, cases: cases, walkRule: walkRule, walks: walks,
                             quoteRule: quoteRule, ambiguousCopy: AmbiguousPathCopy.finding, quotes: quotes)
    }

    // MARK: the harness, through the production rollup

    static func page(_ url: URL) -> String { String(url.absoluteString.dropFirst(AuditIndex.webBase.count + 1)) }

    @MainActor
    static func index(_ c: ExposureScopeVectors.Case) throws -> (audit: AuditIndex, image: URL) {
        let key = "\(ProvenanceService.modelComposeRepo)/\(c.revision.file)"
        var index = AuditIndex.Index(
            schema: 1, images: [c.imagePage.image: [c.imagePage.digest]], sources: nil, projects: nil, tagAudits: nil,
            manifests: c.revision.page == nil ? [:] : [key: [c.revision.fileSHA256]], measured: [], os: nil, verdicts: nil)
        let bare = AuditIndex(fixedIndex: index)
        let image = try #require(bare.imageAuditURL(image: c.imagePage.image, digest: c.imagePage.digest))
        index.verdictClass = [page(image): c.imagePage.verdictClass]
        index.exposure = [page(image): .init(summary: "s", scope_kind: c.imagePage.scope_kind, scoped_by: c.imagePage.scoped_by)]
        if let p = c.revision.page {
            let recipe = try #require(bare.manifestAuditURL(path: c.revision.file, fileSHA256: c.revision.fileSHA256))
            index.verdictClass?[page(recipe)] = p.verdictClass
            index.exposure?[page(recipe)] = .init(summary: "r", scope_kind: "recipe", services: p.services)
        }
        return (AuditIndex(fixedIndex: index, loadedAt: Date()), image)
    }

    static func source(_ r: ExposureScopeVectors.Revision) -> ActionLogReading.Source {
        .init(commit: r.commit, file: r.file, fileSHA256: r.fileSHA256)
    }

    /// The walk over a one-revision recipe: every name in `running` attributed to `source`.
    static func walk(host: String, running: [String], compose: String, source: ActionLogReading.Source) -> ChatPath.Result {
        let rows = running.map { ActionLogReading.RunningService(service: $0, source: source, tag: nil, since: nil) }
        return ChatPath.resolve(host: host, running: rows, body: { $0 == source ? compose : nil })
    }

    @MainActor
    static func path(_ c: ExposureScopeVectors.Case) -> ChatPath.Result? {
        guard let host = c.host, let compose = c.compose else { return nil }
        let services = ChatPath.Compose(compose).services.keys.sorted()
        return walk(host: host, running: services, compose: compose, source: source(c.revision))
    }

    @MainActor
    static func counted(_ c: ExposureScopeVectors.Case) throws -> Bool {
        let (audit, image) = try index(c)
        if let walked = path(c) {
            return ModelNodeAudit.onPath([image], trace: .traced(walked), runningSources: [source(c.revision)], audit: audit).contains(image)
        }
        var hop = ChatPath.Hop(service: c.service,
                               source: .init(commit: c.revision.commit, file: c.revision.file, fileSHA256: c.revision.fileSHA256),
                               image: .init(image: c.pathImage?.image ?? c.imagePage.image,
                                            digest: c.pathImage?.digest ?? c.imagePage.digest))
        hop.named = c.namedImage.map { [ProvenanceService.ImageRef(image: $0.image, digest: $0.digest)] } ?? []
        return ModelNodeAudit.onPath([image], trace: .traced(.path([hop])), runningSources: [hop.source], audit: audit).contains(image)
    }
}

@MainActor
struct ConformanceExposureScopeTests {

    @Test(arguments: ConformanceExposureScopeVectors.cases.map(\.number))
    func eachVectorThroughTheRollup(_ number: Int) throws {
        let c = try #require(ConformanceExposureScopeVectors.cases.first { $0.number == number })
        #expect(try ConformanceExposureScopeVectors.counted(c) == c.expected.counted, "\(c.name)")
    }

    @Test func theKitHasEightVectors() {
        #expect(ConformanceExposureScopeVectors.cases.map(\.number) == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(ConformanceExposureScopeVectors.walks.map(\.number) == Array(1...10))
        #expect(ConformanceExposureScopeVectors.quotes.map(\.number) == [1, 2, 3])
    }

    @Test func itsKitVersion() {
        #expect(ConformanceVectors.kitVersion(for: "exposurescope") == "0.3.1")
    }

    /// 1.2.1 (decided 2026-12-09): a pd router's engines, named on its command line, are hops of a resolved path.
    @Test(arguments: [7, 8])
    func aRouterCaseWalksToItsEngine(_ number: Int) throws {
        let c = try #require(ConformanceExposureScopeVectors.cases.first { $0.number == number })
        guard case .path(let hops)? = ConformanceExposureScopeVectors.path(c) else {
            Issue.record("\(c.name): \(String(describing: ConformanceExposureScopeVectors.path(c)))"); return
        }
        #expect(hops.map(\.service) == c.expected.path, "\(c.name)")
    }

    @Test(arguments: ConformanceExposureScopeVectors.walks.map(\.number))
    func eachWalk(_ number: Int) throws {
        let w = try #require(ConformanceExposureScopeVectors.walks.first { $0.number == number })
        let source = ConformanceExposureScopeVectors.source(ConformanceExposureScopeVectors.pack)
        let result = ConformanceExposureScopeVectors.walk(host: w.host, running: w.running, compose: w.compose, source: source)
        switch result {
        case .ambiguous(let why): #expect(w.expected.ambiguous, "\(w.name): \(why)")
        case .path(let hops):
            #expect(!w.expected.ambiguous, "\(w.name) resolved to \(hops.map(\.service))")
            #expect(hops.map(\.service) == w.expected.path, "\(w.name)")
        }
    }

    /// pm 2026-12-11 option (b): an unresolved path never quotes a finding whose reach depends on the path.
    @Test(arguments: ConformanceExposureScopeVectors.quotes.map(\.number))
    func eachQuote(_ number: Int) throws {
        let q = try #require(ConformanceExposureScopeVectors.quotes.first { $0.number == number })
        let c = ExposureScopeVectors.Case(number: 0, name: q.name, note: "", imagePage: q.imagePage, revision: q.revision,
                                          service: q.service, expected: .init(counted: true))
        let (audit, image) = try ConformanceExposureScopeVectors.index(c)
        let source = ConformanceExposureScopeVectors.source(q.revision)
        let path: ChatPath.Result = q.chatPath == "ambiguous" ? .ambiguous("kit")
            : .path([ChatPath.Hop(service: q.service, source: source,
                                  image: .init(image: q.imagePage.image, digest: q.imagePage.digest))])
        let rollup = ModelNodeAudit.rollup([image], covered: true, trace: .traced(path), runningSources: [source], wholeHost: false,
                                           composeManager: nil, audit: audit)
        #expect(rollup.state == .leaks, "\(q.name): the colour never changes")
        let want = q.expected.quotes == "summary" ? audit.exposureSummary(for: image) : AmbiguousPathCopy.finding
        #expect(rollup.leaksExposure == want, "\(q.name)")
    }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("exposurescope.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "exposurescope"), fixtureClass: "exposurescope",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceExposureScopeVectors.exposureScope()))
        #expect(committed == fresh, "conformance/exposurescope.json is stale: run make conformance")
    }

    /// Beyond the kit: the recipe page must be LEAKS, not only list the service.
    @Test func aRecipePageThatIsNotLeaksDoesNotCarryTheImagesLeak() throws {
        var c = ConformanceExposureScopeVectors.cases[1]
        c = .init(number: 0, name: "reviewed-recipe", note: "", imagePage: c.imagePage,
                  revision: .init(commit: c.revision.commit, file: c.revision.file, fileSHA256: c.revision.fileSHA256,
                                  page: .init(verdictClass: "qualified-pass", services: [c.service])),
                  service: c.service, expected: .init(counted: false))
        #expect(try ConformanceExposureScopeVectors.counted(c) == false)
    }

    /// Beyond the kit: two path services on the image, one the recipe names — it judges the chat.
    @Test func anyPathServiceTheRecipeNamesCarriesIt() throws {
        let c = ConformanceExposureScopeVectors.cases[0]
        let (audit, image) = try ConformanceExposureScopeVectors.index(c)
        let source = ActionLogReading.Source(commit: c.revision.commit, file: c.revision.file, fileSHA256: c.revision.fileSHA256)
        let ref = ProvenanceService.ImageRef(image: c.imagePage.image, digest: c.imagePage.digest)
        let hops = [ChatPath.Hop(service: ConformanceExposureScopeVectors.qwen36, source: source, image: ref),
                    ChatPath.Hop(service: ConformanceExposureScopeVectors.flux, source: source, image: ref)]
        #expect(ModelNodeAudit.onPath([], trace: .traced(.path(hops)), runningSources: [source], audit: audit).contains(image))
        #expect(!ModelNodeAudit.onPath([], trace: .traced(.path(Array(hops.prefix(1)))), runningSources: [source], audit: audit).contains(image))
    }

    /// Beyond the kit (audit 1.2.0 mutant 12, `recipeCarries`' fail-safe): the router names an off-path service whose
    /// image can't be read. It might run the leaking image, so the page stays; reading it as off the image drops it.
    @Test func aNamedServiceWithAnUnreadableImageKeepsThePage() throws {
        let c = ConformanceExposureScopeVectors.cases[5]
        let (audit, image) = try ConformanceExposureScopeVectors.index(c)
        let router = try #require(c.pathImage)
        var hop = ChatPath.Hop(service: c.service,
                               source: .init(commit: c.revision.commit, file: c.revision.file, fileSHA256: c.revision.fileSHA256),
                               image: .init(image: router.image, digest: router.digest))
        hop.named = [nil]
        #expect(ModelNodeAudit.onPath([image], trace: .traced(.path([hop])), runningSources: [hop.source], audit: audit).contains(image),
                "an unreadable named image keeps the image page")
        hop.named = []
        #expect(!ModelNodeAudit.onPath([image], trace: .traced(.path([hop])), runningSources: [hop.source], audit: audit).contains(image),
                "with nothing named, the page is off the path")
    }

    /// Beyond the kit (lockScope image-page/other): an unscoped image page leaks wherever its image runs, so on a
    /// resolved path it counts only when a hop runs that image or names a service that does; ambiguous keeps it.
    @Test func anUnscopedImagePageCountsOnlyWhereThePathRunsItsImage() throws {
        let c = ConformanceExposureScopeVectors.cases[3]
        #expect(c.imagePage.scoped_by == nil)
        let (audit, image) = try ConformanceExposureScopeVectors.index(c)
        let source = ConformanceExposureScopeVectors.source(c.revision)
        var hop = ChatPath.Hop(service: "model-vllm-glm53-pd", source: source,
                               image: .init(image: "docker.io/vllm/vllm-openai", digest: String(repeating: "ab", count: 32)))
        #expect(!ModelNodeAudit.onPath([image], trace: .traced(.path([hop])), runningSources: [source], audit: audit).contains(image),
                "no hop runs the image: off the path")
        hop.named = [.init(image: c.imagePage.image, digest: c.imagePage.digest)]
        #expect(ModelNodeAudit.onPath([image], trace: .traced(.path([hop])), runningSources: [source], audit: audit).contains(image),
                "a hop names an off-path service on the image: kept")
        hop.named = [nil]
        #expect(ModelNodeAudit.onPath([image], trace: .traced(.path([hop])), runningSources: [source], audit: audit).contains(image),
                "an unreadable named image: kept")
        #expect(ModelNodeAudit.onPath([image], trace: .traced(.ambiguous("x")), runningSources: [source], audit: audit).contains(image))
    }

    /// An ambiguous path counts every running revision's page as before; the scope rule never drops a page there.
    @Test func anAmbiguousPathIsUnchanged() throws {
        let c = ConformanceExposureScopeVectors.cases[0]
        let (audit, image) = try ConformanceExposureScopeVectors.index(c)
        #expect(ModelNodeAudit.onPath([image], trace: .traced(.ambiguous("x")), runningSources: [], audit: audit) == [image])
    }
}
