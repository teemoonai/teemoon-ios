//
//  DebugHeaderRedaction.swift
//  teemoon

import Foundation

/// Credential handling for the debug cards. No build draws or copies a whole credential.
///
/// - `value`: ON SCREEN, selectable text included. First six and last four, as the key page draws a key (`KeyMask`):
///   enough to answer "is the key going out, and is it the right one?", never enough to use from a screenshot.
/// - `copyValue` / `copyHeaderBlock` / `copyURLString`: on the PASTEBOARD, the last four only.
enum DebugHeaderRedaction {
    /// Header names whose values are credentials. Matched case-insensitively
    /// because header casing is not guaranteed.
    private static let secretHeaders = ["authorization", "x-subscription-token", "x-api-key", "api-key"]

    /// The keys the app holds, and the header names providers are configured to send
    /// them under (`authHeaderName`); the app sets both at launch. The keys are read only
    /// when something is copied. Names alone missed a provider's own header, and a 401 that
    /// echoes the key put it on the clipboard (gardener 2026-10-25, Android c0ed24c).
    nonisolated(unsafe) static var storedSecrets: () -> [String] = { [] }
    nonisolated(unsafe) static var credentialHeaderNames: () -> Set<String> = { [] }

    private static func secrets() -> [String] {
        storedSecrets().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 8 }
    }

    private static func carriesStoredSecret(_ value: String) -> Bool {
        secrets().contains { value.contains($0) }
    }

    /// Free text as copied (a body, a message, a tool result, an error): every stored
    /// key in it is masked like a header value. Longest first, so a key that contains
    /// another is masked whole. No photo's bytes either (`PhotoBytes`): both cards' copied text ends here.
    static func scrubStoredSecrets(_ text: String) -> String {
        secrets().sorted { $0.count > $1.count }.reduce(PhotoBytes.summarized(text)) { acc, secret in
            acc.contains(secret) ? acc.replacingOccurrences(of: secret, with: mask(secret)) : acc
        }
    }

    /// Words in a header's name that make its value a credential. The configured names (`credentialHeaderNames`) don't
    /// cover a setup that was removed after the request. A public key (near.ai's X-Client-Pub-Key) is no secret.
    private static let secretWords = ["key", "token", "secret", "auth", "password", "cookie", "credential"]
    private static let schemes: Set<String> = ["bearer", "basic", "token", "key", "apikey", "api-key", "bot"]

    /// One header's value as drawn. Never read `storedSecrets` here: that is the Keychain, and this runs in a view body.
    static func value(_ value: String, for name: String) -> String {
        let name = name.lowercased()
        guard secretHeaders.contains(name) || credentialHeaderNames().contains(name)
                || (!name.contains("pub-key") && secretWords.contains { name.contains($0) }) else { return value }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, schemes.contains(parts[0].lowercased()) else { return KeyMask.text(trimmed) }
        return "\(parts[0]) \(KeyMask.text(parts[1].trimmingCharacters(in: .whitespaces)))"
    }

    /// The headers as drawn, one per line.
    static func headerBlock(_ headers: [String: String]) -> String {
        headers.sorted { $0.key < $1.key }.map { "\($0.key): \(value($0.value, for: $0.key))" }.joined(separator: "\n")
    }

    // MARK: - Copy path

    /// One header's value as copied. The pasteboard syncs to every signed-in Mac and iPad, and "copy debug info" is
    /// what someone taps to paste a failure into an issue or a chat, so it keeps less than the screen does.
    static func copyValue(_ value: String, for name: String) -> String {
        let lower = name.lowercased()
        guard secretHeaders.contains(lower) || credentialHeaderNames().contains(lower) || carriesStoredSecret(value)
        else { return value }
        return mask(value)
    }

    /// `Bearer ••••…f456` — scheme kept, secret reduced to its last 4.
    /// A secret too short to have a meaningful tail is masked whole rather
    /// than leaking most of itself as a "hint". Only a known scheme is one, as on screen (`value`): any other first word may be
    /// part of the secret, and is masked with it.
    private static func mask(_ value: String) -> String {
        var scheme = ""
        var secret = value[...]
        if value.contains(" "), let head = value.split(separator: " ", maxSplits: 1).first, schemes.contains(head.lowercased()) {
            scheme = "\(head) "
            secret = value.dropFirst(head.count + 1)
        }
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return "\(scheme)••••" }
        return "\(scheme)••••…\(trimmed.suffix(4))"
    }

    /// The `--- Headers ---` block exactly as it goes on the pasteboard.
    /// Single choke point: both debug cards' `debugText` route through here,
    /// so a header dictionary cannot reach the clipboard un-redacted.
    static func copyHeaderBlock(_ headers: [String: String]) -> String {
        headers
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \(copyValue($0.value, for: $0.key))" }
            .joined(separator: "\n")
    }

    /// Query-parameter names that carry credentials. No adapter in-tree puts a
    /// key in the query string today (they all use headers), but a custom or
    /// self-hosted base URL is user-typed and some vendors' do — and a URL is
    /// the one field of the dump that is copied verbatim by habit.
    private static let secretQueryParams: Set<String> = [
        "key", "api_key", "apikey", "api-key", "access_token", "accesstoken",
        "token", "auth", "auth_token", "subscription_token", "password", "secret"
    ]

    /// Redacts credential-bearing query parameters in a URL, on the copy path.
    /// Non-URL / query-less strings pass through untouched.
    /// String surgery rather than `URLComponents`: re-serialising through
    /// `queryItems` percent-encodes the mask itself, so a redacted key pastes
    /// as `%E2%80%A2%E2%80%A2…` — technically safe, unreadable in a bug report.
    static func copyURLString(_ urlString: String) -> String {
        guard let mark = urlString.firstIndex(of: "?") else { return urlString }
        let base = String(urlString[..<mark])
        var query = String(urlString[urlString.index(after: mark)...])
        var fragment = ""
        if let hash = query.firstIndex(of: "#") {
            fragment = String(query[hash...])
            query = String(query[..<hash])
        }
        var touched = false
        let pairs = query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let halves = pair.split(separator: "=", maxSplits: 1)
            guard halves.count == 2, !halves[1].isEmpty else { return String(pair) }
            let name = String(halves[0]).removingPercentEncoding ?? String(halves[0])
            let value = String(halves[1]).removingPercentEncoding ?? String(halves[1])
            guard secretQueryParams.contains(name.lowercased()) || carriesStoredSecret(value) else { return String(pair) }
            touched = true
            return "\(halves[0])=\(mask(value))"
        }
        guard touched else { return urlString }
        return base + "?" + pairs.joined(separator: "&") + fragment
    }
}
