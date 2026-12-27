import Foundation
import NearAIInferenceSDK

/// One fetch's 408/425/429 retry: at most one, after the server's own wait when it fits. Never let a second one through:
/// a throttled host asked in a loop is the hammering this type exists to prevent.
public struct NearRetry: Sendable {
    public static let statuses: Set<Int> = [408, 425, 429]
    /// A named wait past this is not waited: the answer stays final, as any other 4xx.
    public static let longestWait: Duration = .seconds(10)

    /// The throttled answer's own wait; negative when it named none (the leg's backoff then).
    private var pending: Duration?
    public private(set) var used = false

    public init() {}

    /// Whether this answer is asked once more. True at most once per fetch; the wait is then `wait(orBackoff:)`'s.
    public mutating func takes(status: Int, header: (String) -> String?, now: Date = Date()) -> Bool {
        guard !used, Self.statuses.contains(status), header("x-should-retry")?.lowercased() != "false" else { return false }
        let named = NearRetryAfter.read(milliseconds: header("Retry-After-Ms"), header: header("Retry-After"), now: now)
        if let named, named > Self.longestWait { return false }
        used = true
        pending = named ?? .seconds(-1)
        return true
    }

    mutating func takes(status: Int, headers: HTTPHeaders, now: Date) -> Bool { takes(status: status, header: { headers[$0] }, now: now) }

    /// The wait before the next attempt: the throttled answer's own when it named one, else `backoff`.
    public mutating func wait(orBackoff backoff: Duration) -> Duration {
        defer { pending = nil }
        guard let pending, pending >= .zero else { return backoff }
        return pending
    }
}

/// The wait an answer names, in upstream's order: Retry-After-Ms, then Retry-After.
public enum NearRetryAfter {
    /// nil when the answer names none teemoon can read. A date already past is zero.
    public static func read(milliseconds: String?, header: String?, now: Date) -> Duration? {
        // ASCII digits only: never hand this to `Double(_:)` whole, which reads hex, exponents, signs and "inf".
        if let ms = digits(milliseconds) { return .milliseconds(ms) }
        if let seconds = digits(header) { return .seconds(seconds) }
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return .milliseconds(Int64(max(0, min(date.timeIntervalSince(now), 1e9)) * 1000)) }
        }
        return nil
    }

    /// A number too long to count is still a number: the longest wait there is, never "no wait named".
    private static func digits(_ text: String?) -> Int64? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return min(Int64(text) ?? .max, 1_000_000_000_000)
    }
}
