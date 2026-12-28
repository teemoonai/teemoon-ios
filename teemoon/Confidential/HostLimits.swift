//
//  HostLimits.swift
//  teemoon
//
//  GitHub allows 60 unauthenticated requests an hour for an address, which phones behind one carrier share. Once a host
//  answers that its limit is reached, nothing more is asked of it until the time it names.
//

import Foundation
import os

/// In memory: a new launch asks once and learns it again. A host that isn't asked is no evidence: the caller couldn't check.
final class HostLimits: Sendable {
    /// What every check in the app shares. A service on a session of its own (a test's stub) gets its own.
    static let shared = HostLimits()
    static func of(_ session: URLSession) -> HostLimits { session === URLSession.shared ? shared : HostLimits() }

    /// GitHub's own rule when it names no time, and at most its limit's whole window, whatever a header or the clock says.
    static let shortest: TimeInterval = 60, longest: TimeInterval = 3600

    private let until = OSAllocatedUnfairLock(initialState: [String: Date]())
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    func mayAsk(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), let end = until.withLock({ $0[host] }) else { return true }
        return end <= now()
    }

    /// Reads `url`'s answer: a 403, a 429, or one that says none are left stops the host.
    func heard(_ response: HTTPURLResponse, from url: URL) {
        guard let host = url.host?.lowercased(), let wait = wait(response) else { return }
        let end = now().addingTimeInterval(wait)
        until.withLock { $0[host] = end }
    }

    private func wait(_ response: HTTPURLResponse) -> TimeInterval? {
        func number(_ name: String) -> TimeInterval? {
            response.value(forHTTPHeaderField: name).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0 >= 0 ? TimeInterval($0) : nil }
        }
        let noneLeft = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")?.trimmingCharacters(in: .whitespaces) == "0"
        guard noneLeft || [403, 429].contains(response.statusCode) else { return nil }
        let reset = noneLeft ? number("X-RateLimit-Reset").map { $0 - now().timeIntervalSince1970 } : nil
        return min(max(number("Retry-After") ?? reset ?? 0, Self.shortest), Self.longest)
    }
}
