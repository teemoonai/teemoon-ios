//
//  AppAsksNoLiveHostUITests.swift
//  teemoonUITests
//
//  protects: (1.2.2), the app-process half of HostedSessionAsksNoLiveHostTests. A UI test's app used to reach
//  live hosts freely: the unit tests' refusal lived only in the test bundle. ProductE2E.launch now passes
//  `-teemoonNoLiveNet YES`, the app installs the same refusing URLProtocol (LiveNetRefusal) and writes what it
//  refused to a log the runner reads. Red before: no "installed" line, because the app had no guard.
//
//   again (1.2.2): a near.ai-seeded launch still skipped the argument, every UI test that built its own
//  XCUIApplication skipped it too, and a background session (LocalModelDownloadSession) is made by a daemon that never
//  asks the app's protocols: one UI run reached near.ai, Fireworks and GitHub raw and pulled 2.4 GB from Hugging Face.
//  Every launch now goes through ProductE2E.start (UITestLaunchHelperTests holds that), near.ai's directory and model
//  list come from Fixtures/livenet, and a background configuration is handed out as a guarded foreground one.
//  Red before: testEverySessionKindIsRefusedALiveHost found no probe at all (and its background download reached
//  Hugging Face once the probe alone was added); testANearAILaunchIsGuarded found no "installed" line.
//

import XCTest

final class AppAsksNoLiveHostUITests: XCTestCase {
    private var server: EmbeddedFakeSSEServer!

    override func setUpWithError() throws {
        try XCTSkipIf(ProductE2E.isLiveRun, "a live run keeps the app's network on purpose")
        continueAfterFailure = false
        server = try EmbeddedFakeSSEServer(lines: 1, delay: 0.005)
    }

    override func tearDown() {
        server?.stop()
        server = nil
    }

    /// A chat on a loopback server, sent and answered, then the where sheet: nothing in it needs a live host.
    func testALocalChatAsksNoLiveHost() throws {
        guard let log = ProductE2E.noLiveNetLog() else { throw XCTSkip("no simulator-wide tmp to share a log through") }
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model",
            ProductE2E.noLiveNetLogKey: log.path,
        ])
        defer { try? FileManager.default.removeItem(at: log) }
        ProductE2E.sendAndWait(app, "no live host")
        ProductE2E.whereChip(app).tap()
        Thread.sleep(forTimeInterval: 2)
        let refused = try XCTUnwrap(ProductE2E.refusedLiveRequests(log),
                                    "the app process has no live-host guard (no \"installed\" line in its log)")
        XCTAssertEqual(refused, [], "the app asked live hosts")
    }

    /// The probe asks one live URL through URLSession.shared, a `.default`, an `.ephemeral` and a background download
    /// session; the app must be refused every one before a socket opens.
    func testEverySessionKindIsRefusedALiveHost() throws {
        guard let log = ProductE2E.noLiveNetLog() else { throw XCTSkip("no simulator-wide tmp to share a log through") }
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_LOCAL_ENDPOINT": server.baseURL, "UITEST_SEED_LOCAL_MODEL": "fake-model",
            ProductE2E.noLiveNetLogKey: log.path,
            "TEEMOON_NO_LIVE_NET_PROBE": "https://huggingface.co/robots.txt",
        ])
        defer { try? FileManager.default.removeItem(at: log) }
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, (ProductE2E.probeOutcomes(log)?.count ?? 0) < 4 { Thread.sleep(forTimeInterval: 0.5) }
        let outcomes = try XCTUnwrap(ProductE2E.probeOutcomes(log), "the app process has no live-host guard")
        XCTAssertEqual(outcomes, ["background: refused", "default: refused", "ephemeral: refused", "shared: refused"],
                       "a kind of session the app makes reached a live host")
    }

    /// near.ai seeded, as ProductE2ETests and UseCaseJourneysTests launch it: the guard is installed, and what near.ai
    /// answered came from Fixtures/livenet.
    func testANearAILaunchIsGuarded() throws {
        guard let log = ProductE2E.noLiveNetLog() else { throw XCTSkip("no simulator-wide tmp to share a log through") }
        let app = ProductE2E.launch(environment: [
            "UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.3-flash", "UITEST_SEED_PLACEHOLDER_KEY": "1",
            ProductE2E.noLiveNetLogKey: log.path,
        ])
        defer { try? FileManager.default.removeItem(at: log) }
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)
        let refused = try XCTUnwrap(ProductE2E.refusedLiveRequests(log),
                                    "a near.ai launch has no live-host guard (no \"installed\" line in its log)")
        let served = ProductE2E.servedFixtures(log) ?? []
        add(XCTAttachment(string: "served:\n" + served.joined(separator: "\n") + "\nrefused:\n" + refused.joined(separator: "\n")))
        XCTAssertTrue(served.allSatisfy { $0.hasPrefix("GET https://") }, "a fixture answered something but a GET: \(served)")
    }
}
