//
//  GlideFramesUITests.swift
//  teemoonUITests
//
//  Five sends in a row in a chat that grows, for the glide channel of the dev-only frame recorder (RowFrameLog,
//  glideframes.json). Build with OTHER_SWIFT_FLAGS='$(inherited) -DTEEMOON_FRAME_LOG' or nothing is recorded; read
//  with `python3 -I tools/row_frame_stats.py --glide glideframes.json`. A tool, not a gate: it asserts only the sends.
//

import XCTest

final class GlideFramesUITests: XCTestCase {

    func testFiveSendsInAGrowingChat() throws {
        let server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        defer { server.stop() }
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<12).map { "Line \($0) of a reply that fills the screen." }.joined(separator: "\n\n")]
        let app = ProductE2E.launch(arguments: ["--uitesting", "-developerModeEnabled", "NO"],
                                    environment: ["UITEST_SEED_LOCAL_ENDPOINT": server.baseURL,
                                                  "UITEST_SEED_LOCAL_MODEL": "fake-model",
                                                  "UITEST_SEED_LOCAL_KIND": "ollama"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        for n in 1...5 {
            print("GLIDE-SEND \(n) \(Date().timeIntervalSince1970)")
            ProductE2E.sendAndWait(app, "question \(n)")
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
