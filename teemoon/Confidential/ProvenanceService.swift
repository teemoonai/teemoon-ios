//
//  ProvenanceService.swift
//  teemoon
//
//  Fetches GitHub Artifact Attestations for the image digests named in an
//  attested compose manifest and verifies each with ProvenanceVerifier.
//  This is the network half of the "running code traces to near.ai's source"
//  check; the crypto is in ImageProvenance.swift.
//
//  Fail-closed: any image whose attestation can't be fetched or verified
//  leaves the overall result unverified.
//

import CryptoKit
import Foundation
import NearAITrust
import os

/// Outcome of fetching + hash-checking the model-layer (inner) compose against
/// the action log's pinned `file_sha256`. The three cases are deliberately
/// distinct: a tamper (`hashMismatch`) must fail loud, a transient network
/// failure (`fetchFailed`) must not — see `fetchModelLayerManifest`.
enum ModelLayerFetch: Equatable {
    /// Hash matched — carries the verified YAML text.
    case verified(String)
    /// The fetched file's hash does NOT match the pinned value: an adversarial
    /// integrity break. The launched recipe is not what the action log pinned.
    case hashMismatch(expected: String, got: String)
    /// Could not fetch (network/HTTP error) — transient, not evidence of tamper.
    case fetchFailed
    /// Over `RunningPairCheck.maxBodyBytes`: not read. Never a mismatch, never a pass.
    case tooLarge
}

/// The display-level verdict of the model-layer hash check, stored on the
/// session and read by the attestation summary (without the YAML payload).
enum ModelLayerVerification: Equatable, Sendable {
    /// Recipe hash matched the action-log pin, verified on this device.
    case verified
    /// Recipe hash did NOT match — the running config is unverified. Fail-closed.
    case hashMismatch
    /// Could not reach the source to check — transient, advisory only.
    case fetchFailed
    /// The file is over the size cap, so it was not read. Advisory only, like `fetchFailed`: never clears a known mismatch.
    case tooLarge
}

private let logger = Logger(subsystem: "ai.teemoon", category: "provenance")

struct ProvenanceService {
    let verifier: ProvenanceVerifier
    let session: URLSession
    let defaults: UserDefaults
    let launcherIndex: LauncherIndex
    let limits: HostLimits
    let recipes: KeptRecipes?
    let proofs: KeptRecipes?
    let looks: ProofLooks
    /// nil on a session of its own (a test's stub): the root the SDK carries, and Sigstore isn't asked.
    let sigstoreKeys: SigstoreKeys?

    init(verifier: ProvenanceVerifier = ProvenanceVerifier(), session: URLSession = SessionNetwork.publicHostSession,
         defaults: UserDefaults = .standard, launcherIndex: LauncherIndex? = nil,
         limits: HostLimits? = nil, recipes: KeptRecipes? = nil, proofs: KeptRecipes? = nil, sigstoreKeys: SigstoreKeys? = nil) {
        self.verifier = verifier
        self.session = session
        self.defaults = defaults
        self.launcherIndex = launcherIndex ?? LauncherIndex(session: session, defaults: defaults)
        self.limits = limits ?? .of(session)
        self.recipes = recipes ?? .of(session)
        self.proofs = proofs ?? .proofs(of: session)
        looks = session === URLSession.shared ? .shared : ProofLooks()
        self.sigstoreKeys = sigstoreKeys ?? (session === URLSession.shared ? NearAI.sigstoreKeys : nil)
    }

    /// One image reference and its digest, parsed from a compose manifest.
    struct ImageRef: Equatable, Sendable {
        let image: String   // e.g. "nearaidev/cloud-api"
        let digest: String  // hex sha256, no prefix
        /// The GitHub repository the image's Sigstore certificate names as its
        /// build source (e.g. "https://github.com/nearai/private-ml-sdk").
        /// Populated by verification; nil before/without it.
        var sourceRepo: String? = nil
        /// The git ref the attested build ran on (e.g. "refs/tags/v0.5.1").
        var sourceRef: String? = nil
        /// The exact source commit the attested build resolved.
        var sourceCommit: String? = nil
        /// Its proof was checked with Sigstore keys that are known to be behind, because newer ones couldn't be fetched. No failure.
        var usedOlderKeys = false
        /// Which attested machines run this image ("gateway" / "model"),
        /// merged when the same digest appears in several manifests.
        var hosts: [String] = []
        /// Those of `hosts` ("" for a manifest without one) whose Compose file doesn't name it, only the manifest around it: a start script can start
        /// it. Nothing said of the Compose file is said of it.
        var scriptOnly: Set<String> = []
        /// No Compose file names it.
        var isScriptOnly: Bool { !scriptOnly.isEmpty && scriptOnly.isSuperset(of: hosts) }
    }

    /// One image that failed provenance, with why.
    struct Failure: Equatable, Sendable {
        let ref: ImageRef
        let reason: ImageProvenance
        /// The entry stands for a whole Compose file, not for an image: it has no digest.
        var isUnreadFile: Bool { if case .unverified(.composeFileUnread) = reason { true } else { false } }
    }

    /// The provenance outcome for a whole manifest.
    ///
    /// Only near.ai-built images (`nearaidev/*` / `nearai/*`) are held to the
    /// provenance requirement — that is the check's claim. Third-party
    /// sidecars in the compose (e.g. `datadog/agent`, `alpine`) have no
    /// near.ai attestation to verify; they are digest-pinned by the attested
    /// manifest itself (which code identity binds to MRCONFIGID), so they are
    /// reported distinctly rather than counted as failures. near.ai's own
    /// verifier makes the same distinction.
    enum ManifestProvenance: Equatable, Sendable {
        /// Every near.ai image digest verified against a pinned workflow.
        case allVerified(verified: [ImageRef], thirdParty: [ImageRef])
        /// At least one near.ai image is unverified (fail-closed).
        case incomplete(verified: [ImageRef], failures: [Failure], thirdParty: [ImageRef])

        var isFullyVerified: Bool { if case .allVerified = self { return true }; return false }

        /// True when the only thing standing between this result and
        /// `.allVerified` is transient fetch trouble (rate limits, network) —
        /// no image produced actual negative evidence. Callers should treat
        /// such a result as still-pending rather than degraded: fail-closed
        /// on evidence, in-flight on no evidence.
        var isInconclusive: Bool {
            guard case .incomplete(_, let failures, _) = self, !failures.isEmpty else { return false }
            return failures.allSatisfy {
                if case .unverified(.fetchTransient) = $0.reason { return true }
                return false
            }
        }

        /// A file teemoon doesn't read is in the way and nothing else but an outage: couldn't check, never a failed check. One image
        /// that was refused, or that nobody published, makes it a failure again.
        var isOnlyUnread: Bool {
            guard case .incomplete(_, let failures, _) = self, failures.contains(where: \.isUnreadFile) else { return false }
            return failures.allSatisfy {
                if case .unverified(.fetchTransient) = $0.reason { return true }
                return $0.isUnreadFile
            }
        }

        /// True when every failure is a definitive unpublished attestation
        /// (clean GitHub 404). Not a bad signature, wrong identity, or digest
        /// mismatch — and not an empty failure list. The send gate must not
        /// treat this as an encryption failure; the chip must not say verified.
        var isUnpublishedOnly: Bool {
            guard case .incomplete(_, let failures, _) = self, !failures.isEmpty else { return false }
            return failures.allSatisfy {
                if case .unverified(.fetchFailed) = $0.reason { return true }
                return false
            }
        }
    }

    /// Whether an image reference names a near.ai-published image (and must
    /// therefore carry verifiable provenance). Strips a registry host prefix
    /// (a first path component containing "." or ":") before checking the
    /// publisher namespace.
    static func isNearAIImage(_ image: String) -> Bool {
        var components = image.split(separator: "/")
        if let first = components.first, first.contains(".") || first.contains(":") {
            components.removeFirst()
        }
        guard components.count >= 2 else { return false }  // bare images like "alpine"
        return ["nearai", "nearaidev"].contains(components[0].lowercased())
    }

    /// Extracts `@sha256:<digest>` image references from a compose manifest.
    /// Memoized by document: a manifest is the text an enclave attested to, so its parse is a pure function of its content, and the
    /// trust rows ask once per image on every redraw.
    private static let imageRefsCache: NSCache<NSString, CacheEntry<[ImageRef]>> = {
        let cache = NSCache<NSString, CacheEntry<[ImageRef]>>()
        // A session sees a handful of documents: gateway outer, model outer,
        // model inner. The limit is a leak stop, not a working-set estimate.
        cache.countLimit = 32
        return cache
    }()

    private static let tagPinnedCache: NSCache<NSString, CacheEntry<[String]>> = {
        let cache = NSCache<NSString, CacheEntry<[String]>>()
        cache.countLimit = 32
        return cache
    }()

    static func imageRefs(inManifest manifest: String) -> [ImageRef] {
        let key = manifest as NSString
        if let hit = imageRefsCache.object(forKey: key) { return hit.value }
        let parsed = parseImageRefs(inManifest: manifest)
        imageRefsCache.setObject(CacheEntry(parsed), forKey: key)
        return parsed
    }

    /// Every image with a digest that the file's services name, once each: what they run, what they are built from, and what a
    /// command or a variable of theirs says; never one in a comment. Then those in the manifest's other fields, read as JSON: a start
    /// script can start one. Of a file that isn't read, what looks like one in its text: none of it vouches for the file
    /// (`verifyManifests`), and a bad image in it still fails.
    private static func parseImageRefs(inManifest manifest: String) -> [ImageRef] {
        var seen = Set<String>()
        let file = ComposeText.file(manifest), carrier = try? StrictJSON.manifest(manifest)
        let beside = carrier?["docker_compose_file"] == nil ? [] : carrier?.texts(except: file == nil ? nil : "docker_compose_file") ?? []
        func refs(_ texts: [String], scriptOnly: Set<String>) -> [ImageRef] {
            // `${VAR:-nearaidev/img@sha256:…}` leaves the "-" of its default before the name.
            texts.flatMap(digestRefs).filter { seen.insert($0.digest).inserted }
                .map { ImageRef(image: String($0.image.drop { $0 == "-" }), digest: $0.digest, scriptOnly: scriptOnly) }
        }
        return refs(file?.services.flatMap(\.pinnedTexts) ?? [manifest], scriptOnly: []) + refs(beside, scriptOnly: file == nil ? [] : [""])
    }

    /// (image, digest) for every `<image>[:<tag>]@sha256:<64 hex>` in `text`, in order, without the tag: `lmsysorg/sglang:v0.5@sha256:…`
    /// names `lmsysorg/sglang`. Read from each `@sha256:` backwards, in one pass: never a pattern that tries every start, which one
    /// long line keeps busy for minutes with every screen's image rows waiting.
    static func digestRefs(_ text: String) -> [(image: String, digest: String)] {
        let b = Array(text.utf8), mark = Array("@sha256:".utf8)
        func isTag(_ c: UInt8) -> Bool {
            switch c {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
        func start(before end: Int, _ belongs: (UInt8) -> Bool) -> Int {
            var i = end
            while i > 0, belongs(b[i - 1]) { i -= 1 }
            return i
        }
        func isName(_ c: UInt8) -> Bool { isTag(c) || c == UInt8(ascii: "/") }
        var out: [(String, String)] = []
        var at = 0
        while let found = b[at...].firstIndex(of: mark[0]) {
            at = found + 1
            let hex = found + mark.count
            guard hex + 64 <= b.count, b[found..<hex].elementsEqual(mark),
                  b[hex..<(hex + 64)].allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }) else { continue }
            // "<name>:<tag>@": the name is the run before the colon. Nothing before it, or no colon: the run before the "@".
            let tag = start(before: found, isTag)
            var end = found, name = found
            if tag > 0, tag < found, b[tag - 1] == UInt8(ascii: ":") { end = tag - 1; name = start(before: end, isName) }
            if name == end { end = found; name = start(before: end, isName) }
            if name < end { out.append((String(decoding: b[name..<end], as: UTF8.self), String(decoding: b[hex..<(hex + 64)], as: UTF8.self))) }
        }
        return out
    }

    /// Image refs across several host-labeled manifests, deduplicated by
    /// digest — an image in both the gateway's and the model node's manifest
    /// yields one ref carrying both hosts.
    static func imageRefs(inManifests manifests: [(host: String, manifest: String)]) -> [ImageRef] {
        var order: [String] = []
        var byDigest: [String: ImageRef] = [:]
        for (host, manifest) in manifests {
            for ref in imageRefs(inManifest: manifest) {
                if var existing = byDigest[ref.digest] {
                    let isNew = !host.isEmpty && !existing.hosts.contains(host)
                    if isNew { existing.hosts.append(host) }
                    if ref.scriptOnly.isEmpty {
                        // A Compose file's name for it goes before a script's.
                        if existing.isScriptOnly { existing = ImageRef(image: ref.image, digest: ref.digest, hosts: existing.hosts, scriptOnly: existing.scriptOnly) }
                        existing.scriptOnly.remove(host)
                    } else if isNew { existing.scriptOnly.insert(host) }
                    byDigest[ref.digest] = existing
                } else {
                    var new = ref
                    if !host.isEmpty { new.hosts = [host] }
                    new.scriptOnly = ref.scriptOnly.isEmpty ? [] : [host]
                    byDigest[ref.digest] = new
                    order.append(ref.digest)
                }
            }
        }
        return order.compactMap { byDigest[$0] }
    }

    /// TAG-pinned (digestless) image references declared by a compose
    /// manifest's services — e.g. `nvcr.io/nvidia/k8s/dcgm-exporter:4.5.2-…`
    /// with no `@sha256`. These are REAL action-log-declared containers that
    /// `imageRefs` (digest-only by design) can never surface; without this,
    /// a near-root sidecar renders nowhere at all.
    ///
    /// Flood guards: a service that runs the engine this file builds is
    /// under the local-engine row; any other image tagged `:local` is a row like the rest,
    /// since Docker may fetch it. Replicas dedupe
    /// by full image ref (one dcgm row, not one per model service).
    ///
    /// Call ONLY with the hash-verified inner compose — a tag-pinned row's
    /// facts must come from the document the action log actually pinned.
    static func tagPinnedImageRefs(inManifest manifest: String) -> [String] {
        let key = manifest as NSString
        if let hit = tagPinnedCache.object(forKey: key) { return hit.value }
        let parsed = ComposeText.file(manifest)?.tagPinned ?? []
        tagPinnedCache.setObject(CacheEntry(parsed), forKey: key)
        return parsed
    }

    /// The base image of an in-enclave build: the `FROM <ref>[:tag]@sha256:…`
    /// of a compose `dockerfile_inline`. The engine that runs is `<name>:local`
    /// (no registry digest), so its provenance and its audit live on this base
    /// — e.g. GLM-5.1's `glm51-sgl-awq-tp4-patched:local` builds `FROM
    /// lmsysorg/sglang@sha256:aac6b242…`, and the sglang audit is keyed there.
    ///
    /// SCOPED TO THE SERVICE BLOCK, and fail-closed on ambiguity. A flat scan of
    /// the whole document returns whichever `FROM` happens to come last, which
    /// on a multi-build compose is another model's base entirely: production
    /// `small-models.yaml` carries three in-enclave builds — `sglang-diffusion`
    /// (FLUX, `FROM lmsysorg/sglang@8ece90ad…`), `vllm-with-audio` (whisper,
    /// `FROM vllm/vllm-openai@ccd6a6db…`) and `privacy-filter-hf` — so the flat
    /// scan handed the whisper base to every model on that node and the
    /// local-engine row named the wrong image (and adopted the wrong audit).
    /// Now: consider only service blocks that are BOTH an in-enclave `build:`
    /// AND a model server, take that block's own last `FROM` (its final build
    /// stage), and return a base only when exactly one such service exists.
    /// Several → we cannot tell which one is "the" engine, so return nil and
    /// let the caller show no base rather than confidently show the wrong one.
    static func dockerfileBaseImage(inManifest manifest: String) -> ImageRef? {
        let bases = ComposeText.file(manifest)?.enginesBuiltHere.compactMap(\.base) ?? []
        return bases.count == 1 ? ImageRef(image: bases[0].name, digest: bases[0].digest!) : nil
    }

    /// Whether this compose builds its inference engine in-enclave at all.
    /// `dockerfileBaseImage` returns nil both when there is no such build and
    /// when there are several; callers that decide whether to render a
    /// local-engine row need to tell those apart — a compose whose engine is a
    /// plain digest-pinned registry image (most of the fleet) must not get a
    /// row claiming something was "built in-enclave".
    static func hasInEnclaveEngineBuild(inManifest manifest: String) -> Bool {
        lastEngineBuildAnswers.answer(for: ExactText(manifest)) { ComposeText.file(manifest)?.enginesBuiltHere.isEmpty == false }
    }

    /// : asked on every chat redraw through the trust hero; a pure function of the manifest, kept per manifest.
    static let lastEngineBuildAnswers = LastAnswers<ExactText, Bool>()

    /// Maps a Docker image name to the GitHub repo that publishes its
    /// attestations. near.ai builds under `nearai/<name>` and publishes to
    /// Docker Hub as `nearaidev/<name>`, so the trailing path component maps
    /// across. The verifier's SAN identity check is the real gate — this only
    /// picks which repo to query.
    /// Only where to LOOK; the SAN identity is the gate. SelfVerifyScript's REPO_ALIASES must match (tested), and each row needs a fixture test.
    static let repoAliases = [
        "compose-manager-launcher": "compose-manager",
        "compose-manager-otelcol": "compose-manager",
        "vllm-proxy-rs": "inference-proxy",
    ]

    /// The public repo compose-manager pulls model-layer YAMLs from
    /// (verified empirically: attested action-log paths + commits resolve
    /// here with matching file hashes).
    static let modelComposeRepo = "nearai/cvm-compose-files"

    /// The compose file's page, or nil unless the attested commit and path pass the raw-URL gate.
    static func composeBlobURL(commit: String, path: String) -> String? {
        guard ActionLogReading.isFullCommit(commit), ActionLogReading.isPlainRelativePath(path) else { return nil }
        return "https://github.com/\(modelComposeRepo)/blob/\(commit)/\(path)"
    }

    static func composeReleaseURL(tag: String) -> String? {
        ActionLogReading.isPlainTag(tag) ? "https://github.com/\(modelComposeRepo)/releases/tag/\(tag)" : nil
    }

    static func githubRepo(forImage image: String) -> String? {
        guard let name = image.split(separator: "/").last.map(String.init) else { return nil }
        return "nearai/\(repoAliases[name] ?? name)"
    }

    /// Where to look after the guessed repo answers a clean 404: near.ai
    /// publishes attestations for the engine images it builds from the compose
    /// repo's own workflows. The identity policy is org-level, so a hit here
    /// verifies as-is. `SelfVerifyScript` restates this list (its offline
    /// renderer substitutes only the session block); a test pins the two.
    static let fallbackRepos = [modelComposeRepo]

    /// Only this repository's children are looked up through an index; don't extend it to other images.
    static func isLauncherImage(_ image: String) -> Bool {
        var parts = image.lowercased().split(separator: "/").map(String.init)
        if parts.count == 3, ["docker.io", "index.docker.io"].contains(parts[0]) { parts.removeFirst() }
        return parts.joined(separator: "/") == LauncherIndex.repository
    }

    /// The repos to ask for an image's attestation, guessed one first.
    static func githubRepos(forImage image: String) -> [String] {
        guard let guessed = githubRepo(forImage: image) else { return [] }
        return [guessed] + fallbackRepos.filter { $0 != guessed }
    }

    /// Fetches the model-layer compose YAML at the attested commit and path and
    /// hash-checks it against the action log's pinned `file_sha256`. The three
    /// outcomes are DISTINCT and must stay so: a `.hashMismatch` is an
    /// adversarial integrity break (the recipe on disk is not what the signed
    /// action log pinned — fail loud), while a `.fetchFailed` is transient
    /// (GitHub unreachable / throttled — never accuse near.ai of tampering over
    /// a network blip). Collapsing the two — as an earlier `String?` return did —
    /// makes the loud tamper state unreachable and the seam check fail open.
    /// A recipe that matched is kept (`KeptRecipes`): the file at a commit never changes, so it isn't asked for again.
    /// The whole recipe fetch, like one running-pair fetch: a slow or black-holed GitHub ends as `.fetchFailed`.
    static let modelLayerDeadline: Duration = .seconds(5)

    func fetchModelLayerManifest(path: String, commit: String, expectedSHA256: String) async -> ModelLayerFetch {
        guard let url = ActionLogReading.rawGitHubURL(repo: Self.modelComposeRepo, commit: commit, file: path) else { return .fetchFailed }
        if let kept = recipes?.recipe(commit: commit, path: path, sha256: expectedSHA256) { return .verified(String(decoding: kept, as: UTF8.self)) }
        switch await CappedFetch.get(url, session: session, cap: RunningPairCheck.maxBodyBytes, deadline: Self.modelLayerDeadline, limits: limits) {
        case .tooLarge: return .tooLarge
        case .failed: return .fetchFailed
        case .body(let data, let status):
            guard status == 200 else { return .fetchFailed }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == expectedSHA256.lowercased() else {
                logger.error("model-layer compose hash mismatch: attested \(expectedSHA256, privacy: .public) got \(digest, privacy: .public)")
                return .hashMismatch(expected: expectedSHA256.lowercased(), got: digest)
            }
            recipes?.keep(data, commit: commit, path: path, sha256: expectedSHA256)
            return .verified(String(decoding: data, as: UTF8.self))
        }
    }

    /// Verifies provenance for every near.ai image in `manifest`. Fail-closed
    /// for near.ai images; third-party sidecars are classified, not verified.
    func verifyManifest(_ manifest: String) async -> ManifestProvenance {
        await verifyManifests([(host: "", manifest: manifest)])
    }

    /// Verifies provenance across several host-labeled attested manifests as
    /// one set — e.g. the gateway CVM's and the model node's, deduplicated by
    /// digest with host membership merged.
    func verifyManifests(_ manifests: [(host: String, manifest: String)]) async -> ManifestProvenance {
        let refs = Self.imageRefs(inManifests: manifests)
        let nearAI = refs.filter { Self.isNearAIImage($0.image) }
        let thirdParty = refs.filter { !Self.isNearAIImage($0.image) }
        // A file teemoon doesn't read as Docker does verifies nothing, whatever its images do: one may be missing from `refs`.
        var failures: [Failure] = manifests.compactMap { host, manifest in
            ComposeText.refusal(manifest).map { why in
                logger.warning("[provenance] the \(host, privacy: .public) compose file isn't read: \(why, privacy: .public)")
                return Failure(ref: ImageRef(image: "compose file", digest: "", hosts: host.isEmpty ? [] : [host]), reason: .unverified(.composeFileUnread(why)))
            }
        }
        guard nearAI.contains(where: { !$0.isScriptOnly }) else {
            // A manifest whose Compose file names no near.ai image is not something this
            // check can vouch for — fail-closed. One in a start script doesn't stand in for it.
            return .incomplete(verified: [], failures: failures, thirdParty: thirdParty)
        }
        var verified: [ImageRef] = []
        for ref in nearAI {
            let (outcome, usedOlderKeys) = await checked(ref)
            var v = ref
            v.usedOlderKeys = usedOlderKeys
            if case .verified(let repositoryURL, _, let sourceRef, let sourceCommit) = outcome {
                v.sourceRepo = repositoryURL
                v.sourceRef = sourceRef
                v.sourceCommit = sourceCommit
                verified.append(v)
            } else {
                failures.append(Failure(ref: v, reason: outcome))
            }
        }
        return failures.isEmpty ? .allVerified(verified: verified, thirdParty: thirdParty)
                                : .incomplete(verified: verified, failures: failures, thirdParty: thirdParty)
    }

    /// Fetches and verifies one image's GitHub Artifact Attestation.
    ///
    /// What a digest's build was never changes, so verified results are cached
    /// persistently — GitHub's unauthenticated rate limit (60/hr) can then
    /// never flip a previously-verified image back to failed, and routine
    /// attestation refreshes cost no API calls for unchanged images. The keys
    /// it was signed with can be withdrawn: `lookedAtAgain`.
    /// Digests every candidate repo answered 404 for, with when: an unpublished
    /// image is asked about once an hour, not on every pass, so the anonymous
    /// GitHub quota is not spent re-learning the same absence.
    private static let recentMisses = OSAllocatedUnfairLock(initialState: [String: Date]())
    static let missTTL: TimeInterval = 3600

    static func recentlyMissed(_ digest: String, now: Date = Date()) -> Bool {
        recentMisses.withLock { misses in
            guard let at = misses[digest] else { return false }
            if now.timeIntervalSince(at) < missTTL { return true }
            misses[digest] = nil
            return false
        }
    }
    static func forgetMisses() { recentMisses.withLock { $0.removeAll() } }

    func verify(_ ref: ImageRef) async -> ImageProvenance { await checked(ref).outcome }

    typealias Checked = (outcome: ImageProvenance, usedOlderKeys: Bool)

    func checked(_ ref: ImageRef) async -> Checked {
        if let cached = Self.cachedVerification(digest: ref.digest, defaults: defaults) {
            let older = Self.cachedWithOlderKeys(digest: ref.digest, defaults: defaults)
            // Without Sigstore's keys only an answer from older ones, or from before the source's ref and commit were kept, has something to learn.
            var isLegacy: Bool { if case .verified(_, _, nil, nil) = cached { true } else { false } }
            guard sigstoreKeys != nil || older || isLegacy else { return (cached, older) }
            return await lookedAtAgain(ref, (cached, older))
        }
        if Self.recentlyMissed(ref.digest) {
            return (.unverified(.fetchFailed("GitHub attestations HTTP 404 (asked within the hour)")), false)
        }
        return await fetchAndVerify(ref).checked
    }

    /// A verdict from before, under the keys in use now: Sigstore may have withdrawn the one its proof was signed with. Once a day for each image, on the phone,
    /// from the proof kept beside the verdict; GitHub is asked only when there is none (`ProofLooks`: a verdict of 1.2.1 or before, a caches folder the system
    /// emptied). A refusal counts, unless the keys at hand are the app's own and those it held under came later: the verdict stays, and the expert view says that older keys checked it. No answer changes nothing.
    private func lookedAtAgain(_ ref: ImageRef, _ cached: Checked) async -> Checked {
        let entry = Self.keptProof(digest: ref.digest, defaults: defaults)
        let data = entry.flatMap { proofs?.recipe(commit: $0.asked, path: "", sha256: $0.sha256) }
        guard looks.begin(ref.digest, asksGitHub: data == nil) else { return cached }
        let looked: Judged
        if let entry, let data { looked = await judged(data, entry.asked, of: ref) } else { looked = await fetchAndVerify(ref) }
        if Task.isCancelled { looks.undo(ref.digest) }
        switch looked.checked.outcome {
        case .verified:
            if let entry, let data { keep(looked, data, asked: entry.asked, of: ref) }
            return looked.checked
        case .unverified(.fetchTransient), .unverified(.fetchFailed): return cached
        case .unverified:
            if let entry, entry.usedUpdate, !looked.usedUpdate {
                Self.cacheVerification(digest: ref.digest, outcome: cached.outcome, usedOlderKeys: true, proof: entry, defaults: defaults)
                return (cached.outcome, true)
            }
            logger.warning("[provenance] \(ref.image, privacy: .public): the kept proof no longer holds: \(looked.checked.outcome.failureReason ?? "", privacy: .public)")
            Self.forgetVerification(digest: ref.digest, defaults: defaults)
            // Its publisher may have signed the same image again.
            guard data != nil else { return looked.checked }
            let fresh = await fetchAndVerify(ref)
            return fresh.checked.outcome.isVerified ? fresh.checked : looked.checked
        }
    }

    private enum AttestationFetch {
        case found(Data)
        case notFound
        case transient(String)
    }

    /// The proof `data` says of `digest`, under Sigstore's current keys: the one place Sigstore is asked, with a build proof in hand. A cancelled check has no answer.
    /// `asked`: the digest it was asked for, the image's own or the index's that lists it.
    private func judged(_ data: Data, _ asked: String, of ref: ImageRef) async -> Judged {
        do {
            let (outcome, older, update) = try await verifier.check(attestationJSON: data, expectedDigest: asked, keys: sigstoreKeys)
            return Judged(checked: (asked == ref.digest ? outcome : LauncherIndex.signedByItsBuilder(outcome), older), usedUpdate: update)
        } catch { return Judged(checked: (.unverified(.fetchTransient("cancelled")), false)) }
    }

    private struct Judged { let checked: Checked; var usedUpdate = false }

    /// The verdict, and the proof beside it. A proof too long to keep is asked for again.
    private func keep(_ judged: Judged, _ data: Data, asked: String, of ref: ImageRef) {
        guard judged.checked.outcome.isVerified else { return }
        let sha256 = KeptRecipes.digest(data)
        if data.count <= 1 << 20 { proofs?.keep(data, commit: asked, path: "", sha256: sha256) }
        Self.cacheVerification(digest: ref.digest, outcome: judged.checked.outcome, usedOlderKeys: judged.checked.usedOlderKeys,
                               proof: KeptProof(sha256: sha256, asked: asked, usedUpdate: judged.usedUpdate), defaults: defaults)
    }

    private func fetchAndVerify(_ ref: ImageRef) async -> Judged {
        let repos = Self.githubRepos(forImage: ref.image)
        guard !repos.isEmpty else {
            return Judged(checked: (.unverified(.fetchFailed("no GitHub repo for image \(ref.image)")), false))
        }
        for repo in repos {
            // Every candidate gets the retry; one answer is never believed.
            switch await fetchAttestation(repo: repo, digest: ref.digest) {
            case .found(let data):
                let judged = await judged(data, ref.digest, of: ref)
                keep(judged, data, asked: ref.digest, of: ref)
                return judged
            case .transient(let reason):
                return Judged(checked: (.unverified(.fetchTransient(reason)), false))
            case .notFound:
                continue
            }
        }
        if Self.isLauncherImage(ref.image) {
            switch await launcherIndex.resolve(child: ref.digest) {
            case .found(let index):
                if let outcome = await verifyThroughIndex(ref, index: index, repos: repos) { return outcome }
            case .inconclusive(let why):
                // Docker Hub not answering is GitHub not answering: never unpublished.
                return Judged(checked: (.unverified(.fetchTransient(why, from: .dockerHub)), false))
            case .notFound:
                break
            }
        }
        Self.recentMisses.withLock { $0[ref.digest] = Date() }
        return Judged(checked: (.unverified(.fetchFailed("GitHub attestations HTTP 404")), false))
    }

    /// nil: no candidate repo has the index's attestation either. The verdict is cached under the CHILD's digest.
    private func verifyThroughIndex(_ ref: ImageRef, index: String, repos: [String]) async -> Judged? {
        for repo in repos {
            switch await fetchAttestation(repo: repo, digest: index) {
            case .found(let data):
                let judged = await judged(data, index, of: ref)
                keep(judged, data, asked: index, of: ref)
                return judged
            case .transient(let reason):
                return Judged(checked: (.unverified(.fetchTransient(reason)), false))
            case .notFound:
                continue
            }
        }
        return nil
    }

    private func fetchAttestation(repo: String, digest: String) async -> AttestationFetch {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/attestations/sha256:\(digest)") else {
            return .notFound
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        do {
            for attempt in 0..<2 {
                // It refused for its limit a moment ago: not asked, and no evidence, as the refusal itself was.
                guard limits.mayAsk(url) else { return .transient("GitHub attestations not asked: over its limit") }
                let (d, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse
                if let http { limits.heard(http, from: url) }
                switch http?.statusCode ?? 0 {
                case 200:
                    return .found(d)
                case 404:
                    // A 404 is only definitive when GitHub actually answered
                    // the question. Under rate pressure the unauthenticated
                    // API returns 404s that are NOT evidence of absence
                    // (observed live 2026-07-19: a digest 404'd on-device
                    // while the same URL served 200 elsewhere — the
                    // attestation existed; the device had exhausted the
                    // 60/hr anonymous quota re-verifying). A 404 carrying
                    // `X-RateLimit-Remaining: 0` is a throttling artifact →
                    // transient, non-blocking. A clean 404 gets one retry;
                    // only a repeatable, un-throttled 404 fails closed.
                    if http?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
                        return .transient("GitHub attestations HTTP 404 under rate limit")
                    }
                    if attempt == 0 {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }
                    return .notFound
                default:
                    // Rate limits (403/429), server errors: no evidence either way.
                    return .transient("GitHub attestations HTTP \(http?.statusCode ?? 0)")
                }
            }
            return .notFound
        } catch {
            return .transient(error.localizedDescription)
        }
    }

    // MARK: - Verified-digest cache

    private static let cacheKey = "ai.teemoon.provenance.verified"

    static func cachedVerification(digest: String, defaults: UserDefaults = .standard) -> ImageProvenance? {
        guard let cache = defaults.dictionary(forKey: cacheKey) as? [String: [String]],
              let entry = cache[digest] else { return nil }
        switch entry.count {
        // [repo, identity, ref, commit, in the log, kept at (seconds), "older" when Sigstore's keys were behind, "updated" when they came from Sigstore, the
        // proof's sha256, the digest it was asked for] — empty string means nil; the last four since 1.2.2. "false" was written by versions before 1.2.2 for a proof whose
        // log entry didn't hold, which no longer verifies: it is asked again.
        case 5... where entry[4] == "true":
            return .verified(repositoryURL: entry[0], workflowIdentity: entry[1],
                             sourceRef: entry[2].isEmpty ? nil : entry[2],
                             sourceCommit: entry[3].isEmpty ? nil : entry[3])
        case 3 where entry[2] == "true":  // legacy pre-ref/commit entry
            return .verified(repositoryURL: entry[0], workflowIdentity: entry[1],
                             sourceRef: nil, sourceCommit: nil)
        default:
            return nil
        }
    }

    static func cachedWithOlderKeys(digest: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.dictionary(forKey: cacheKey) as? [String: [String]])?[digest]?.dropFirst(6).first == "older"
    }

    /// The proof a verdict was made from, and whether under keys from Sigstore. nil: a version before 1.2.2 made it.
    struct KeptProof: Equatable { let sha256: String, asked: String, usedUpdate: Bool }

    static func keptProof(digest: String, defaults: UserDefaults = .standard) -> KeptProof? {
        guard let entry = (defaults.dictionary(forKey: cacheKey) as? [String: [String]])?[digest], entry.count == 10, !entry[8].isEmpty else { return nil }
        return KeptProof(sha256: entry[8], asked: entry[9], usedUpdate: entry[7] == "updated")
    }

    static func forgetVerification(digest: String, defaults: UserDefaults = .standard) {
        var cache = (defaults.dictionary(forKey: cacheKey) as? [String: [String]]) ?? [:]
        cache[digest] = nil
        defaults.set(cache, forKey: cacheKey)
    }

    static let mostVerified = 64

    static func cacheVerification(digest: String, outcome: ImageProvenance, usedOlderKeys: Bool = false, proof: KeptProof? = nil, defaults: UserDefaults = .standard, now: Date = Date()) {
        guard case .verified(let repo, let identity, let ref, let commit) = outcome else { return }
        var cache = (defaults.dictionary(forKey: cacheKey) as? [String: [String]]) ?? [:]
        cache[digest] = nil
        // Old digests rotate out of manifests: the newest stay. Until 2026-12-24 one past the bound dropped every other.
        if cache.count >= mostVerified {
            func time(_ entry: [String]) -> Int { entry.count >= 6 ? Int(entry[5]) ?? 0 : 0 }
            for old in cache.sorted(by: { time($0.value) > time($1.value) }).dropFirst(mostVerified - 1) { cache[old.key] = nil }
        }
        cache[digest] = [repo, identity, ref ?? "", commit ?? "", "true", String(Int(now.timeIntervalSince1970)),
                         usedOlderKeys ? "older" : "", proof?.usedUpdate == true ? "updated" : "", proof?.sha256 ?? "", proof?.asked ?? ""]
        defaults.set(cache, forKey: cacheKey)
    }
}

/// Which kept verdicts were looked at again (`ProvenanceService.lookedAtAgain`): each once a day, since Sigstore is asked for newer keys once a week, and no
/// more than ten a launch by a request to GitHub, which answers sixty an hour.
final class ProofLooks: Sendable {
    static let shared = ProofLooks()
    static let mostRequests = 10
    private let state = OSAllocatedUnfairLock(initialState: (at: [String: Date](), requests: 0))

    func begin(_ digest: String, asksGitHub: Bool, now: Date = Date()) -> Bool {
        state.withLock { state in
            if let at = state.at[digest], abs(now.timeIntervalSince(at)) < 86400 { return false }
            if asksGitHub {
                guard state.requests < Self.mostRequests else { return false }
                state.requests += 1
            }
            state.at[digest] = now
            return true
        }
    }

    /// It was given up half-way.
    func undo(_ digest: String) { state.withLock { $0.at[digest] = nil } }
}

// MARK: - What a file says of its images

extension ComposeFile {
    /// The images without a digest that says what runs, but for an engine that is built here.
    var tagPinned: [String] {
        let builtHere = Set(services.filter { $0.isBuilt && $0.isModelServer }.compactMap(\.image?.text))
        let built = Set(services.filter(\.isBuilt).compactMap(\.image?.text))
        var seen = Set<String>()
        return services.compactMap(\.image?.text).filter { (ImageName($0)?.digest == nil || built.contains($0)) && !($0.hasSuffix(":local") && builtHere.contains($0)) && seen.insert($0).inserted }
    }

    var enginesBuiltHere: [Service] { services.filter { $0.isBuilt && $0.isModelServer } }
}

extension ComposeFile.Service {
    /// `texts` less the image of a service that is built here: Docker runs the build, whatever digest stands beside it.
    fileprivate var pinnedTexts: [String] { isBuilt ? keys.list.filter { $0.name != "image" }.flatMap { $0.value.texts.map { Said($0).text ?? $0 } } : texts }
}
