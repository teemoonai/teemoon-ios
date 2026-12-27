//
//  LiveNetRefusalFixtureTests.swift
//  teemoonTests
//
//   (1.2.2): the refusing protocol answers the GETs its fixture table names (what a near.ai-seeded UI test's app
//  reads from Fixtures/livenet) and still refuses everything else, and a background configuration comes back as a
//  guarded foreground one. XCTest, not Swift Testing: one case at a time, so what the guard collects is this case's.
//

import Foundation
import XCTest
@testable import teemoon

final class LiveNetRefusalFixtureTests: XCTestCase {
    private var dir: URL!
    private let body = Data(#"{"object":"list","data":[{"id":"z-ai/glm-5.3-flash"}]}"#.utf8)

    override func setUpWithError() throws {
        try XCTSkipUnless(NoLiveNet.enforced, "TEEMOON_LIVE=1")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try body.write(to: dir.appendingPathComponent("models.json"))
        try Data(#"{"cloud-api.near.ai/v1/models": "models.json", "completions.near.ai/endpoints": "missing.json"}"#.utf8)
            .write(to: dir.appendingPathComponent("manifest.json"))
    }

    override func tearDown() {
        LiveNetRefusal.fixtures = [:]
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    func testAManifestNamesOnlyFilesThatExist() {
        let table = LiveNetRefusal.loadFixtures(directory: dir)
        XCTAssertEqual(Array(table.keys), ["cloud-api.near.ai/v1/models"], "a missing file must leave its host refused")
        XCTAssertEqual(LiveNetRefusal.loadFixtures(directory: dir.appendingPathComponent("nowhere")), [:])
    }

    func testAFixtureAnswersItsGetAndEverythingElseIsRefused() async throws {
        LiveNetRefusal.fixtures = LiveNetRefusal.loadFixtures(directory: dir)
        let session = URLSession(configuration: .ephemeral)
        let collecting = NoLiveNet.beginCollecting()

        let (data, response) = try await session.data(from: URL(string: "https://cloud-api.near.ai/v1/models?page=1")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, body)
        XCTAssertEqual(NoLiveNet.endCollecting(collecting).map(\.description), [], "a served GET was counted as refused")

        let refusing = NoLiveNet.beginCollecting()
        var post = URLRequest(url: URL(string: "https://cloud-api.near.ai/v1/models")!)
        post.httpMethod = "POST"
        for request in [post, URLRequest(url: URL(string: "https://cloud-api.near.ai/v1/attestation/report")!),
                        URLRequest(url: URL(string: "https://completions.near.ai/endpoints")!)] {
            do {
                _ = try await session.data(for: request)
                XCTFail("\(request.httpMethod ?? "GET") \(request.url!) was answered")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .notConnectedToInternet)
            }
        }
        XCTAssertEqual(NoLiveNet.endCollecting(refusing).map(\.description), [
            "POST https://cloud-api.near.ai/v1/models",
            "GET https://cloud-api.near.ai/v1/attestation/report",
            "GET https://completions.near.ai/endpoints",
        ])
    }

    /// protects: a UI test can have near.ai answer "busy" instead of being refused, and no plain fixture turns into an error.
    func testAFixtureNamedForAStatusAnswersWithIt() async throws {
        try body.write(to: dir.appendingPathComponent("503_report.json"))
        try Data(#"{"cloud-api.near.ai/v1/attestation/report": "503_report.json", "cloud-api.near.ai/v1/models": "models.json"}"#.utf8)
            .write(to: dir.appendingPathComponent("manifest.json"))
        LiveNetRefusal.fixtures = LiveNetRefusal.loadFixtures(directory: dir)
        let session = URLSession(configuration: .ephemeral)
        for (path, status) in [("attestation/report", 503), ("models", 200)] {
            let (_, response) = try await session.data(from: URL(string: "https://cloud-api.near.ai/v1/\(path)")!)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status, path)
        }
    }

    /// protects: http to a public host fails as iOS fails it, so the app's own words for that can be tested, and it is still
    /// refused and counted. An address on the network, https, and a plist that allows http keep "offline".
    func testHTTPToAPublicHostIsRefusedAsTheSystemRefusesIt() async throws {
        let plist: [String: Any] = ["NSAllowsLocalNetworking": true]
        func code(_ url: String, _ settings: [String: Any]?) -> URLError.Code {
            LiveNetRefusal.refusal(of: URL(string: url), transportSecurity: settings).code
        }
        XCTAssertEqual(code("http://example.com:11434/v1/models", plist), .appTransportSecurityRequiresSecureConnection)
        XCTAssertEqual(code("http://example.com/v1/models", nil), .appTransportSecurityRequiresSecureConnection)
        for local in ["http://192.168.1.5:11434/v1", "http://studio.local/v1", "http://studio/v1", "http://[fd00::1]/v1", "https://example.com/v1"] {
            XCTAssertEqual(code(local, plist), .notConnectedToInternet, local)
        }
        XCTAssertEqual(code("http://example.com/v1", ["NSAllowsArbitraryLoads": true]), .notConnectedToInternet)
        let exception: [String: Any] = ["NSExceptionDomains": ["example.com": ["NSExceptionAllowsInsecureHTTPLoads": true]]]
        XCTAssertEqual(code("http://example.com/v1", exception), .notConnectedToInternet)
        XCTAssertEqual(code("http://a.example.com/v1", exception), .appTransportSecurityRequiresSecureConnection)

        let refusing = NoLiveNet.beginCollecting()
        do {
            _ = try await URLSession(configuration: .ephemeral).data(from: URL(string: "http://example.com/v1/models")!)
            XCTFail("http to a public host was answered")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .appTransportSecurityRequiresSecureConnection)
        }
        XCTAssertEqual(NoLiveNet.endCollecting(refusing).count, 1, "refused and not counted")
    }

    /// What the app's install exchanges `background(withIdentifier:)` for: no daemon, the refusing protocol first.
    func testABackgroundConfigurationIsHandedOutGuarded() {
        let configuration = URLSessionConfiguration.liveNetRefusal_background(withIdentifier: "ai.teemoon.local-models")
        XCTAssertNil(configuration.identifier, "still a background configuration: the daemon would make its requests")
        XCTAssertTrue(configuration.protocolClasses?.first == LiveNetRefusalProtocol.self)
    }

    /// DownloadLifecycleUITests need a real background session (it outlives the app); a loopback Hub keeps one,
    /// a live host never does.
    func testBackgroundSessionsStayRealOnlyForALoopbackHub() {
        let key = LiveNetRefusal.localHubEnvironmentKey
        XCTAssertTrue(LiveNetRefusal.keepsBackgroundSessions(environment: [key: "http://127.0.0.1:8765"]))
        XCTAssertTrue(LiveNetRefusal.keepsBackgroundSessions(environment: [key: "http://localhost:8765/hub"]))
        XCTAssertFalse(LiveNetRefusal.keepsBackgroundSessions(environment: [key: "https://huggingface.co"]))
        XCTAssertFalse(LiveNetRefusal.keepsBackgroundSessions(environment: [key: "not a url"]))
        XCTAssertFalse(LiveNetRefusal.keepsBackgroundSessions(environment: [:]))
    }
}
