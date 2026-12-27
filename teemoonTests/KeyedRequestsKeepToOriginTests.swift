//
//  KeyedRequestsKeepToOriginTests.swift
//  teemoonTests
//
//  protects: the review of 2026-12-23. A key goes only to the server it belongs to. Seven requests put the key under
//  Authorization and left it to the loading system to drop it on a redirect elsewhere: near.ai's attestation reports,
//  its enclave list, its reply signatures and its model list, Fireworks's list and the onboarding key check. The scan
//  reads the app's sources, so a new request that sets a key without `KeyedRedirectGuard.keepToOrigin`, or sends one on
//  a session without the guard as its delegate, fails here. ListRedirectTests drives the guard itself on a fake wire.
//

import Foundation
import Testing
@testable import teemoon

/// One function's text, by name.
private struct SourceFunction { let name: String; var text: String }

private enum KeyScan {
    /// Functions that set a key and are held some other way. An entry that no longer sets one fails the test.
    static let heldElsewhere: [String: String] = [
        "HTTPTransport.swift/runTurn": "a send: KeyedRedirectGuard.sendDelegate, always (SendRedirectTests)",
        "ServerAPI.swift/fetch": "RefusesRedirects: no redirect at all",
        "SaveKeyProbe.swift/unkeptRequest": "SaveKeyProbe.request keeps it",
        "SaveKeyProbe.swift/messagesListRequest": "SaveKeyProbe.request keeps it",
        "SaveKeyProbe.swift/nearMessagesRequest": "SaveKeyProbe.request keeps it",
        "BraveWebSearchTool.swift/checkKey": "x-subscription-token: URLSessionHTTP guards every credential header",
        "BraveWebSearchTool.swift/fetchContext": "x-subscription-token: URLSessionHTTP guards every credential header",
        "KeyedRedirectGuard.swift/setBearer": "the setter itself: the scan reads its callers",
        "KeyedRedirectGuard.swift/setKey": "the setter itself: the scan reads its callers",
        "LauncherIndex.swift/request": "a public registry's anonymous token, never a user's key",
    ]

    /// What sets a key on a request.
    static let setsKey = [
        #""Bearer \\\("#, #"forHTTPHeaderField:\s*"[Aa]uthorization""#,
        #"forHTTPHeaderField:\s*"(?i:x-api-key|api-key|x-subscription-token)""#,
        #"(set|add)Value\(\s*(\w+\.)?(\w*[kK]ey|\w*[tT]oken)\s*,"#,
        #"KeyedRedirectGuard\.set(Credential|Bearer|Key)\("#, #"\.headers\(apiKey:"#,
    ]
    /// A request handed straight to a URLSession with no task delegate.
    static let sendsBare = #"\.(data|bytes|upload|download)\(\s*for:\s*\w+\s*\)"#

    static func functions(in source: String) -> [SourceFunction] {
        var out = [SourceFunction(name: "file", text: "")]
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if trimmed.contains("func "), let name = line.firstMatch(of: #/^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:[a-z]+(?:\(set\))?\s+)*func\s+(\w+)/#) {
                out.append(SourceFunction(name: String(name.1), text: ""))
            }
            out[out.count - 1].text += line + "\n"
        }
        return out
    }

    /// `value(forHTTPHeaderField:)` looks at a header; it sets none.
    static let readsHeader = #"\bvalue\(\s*forHTTPHeaderField:\s*"[^"]*"\s*\)"#

    static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    static func keyed(_ source: String) -> [SourceFunction] {
        // Most files set no header at all: they are not read line by line.
        guard ["HTTPHeaderField", "KeyedRedirectGuard.set", ".headers("].contains(where: source.contains) else { return [] }
        return functions(in: source).filter { f in
            let sets = f.text.replacingOccurrences(of: readsHeader, with: "", options: .regularExpression)
            return setsKey.contains { has($0, sets) }
        }
    }

    /// The functions of `file` that set a key and don't hold it to its origin.
    static func loose(_ source: String, file: String) -> [String] {
        keyed(source).filter { f in
            guard heldElsewhere["\(file)/\(f.name)"] == nil else { return false }
            guard f.text.contains("KeyedRedirectGuard.keepToOrigin(") else { return true }
            // `http.data(for:)` is URLSessionHTTP's, which passes the guard itself.
            return has(sendsBare, f.text.replacingOccurrences(of: "http.data(", with: "http("))
        }.map { "\(file)/\($0.name)" }
    }
}

@Suite("Every request that carries a key is held to its own origin")
struct KeyedRequestsKeepToOriginTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("teemoon")

    private static func sources() throws -> [(file: String, text: String)] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try files.filter { $0.pathExtension == "swift" }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func noKeyedRequestIsMadeWithoutTheGuard() throws {
        let sources = try Self.sources()
        try #require(sources.count > 100, "the app's sources were not found")
        let loose = sources.flatMap { KeyScan.loose($0.text, file: $0.file) }.sorted()
        #expect(loose.isEmpty, "a key could follow a redirect to another server: \(loose)")
        // An exception outlives its function only by mistake: the next one of that name would pass unread.
        let keyed = Set(sources.flatMap { s in KeyScan.keyed(s.text).map { "\(s.file)/\($0.name)" } })
        #expect(Set(KeyScan.heldElsewhere.keys).subtracting(keyed).isEmpty, "stale exceptions")
        // Those the review found that still carry a key are really seen by the scan. near.ai's own go through its SDK.
        for known in ["FireworksAdapter.swift/fetchPage", "ProviderKeyValidator.swift/validate"] {
            #expect(keyed.contains { $0.hasPrefix(known) }, "the scan no longer sees \(known)")
        }
    }

    /// The control: each way to forget the guard is caught, and a guarded request is not.
    @Test func theScanCatchesAForgottenGuard() {
        let bearer = #"request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")"#
        func file(_ body: String) -> String { "enum New {\n    static func ask() async {\n        \(body)\n    }\n}\n" }
        for set in [bearer, #"request.setValue(key, forHTTPHeaderField: "x-api-key")"#,
                    "request.setValue(provider.apiKey, forHTTPHeaderField: name)",
                    "KeyedRedirectGuard.setCredential(key, header: name, on: &request)",
                    "KeyedRedirectGuard.setBearer(key, on: &request)",
                    #"KeyedRedirectGuard.setKey(key, header: "x-api-key", on: &request)"#] {
            #expect(KeyScan.loose(file(set), file: "New.swift") == ["New.swift/ask"], "missed: \(set)")
        }
        let kept = bearer + "\n        KeyedRedirectGuard.keepToOrigin(&request)\n        "
        #expect(KeyScan.loose(file(kept + "try await session.data(for: request)"), file: "New.swift") == ["New.swift/ask"],
                "a session with no delegate never asks the guard")
        #expect(KeyScan.loose(file(kept + "try await session.data(for: request, delegate: KeyedRedirectGuard.delegate(for: request))"),
                              file: "New.swift").isEmpty)
        #expect(KeyScan.loose(file(kept + "try await http.data(for: request)"), file: "New.swift").isEmpty)
        #expect(KeyScan.loose(file("// " + bearer), file: "New.swift").isEmpty, "a comment is not a request")
        let read = #"let keyed = request.value(forHTTPHeaderField: "Authorization") != nil"#
        #expect(KeyScan.loose(file(read), file: "New.swift").isEmpty, "a look at a header sets none")
        #expect(KeyScan.loose(file(read + "; " + bearer), file: "New.swift") == ["New.swift/ask"], "a look beside a set hides nothing")
    }
}
