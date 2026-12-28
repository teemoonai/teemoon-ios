//
//  ProductE2ESupport.swift
//  teemoonUITests
//
//  Shared driver for the product E2E suite. Title chip is `chat.titleBlock`,
//  never the VoiceOver hint. Typing retries until the composer actually holds
//  the text (WireProof's focus flake).
//

import XCTest

enum ProductE2E {
    /// A tap on a freshly presented button can be dropped while its view settles; it is retried until the button
    /// has acted (gone), never once it has, so a retry cannot fire an action twice.
    static func tapUntilGone(_ button: XCUIElement, attempts: Int = 3) {
        for _ in 0..<attempts {
            guard button.exists else { return }
            if button.isHittable { button.tap() }
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: button)
            if XCTWaiter().wait(for: [gone], timeout: 4) == .completed { return }
        }
    }


    /// Mac home as this test process sees it. Not a secret.
    static func runnerHostHome() -> String? {
        let env = ProcessInfo.processInfo.environment
        if let home = env["SIMULATOR_HOST_HOME"], !home.isEmpty { return home }
        if let home = env["HOME"], home.hasPrefix("/Users/"), !home.contains("Containers") {
            return home
        }
        return nil
    }

    /// Filenames under the Mac home, matching `UITestHostSecrets`.
    static func hostKeyFileNames(forPreset raw: String) -> [String] {
        switch raw.lowercased() {
        case "nearai", "near.ai", "near": return [".NEAR_AI_API_KEY", ".nearai_api_key"]
        case "grok", "xai":               return [".XAI_API_KEY", ".xai_api_key"]
        case "fireworks":                 return [".FIREWORKS_API_KEY", ".fireworks_api_key"]
        case "brave", "braveanswers":     return [".BRAVE_ANSWERS_API_KEY"]
        case "grounding", "bravesearch":  return [".BRAVE_API_KEY", ".brave_api_key"]
        default:                          return []
        }
    }

    static func hostKeyFileExists(forPreset preset: String) -> Bool {
        guard let home = runnerHostHome() else { return false }
        return hostKeyFileNames(forPreset: preset).contains {
            FileManager.default.isReadableFile(atPath: (home as NSString).appendingPathComponent($0))
        }
    }

    /// Skip only when this Mac has no host-file key for the preset.
    static func requireHostKey(forPreset preset: String) throws {
        guard hostKeyFileExists(forPreset: preset) else {
            throw XCTSkip("no ~/.…_API_KEY for \(preset) on this Mac")
        }
    }

    /// Skip unless this is a live run (TEEMOON_LIVE=1) and `host` answers HTTPS from this runner. Any HTTP status
    /// counts as an answer: only a transport failure (offline, DNS, refused, timeout) skips, so a live server that
    /// misbehaves still fails its test. Never let reachability alone open the app's network.
    static func requireReachable(_ host: String, timeout: TimeInterval = 8) throws {
        guard isLiveRun else { throw XCTSkip("\(host) is a live host: TEEMOON_LIVE=1 (TEST_RUNNER_TEEMOON_LIVE=1) only") }
        guard let url = URL(string: "https://\(host)/") else { throw XCTSkip("bad host \(host)") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        var failure: Error?
        var answered = false
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, error in
            answered = response != nil
            failure = error
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 2)
        guard answered else {
            throw XCTSkip("live server \(host) unreachable from this runner (\(failure?.localizedDescription ?? "timed out"))")
        }
    }

    /// TEEMOON_LIVE=1 on the runner (TEST_RUNNER_TEEMOON_LIVE=1): the paid run that exists to reach live hosts.
    static var isLiveRun: Bool { ProcessInfo.processInfo.environment["TEEMOON_LIVE"] == "1" }

    /// Simulator-wide tmp the UI-test runner (iOS) can write with FileManager.
    /// Not the app sandbox — `Process`/`simctl` are unavailable in this target.
    static func stagedKeysDirectory() -> URL? {
        guard let home = runnerHostHome() else { return nil }
        let udid = ProcessInfo.processInfo.environment["SIMULATOR_UDID"]
            ?? ProcessInfo.processInfo.environment["TARGET_DEVICE_IDENTIFIER"]
        guard let udid, !udid.isEmpty else { return nil }
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(udid)/data/tmp/teemoon-uitest-keys",
                                    isDirectory: true)
    }

    /// Copy `~/.…_API_KEY` files into simulator tmp so the sandboxed app can
    /// read them. Path only — never the key in env/`ps`.
    @discardableResult
    static func stageHostKeys() -> URL? {
        guard let home = runnerHostHome(), let dest = stagedKeysDirectory() else {
            print("[uitest-runner] no host home / UDID — cannot stage keys")
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        } catch {
            print("[uitest-runner] could not create staged-keys dir: \(error)")
            return nil
        }
        var staged = 0
        let names = [
            ".NEAR_AI_API_KEY", ".nearai_api_key",
            ".XAI_API_KEY", ".xai_api_key",
            ".FIREWORKS_API_KEY", ".fireworks_api_key",
            ".BRAVE_ANSWERS_API_KEY",
            ".BRAVE_API_KEY", ".brave_api_key",
        ]
        for name in names {
            let src = URL(fileURLWithPath: home).appendingPathComponent(name)
            guard FileManager.default.isReadableFile(atPath: src.path) else { continue }
            let dst = dest.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dst)
            do {
                try FileManager.default.copyItem(at: src, to: dst)
                staged += 1
            } catch {
                print("[uitest-runner] could not stage \(name): \(error)")
            }
        }
        print("[uitest-runner] staged \(staged) host-key file(s) at \(dest.path)")
        return staged > 0 ? dest : nil
    }

    /// "+" asks for a review every 5th launch the simulator remembers across runs, and the card covers the toolbar
    /// until it is dismissed. Pinned off (argument domain) for every launch; do not tap it away instead.
    static let noReviewAsk = ["-numberOfVisits", "0", "-numberOfVisitsOfLastRequest", "0"]

    /// The app refuses every live host (LiveNetRefusal, the unit tests' guard) and answers the GETs in
    /// Fixtures/livenet/manifest.json from those files. Left off only on a live run or a `liveBecause:` start.
    static let noLiveNet = ["-teemoonNoLiveNet", "YES"]

    /// The ONE way a UI test starts the app (UITestLaunchHelperTests fails a `.launch()` anywhere else): adds
    /// `-teemoonNoLiveNet YES`, its refusal log and the fixture directory, unless the run is live. `liveBecause` is for
    /// a run that drives a person's own providers on purpose (device check, driver, real-model trace), each opted in
    /// by its own environment flag; never pass it to make a failing test pass.
    static func start(_ app: XCUIApplication, liveBecause reason: String? = nil) {
        if isLiveRun || reason != nil {
            if let reason { print("[uitest-runner] live network kept: \(reason)") }
            app.launchArguments = withoutNoLiveNet(app.launchArguments)
            app.launch()
            return
        }
        if !app.launchArguments.contains(noLiveNet[0]) { app.launchArguments += noLiveNet }
        if app.launchEnvironment[noLiveNetLogKey] == nil, let log = noLiveNetLog() {
            app.launchEnvironment[noLiveNetLogKey] = log.path
            failOnRefusals(log)
        }
        if app.launchEnvironment[noLiveNetFixturesKey] == nil, let fixtures = stageLiveNetFixtures() {
            app.launchEnvironment[noLiveNetFixturesKey] = fixtures.path
        }
        // A real background session for a loopback Hub only; the app checks the host again.
        if let hub = localHub(app.launchEnvironment["UITEST_HUB_BASE_URL"]) {
            app.launchEnvironment[noLiveNetLocalHubKey] = hub
        }
        app.launch()
    }

    /// A test that starts a model download points the app at the runner's loopback Hub
    /// (TEST_RUNNER_UITEST_HUB_BASE_URL; tools/run_download_uitests.sh starts it throttled). Without one it skips off a
    /// live run: the CDN is a live host, the guard refuses it, and the test would pass on a download that never ran.
    /// `key` is UITEST_FAKE_HUB for a test that must finish a download, which needs the real file unthrottled.
    static func useDownloadHub(_ app: XCUIApplication, key: String = "UITEST_HUB_BASE_URL") throws {
        if let hub = localHub(ProcessInfo.processInfo.environment[key]) {
            app.launchEnvironment["UITEST_HUB_BASE_URL"] = hub
            return
        }
        guard isLiveRun else {
            throw XCTSkip("starts a model download: a loopback Hub in TEST_RUNNER_\(key) (tools/run_download_uitests.sh), or TEEMOON_LIVE=1")
        }
    }

    /// Fails the running test, at its teardown, if the app's guard refused it anything: a refused request is a test
    /// that ran without what it was testing. A test that passes its own log asserts on it itself and is not watched.
    private static func failOnRefusals(_ log: URL) {
        guard let test = UITestNetWatch.running else { return }
        test.addTeardownBlock {
            let expected = UITestNetWatch.expectedRefusals
            let refused = (ProductE2E.refusedLiveRequests(log) ?? []).filter { !expected.contains($0) }
            XCTAssertEqual(refused, [], "the app asked live hosts and its guard refused them (log: \(log.path))")
        }
    }

    /// What a saved near.ai key starts: the gateway's and its starting model's direct host's attestation reports. The
    /// fixture table cannot answer them honestly (it serves 200 only, and a real report leads on to NRAS's POST).
    static let nearAIAttestationOnKeySave: Set<String> = [
        "GET https://cloud-api.near.ai/v1/attestation/report",
        "GET https://deepseek-v4-1-flash-1214.completions.near.ai/v1/attestation/report",
    ]

    /// "connect" to `http://example.com/v1`, the address iOS refuses for its http: the one list it asks for.
    static let publicHTTPHostOnConnect: Set<String> = ["GET https://example.com/v1/models"]

    /// The running test's teardown does not fail on these exact refused lines (`METHOD https://host/path`). Exact
    /// lines only, never a host or a prefix; UITestLaunchHelperTests names the tests allowed to call it.
    static func expectRefusals(_ lines: Set<String>) {
        UITestNetWatch.expectedRefusals.formUnion(lines)
    }

    /// Stands in for near.ai's report servers for the running test: the gateway and the own hosts of the models it uses (GLM
    /// 5.2's unless named) answer "503, busy". The app rightly asks both for a report as soon as a near.ai model is the chosen
    /// place, seeded verdict or not. For tests whose verdict is seeded (UITEST_SEED_ATTESTATION) or that read none. Any other
    /// live request, another model's report too, still fails the teardown.
    static func answerNearAIReportsBusy(from modelHosts: [String] = ["glm-5-2"]) {
        for host in ["cloud-api.near.ai"] + modelHosts.map({ "\($0).completions.near.ai" }) {
            UITestNetWatch.extraFixtures["\(host)/v1/attestation/report"] = "503_nearai_report.json"
        }
    }

    /// LiveNetRefusal.localHubEnvironmentKey (the app's; this target does not import it).
    static let noLiveNetLocalHubKey = "TEEMOON_NO_LIVE_NET_LOCAL_HUB"

    /// `raw` when it is a Hub on this machine (127.x, localhost, ::1); nil for anything else.
    static func localHub(_ raw: String?) -> String? {
        guard let raw, let host = URL(string: raw)?.host?.lowercased() else { return nil }
        let loopback = host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host.hasPrefix("127.")
        return loopback ? raw : nil
    }

    private static func withoutNoLiveNet(_ arguments: [String]) -> [String] {
        guard let at = arguments.firstIndex(of: noLiveNet[0]) else { return arguments }
        var out = arguments
        out.removeSubrange(at..<min(at + 2, out.count))
        return out
    }

    /// LiveNetRefusal.fixturesEnvironmentKey (the app's; this target does not import it).
    static let noLiveNetFixturesKey = "TEEMOON_NO_LIVE_NET_FIXTURES"

    /// Fixtures/livenet copied into simulator tmp, where the app can read it; nil off the simulator (refused instead).
    static func stageLiveNetFixtures(file: String = #filePath) -> URL? {
        guard let keys = stagedKeysDirectory() else { return nil }
        let source = URL(fileURLWithPath: file).deletingLastPathComponent().appendingPathComponent("Fixtures/livenet")
        let dest = keys.deletingLastPathComponent().appendingPathComponent("teemoon-uitest-livenet", isDirectory: true)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: dest)
            if !UITestNetWatch.extraFixtures.isEmpty {
                let manifest = dest.appendingPathComponent("manifest.json")
                let table = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: manifest))
                try JSONEncoder().encode(table.merging(UITestNetWatch.extraFixtures) { $1 }).write(to: manifest)
            }
        } catch {
            print("[uitest-runner] could not stage live-net fixtures: \(error)")
            return nil
        }
        return dest
    }

    /// Where the app writes what it refused, readable by the runner; nil off the simulator.
    static func noLiveNetLog() -> URL? {
        guard let keys = stagedKeysDirectory() else { return nil }
        let dir = keys.deletingLastPathComponent().appendingPathComponent("teemoon-uitest-netlog", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(UUID().uuidString + ".log")
    }

    /// The live hosts a launch's app asked, read from its log; nil when the guard never said it was installed.
    /// Only `METHOD scheme://…` lines (LiveNetRefusal.logLine): the guard's status lines are not requests.
    static func refusedLiveRequests(_ log: URL) -> [String]? {
        guardLog(log)?.filter { $0.range(of: #"^[A-Z]+ [a-z][a-z0-9+.-]*://"#, options: .regularExpression) != nil }
    }

    /// What the app answered from Fixtures/livenet ("GET https://host/path"); nil when the guard was not installed.
    static func servedFixtures(_ log: URL) -> [String]? {
        guardLog(log)?.filter { $0.hasPrefix("served ") }.map { String($0.dropFirst("served ".count)) }
    }

    /// The probe's outcomes ("<kind>: refused" or "<kind>: reached …"), sorted; nil when the guard was not installed.
    static func probeOutcomes(_ log: URL) -> [String]? {
        guardLog(log)?.filter { $0.hasPrefix("probe ") }.map { String($0.dropFirst("probe ".count)) }.sorted()
    }

    private static func guardLog(_ log: URL) -> [String]? {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.first == "installed" else { return nil }
        return Array(lines.dropFirst())
    }

    /// A near.ai launch loads the LIVE audits index, and a record in its everyday period brings up the chat's one-time
    /// incident sheet over the chat, on a fresh simulator only. Every record in the committed copy is marked seen
    /// (argument domain, IncidentSheetSeen's key) on every launch; a new upstream record shows `incidentSheetNote`.
    static func incidentSheetsSeen(file: String = #filePath) throws -> [String] {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoonTests/Fixtures/audits_index_incidents_39eed56.json")
        let index = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let records = index?["incidents"] as? [String: [String: Any]] ?? [:]
        return records.keys.sorted().flatMap { page -> [String] in
            let record = records[page] ?? [:]
            let window = record["window"] as? [String: Any] ?? [:]
            let parts = [page, record["status"] as? String ?? "",
                         window["from"] as? String ?? "", window["to"] as? String ?? ""]
            return ["-incidentSheetSeen." + parts.joined(separator: "|"), "YES"]
        }
    }

    /// Empty unless the incident sheet is up; then names it. Append to any "covered" / "did not open" message.
    static func incidentSheetNote(_ app: XCUIApplication) -> String {
        guard app.state == .runningForeground else { return "" }
        guard app.descendants(matching: .any)["incidentSheet"].firstMatch.exists else { return "" }
        let title = app.descendants(matching: .any)["incidentSheet.title"].firstMatch
        return " — the near.ai INCIDENT SHEET is up (\(title.exists ? title.label : "no title")): the live audits index"
            + " has a record teemoonTests/Fixtures/audits_index_incidents_39eed56.json does not carry; refresh that fixture"
    }

    /// Run after every test of a suite that launches through `launch`: the sheet must never be what a test met.
    static func assertNoIncidentSheet(_ app: XCUIApplication = XCUIApplication(),
                                      file: StaticString = #filePath, line: UInt = #line) {
        let note = incidentSheetNote(app)
        XCTAssertTrue(note.isEmpty, "incident sheet over the test\(note)", file: file, line: line)
    }

    static func launch(
        arguments: [String] = ["--uitesting"],
        environment: [String: String] = [:]
    ) -> XCUIApplication {
        var env = environment
        // `TEST_RUNNER_UITEST_NO_HOST_KEYS=1` on xcodebuild: the app sees no
        // host key files, as on the GitHub runner. Forwarded, and no keys
        // are staged into the container either.
        // Host keys spend real money: staged and read only with TEEMOON_LIVE=1 (TEST_RUNNER_TEEMOON_LIVE=1).
        let runnerEnv = ProcessInfo.processInfo.environment
        let live = runnerEnv["TEEMOON_LIVE"] == "1"
        let noHostKeys = !live || runnerEnv["UITEST_NO_HOST_KEYS"] == "1"
        if noHostKeys { env["UITEST_NO_HOST_KEYS"] = "1" }
        if live { env["TEEMOON_LIVE"] = "1" }
        // Path only — never the key. `SIMULATOR_*` can be stripped from
        // launchEnvironment; `TEEMOON_HOST_HOME` is ours.
        if !noHostKeys, let home = runnerHostHome() {
            if env["SIMULATOR_HOST_HOME"] == nil { env["SIMULATOR_HOST_HOME"] = home }
            if env["TEEMOON_HOST_HOME"] == nil { env["TEEMOON_HOST_HOME"] = home }
        }
        if !noHostKeys, let staged = stageHostKeys() {
            env["TEEMOON_STAGED_KEYS"] = staged.path
        }
        let seen: [String]
        do { seen = try incidentSheetsSeen() } catch {
            XCTFail("the committed audits fixture did not read, so the incident sheet is not marked seen: \(error)")
            seen = []
        }
        XCTAssertFalse(seen.isEmpty, "the committed audits fixture has no incident record to mark seen")
        let app = XCUIApplication()
        app.launchArguments = arguments + noReviewAsk + seen
        app.launchEnvironment = env
        start(app)
        return app
    }

    /// LiveNetRefusal.logEnvironmentKey (the app's; this target does not import it).
    static let noLiveNetLogKey = "TEEMOON_NO_LIVE_NET_LOG"

    static func launchNearAI(model: String = "z-ai/glm-5.3-flash",
                             developerMode: Bool = false) -> XCUIApplication {
        var env = ["UITEST_SEED_NEARAI_MODEL": model]
        if developerMode { env["UITEST_DEVELOPER_MODE"] = "1" }
        return launch(environment: env)
    }

    /// near.ai plus the Brave Search key, so `web_search` actually runs.
    static func launchNearAIGrounded(model: String = "z-ai/glm-5.3-flash") -> XCUIApplication {
        launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": model,
            "UITEST_SEED_GROUNDING": "1",
        ])
    }

    static func launchPreset(_ preset: String, model: String? = nil, grounding: Bool = false,
                             developerMode: Bool = false) -> XCUIApplication {
        var env = ["UITEST_SEED_PRESET": preset]
        if let model { env["UITEST_SEED_MODEL"] = model }
        if grounding { env["UITEST_SEED_GROUNDING"] = "1" }
        if developerMode { env["UITEST_DEVELOPER_MODE"] = "1" }
        return launch(environment: env)
    }

    static func launchOllama(
        endpoint: String = ProcessInfo.processInfo.environment["TEEMOON_OLLAMA_ENDPOINT"] ?? "https://ringzero.tailnet-name.ts.net:11434/v1",
        model: String = "gemma4:e4b",
        grounding: Bool = false
    ) -> XCUIApplication {
        var env = [
            "UITEST_SEED_LOCAL_ENDPOINT": endpoint,
            "UITEST_SEED_LOCAL_MODEL": model,
        ]
        if grounding { env["UITEST_SEED_GROUNDING"] = "1" }
        return launch(environment: env)
    }

    /// Soft-degrade send gate: tap through so a live completion still goes out.
    static func confirmSendIfAsked(_ app: XCUIApplication) {
        let alert = app.alerts.firstMatch
        guard alert.waitForExistence(timeout: 3) else { return }
        for title in ["send without encryption", "send anyway"] {
            let button = alert.buttons[title]
            if button.exists { button.tap(); return }
        }
    }

    static func sendLive(_ app: XCUIApplication, _ text: String, settle: TimeInterval = 120,
                         test: XCTestCase,
                         file: StaticString = #filePath, line: UInt = #line) throws {
        typeIntoComposer(app, text, file: file, line: line)
        send(app, file: file, line: line)
        confirmSendIfAsked(app)
        let sent = elementContaining(app, text)
        if !sent.waitForExistence(timeout: 20) {
            attachScreenshot(app, name: "live-send-never-landed", to: test)
            XCTFail("prompt never landed: \(text)", file: file, line: line)
            return
        }
        XCTAssertTrue(waitUntilSettled(app, timeout: settle),
                      "live turn did not settle", file: file, line: line)
        let error = app.descendants(matching: .any)["chat.error"].firstMatch
        if error.exists {
            let hay = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ").lowercased()
            if hay.contains("http ") || hay.contains("401") || hay.contains("unauthorized")
                || hay.contains("422") || hay.contains("field required") {
                XCTFail("live turn ended on the error card: \(hay)", file: file, line: line)
            }
        }
    }

    /// 401 / missing key — skip, don't fail. The host-file inject should have
    /// filled an empty Keychain slot; this is the remaining honest miss.
    /// Wait until the title is no longer "verifying" so a live send is not
    /// racing the first attestation fetch.
    static func waitUntilNotVerifying(_ app: XCUIApplication, timeout: TimeInterval = 40) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let label = folded(titleLabel(app))
            if !label.contains("verifying") { return }
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    /// Live send must go out sealed. Wait for the verified caption.
    @discardableResult
    static func waitUntilVerified(_ app: XCUIApplication, timeout: TimeInterval = 60) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if titleLooksVerified(app) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return titleLooksVerified(app)
    }

    static func skipIfUnauthorized(_ app: XCUIApplication, timeout: TimeInterval = 8) throws {
        let auth = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                                  "401", "unauthorized", "api key"))
            .firstMatch
        if auth.waitForExistence(timeout: timeout) {
            throw XCTSkip("provider rejected the request (\(auth.label)) — no usable key in this simulator")
        }
    }

    /// Local provider pointed at the in-process fake SSE server.
    static func launchLocal(
        server: EmbeddedFakeSSEServer,
        model: String = "fake-model",
        extraEnv: [String: String] = [:]
    ) -> XCUIApplication {
        var env: [String: String] = [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
            "UITEST_SEED_LOCAL_MODEL": model,
        ]
        extraEnv.forEach { env[$0] = $1 }
        return launch(environment: env)
    }

    /// The send gate's question, an alert or an action sheet: a bare `app.alerts` check would miss a sheet and
    /// a "no alert" assertion would then pass whatever is on screen.
    static func sendGateDialog(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d",
                                  XCUIElement.ElementType.alert.rawValue, XCUIElement.ElementType.sheet.rawValue))
            .firstMatch
    }

    static func composer(_ app: XCUIApplication) -> XCUIElement {
        app.composer
    }

    static func titleBlock(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["chat.titleBlock"].firstMatch
    }

    static func titleLabel(_ app: XCUIApplication) -> String {
        let block = titleBlock(app)
        guard block.waitForExistence(timeout: 10) else { return "" }
        return block.label
    }

    /// Waits on the title block's own label, never a fixed sleep: the label changes when the launch seed lands and
    /// when a generated title arrives.
    @discardableResult
    static func waitForTitle(_ app: XCUIApplication, containing fragment: String, timeout: TimeInterval = 20) -> Bool {
        let block = titleBlock(app)
        guard block.waitForExistence(timeout: timeout) else { return false }
        let has = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS[c] %@", fragment), object: block)
        return XCTWaiter().wait(for: [has], timeout: timeout) == .completed
    }

    /// Type into the composer and confirm the characters landed (focus flake).
    static func typeIntoComposer(_ app: XCUIApplication, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = composer(app)
        XCTAssertTrue(field.waitForExistence(timeout: 15), "composer not found", file: file, line: line)
        // typeText on an unfocused field fails the test outright, so the retry below never ran: a tap while a sheet
        // is still going away lands on the sheet. Tap until the composer holds the keyboard, then type.
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        func takeFocus() -> Bool {
            for _ in 0..<4 {
                if focused.evaluate(with: field) { return true }
                field.tap()
                let took = XCTNSPredicateExpectation(predicate: focused, object: field)
                if XCTWaiter().wait(for: [took], timeout: 2) == .completed { return true }
            }
            return false
        }
        var typed = false
        for _ in 0..<3 where !typed {
            guard takeFocus() else {
                XCTFail("the composer never took the keyboard after four taps (hittable=\(field.isHittable))"
                        + incidentSheetNote(app), file: file, line: line)
                return
            }
            field.typeText(text)
            for _ in 0..<10 {
                let value = (field.value as? String) ?? field.label
                if value.contains(text) { typed = true; break }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        XCTAssertTrue(typed, "prompt never landed in the composer (value=\(field.value ?? "nil"))", file: file, line: line)
    }

    static func send(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons["chat.send"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "send button not found", file: file, line: line)
        XCTAssertTrue(button.isEnabled, "send is disabled", file: file, line: line)
        button.tap()
    }

    /// Wait until generation has finished (`chat.stop` is gone).
    @discardableResult
    static func waitUntilSettled(_ app: XCUIApplication, timeout: TimeInterval = 30) -> Bool {
        app.buttons["chat.stop"].waitForNonExistence(timeout: timeout)
    }

    static func sendAndWait(_ app: XCUIApplication, _ text: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        typeIntoComposer(app, text, file: file, line: line)
        send(app, file: file, line: line)
        let sent = app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 15),
                      "prompt never appeared in the transcript: \(text)", file: file, line: line)
        XCTAssertTrue(waitUntilSettled(app, timeout: timeout),
                      "generation did not settle", file: file, line: line)
    }

    static func elementContaining(_ app: XCUIApplication, _ fragment: String) -> XCUIElement {
        // `matching` on the element's own label. `containing` matches ancestors
        // (including the application), so firstMatch would exist before the reply.
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", fragment))
            .firstMatch
    }

    static func whereChip(_ app: XCUIApplication) -> XCUIElement {
        // SwiftUI duplicates the identifier on a parent and a child; only
        // the inner one carries the spoken label.
        let matches = app.descendants(matching: .any).matching(identifier: "chat.whereChip")
        let n = matches.count
        for i in 0..<n {
            let el = matches.element(boundBy: i)
            if !el.label.isEmpty { return el }
        }
        return matches.firstMatch
    }

    static func titleLooksMismatched(_ app: XCUIApplication) -> Bool {
        folded(titleLabel(app)).contains("didnt check out")
    }

    static func titleLooksBlocked(_ app: XCUIApplication) -> Bool {
        folded(titleLabel(app)).contains("sending blocked")
    }

    /// "not end-to-end encrypted" contains "end-to-end encrypted".
    static func titleLooksVerified(_ app: XCUIApplication) -> Bool {
        let label = folded(titleLabel(app))
        return label.contains("endtoend encrypted") && !label.contains("not endtoend encrypted")
    }

    /// Strip punctuation so "didn't" / "didn’t" / em-dash variants compare.
    static func folded(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
    }

    static func attachScreenshot(_ app: XCUIApplication, name: String, to test: XCTestCase) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        test.add(shot)
    }

    static func openSettings(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let gear = app.buttons["chat.settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 10), "settings gear missing", file: file, line: line)
        gear.tap()
        XCTAssertTrue(app.navigationBars["settings"].waitForExistence(timeout: 5),
                      "settings did not open", file: file, line: line)
    }

    static func dismissSettings(_ app: XCUIApplication) {
        let close = app.buttons["settings.close"]
        if close.waitForExistence(timeout: 3) {
            close.tap()
        } else {
            app.swipeDown(velocity: .fast)
        }
        // gone, not going: the next tap otherwise lands on the sheet as it slides away
        _ = app.navigationBars["settings"].waitForNonExistence(timeout: 5)
    }

    static func openChats(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let chats = app.buttons["list.bullet"].firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 10), "chats button missing", file: file, line: line)
        // A tap on a covered button lands nowhere and reads as "did not open"; name the cover instead.
        let uncovered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: chats)
        XCTAssertEqual(XCTWaiter().wait(for: [uncovered], timeout: 5), .completed,
                       "chats button is covered\(incidentSheetNote(app)): \(app.debugDescription)", file: file, line: line)
        chats.tap()
        XCTAssertTrue(app.navigationBars["chats"].waitForExistence(timeout: 5),
                      "chats list did not open", file: file, line: line)
    }

    static func requireGroundingKey() throws {
        try requireHostKey(forPreset: "grounding")
    }

    /// Visible transcript must not leak tool markup the user is not meant to see.
    static func assertNoToolMarkup(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let hay = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        for leak in ["<tool_call>", "</tool_call>", "```tool_code", "tool_call_id",
                     "<｜DSML｜tool_calls>", "functions.web_search"] {
            XCTAssertFalse(hay.contains(leak), "tool markup leaked into the transcript: \(leak)",
                           file: file, line: line)
        }
    }

    static func sourcesChip(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["chat.sourcesChip"].firstMatch
    }

    static func webSearchOffer(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["chat.webSearchOffer"].firstMatch
    }

    /// A completed grounded turn: the stacked sources chip, or a "N sources" label.
    static func sourcesAppeared(_ app: XCUIApplication, timeout: TimeInterval = 8) -> Bool {
        if sourcesChip(app).waitForExistence(timeout: timeout) { return true }
        return elementContaining(app, "source").waitForExistence(timeout: 2)
    }

    static func activityChip(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["chat.activityChip"].firstMatch
    }

    static func debugCard(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["chat.debugCard"].firstMatch
    }

    /// The thinking chip must sit on the leading edge, not in the middle of
    /// the full-width streaming host.
    static func assertChipIsLeading(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let chip = activityChip(app)
        XCTAssertTrue(chip.waitForExistence(timeout: 8),
                      "thinking chip never appeared", file: file, line: line)
        // The chip changes host (pending row, then the streaming view) as the request starts and leaves when text
        // lands; a bare `.frame` between those re-resolves to nothing and fails the test. Read one snapshot.
        var frame: CGRect?
        let deadline = Date().addingTimeInterval(3)
        while frame == nil, Date() < deadline {
            if let f = try? chip.snapshot().frame, !f.isEmpty { frame = f } else { Thread.sleep(forTimeInterval: 0.1) }
        }
        guard let frame else {
            XCTFail("thinking chip left before its frame could be read", file: file, line: line)
            return
        }
        let window = app.windows.firstMatch.frame
        // By its edge and width, not its middle: the text names the place it waits for, as long as that is.
        XCTAssertLessThan(frame.width, window.width * 0.75,
                          "thinking chip should be as wide as its text, frame=\(frame)",
                          file: file, line: line)
        XCTAssertLessThan(frame.minX, 48,
                          "thinking chip leading edge should be near the left, minX=\(frame.minX)",
                          file: file, line: line)
    }

    @discardableResult
    static func waitForDebugCardOnScreen(_ app: XCUIApplication, timeout: TimeInterval = 12) -> Bool {
        let card = debugCard(app)
        guard card.waitForExistence(timeout: timeout) else { return false }
        let window = app.windows.firstMatch
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            let f = card.frame
            if f.height > 0, f.minY < window.frame.maxY, f.maxY > window.frame.minY {
                return true
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }
}

/// The UI-test bundle's principal class (INFOPLIST_KEY_NSPrincipalClass): knows which test is running, so a launch can
/// hang its refusal check on that test's teardown.
@objc(UITestNetWatch)
final class UITestNetWatch: NSObject, XCTestObservation {
    nonisolated(unsafe) static var running: XCTestCase?

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    /// ProductE2E.expectRefusals; cleared per test.
    nonisolated(unsafe) static var expectedRefusals: Set<String> = []

    /// ProductE2E.answerNearAIReportsBusy: "host/path" to its file, beside the manifest's own; cleared per test.
    nonisolated(unsafe) static var extraFixtures: [String: String] = [:]

    func testCaseWillStart(_ testCase: XCTestCase) { Self.running = testCase; Self.expectedRefusals = []; Self.extraFixtures = [:] }
    func testCaseDidFinish(_ testCase: XCTestCase) { Self.running = nil; Self.expectedRefusals = []; Self.extraFixtures = [:] }
}
