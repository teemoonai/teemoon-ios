// Ported from nearai/inference-sdk go/provenance.go and go/compose_manager_provenance.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
internal import SigstoreBundleVerification
import Synchronization

/// Where an image must have been built.
public struct ImageProvenancePolicy: Sendable, Equatable {
    public var repository: String
    public var workflow: String
    public var ref: String?
    public var commit: String?
    /// Set this for a reusable workflow, which signs under its own identity.
    public var signerIdentity: String?
    public var issuer: String?

    public init(repository: String, workflow: String, ref: String? = nil, commit: String? = nil, signerIdentity: String? = nil, issuer: String? = nil) {
        self.repository = repository
        self.workflow = workflow
        self.ref = ref
        self.commit = commit
        self.signerIdentity = signerIdentity
        self.issuer = issuer
    }
}

/// What a verified attestation says about an image.
public struct VerifiedImageProvenance: Sendable, Equatable {
    public let digest: String
    public let repository: String
    public let workflow: String
    public let ref: String
    public let commit: String
    public let certificateIdentity: String
    public let issuer: String
    public let predicateType: String
    public internal(set) var trustedRootSource: SigstoreRootSource = .builtIn
    /// The root is known to be behind: its signatures ran out, or a newer one was withdrawn.
    public internal(set) var isTrustedRootStale = false
    /// The store fails, so the root is not kept up to date.
    public internal(set) var isTrustedRootStoreFailing = false

    init(digest: String, repository: String, workflow: String, ref: String, commit: String, certificateIdentity: String, issuer: String, predicateType: String) {
        self.digest = digest
        self.repository = repository
        self.workflow = workflow
        self.ref = ref
        self.commit = commit
        self.certificateIdentity = certificateIdentity
        self.issuer = issuer
        self.predicateType = predicateType
    }
}

/// The certificate authorities and logs a provenance check trusts.
public struct SigstoreTrustedRoot: Sendable, Equatable {
    let data: TrustedRoot
    public let json: Data

    public init(json: Data) throws {
        guard let data = try? TrustedRoot(json: json) else { throw NearAIError.detail(.inputInvalid, "field", "trusted_root") }
        self.data = data
        self.json = json
    }

    private init(pinned: Void) {
        let json = TrustedRoot.builtInJSON
        guard let data = try? TrustedRoot(json: json) else { preconditionFailure("the pinned Sigstore root does not parse") }
        self.data = data
        self.json = json
    }

    /// Goes stale. A key that Sigstore withdraws stays trusted here until the SDK is updated.
    public static let pinned = SigstoreTrustedRoot(pinned: ())

    public static func == (a: SigstoreTrustedRoot, b: SigstoreTrustedRoot) -> Bool { a.json == b.json }
}

struct SigstoreRefusal: Error, Equatable {
    let reason: String
}

/// Omit the root to use the SDK's. The token goes only to api.github.com, never to a custom URL.
public struct ProvenanceOptions: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var gitHubAPIURL: URL? {
        get { apiURLText.flatMap { URL(string: $0) } }
        set { apiURLText = newValue?.absoluteString }
    }
    public var trustedRoot: SigstoreTrustedRoot?
    var token: String?
    var apiURLText: String?

    public init(gitHubAPIURL: URL? = nil, trustedRoot: SigstoreTrustedRoot? = nil, gitHubToken: String? = nil) {
        self.apiURLText = gitHubAPIURL?.absoluteString
        self.trustedRoot = trustedRoot
        self.token = gitHubToken
    }

    init(apiURLText: String?, trustedRoot: SigstoreTrustedRoot?, gitHubToken: String?) {
        self.apiURLText = apiURLText
        self.trustedRoot = trustedRoot
        self.token = gitHubToken
    }

    public var description: String { "ProvenanceOptions(gitHubAPIURL: \(apiURLText ?? "nil"), token: \((token ?? "").isEmpty ? "none" : "set"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["gitHubAPIURL": apiURLText as Any], displayStyle: .struct) }
}

public struct ComposeManagerImagePolicy: Sendable, Equatable {
    public var imageRepository: String
    public var build: ImageProvenancePolicy

    public init(imageRepository: String, build: ImageProvenancePolicy) {
        self.imageRepository = imageRepository
        self.build = build
    }
}

/// Verifies GitHub artifact attestations for the images of a deployment.
public struct ImageProvenanceVerifier: Sendable {
    private let options: ProvenanceOptions
    private let environment: SDKEnvironment

    public init(options: ProvenanceOptions = ProvenanceOptions(), environment: SDKEnvironment = .default) {
        self.options = options
        self.environment = environment
    }

    public static let gitHubAPI = "https://api.github.com"
    public static let gitHubActionsIssuer = "https://token.actions.githubusercontent.com"

    static let maxPageBytes = 16 << 20
    static let maxTotalBytes = 64 << 20
    static let maxPages = 32
    static let maxPageEntries = 100
    static let maxLinkBytes = 8 << 10
    static let maxCursorBytes = 4 << 10
    static let maxComposeFileBytes = 8 * 1024 * 1024

    private static func isHex(_ text: some Sequence<UInt8>, count: Int) -> Bool {
        var n = 0
        for c in text {
            guard (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66) || (c >= 0x41 && c <= 0x46) else { return false }
            n += 1
        }
        return n == count
    }

    static func isDigest(_ text: String) -> Bool {
        let c = Array(text.utf8)
        return c.starts(with: Array("sha256:".utf8)) && isHex(c.dropFirst(7), count: 64)
    }

    static func isCommit(_ text: String) -> Bool { isHex(text.utf8, count: 40) }

    private static func isNameByte(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || c == UInt8(ascii: "_") || c == UInt8(ascii: ".") || c == UInt8(ascii: "-")
    }

    static func validRepository(_ text: String) -> Bool {
        let parts = Array(text.utf8).split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(isNameByte) && Array($0) != [0x2e] && Array($0) != [0x2e, 0x2e] }
    }

    static func pinnedDigest(suffix: [UInt8]) -> String? {
        var rest = suffix[...]
        if rest.first == UInt8(ascii: ":") {
            guard let at = rest.firstIndex(of: UInt8(ascii: "@")) else { return nil }
            let tag = rest[(rest.startIndex + 1)..<at]
            guard let first = tag.first, first != UInt8(ascii: "."), first != UInt8(ascii: "-"), tag.count <= 128, tag.allSatisfy(isNameByte) else { return nil }
            rest = rest[at...]
        }
        guard rest.first == UInt8(ascii: "@") else { return nil }
        let digest = String(decoding: rest.dropFirst(), as: UTF8.self)
        return isDigest(digest) ? digest : nil
    }

    private static func hasPrefix(_ text: String, _ prefix: String) -> Bool { text.utf8.starts(with: prefix.utf8) }

    private static func removingPrefix(_ text: String, _ prefix: String) -> String {
        hasPrefix(text, prefix) ? String(decoding: Array(text.utf8.dropFirst(prefix.utf8.count)), as: UTF8.self) : text
    }

    private static func removingSuffix(_ text: String, _ suffix: String) -> String {
        let a = Array(text.utf8), b = Array(suffix.utf8)
        return a.count >= b.count && Array(a[(a.count - b.count)...]) == b ? String(decoding: a[..<(a.count - b.count)], as: UTF8.self) : text
    }

    /// Fetches unverified bundles. A Link header supplies only the next cursor, never a host.
    public func fetchImageProvenance(repository: String, digest: String) async throws -> [Data] {
        guard Self.validRepository(repository), Self.isDigest(digest) else { throw NearAIError(.apiInvalidInput) }
        let apiBase = try apiBase()
        let base = "\(apiBase)/repos/\(repository)/attestations/\(Hex.foldASCII(digest))?per_page=100"
        var target = base
        var visited: Set<[UInt8]> = []
        var totalBytes = 0
        var bundles: [Data] = []
        while true {
            if visited.count >= Self.maxPages { throw NearAIError.detail(.apiInvalidResponse, "reason", "page_limit") }
            if totalBytes >= Self.maxTotalBytes { throw NearAIError(.apiBodyTooLarge) }
            guard visited.insert(Array(target.utf8)).inserted else { throw NearAIError(.apiInvalidResponse) }
            let limit = min(Self.maxPageBytes, Self.maxTotalBytes - totalBytes)
            let response: TransportResponse
            do {
                response = try await exchange(try request(target, accept: "application/vnd.github+json", maxBytes: limit))
            } catch let error as NearAIError {
                throw error
            } catch let error as CancellationError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw NearAIError(.apiTransportFailed, isRetryable: true, cause: error)
            }
            let status = response.status
            if status < 200 || status >= 300 {
                throw NearAIError(.apiHTTPStatus, details: ["status": .int(status)], isRetryable: status == 429 || status >= 500)
            }
            if response.body.count > limit { throw NearAIError(.apiBodyTooLarge) }
            totalBytes += response.body.count
            bundles.append(contentsOf: try Self.pageBundles([UInt8](response.body)).map { Data($0) })
            guard let next = try Self.nextCursor(response.headers.values("Link")) else { return bundles }
            target = "\(base)&\(next)"
        }
    }

    static func pageBundles(_ body: [UInt8]) throws -> [[UInt8]] {
        let invalid = NearAIError(.apiInvalidResponse)
        var last: [RawJSON?]?
        do {
            // Check every repeated member, but return only the last, as Go does.
            let read = try GoStruct.decode(GoJSON.read(body), fields: ["attestations"]) { _, value in
                if value.isNull {
                    last = nil
                    return
                }
                guard let entries = value.elements(), entries.count <= maxPageEntries else { throw invalid }
                var found: [RawJSON?] = []
                for entry in entries {
                    var bundle: RawJSON?
                    try GoStruct.decode(entry, fields: ["bundle"]) { _, value in bundle = value }
                    found.append(bundle)
                }
                last = found
            }
            guard read else { throw invalid }
        } catch {
            throw invalid
        }
        guard let last else { throw invalid }
        var bundles: [[UInt8]] = []
        for bundle in last {
            guard let bundle = bundle.map({ Array($0.bytes) }), GoJSON.parseObject(bundle) != nil else { throw invalid }
            bundles.append(bundle)
        }
        return bundles
    }

    private static func goFields(_ text: String) -> [String] {
        var out: [String] = []
        var word = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if Utf8.isGoSpace(scalar.value) {
                if !word.isEmpty { out.append(String(word)) }
                word = String.UnicodeScalarView()
            } else {
                word.append(scalar)
            }
        }
        if !word.isEmpty { out.append(String(word)) }
        return out
    }

    private static func trim(_ text: String, _ set: [UInt8]) -> String {
        var c = Array(text.utf8)[...]
        while let first = c.first, set.contains(first) { c = c.dropFirst() }
        while let last = c.last, set.contains(last) { c = c.dropLast() }
        return String(decoding: c, as: UTF8.self)
    }

    private static func split(_ text: String, _ separator: UInt8) -> [String] {
        Array(text.utf8).split(separator: separator, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    static func nextCursor(_ links: [String]) throws -> String? {
        let invalid = NearAIError(.apiInvalidResponse)
        var linkBytes = 0
        for (i, link) in links.enumerated() {
            if i > 0 { linkBytes += 1 }
            if link.utf8.count > maxLinkBytes - linkBytes { throw NearAIError.detail(.apiInvalidResponse, "reason", "link_limit") }
            linkBytes += link.utf8.count
        }
        var next: String?
        for link in split(links.joined(separator: ","), UInt8(ascii: ",")) {
            let parts = split(link, UInt8(ascii: ";"))
            var isNext = false
            for p in parts.dropFirst() {
                let trimmed = Utf8.trimGoSpace(p)
                if hasPrefix(trimmed, "rel="), goFields(trim(removingPrefix(trimmed, "rel="), [UInt8(ascii: "\"")])).contains(where: { sameBytes($0, "next") }) {
                    isNext = true
                }
            }
            if !isNext { continue }
            guard let query = linkQuery(trim(Utf8.trimGoSpace(parts[0]), [UInt8(ascii: "<"), UInt8(ascii: ">")])) else { throw invalid }
            var cursor: String?
            var count = 0
            for pair in split(query, UInt8(ascii: "&")) where !pair.isEmpty {
                if pair.utf8.contains(UInt8(ascii: ";")) { throw invalid }
                let c = Array(pair.utf8)
                let eq = c.firstIndex(of: UInt8(ascii: "="))
                guard let name = queryUnescape(eq.map { c[..<$0] } ?? c[...]), let value = queryUnescape(eq.map { c[($0 + 1)...] } ?? []) else { throw invalid }
                if sameBytes(name, "before") || sameBytes(name, "after") {
                    count += 1
                    if value.isEmpty { throw invalid }
                    cursor = AttestationClient.queryEscape(name) + "=" + AttestationClient.queryEscape(value)
                }
            }
            guard count == 1, next == nil, let cursor else { throw invalid }
            if cursor.utf8.count > maxCursorBytes { throw NearAIError.detail(.apiInvalidResponse, "reason", "cursor_limit") }
            next = cursor
        }
        return next
    }

    private static func isLetter(_ c: UInt8) -> Bool { (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) }
    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    private static func linkQuery(_ url: String) -> String? {
        let c = Array(url.utf8)
        guard c.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e }),
            let scheme = (0..<max(0, c.count - 2)).first(where: { c[$0] == UInt8(ascii: ":") && c[$0 + 1] == UInt8(ascii: "/") && c[$0 + 2] == UInt8(ascii: "/") }),
            scheme >= 1, isLetter(c[0]), c[..<scheme].allSatisfy({ isLetter($0) || isDigit($0) || "+-.".utf8.contains($0) })
        else { return nil }
        var rest = c[(scheme + 3)...]
        if let fragment = rest.firstIndex(of: UInt8(ascii: "#")) { rest = rest[..<fragment] }
        let hostEnd = rest.firstIndex { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "?") } ?? rest.endIndex
        let host = rest[..<hostEnd]
        guard !host.isEmpty, host.allSatisfy({ isLetter($0) || isDigit($0) || ".-:".utf8.contains($0) }) else { return nil }
        let question = rest.firstIndex(of: UInt8(ascii: "?"))
        let path = question.map { rest[..<$0] } ?? rest
        if path.contains(UInt8(ascii: "%")) && !validEscapes(path) { return nil }
        return question.map { String(decoding: rest[($0 + 1)...], as: UTF8.self) } ?? ""
    }

    private static func hexDigit(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: c - 0x30
        case 0x61...0x66: c - 0x61 + 10
        case 0x41...0x46: c - 0x41 + 10
        default: nil
        }
    }

    private static func validEscapes(_ text: ArraySlice<UInt8>) -> Bool {
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == UInt8(ascii: "%") {
                guard i + 2 < text.endIndex, hexDigit(text[i + 1]) != nil, hexDigit(text[i + 2]) != nil else { return false }
                i += 2
            }
            i += 1
        }
        return true
    }

    private static func queryUnescape(_ text: ArraySlice<UInt8>) -> String? {
        var out: [UInt8] = []
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == UInt8(ascii: "%") {
                guard i + 2 < text.endIndex, let hi = hexDigit(text[i + 1]), let lo = hexDigit(text[i + 2]) else { return nil }
                out.append((hi << 4) | lo)
                i += 2
            } else if c == UInt8(ascii: "+") {
                out.append(0x20)
            } else {
                out.append(c)
            }
            i += 1
        }
        return Utf8.decode(out)
    }

    /// Returns the first bundle that verifies under the policy.
    public func verifyImageProvenance(bundles: [Data], digest: String, policy: ImageProvenancePolicy) async throws -> VerifiedImageProvenance {
        let commit = policy.commit ?? ""
        guard Self.isDigest(digest), Self.validRepository(policy.repository), !policy.workflow.isEmpty, commit.isEmpty || Self.isCommit(commit) else {
            throw NearAIError(.inputInvalid)
        }
        let issuer = (policy.issuer ?? "").isEmpty ? Self.gitHubActionsIssuer : (policy.issuer ?? "")
        try Task.checkCancellation()
        func given(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
        let asked = VerificationPolicy.gitHubWorkflow(
            repository: policy.repository, workflow: policy.workflow, ref: given(policy.ref), commit: given(policy.commit),
            signerIdentity: given(policy.signerIdentity), issuer: issuer)
        guard let wanted = Hex.decodePlain(String(decoding: Array(digest.utf8.dropFirst(7)), as: UTF8.self)) else { throw NearAIError(.inputInvalid) }
        let updates = options.trustedRoot == nil ? environment.sigstoreRootUpdates : nil
        let used = Mutex<CurrentTrustedRoot?>(nil)
        var last: BundleRefusal?
        for raw in bundles {
            try Task.checkCancellation()
            do {
                // A signature over a file is not an attestation of an image.
                if GoJSON.parseObject([UInt8](raw))?.has("messageSignature") == true { throw BundleRefusal.bundleUnsupported }
                let bundle = try SigstoreBundle(json: raw)
                @Sendable func check(_ root: TrustedRoot) throws(BundleRefusal) -> VerifiedImageProvenance {
                    let verified = try Verifier(trustedRoot: root).verify(bundle, sha256Digest: Data(wanted), policy: asked)
                    guard case .statement(let statement) = verified.content else { throw .bundleUnsupported }
                    return try Self.checkImageStatement([UInt8](statement), of: verified, digest: Hex.foldASCII(digest), policy: policy)
                }
                guard let updates else {
                    var provenance = try check((options.trustedRoot ?? .pinned).data)
                    if options.trustedRoot != nil { provenance.trustedRootSource = .given }
                    return provenance
                }
                return try await updates.keeper.withRoot(at: environment.clock.now()) { root in
                    used.withLock { $0 = root }
                    var provenance = try check(root.trustedRoot)
                    (provenance.trustedRootSource, provenance.isTrustedRootStale) = (root.source == .updated ? .updated : .builtIn, root.isStale)
                    provenance.isTrustedRootStoreFailing = root.isStoreFailing
                    return provenance
                }
            } catch let refusal as BundleRefusal {
                last = refusal
            }
        }
        var details: [String: DetailValue] = [:]
        if let last { details["sigstore"] = .string(last.rawValue) }
        if let root = used.withLock({ $0 }) {
            details["trusted_root"] = .string(root.isStale ? "stale" : root.source.rawValue)
            if root.isStoreFailing { details["trusted_root_store"] = "failing" }
        }
        throw NearAIError(.provenanceVerificationFailed, details: details, cause: last.map { SigstoreRefusal(reason: $0.rawValue) })
    }

    static func checkImageStatement(
        _ payload: [UInt8], of verified: VerifiedBundle, digest: String, policy p: ImageProvenancePolicy
    ) throws(BundleRefusal) -> VerifiedImageProvenance {
        guard let source = verified.source else { throw .sourceMismatch }
        let repository = source.repository, ref = source.ref, commit = source.commit
        guard let statement = GoJSON.parseObject(payload) else { throw .statementInvalid }
        guard let type = statement["_type"]?.stringOrNil, sameBytes(type, "https://in-toto.io/Statement/v1") || sameBytes(type, "https://in-toto.io/Statement/v0.1"),
            let predicate = statement["predicate"]?.objectOrNil
        else { throw .sourceMismatch }

        func text(_ v: JSONValue?) -> String? { v?.stringOrNil }
        func isText(_ v: JSONValue?, _ expected: String) -> Bool { text(v).map { sameBytes($0, expected) } ?? false }
        func sourceMatches(_ v: JSONValue?) -> Bool {
            guard let uri = text(v) else { return false }
            let c = Array(removingPrefix(uri, "git+").utf8)
            guard let at = c.firstIndex(of: UInt8(ascii: "@")) else { return false }
            return sameBytes(removingSuffix(String(decoding: c[..<at], as: UTF8.self), ".git"), repository) && Array(c[(at + 1)...]) == Array(ref.utf8)
        }
        let predicateType = text(statement["predicateType"]) ?? ""
        var sourceCommit = ""
        if sameBytes(predicateType, "https://slsa.dev/provenance/v1") {
            let definition = predicate["buildDefinition"]?.objectOrNil
            let workflow = definition?["externalParameters"]?.objectOrNil?["workflow"]?.objectOrNil
            guard sameBytes(removingSuffix(text(workflow?["repository"]) ?? "", ".git"), repository), isText(workflow?["path"], p.workflow), isText(workflow?["ref"], ref)
            else { throw .sourceMismatch }
            for dep in definition?["resolvedDependencies"]?.arrayOrNil?.items ?? [] {
                guard let fields = dep.objectOrNil, sourceMatches(fields["uri"]) else { continue }
                sourceCommit = text(fields["digest"]?.objectOrNil?["gitCommit"]) ?? ""
                break
            }
        } else if sameBytes(predicateType, "https://slsa.dev/provenance/v0.2") {
            let source = predicate["invocation"]?.objectOrNil?["configSource"]?.objectOrNil
            guard sourceMatches(source?["uri"]), isText(source?["entryPoint"], p.workflow) else { throw .sourceMismatch }
            sourceCommit = text(source?["digest"]?.objectOrNil?["sha1"]) ?? ""
        } else {
            throw .sourceMismatch
        }
        guard isCommit(sourceCommit), sameBytes(Hex.foldASCII(sourceCommit), commit) else { throw .sourceMismatch }
        return VerifiedImageProvenance(
            digest: digest, repository: p.repository, workflow: p.workflow, ref: ref, commit: commit, certificateIdentity: verified.certificateIdentity,
            issuer: verified.issuer, predicateType: predicateType)
    }

    private static func imagesInvalid(_ reason: String? = nil, cause: (any Error)? = nil) -> NearAIError {
        NearAIError(.provenanceDeploymentImagesInvalid, details: reason.map { ["reason": .string($0)] } ?? [:], cause: cause)
    }

    /// All matching images must be pinned by digest, and every policy must match a service. No variable is expanded.
    @discardableResult
    public func verifyDeploymentImageProvenance(appCompose: String, policies: [String: ImageProvenancePolicy]) async throws -> [VerifiedImageProvenance] {
        if policies.isEmpty { throw Self.imagesInvalid() }
        var compose = ""
        do {
            guard try GoStruct.decode(GoJSON.read(Array(appCompose.utf8)), fields: ["docker_compose_file"], assign: { _, value in try GoStruct.string(value, &compose) }) else {
                throw Self.imagesInvalid()
            }
        } catch {
            throw Self.imagesInvalid()
        }
        if compose.isEmpty { throw Self.imagesInvalid() }
        return try await verifyComposeImages(compose, policies: policies, services: [])
    }

    private func verifyComposeImages(_ content: String, policies: [String: ImageProvenancePolicy], services: [String]) async throws -> [VerifiedImageProvenance] {
        if policies.isEmpty { throw Self.imagesInvalid("empty_policy") }
        let all: [(name: String, image: ComposeYAML.ServiceImage)]
        do {
            all = try ComposeYAML.services(content)
        } catch let error as ComposeYAML.Invalid {
            throw Self.imagesInvalid(error.reason)
        } catch {
            throw Self.imagesInvalid("unsupported_yaml", cause: error)
        }
        for name in services where !all.contains(where: { sameBytes($0.name, name) }) { throw Self.imagesInvalid("service_missing") }
        var images: [String] = []
        for (name, image) in all {
            if !services.isEmpty && !services.contains(where: { sameBytes($0, name) }) { continue }
            switch image {
            case .none: break
            case .image(let reference): images.append(reference)
            case .invalid: throw Self.imagesInvalid("invalid_docker_compose")
            case .notRead(let what): throw Self.imagesInvalid("unsupported_yaml", cause: ComposeYAML.Unsupported(what))
            }
        }
        if images.contains(where: { $0.utf8.contains(UInt8(ascii: "$")) }) { throw Self.imagesInvalid() }
        var selected: [(digest: String, policy: ImageProvenancePolicy)] = []
        for (repository, policy) in policies.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
            let repo = Self.removingPrefix(repository, "docker.io/")
            if repo.isEmpty { throw Self.imagesInvalid() }
            var found = false
            for reference in images {
                let image = Self.removingPrefix(reference, "docker.io/")
                if sameBytes(image, repo) || Self.hasPrefix(image, repo + "@") || Self.hasPrefix(image, repo + ":") {
                    found = true
                    guard let digest = Self.pinnedDigest(suffix: Array(image.utf8.dropFirst(repo.utf8.count))) else { throw Self.imagesInvalid() }
                    selected.append((Hex.foldASCII(digest), policy))
                }
            }
            if !found { throw Self.imagesInvalid() }
        }
        var verified: [VerifiedImageProvenance] = []
        for item in selected { verified.append(try await verifyRequiredImage(digest: item.digest, policy: item.policy)) }
        return verified
    }

    private func verifyRequiredImage(digest: String, policy: ImageProvenancePolicy) async throws -> VerifiedImageProvenance {
        let bundles: [Data]
        do {
            bundles = try await fetchImageProvenance(repository: policy.repository, digest: digest)
        } catch let error as NearAIError {
            throw NearAIError(.provenanceImageRequestFailed, cause: error)
        }
        return try await verifyImageProvenance(bundles: bundles, digest: digest, policy: policy)
    }

    /// Checks the images of the recorded Compose file and the manager's own image.
    @discardableResult
    public func verifyComposeManagerDeploymentImageProvenance(
        deployment: MeasuredDeployment, policies: [String: ImageProvenancePolicy], composeManagerImagePolicy: ComposeManagerImagePolicy,
        composeRepository: String? = nil, composeFile: String? = nil
    ) async throws -> [VerifiedImageProvenance] {
        func invalid(_ reason: String) -> NearAIError { NearAIError.detail(.provenanceComposeManagerDeploymentInvalid, "reason", .string(reason)) }
        if policies.isEmpty { throw Self.imagesInvalid("empty_policy") }
        guard let manager = deployment.composeManager else { throw invalid("attestation_missing") }
        var action: ComposeManagerAction?
        var started: ComposeManagerAction?
        let wantedFile = composeFile ?? ""
        for a in manager.actions.reversed() {
            if action == nil, a.action.map({ sameBytes($0, "compose_up") }) == true, wantedFile.isEmpty || sameBytes(a.file ?? "", wantedFile) { action = a }
            if started == nil, a.action.map({ sameBytes($0, "compose_manager_started") }) == true { started = a }
        }
        guard let action else { throw invalid("compose_up_missing") }
        guard let image = started?.image else { throw invalid("manager_image_missing") }
        let repo = Self.removingPrefix(composeManagerImagePolicy.imageRepository, "docker.io/")
        let normalized = Self.removingPrefix(image, "docker.io/")
        guard !repo.isEmpty, Self.hasPrefix(normalized, repo + "@") || Self.hasPrefix(normalized, repo + ":") else { throw invalid("manager_image_mismatch") }
        guard let managerPin = Self.pinnedDigest(suffix: Array(normalized.utf8.dropFirst(repo.utf8.count))) else { throw Self.imagesInvalid() }
        let repository = (composeRepository ?? "").isEmpty ? "nearai/cvm-compose-files" : (composeRepository ?? "")
        let commit = action.commit ?? "", file = action.file ?? "", digest = action.fileSHA256 ?? ""
        guard Self.validRepository(repository), Self.isCommit(commit), Self.isDigest("sha256:" + digest) else { throw invalid("invalid_file_reference") }
        let parts = Self.split(file, UInt8(ascii: "/"))
        if parts.contains(where: { $0.isEmpty || sameBytes($0, ".") || sameBytes($0, "..") }) { throw invalid("invalid_file_reference") }
        let path = parts.map { AttestationClient.pathEscape($0) }.joined(separator: "/")
        let target = "\(try apiBase())/repos/\(repository)/contents/\(path)?ref=\(AttestationClient.queryEscape(commit))"
        let response: TransportResponse
        do {
            response = try await exchange(try request(target, accept: "application/vnd.github.raw+json", maxBytes: Self.maxComposeFileBytes))
        } catch let error as CancellationError {
            throw error
        } catch let error as NearAIError where error.code == .apiBodyTooLarge {
            throw invalid("compose_file_too_large")
        } catch {
            try Task.checkCancellation()
            throw NearAIError(.provenanceComposeFileRequestFailed, isRetryable: true, cause: error)
        }
        let status = response.status
        if status < 200 || status >= 300 {
            throw NearAIError(.provenanceComposeFileRequestFailed, details: ["status": .int(status)], isRetryable: status == 429 || status >= 500)
        }
        let body = [UInt8](response.body)
        if body.count > Self.maxComposeFileBytes { throw invalid("compose_file_too_large") }
        guard sameBytes(Hex.encode(Bytes.sha256(body)), Hex.foldASCII(digest)) else { throw NearAIError(.provenanceComposeFileHashMismatch) }
        guard let text = Utf8.decode(body) else { throw Self.imagesInvalid("invalid_docker_compose") }
        let verified = try await verifyComposeImages(text, policies: policies, services: action.services ?? [])
        return verified + [try await verifyRequiredImage(digest: Hex.foldASCII(managerPin), policy: composeManagerImagePolicy.build)]
    }

    private func exchange(_ request: TransportRequest) async throws -> TransportResponse {
        let transport = environment.transport, clock = environment.clock
        do {
            return try await withBudget(clock: clock, until: clock.monotonic().advanced(by: environment.timeouts.provenance)) {
                try await transport.send(request)
            }
        } catch is BudgetExceeded {
            throw NearAIError(.apiTransportFailed, details: ["reason": "timeout"], isRetryable: true)
        }
    }

    private func request(_ url: String, accept: String, maxBytes: Int) throws -> TransportRequest {
        guard let parsed = URL(string: url) else { throw NearAIError(.apiInvalidInput) }
        var headers = HTTPHeaders([("Accept", accept), ("X-GitHub-Api-Version", "2022-11-28")])
        if let token = options.token, !token.isEmpty, (options.apiURLText ?? "").isEmpty { headers = headers.with("Authorization", "Bearer \(token)") }
        return try TransportRequest(method: "GET", url: parsed, headers: headers, timeout: environment.timeouts.provenance, maxResponseBytes: maxBytes, purpose: .provenance)
    }

    private func apiBase() throws -> String {
        guard let text = options.apiURLText, !text.isEmpty else { return Self.gitHubAPI }
        guard let url = URL(string: text), let origin = URLOrigin.parse(url), !origin.hasUserInfo, !text.utf8.contains(UInt8(ascii: "?")),
            !text.utf8.contains(UInt8(ascii: "#"))
        else { throw NearAIError.detail(.apiInvalidInput, "field", "github_api_url") }
        return Self.trimEnd(text, UInt8(ascii: "/"))
    }

    private static func trimEnd(_ text: String, _ byte: UInt8) -> String {
        var c = Array(text.utf8)[...]
        while c.last == byte { c = c.dropLast() }
        return String(decoding: c, as: UTF8.self)
    }
}
