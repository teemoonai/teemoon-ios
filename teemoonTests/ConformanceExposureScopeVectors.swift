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
    struct Expected: Encodable { let counted: Bool }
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
        /// An off-path service the hop names (a router's engine on its command line), by the image it runs.
        var namedImage: ImagePageRef? = nil
        let expected: Expected
    }
    let rule: String
    let harness: String
    let cases: [Case]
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
        (a router's engines are named on its command line), drops the recipe-scoped image page (maintainer \
        2026-12-09); an ambiguous or unknown path still counts it.
        """
    static let harness = """
        Build an index with: the image page (images/<image>/sha256-<digest>.md) listed under images, with imagePage's \
        verdictClass and exposure {scope_kind, scoped_by when present}; and, when revision.page is not null, the \
        recipe page (manifests/nearai/cvm-compose-files/<file without .yaml>/sha256-<fileSHA256>.md) listed under \
        manifests, with its verdictClass and exposure {scope_kind "recipe", services}. The chat path is one hop: \
        service on revision, running image@digest. counted is whether the image page is among the pages that judge \
        the chat; it must equal expected.counted. The image page is also one of the enclave's own pages (it came in through \
        the enclave's image rows), and the hop runs pathImage when given, else the page's image; namedImage, when given, \
        is the image of an off-path service the hop names (a router's engine on its command line).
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
              note: "the chat's last hop is a prefill/decode router that names an engine on the image on its command line: the walk doesn't follow it, so the page stays",
              imagePage: scoped, revision: unpaged, service: "pd-router-glm53-a",
              pathImage: .init(image: "docker.io/lmsysorg/sglang-router", digest: String(repeating: "cd", count: 32)),
              namedImage: .init(image: sglang, digest: sglangDigest),
              expected: .init(counted: true)),
    ]

    static func exposureScope() -> ExposureScopeVectors {
        ExposureScopeVectors(rule: rule, harness: harness, cases: cases)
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

    @MainActor
    static func counted(_ c: ExposureScopeVectors.Case) throws -> Bool {
        let (audit, image) = try index(c)
        var hop = ChatPath.Hop(service: c.service,
                               source: .init(commit: c.revision.commit, file: c.revision.file, fileSHA256: c.revision.fileSHA256),
                               image: .init(image: c.pathImage?.image ?? c.imagePage.image,
                                            digest: c.pathImage?.digest ?? c.imagePage.digest))
        hop.named = c.namedImage.map { [ProvenanceService.ImageRef(image: $0.image, digest: $0.digest)] } ?? []
        return ModelNodeAudit.onPath([image], chatPath: .path([hop]), runningSources: [hop.source], audit: audit).contains(image)
    }
}

@MainActor
struct ConformanceExposureScopeTests {

    @Test(arguments: ConformanceExposureScopeVectors.cases.map(\.number))
    func eachVectorThroughTheRollup(_ number: Int) throws {
        let c = try #require(ConformanceExposureScopeVectors.cases.first { $0.number == number })
        #expect(try ConformanceExposureScopeVectors.counted(c) == c.expected.counted, "\(c.name)")
    }

    @Test func theKitHasAuditsSixVectors() {
        #expect(ConformanceExposureScopeVectors.cases.map(\.number) == [1, 2, 3, 4, 5, 6])
    }

    @Test func itsKitVersion() {
        #expect(ConformanceVectors.kitVersion(for: "exposurescope") == "0.2.0")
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
        #expect(ModelNodeAudit.onPath([], chatPath: .path(hops), runningSources: [source], audit: audit).contains(image))
        #expect(!ModelNodeAudit.onPath([], chatPath: .path(Array(hops.prefix(1))), runningSources: [source], audit: audit).contains(image))
    }

    /// An ambiguous path counts every running revision's page as before; the scope rule never drops a page there.
    @Test func anAmbiguousPathIsUnchanged() throws {
        let c = ConformanceExposureScopeVectors.cases[0]
        let (audit, image) = try ConformanceExposureScopeVectors.index(c)
        #expect(ModelNodeAudit.onPath([image], chatPath: .ambiguous("x"), runningSources: [], audit: audit) == [image])
    }
}
