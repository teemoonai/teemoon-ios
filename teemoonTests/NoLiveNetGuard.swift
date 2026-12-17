//
//  NoLiveNetGuard.swift
//  teemoonTests
//
//  Backlog #102: a hosted test must never reach a live host. A Mac full run on the 1.2.1 merge started 92 live
//  attestation fetches in 8 minutes (56 of them in ComposerKeyboardTests.testEveryThemeKeepsTheComposerAboveTheKeyboard),
//  and near.ai's model list landing mid-test is the likely cause of the full-suite-only failure of
//  ChatTypingCostTests.testAKeystrokeInANearAIChatNeverReEvaluatesTheSession.
//
//  The guard is this bundle's principal class (INFOPLIST_KEY_NSPrincipalClass), so it is in place before the first
//  test. Every URLSession request to a host that is not loopback is refused before a socket opens (the caller sees
//  "not connected to the internet"), written down, and recorded as a failure of the test that was running.
//
//  What it sees: URLSession.shared (URLProtocol.registerClass) and every session whose configuration came from
//  `.default` or `.ephemeral` after the bundle loaded. That is every entry point the app has, the model node's TLS
//  probe included (TLSAttestationVerifier, GatewayTLS and HTTPClient's capture all build `.ephemeral` sessions;
//  `.chatLike` is `.ephemeral`). The app uses no NWConnection, CFStream or web view.
//
//  What it cannot see:
//   - a request the app host made at launch, before this bundle loaded (HostedTestRun keeps the host quiet);
//   - a session created before the bundle loaded (`URLSession.chat` if launch touched it);
//   - a session whose test replaced `protocolClasses` outright with its own stub (the stub answers instead);
//   - background sessions (LocalModelDownloadSession: the daemon makes those connections).
//
//  TEEMOON_LIVE=1 (tools/live_smoke.sh) turns it off: those runs exist to reach near.ai.
//

import Foundation
import Testing
import XCTest

@objc(NoLiveNetGuard)
final class NoLiveNetGuard: NSObject, XCTestObservation {
    override init() {
        super.init()
        NoLiveNet.install(byPrincipalClass: true)
        XCTestObservationCenter.shared.addTestObserver(self)
        _ = atexit { NoLiveNet.printSummary() }
    }

    func testCaseWillStart(_ testCase: XCTestCase) { NoLiveNet.setRunning(testCase) }
    func testCaseDidFinish(_ testCase: XCTestCase) { NoLiveNet.setRunning(nil) }
    func testBundleDidFinish(_ testBundle: Bundle) { NoLiveNet.printSummary() }
}

enum NoLiveNet {
    /// One refused request. Never the query or a header: a nonce or a key may ride there.
    struct Request: CustomStringConvertible {
        let method: String
        let host: String
        let path: String
        /// The XCTest case running when it was asked; nil under Swift Testing, which has no global hook.
        let test: String?
        var description: String { "\(method) https://\(host)\(path)" }
    }

    private struct State {
        var installed = false
        var byPrincipalClass = false
        var running: XCTestCase?
        var seen: [Request] = []
        var collectors: [UUID: [Request]] = [:]
        var printed = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    private static func locked<T>(_ body: (inout State) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&state)
    }

    /// Off for the paid live runs, which set TEEMOON_LIVE=1 (TestSupport.liveKeysAllowed).
    static let enforced = ProcessInfo.processInfo.environment["TEEMOON_LIVE"] != "1"

    static var installed: Bool { locked { $0.installed } }
    static var installedByPrincipalClass: Bool { locked { $0.byPrincipalClass } }
    /// Every request refused so far in this process, the collected ones excluded.
    static var seen: [Request] { locked { $0.seen } }

    static func install(byPrincipalClass: Bool = false) {
        let first = locked { state -> Bool in
            if byPrincipalClass { state.byPrincipalClass = true }
            if state.installed { return false }
            state.installed = true
            return true
        }
        guard first else { return }
        URLProtocol.registerClass(NoLiveNetProtocol.self)
        swizzle("defaultSessionConfiguration", with: "noLiveNet_defaultSessionConfiguration")
        swizzle("ephemeralSessionConfiguration", with: "noLiveNet_ephemeralSessionConfiguration")
    }

    private static func swizzle(_ original: String, with replacement: String) {
        let type: AnyClass = URLSessionConfiguration.self
        guard let a = class_getClassMethod(type, NSSelectorFromString(original)),
              let b = class_getClassMethod(type, NSSelectorFromString(replacement)) else {
            fputs("[no-live-net] could not guard \(original): sessions built from it are NOT watched\n", stderr)
            return
        }
        method_exchangeImplementations(a, b)
    }

    /// http(s) or ws(s) to anything but this machine.
    static func isLive(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(),
              ["http", "https", "ws", "wss"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") { return false }
        if host == "::1" || host == "[::1]" { return false }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }), octets[0] == "127" { return false }
        return true
    }

    static func setRunning(_ testCase: XCTestCase?) { locked { $0.running = testCase } }

    /// A test that asks on purpose (the guard's own pins) collects what was refused instead of failing on it.
    static func beginCollecting() -> UUID {
        let id = UUID()
        locked { $0.collectors[id] = [] }
        return id
    }

    static func endCollecting(_ id: UUID) -> [Request] {
        locked { $0.collectors.removeValue(forKey: id) ?? [] }
    }

    fileprivate static func refused(_ request: URLRequest) {
        let url = request.url
        let (entry, running, collected) = locked { state -> (Request, XCTestCase?, Bool) in
            let entry = Request(method: request.httpMethod ?? "GET", host: url?.host ?? "?", path: url?.path ?? "",
                                test: state.running?.name)
            if state.collectors.isEmpty {
                state.seen.append(entry)
                return (entry, state.running, false)
            }
            for id in state.collectors.keys { state.collectors[id]?.append(entry) }
            return (entry, nil, true)
        }
        guard !collected else { return }
        let message = "[no-live-net] a hosted test asked a live host: \(entry)"
        fputs(message + (entry.test.map { " (during \($0))" } ?? "") + "\n", stderr)
        if let running {
            running.record(XCTIssue(type: .assertionFailure, compactDescription: message))
        } else {
            // No XCTest case is running: a Swift Testing test asked, from a task this thread cannot name.
            Issue.record(Comment(rawValue: message))
        }
    }

    static func printSummary() {
        let fresh = locked { state -> [Request] in
            let fresh = Array(state.seen.dropFirst(state.printed))
            state.printed = state.seen.count
            return fresh
        }
        guard !fresh.isEmpty else { return }
        var counts: [String: Int] = [:]
        for entry in fresh { counts["\(entry.test ?? "swift-testing or between tests") -> \(entry)", default: 0] += 1 }
        fputs("[no-live-net] \(fresh.count) live request(s) refused:\n", stderr)
        for (line, count) in counts.sorted(by: { $0.key < $1.key }) { fputs("[no-live-net]   \(count)x \(line)\n", stderr) }
    }
}

final class NoLiveNetProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        NoLiveNet.enforced && NoLiveNet.isLive(request.url)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        NoLiveNet.refused(request)
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

extension URLSessionConfiguration {
    /// After the exchange these names hold the system's implementations, so each calls through to the original.
    @objc(noLiveNet_defaultSessionConfiguration)
    dynamic class func noLiveNet_defaultSessionConfiguration() -> URLSessionConfiguration {
        noLiveNetGuarded(noLiveNet_defaultSessionConfiguration())
    }

    @objc(noLiveNet_ephemeralSessionConfiguration)
    dynamic class func noLiveNet_ephemeralSessionConfiguration() -> URLSessionConfiguration {
        noLiveNetGuarded(noLiveNet_ephemeralSessionConfiguration())
    }

    /// First, ahead of the system's own HTTP loader; a test's stub goes in front of it or replaces the list.
    fileprivate static func noLiveNetGuarded(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.protocolClasses = [NoLiveNetProtocol.self] + (configuration.protocolClasses ?? [])
        return configuration
    }
}
