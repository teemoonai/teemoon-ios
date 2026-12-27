import Foundation

/// Which report or request a failure is about.
public enum NearReportPlace: Sendable, Equatable {
    case gateway, list
    /// The n-th machine of near.ai's list for the model, from 1.
    case machine(Int)
    /// The direct host's own report, its compose manager's quote, and teemoon's TLS probe of it.
    case node, nodeManager, probe
}

/// One failure as a row of the expert view shows it: machines that failed alike are one entry with a count.
public struct NearFailureEntry: Sendable, Equatable {
    public let failure: NearFailure
    /// "model machine 2 of 5 · 4 passed"
    public let place: String
    /// Which report it is about.
    public let at: NearReportPlace
    /// Every machine of near.ai's list it is about, from 1.
    public let machines: [Int]
    public var home: NearHome { failure.home(at: at) }

    public static let teemoons = "teemoon's own check"

    /// The value pill: the SDK's code as it is, never for a rule of teemoon's.
    public var pill: String { failure.isTeemoons ? Self.teemoons : failure.code ?? NearFailureEntry.teemoons }

    /// The small text under the pill.
    public var detail: String {
        var parts = failure.fields.map { "\($0.name) \($0.value ?? Self.notShown)" }
        if failure.isTeemoons, let code = failure.code { parts.insert(code, at: 0) }
        if let retryable = failure.isRetryable { parts.append("retryable \(retryable ? "yes" : "no")") }
        // A verifier's words stand under their label, as they are copied: they can't pass for teemoon's.
        let said = failure.words.map { failure.isTeemoons ? $0 : "words: \($0)" } ?? ""
        return [place, parts.joined(separator: " · "), said].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// What the pill's copy button yields: the whole error.
    public var copied: String {
        var lines = [failure.code ?? Self.teemoons, "from: \(failure.isTeemoons ? Self.teemoons : "near.ai's sdk")"]
        if !place.isEmpty { lines.append("report: \(place)") }
        lines += failure.fields.map { "\($0.name): \($0.value ?? Self.notShown)" }
        if let retryable = failure.isRetryable { lines.append("retryable: \(retryable ? "yes" : "no")") }
        if let words = failure.words { lines.append("words: \(words)") }
        return lines.joined(separator: "\n")
    }

    /// The one that says how a row or a card reads: the first that is evidence, else the first. nil: there is none.
    public static func deciding(_ entries: [NearFailureEntry]) -> NearFailure? { (entries.first { !$0.failure.isUnfinished } ?? entries.first)?.failure }

    /// A detail this build has no rule for.
    static let notShown = "(not shown)"

    public init(_ failure: NearFailure, place: String, at: NearReportPlace = .machine(0), machines: [Int] = []) {
        self.failure = failure; self.place = place; self.at = at; self.machines = machines
    }

    /// `found` in order, machines that failed alike as one entry. `of`: how many machines near.ai lists. `passed`: how many of them
    /// passed this check; nil while some are still out.
    public static func entries(_ found: [(NearReportPlace, NearFailure)], of machines: Int, passed: Int?) -> [NearFailureEntry] {
        var out: [(failure: NearFailure, place: NearReportPlace, numbers: [Int])] = []
        for (place, failure) in found {
            guard case .machine(let n) = place else {
                if !out.contains(where: { $0.place == place && $0.failure == failure }) { out.append((failure, place, [])) }
                continue
            }
            if let i = out.firstIndex(where: { !$0.numbers.isEmpty && alike($0.failure, failure) }) {
                if !out[i].numbers.contains(n) { out[i].numbers.append(n) }
            } else { out.append((failure, place, [n])) }
        }
        return out.map { NearFailureEntry($0.failure, place: words($0.place, $0.numbers, machines, passed), at: $0.place, machines: $0.numbers.sorted()) }
    }

    /// The wait a busy service named differs by milliseconds from one machine to the next: it is no other error.
    private static func alike(_ a: NearFailure, _ b: NearFailure) -> Bool { a.withoutWait == b.withoutWait }

    private static func words(_ place: NearReportPlace, _ numbers: [Int], _ machines: Int, _ passed: Int?) -> String {
        switch place {
        case .gateway: return "near.ai's gateway"
        case .list: return "near.ai's list of machines"
        case .node: return "model node"
        case .nodeManager: return "model node's compose manager"
        case .probe: return "teemoon's probe of the model node"
        case .machine:
            let which = numbers.count == 1 ? "model machine \(numbers[0]) of \(machines)"
                : "\(numbers.count) of \(machines) model machines (\(numbers.sorted().map(String.init).joined(separator: ", ")))"
            return which + (passed.map { " · \($0) passed" } ?? "")
        }
    }
}

extension NearFailure {
    fileprivate var withoutWait: NearFailure { NearFailure(self, fields: fields.filter { $0.name != "retryAfterMs" }) }
    private init(_ other: NearFailure, fields: [Field]) {
        code = other.code; isTeemoons = other.isTeemoons; maker = other.maker; self.fields = fields; isRetryable = other.isRetryable
        words = other.words; sentence = other.sentence; isUnfinished = other.isUnfinished; ownHome = other.ownHome
    }
}

/// One of Intel's notices on a report that passed.
public struct IntelNotice: Sendable, Equatable {
    public let id: String
    /// Intel's own page. nil when the id is not shaped like one of Intel's: it is text then, never a link.
    public let url: String?

    init(_ raw: String) {
        id = NearFailureText.clean(raw, limit: 40)
        let digits = raw.dropFirst(Self.prefix.count)
        let isIntels = raw.hasPrefix(Self.prefix) && (1...8).contains(digits.count) && digits.utf8.allSatisfy { (0x30...0x39).contains($0) }
        url = isIntels ? "https://www.intel.com/content/www/us/en/security-center/advisory/\(raw.lowercased()).html" : nil
    }

    private static let prefix = "INTEL-SA-"

    /// Each id once, in order.
    public static func notices(_ ids: [String]) -> [IntelNotice] {
        ids.prefix(200).map(IntelNotice.init).filter { !$0.id.isEmpty }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }.sorted { $0.id < $1.id }
    }
}
