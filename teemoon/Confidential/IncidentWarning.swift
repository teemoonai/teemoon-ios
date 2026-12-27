//
//  IncidentWarning.swift
//  teemoon
//
//  Whether a published provider incident (audits index.json `incidents`) warns on this chat, and where: the
//  everyday screen or the expert view only (the maintainer 2026-11-25). Vectors: conformance/incidentwarning.json.
//

import Foundation

enum IncidentWarning {

    /// Ordered: the strongest of several incidents wins.
    enum Level: Int, Comparable, Equatable {
        case none, expertOnly, everyday
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    struct Matched: Equatable {
        let incident: AuditIndex.Incident
        /// An image-scoped match that couldn't be placed on this chat's path (unresolved, and the image may run here).
        let unplaced: Bool
        /// The incident's page path in the audits repo (index.json `incidents` key); nil only over a bare list.
        var page: String? = nil
    }

    struct Result: Equatable {
        let level: Level
        /// Every incident that matches this chat, in the order given; the expert view lists them, each with its own
        /// `unplaced`. Never collapse it to the result's.
        let matching: [Matched]
        var anyUnplaced: Bool { matching.contains(where: \.unplaced) }

        static let none = Result(level: .none, matching: [])
    }

    /// Every image the chat could reach when its path is unresolved. A digest-less (tag-pinned) row can't rule out
    /// any digest of its repository. nil anywhere upstream means "can't tell", never "absent".
    struct KnownImages: Equatable {
        var digests: Set<String> = []
        var undigestedRepos: Set<String> = []

        init(digests: [String] = [], undigestedRepos: [String] = []) {
            self.digests = Set(digests.map { $0.lowercased() })
            self.undigestedRepos = Set(undigestedRepos.map(IncidentWarning.repo))
        }
        init(_ refs: [ProvenanceService.ImageRef]) { self.init(digests: refs.map(\.digest)) }

        mutating func formUnion(_ other: KnownImages) {
            digests.formUnion(other.digests)
            undigestedRepos.formUnion(other.undigestedRepos)
        }

        func mayRun(repo: String, digest: String) -> Bool {
            digests.contains(digest.lowercased()) || undigestedRepos.contains(IncidentWarning.repo(repo))
        }
    }

    /// A closed incident stays on the everyday screen this long after its window ends (the widened end of window.to).
    static let everydayAfterClose: TimeInterval = 30 * 24 * 3600

    /// The incident provider id a chat's provider answers to; nil for every provider no record can name.
    static func providerID(of provider: Provider?) -> String? {
        provider?.isNearAI == true ? IncidentExposure.providerID : nil
    }

    private enum Match { case no, placed, unplaced }

    /// `pathImages`: the resolved path's hop images; nil when the path is unresolved or a hop's image is unread.
    /// `pages`: each record's page, parallel to `incidents`; each match keeps its own even when two records are equal.
    static func evaluate(incidents: [AuditIndex.Incident], pages: [String]? = nil, provider: String?, model: String?,
                         pathImages: [ProvenanceService.ImageRef]?, knownImages: KnownImages?, now: Date,
                         firstSeen: (AuditIndex.Incident) -> Date? = { IncidentFirstSeen.date(for: $0, in: IncidentFirstSeen.store) })
        -> Result {
        var matching: [Matched] = []
        var level = Level.none
        for (i, incident) in incidents.enumerated() {
            let m = match(incident, provider: provider, model: model, pathImages: pathImages, knownImages: knownImages)
            guard m != .no else { continue }
            matching.append(Matched(incident: incident, unplaced: m == .unplaced, page: pages?[i]))
            level = max(level, self.level(of: incident, now: now, firstSeen: firstSeen(incident)))
        }
        return Result(level: level, matching: matching)
    }

    /// The narrowest scope given decides: image, else model, else provider. A narrower miss is no match. An image on
    /// an unresolved path matches unless the known image set rules its digest out (fail toward the warning).
    private static func match(_ incident: AuditIndex.Incident, provider: String?, model: String?,
                              pathImages: [ProvenanceService.ImageRef]?, knownImages: KnownImages?) -> Match {
        func ids(_ kind: String) -> [String] { incident.scope.filter { $0.kind == kind }.map(\.id) }
        let providers = ids("provider"), models = ids("model")
        let images: [(repo: String, digest: String)] = ids("image").compactMap { id in
            id.range(of: "@sha256:").map { (String(id[..<$0.lowerBound]), String(id[$0.upperBound...]).lowercased()) }
        }
        guard !incident.scope.isEmpty, providers.isEmpty || provider.map(providers.contains) == true else { return .no }
        if !ids("image").isEmpty {
            if let pathImages {
                let onPath = Set(pathImages.map { $0.digest.lowercased() })
                return images.contains { onPath.contains($0.digest) } ? .placed : .no
            }
            if let knownImages, !images.contains(where: { knownImages.mayRun(repo: $0.repo, digest: $0.digest) }) {
                return .no
            }
            return .unplaced
        }
        if !models.isEmpty { return model.map(models.contains) == true ? .placed : .no }
        return providers.isEmpty ? .no : .placed
    }

    /// Anything but a readable closed window warns on the everyday screen (fail toward the warning).
    static func level(of incident: AuditIndex.Incident, now: Date) -> Level {
        level(of: incident, now: now, firstSeen: IncidentFirstSeen.date(for: incident, now: now))
    }

    /// A closed record warns on the everyday screen until 30 days after the later of its widened end and when this
    /// device first loaded it (kit incidentwarning 0.4.0); no record yet reads as now.
    static func level(of incident: AuditIndex.Incident, now: Date, firstSeen: Date?) -> Level {
        guard incident.status == "closed", incident.window.to != nil,
              let end = IncidentExposure.window(incident.window, now: now)?.upperBound else { return .everyday }
        return now < max(end, firstSeen ?? now).addingTimeInterval(everydayAfterClose) ? .everyday : .expertOnly
    }

    /// "docker.io/library/x:tag" and "x" name one repository: registry host, `library/` and tag dropped.
    static func repo(_ ref: String) -> String {
        var parts = ref.lowercased().split(separator: "/").map(String.init)
        if parts.count > 1, parts[0].contains(".") || parts[0].contains(":") || parts[0] == "localhost" { parts.removeFirst() }
        if parts.count > 1, parts[0] == "library" { parts.removeFirst() }
        if var last = parts.popLast() {
            if let at = last.firstIndex(of: "@") { last = String(last[..<at]) }
            if let colon = last.firstIndex(of: ":") { last = String(last[..<colon]) }
            parts.append(last)
        }
        return parts.joined(separator: "/")
    }

    /// The resolved path's hop images; nil when unresolved or when any hop's image couldn't be read.
    static func pathImages(_ chatPath: ChatPath.Result?) -> [ProvenanceService.ImageRef]? {
        guard case .path(let hops) = chatPath else { return nil }
        let images = hops.compactMap(\.image)
        return images.count == hops.count ? images : nil
    }

    /// The images a chat with an unresolved path could reach: the read enclave's image rows (every provenance row,
    /// with the model layer's tag-pinned images, only once the layer verified when the record names one), plus every
    /// listed enclave's running images (each scope's (c) in), plus the read node's running images when known.
    /// nil = can't tell: provenance not in, the layer unverified, the list failed, or a listed scope's images unread.
    static func knownImages(provenance: ProvenanceService.ManifestProvenance?, recordNamesModelLayer: Bool,
                            modelLayer: ModelLayerVerification?, modelLayerManifest: String?,
                            readRunning: [ProvenanceService.ImageRef]?,
                            listed: ModelCandidates.Listed?, listFailed: Bool, listedScopes: [TrustScope]?) -> KnownImages? {
        guard let provenance, !listFailed else { return nil }
        if recordNamesModelLayer, modelLayer != .verified { return nil }
        // A Compose file that isn't read may start any image.
        if modelLayerManifest.flatMap(ComposeText.refusal) != nil { return nil }
        if case .incomplete(_, let failures, _) = provenance, failures.contains(where: \.isUnreadFile) { return nil }
        let rows: [ProvenanceService.ImageRef]
        switch provenance {
        case .allVerified(let v, let t): rows = v + t
        case .incomplete(let v, let f, let t): rows = v + f.map(\.ref) + t
        }
        var known = KnownImages(digests: rows.map(\.digest),
                                undigestedRepos: modelLayerManifest.map(ProvenanceService.tagPinnedImageRefs(inManifest:)) ?? [])
        if let readRunning { known.formUnion(KnownImages(readRunning)) }
        if let listed {
            guard let listedScopes, listedScopes.count == listed.enclaves.count else { return nil }
            for scope in listedScopes {
                guard let running = scope.runningImages else { return nil }
                known.formUnion(KnownImages(running))
            }
        }
        return known
    }

    /// The session's input: the loaded index's records by page, this chat's provider and model, its path's images,
    /// and the known image set for an unresolved path.
    @MainActor
    static func evaluate(audit: AuditIndex, provider: Provider?, chatPath: ChatPath.Result?,
                         knownImages: KnownImages?, now: Date,
                         firstSeen: (AuditIndex.Incident) -> Date? = { IncidentFirstSeen.date(for: $0, in: IncidentFirstSeen.store) })
        -> Result {
        let records = (audit.index?.incidents?.records ?? [:]).sorted { $0.key < $1.key }
        return evaluate(incidents: records.map(\.value), pages: records.map(\.key), provider: providerID(of: provider),
                        model: provider?.model, pathImages: pathImages(chatPath), knownImages: knownImages, now: now,
                        firstSeen: firstSeen)
    }
}

/// Display state only, kept out of the send gate's files (SendGateRuleTests.theGateNeverReadsTheAuditsIndex).
@MainActor
extension ConfidentialSession {
    /// The provider-incident warning for this chat, from the audits index the app loads; the trust screen switches on
    /// `level` and shows each incident's `summary` verbatim. Never read by the send gate.
    func incidentWarning(audit: AuditIndex = .shared) -> IncidentWarning.Result {
        IncidentWarning.evaluate(audit: audit, provider: activeProvider, chatPath: trustScope?.chatPath,
                                 knownImages: incidentKnownImages, now: now(), firstSeen: incidentFirstSeen)
    }

    /// What the screens show of `incidentWarning`, strongest first, open ones included. Every view reads this, never the warning.
    /// A plain (.none) chat matches on provider and model alone: never pass it the session's path or images, which may be
    /// an earlier sealed model's (android ef607b20).
    func incidentNotices(audit: AuditIndex = .shared) -> [IncidentNotice.Notice] {
        let at = now()
        if attestationState == .none {
            return IncidentNotice.shown(IncidentWarning.evaluate(audit: audit, provider: activeProvider, chatPath: nil,
                                                                 knownImages: nil, now: at, firstSeen: incidentFirstSeen),
                                        now: at, firstSeen: incidentFirstSeen)
        }
        return IncidentNotice.shown(incidentWarning(audit: audit), now: at, firstSeen: incidentFirstSeen)
    }

    /// The trust sheet's card: the strongest notice in its everyday period.
    func everydayIncident(audit: AuditIndex = .shared) -> IncidentNotice.Notice? {
        incidentNotices(audit: audit).first(where: \.everyday)
    }

    /// The images an unresolved chat path could reach; nil while any part can't be told.
    var incidentKnownImages: IncidentWarning.KnownImages? {
        IncidentWarning.knownImages(
            provenance: imageProvenance, recordNamesModelLayer: attestation?.modelComposePath != nil,
            modelLayer: modelLayerVerification, modelLayerManifest: modelLayerManifest,
            readRunning: trustScope?.runningImages, listed: attestation?.modelCandidates,
            listFailed: attestation?.modelCandidatesListFailed == true, listedScopes: listedTrustScopes)
    }
}

/// When this device first showed each incident (the maintainer 2026-12-08: "The incident screen should stay for a month after
/// launch"): the everyday period's month starts here, per device. UserDefaults, never the chat store.
enum IncidentFirstSeen {
    nonisolated(unsafe) static var store: UserDefaults = .standard
    /// Scope and window (kit incidentwarning 0.5.0): a later incident on the same window keeps its own month.
    static func key(_ incident: AuditIndex.Incident) -> String {
        let scope = incident.scope.map { "\($0.kind):\($0.id)" }.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        return "incidentFirstSeen.\(scope.joined(separator: ","))|\(incident.window.from)|\(incident.window.to ?? "open")"
    }
    static func date(for incident: AuditIndex.Incident, now: Date) -> Date? { date(for: incident, in: store) }
    static func date(for incident: AuditIndex.Incident, in store: UserDefaults) -> Date? {
        store.object(forKey: key(incident)) as? Date
    }
    /// The index load that shows a record (AuditIndex): once per record, never overwritten.
    static func record(_ incidents: [AuditIndex.Incident], now: Date, in store: UserDefaults) {
        for incident in incidents where store.object(forKey: key(incident)) == nil { store.set(now, forKey: key(incident)) }
    }
}
