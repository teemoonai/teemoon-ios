//
//  ModelDefaultRule.swift
//  teemoon
//
//  How a provider chooses its default / highlighted model from the LIVE catalogue.
//  Per-provider, resolved against live data, so each provider expresses its own
//  notion of "the right default". Three name the model the maintainer chose
//  (`preferring`), and take it only while the live list has it; the rule after it
//  is never version-pinned (glm 5.2 → 5.3 just works). Cloud users reach for the biggest model they can't run locally, so a
//  capability-forward pick (most expensive) is the sensible cloud default; local
//  providers favour what fits instead.
//
//  Kept as a preset → rule map in Provider+Presets — never a stored field, so there
//  is no persisted-schema change.
//

import Foundation

indirect enum ModelDefaultRule: Equatable {
    /// No /models endpoint — pin this id and skip the fetch entirely (Brave).
    case fixed(String)
    /// Most expensive by input+output rate (ties → most recent). `e2eeOnly` restricts
    /// to the attestable tier so a proxied Claude/GPT can never win (near.ai).
    case mostExpensive(e2eeOnly: Bool)
    /// Newest model (the catalogue is recency-sorted, so the first in the pool).
    case newest(e2eeOnly: Bool)
    /// First match from an ordered curated id list — for huge catalogues (Fireworks,
    /// OpenRouter) where a hand-picked shortlist beats a heuristic.
    case curated([String])
    /// The strongest model whose weights are published, by what every
    /// catalog reports: price tier first, then parameter count read from the
    /// id, then recency. No leaderboard is consulted — this is a consistent,
    /// explainable proxy, not a quality measurement. Falls back to the
    /// catalog's first model when nothing is marked open.
    case strongestOpenWeight
    /// The maintainer's pick for a provider (2026-12-27, the same on both phones: conformance/startingmodels.json) while its
    /// live list has it, else `otherwise`. Under a rule for sealed models only, the pick counts only while it is one of them.
    case preferring(String, otherwise: ModelDefaultRule)
    /// Whatever the catalogue returns first — generic fallback (Grok / unknown).
    case first

    /// Whether this rule needs the live catalogue at all. `.fixed` doesn't.
    var needsCatalogue: Bool {
        if case .fixed = self { return false }
        return true
    }

    /// The rule takes only what teemoon can seal (near.ai).
    private var sealedOnly: Bool {
        switch self {
        case .mostExpensive(let e2eeOnly), .newest(let e2eeOnly): e2eeOnly
        default: false
        }
    }

    /// Resolve to a model id against a catalogue that is already recency-sorted
    /// (newest first within each family). Returns nil only for an empty catalogue.
    /// Never an abliterated model while the rule has another to take (the maintainer, 2026-12-27): only the user picks one.
    func resolve(from listed: [KnownModel]) -> String? {
        let models = Self.notAbliterated(listed)
        func pool(_ e2eeOnly: Bool) -> [KnownModel] {
            // `.teeOwn` only. Attested third-party (Chutes) hardware has no
            // confidential endpoint via near.ai, so recommending one under an
            // e2ee-only rule would name a model teemoon cannot seal.
            // From the whole list: with nothing else to seal, an abliterated one comes before a model that isn't sealed.
            e2eeOnly ? Self.notAbliterated(listed.filter { NearAIModelCatalog.confidentiality(forID: $0.id) == .teeOwn })
                     : models
        }
        switch self {
        case .fixed(let id):
            return id
        case .preferring(let id, let otherwise):
            let from = otherwise.sealedOnly ? pool(true) : listed
            return from.first { $0.id.lowercased() == id.lowercased() }?.id ?? otherwise.resolve(from: listed)
        case .first:
            return models.first?.id
        case .newest(let e2eeOnly):
            return (pool(e2eeOnly).first ?? models.first)?.id
        case .strongestOpenWeight:
            let open = models.filter { $0.openWeights == true }
            guard !open.isEmpty else { return models.first?.id }
            // Price, then size, then recency, then catalogue order.
            let keyed = open.enumerated().map { i, m in
                (key: (Self.priceScore(m), Self.parameterCount(m.id) ?? 0, m.isNew ? 1.0 : 0, -Double(i)), id: m.id)
            }
            return keyed.max { $0.key < $1.key }?.id
        case .curated(let ids):
            let have = Set(models.map { $0.id.lowercased() })
            return ids.first { have.contains($0.lowercased()) } ?? models.first?.id
        case .mostExpensive(let e2eeOnly):
            let p = pool(e2eeOnly)
            guard !p.isEmpty else { return models.first?.id }
            // Highest price wins; on a tie prefer the larger context window (the newer
            // flagship — e.g. GLM 5.2 at 1M beats GLM 5.1 at 203K, both $1.40/$4.40),
            // which is order-independent so a namespace-drift sort can't flip the pick.
            return p.reduce(nil as KnownModel?) { best, m in
                guard let best else { return m }
                let sm = Self.priceScore(m), sb = Self.priceScore(best)
                if sm != sb { return sm > sb ? m : best }
                return Self.contextValue(m.contextWindow) > Self.contextValue(best.contextWindow) ? m : best
            }?.id
        }
    }

    /// The models without the ones whose refusals were taken out, as their id or name says; all of them when there are no others.
    static func notAbliterated(_ models: [KnownModel]) -> [KnownModel] {
        let others = models.filter { model in
            ![model.id, model.displayName].contains { $0.range(of: "abliterated", options: .caseInsensitive) != nil }
        }
        return others.isEmpty ? models : others
    }

    /// input + output per-1M rates from "$1.40/$4.40".
    static func priceScore(_ m: KnownModel) -> Double {
        m.price.split(separator: "/").reduce(0.0) { acc, part in
            let d = part.drop(while: { !$0.isNumber && $0 != "." })
            return acc + (Double(d.prefix(while: { $0.isNumber || $0 == "." })) ?? 0)
        }
    }

    /// Total parameters in billions, read from the id: "27b" → 27,
    /// "120b-a12b" → 120 (the total, not the active count), "2.4t-a95b" →
    /// 2400. nil when the id carries no size.
    private static let sizeInID = try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)([tb])(?![a-z0-9])"#)

    static func parameterCount(_ id: String) -> Double? {
        let l = id.lowercased()
        guard let m = sizeInID.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let numRange = Range(m.range(at: 1), in: l), let unitRange = Range(m.range(at: 2), in: l),
              let n = Double(l[numRange]) else { return nil }
        return l[unitRange] == "t" ? n * 1000 : n
    }

    /// "1M" → 1_000_000, "203k" → 203_000, "128000" → 128_000.
    /// Only the unit directly after the number counts: a local row reads
    /// "128k · Q4_K_M", and a `contains("m")` there returned 128 million.
    static func contextValue(_ s: String) -> Double {
        let t = s.lowercased()
        let digits = t.prefix(while: { $0.isNumber || $0 == "." })
        let num = Double(digits) ?? 0
        switch t.dropFirst(digits.count).first {
        case "m": return num * 1_000_000
        case "k": return num * 1_000
        default:  return num
        }
    }
}
