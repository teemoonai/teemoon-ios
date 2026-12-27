//
//  ReportRetry.swift
//  teemoon
//
//  Which near.ai report answers (the gateway, the model, the GPU node, the enclave list) are asked once more, and
//  after how long. Matches upstream (public nearai/inference-sdk: go/api.go `get` marks 408, 425 and 429 retryable;
//  go/retry.go `responseRetryDelay` reads Retry-After-Ms, then Retry-After, and honours x-should-retry: false).
//

import Foundation
import NearAITrust

/// `NearRetry` for a leg asked through URLSession.
struct ReportRetry {
    private var retry = NearRetry()

    /// Whether this answer is asked once more. True at most once per fetch; the wait is then `wait(orBackoff:)`'s.
    mutating func takes(_ response: URLResponse?, now: Date = Date()) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return retry.takes(status: http.statusCode, header: { http.value(forHTTPHeaderField: $0) }, now: now)
    }

    /// The wait before the next attempt: the throttled answer's own when it named one, else `backoff`.
    mutating func wait(orBackoff backoff: Duration) -> Duration { retry.wait(orBackoff: backoff) }
}
