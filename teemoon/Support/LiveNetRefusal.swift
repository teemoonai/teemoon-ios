//
//  LiveNetRefusal.swift
//  teemoon
//

#if DEBUG
import Foundation
import ObjectiveC

/// Refuses every http(s)/ws(s) request to a host that is not this machine, before a socket opens; the caller sees
/// "not connected to the internet", or for http to a public host iOS's own refusal of it. A GET the fixture table names
/// is answered from its file instead. One
/// implementation for both test processes: the unit-test bundle installs it (NoLiveNetGuard) and the app installs it
/// when a UI test launches it with `-teemoonNoLiveNet YES`. Debug builds only: never move this out of `#if DEBUG`.
enum LiveNetRefusal {
    static let launchArgument = "teemoonNoLiveNet"
    /// A file the app appends each refused request to, one line each, for the UI test that launched it.
    static let logEnvironmentKey = "TEEMOON_NO_LIVE_NET_LOG"
    /// A directory holding `manifest.json` (`"host/path": "file"`) and the files it names; the UI test stages it.
    static let fixturesEnvironmentKey = "TEEMOON_NO_LIVE_NET_FIXTURES"
    /// A live URL the app asks once through each kind of session it makes, logging what came back (AppAsksNoLiveHostUITests).
    static let probeEnvironmentKey = "TEEMOON_NO_LIVE_NET_PROBE"
    /// A loopback Hub the launch downloads models from (DownloadLifecycleUITests' fake Hub).
    static let localHubEnvironmentKey = "TEEMOON_NO_LIVE_NET_LOCAL_HUB"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var onRefused: @Sendable (URLRequest) -> Void = { _ in }
    nonisolated(unsafe) private static var enforcedFlag = true
    nonisolated(unsafe) private static var fixtureTable: [String: URL] = [:]
    nonisolated(unsafe) private static var onServed: @Sendable (URLRequest) -> Void = { _ in }

    /// Off for paid live runs (TEEMOON_LIVE=1, the unit bundle's NoLiveNet.enforced).
    static var enforced: Bool {
        get { lock.withLock { enforcedFlag } }
        set { lock.withLock { enforcedFlag = newValue } }
    }

    /// `"host/path"` (host lowercased, no query) to the file that answers a GET for it.
    static var fixtures: [String: URL] {
        get { lock.withLock { fixtureTable } }
        set { lock.withLock { fixtureTable = newValue } }
    }

    /// First call wins; later calls change nothing and return false. `backgroundSessions`: a background session's
    /// transfers run in a system daemon that never asks this process's protocols, so the app hands out a guarded
    /// foreground configuration in its place (the unit bundle never builds one: its tests stub their own).
    @discardableResult
    static func install(backgroundSessions: Bool = false,
                        onServed served: @escaping @Sendable (URLRequest) -> Void = { _ in },
                        onRefused hook: @escaping @Sendable (URLRequest) -> Void) -> Bool {
        let first = lock.withLock { () -> Bool in
            guard !installed else { return false }
            installed = true
            onRefused = hook
            onServed = served
            return true
        }
        guard first else { return false }
        URLProtocol.registerClass(LiveNetRefusalProtocol.self)
        swizzle("defaultSessionConfiguration", with: "liveNetRefusal_defaultSessionConfiguration")
        swizzle("ephemeralSessionConfiguration", with: "liveNetRefusal_ephemeralSessionConfiguration")
        if backgroundSessions {
            swizzle("backgroundSessionConfigurationWithIdentifier:",
                    with: "liveNetRefusal_backgroundSessionConfigurationWithIdentifier:")
        }
        return true
    }

    static var isInstalled: Bool { lock.withLock { installed } }

    /// App launch: installs when the UI test asked (a live run does not ask), writing refusals to stderr and to the
    /// test's log file.
    static func installForUITestIfAsked(defaults: UserDefaults = .standard,
                                        environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard defaults.bool(forKey: launchArgument) else { return }
        let log = environment[logEnvironmentKey].map(URL.init(fileURLWithPath:))
        if let dir = environment[fixturesEnvironmentKey] {
            fixtures = loadFixtures(directory: URL(fileURLWithPath: dir, isDirectory: true))
        }
        let keepsBackground = keepsBackgroundSessions(environment: environment)
        if let log { append("installed", to: log) }
        if keepsBackground, let log { append("background sessions kept for the loopback hub", to: log) }
        install(backgroundSessions: !keepsBackground, onServed: { request in
            if let log { append("served " + logLine(request), to: log) }
        }, onRefused: { request in
            let line = logLine(request)
            fputs("[no-live-net] the app asked a live host: \(line)\n", stderr)
            if let log { append(line, to: log) }
        })
    }

    /// Background sessions stay real only for a launch that declared a loopback Hub: the model downloader is the
    /// app's one background session, and its URLs then come from that Hub. Never keep them for a live host.
    static func keepsBackgroundSessions(environment: [String: String]) -> Bool {
        guard let raw = environment[localHubEnvironmentKey], let url = URL(string: raw), url.host != nil else { return false }
        return !isLive(url)
    }

    /// Refused lines are bare `METHOD https://host/path`; served ones start with "served ".
    static func logLine(_ request: URLRequest) -> String {
        "\(request.httpMethod ?? "GET") https://\(request.url?.host ?? "?")\(request.url?.path ?? "")"
    }

    /// The fixture directory's table; an unreadable manifest or a missing file names nothing (refused, not served).
    static func loadFixtures(directory: URL) -> [String: URL] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let names = try? JSONDecoder().decode([String: String].self, from: data) else {
            fputs("[no-live-net] no fixture manifest in \(directory.path): every live host is refused\n", stderr)
            return [:]
        }
        var table: [String: URL] = [:]
        for (key, name) in names {
            let file = directory.appendingPathComponent(name)
            guard FileManager.default.isReadableFile(atPath: file.path) else { continue }
            table[key.lowercased()] = file
        }
        return table
    }

    /// A GET whose `host/path` the table names; never a POST, whatever its path.
    static func fixture(for request: URLRequest) -> URL? {
        guard (request.httpMethod ?? "GET").uppercased() == "GET",
              let url = request.url, let host = url.host?.lowercased() else { return nil }
        let table = fixtures
        guard !table.isEmpty else { return nil }
        var path = url.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return table[host + path]
    }

    /// The status a fixture answers with: 200, or the one its file name starts with ("503_nearai_report.json").
    static func status(of file: URL) -> Int {
        let name = file.lastPathComponent
        guard name.dropFirst(3).first == "_", let status = Int(name.prefix(3)), (200...599).contains(status) else { return 200 }
        return status
    }

    /// One request to `TEEMOON_NO_LIVE_NET_PROBE` through the shared session, a `.default`, an `.ephemeral` and a
    /// background download session, each logged as `probe <kind>: refused` or `probe <kind>: reached <what>`.
    static func probeIfAsked(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let raw = environment[probeEnvironmentKey], let url = URL(string: raw),
              let log = environment[logEnvironmentKey].map(URL.init(fileURLWithPath:)) else { return }
        let report: @Sendable (String, Error?, URLResponse?) -> Void = { kind, error, response in
            let outcome: String
            if let error = error as? URLError, error.code == .notConnectedToInternet {
                outcome = "refused"
            } else if let status = (response as? HTTPURLResponse)?.statusCode {
                outcome = "reached \(status)"
            } else {
                outcome = "reached \(error.map { "\($0)" } ?? "no response")"
            }
            append("probe \(kind): \(outcome)", to: log)
        }
        let sessions: [(String, URLSession)] = [
            ("shared", URLSession.shared),
            ("default", URLSession(configuration: .default)),
            ("ephemeral", URLSession(configuration: .ephemeral)),
        ]
        for (kind, session) in sessions {
            session.dataTask(with: url) { _, response, error in report(kind, error, response) }.resume()
        }
        let probe = BackgroundProbe(report: report)
        let background = URLSession(configuration: .background(withIdentifier: "ai.teemoon.no-live-net-probe"),
                                    delegate: probe, delegateQueue: nil)
        background.downloadTask(with: url).resume()
    }

    /// A background session takes no completion handler: its outcome comes through the delegate.
    private final class BackgroundProbe: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let report: @Sendable (String, Error?, URLResponse?) -> Void
        init(report: @escaping @Sendable (String, Error?, URLResponse?) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            report("background", error, task.response)
            session.finishTasksAndInvalidate()
        }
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

    /// What a refused request fails with. http to a public host never leaves an app whose Info.plist does not allow it: iOS refuses
    /// it first, with its own error, which this protocol would otherwise hide (it is asked before the system's loader). Read from
    /// the app's own Info.plist, so a plist that opened http would show here too. Nothing is let through either way.
    static func refusal(of url: URL?, transportSecurity: [String: Any]?) -> URLError {
        URLError(systemRefusesHTTP(url, transportSecurity) ? .appTransportSecurityRequiresSecureConnection : .notConnectedToInternet)
    }

    private static func systemRefusesHTTP(_ url: URL?, _ settings: [String: Any]?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "ws",
              let host = url.host?.lowercased(), settings?["NSAllowsArbitraryLoads"] as? Bool != true else { return false }
        // Local networking (NSAllowsLocalNetworking): an address, a bare name, .local. Left "offline", as before.
        if host.contains(":") || !host.contains(".") || host.hasSuffix(".local")
            || host.split(separator: ".").allSatisfy({ UInt8($0) != nil }) { return false }
        let exceptions = settings?["NSExceptionDomains"] as? [String: [String: Any]] ?? [:]
        return !exceptions.contains { domain, rule in
            rule["NSExceptionAllowsInsecureHTTPLoads"] as? Bool == true
                && (host == domain.lowercased() || rule["NSIncludesSubdomains"] as? Bool == true && host.hasSuffix("." + domain.lowercased()))
        }
    }

    fileprivate static func refused(_ request: URLRequest) {
        let hook = lock.withLock { onRefused }
        hook(request)
    }

    fileprivate static func served(_ request: URLRequest) {
        let hook = lock.withLock { onServed }
        hook(request)
    }

    private static func append(_ line: String, to url: URL) {
        lock.withLock {
            let data = Data((line + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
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
}

final class LiveNetRefusalProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        LiveNetRefusal.enforced && LiveNetRefusal.isLive(request.url)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let file = LiveNetRefusal.fixture(for: request), let data = try? Data(contentsOf: file),
           let url = request.url,
           let response = HTTPURLResponse(url: url, statusCode: LiveNetRefusal.status(of: file), httpVersion: "HTTP/1.1",
                                          headerFields: ["Content-Type": "application/json"]) {
            LiveNetRefusal.served(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        LiveNetRefusal.refused(request)
        client?.urlProtocol(self, didFailWithError: LiveNetRefusal.refusal(
            of: request.url, transportSecurity: Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]))
    }

    override func stopLoading() {}
}

extension URLSessionConfiguration {
    /// After the exchange these names hold the system's implementations, so each calls through to the original.
    @objc(liveNetRefusal_defaultSessionConfiguration)
    dynamic class func liveNetRefusal_defaultSessionConfiguration() -> URLSessionConfiguration {
        liveNetRefusalGuarded(liveNetRefusal_defaultSessionConfiguration())
    }

    @objc(liveNetRefusal_ephemeralSessionConfiguration)
    dynamic class func liveNetRefusal_ephemeralSessionConfiguration() -> URLSessionConfiguration {
        liveNetRefusalGuarded(liveNetRefusal_ephemeralSessionConfiguration())
    }

    /// Not a background configuration: the daemon would make the request where no protocol of ours can see it.
    @objc(liveNetRefusal_backgroundSessionConfigurationWithIdentifier:)
    dynamic class func liveNetRefusal_background(withIdentifier identifier: String) -> URLSessionConfiguration {
        fputs("[no-live-net] background session \(identifier) runs in the foreground, guarded\n", stderr)
        return .ephemeral
    }

    /// First, ahead of the system's own HTTP loader; a test's stub goes in front of it or replaces the list.
    fileprivate static func liveNetRefusalGuarded(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.protocolClasses = [LiveNetRefusalProtocol.self] + (configuration.protocolClasses ?? [])
        return configuration
    }
}
#endif
