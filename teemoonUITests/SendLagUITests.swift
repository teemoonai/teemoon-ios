//
//  SendLagUITests.swift
//  teemoonUITests
//
//  Ten sends in a row per launch, with and without a camera-sized photo, for the send channel of the dev-only frame
//  recorder (RowFrameLog, sendframes.json: every frame for 2 s after each tap, with what ran in between). Build with
//  OTHER_SWIFT_FLAGS='$(inherited) -DTEEMOON_FRAME_LOG' or nothing is recorded; read with
//  `python3 -I tools/send_frame_stats.py sendframes.json`. A tool, not a gate: run with TEEMOON_CAPTURE=1.
//
//  The plain provider is the in-process fake server. near.ai runs its real check (the attestation fetch costs nothing)
//  with a placeholder key: each send is gated, sealed and sent, and near.ai refuses it unbilled. One send per 10 s.
//

#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import XCTest

final class SendLagUITests: XCTestCase {

    override func setUpWithError() throws {
        try CaptureRig.skipUnlessAsked()
        continueAfterFailure = true
    }

    /// A 4032 × 3024 JPEG, a phone camera's size, with enough detail that it doesn't compress to nothing.
    static let cameraPhoto: Data = {
        let size = CGSize(width: 4032, height: 3024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemOrange.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            var seed: UInt64 = 221
            for _ in 0..<1500 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let x = CGFloat(seed >> 40 & 0xFFF), y = CGFloat(seed >> 20 & 0xFFF), r = CGFloat(seed & 0x7F) + 8
                UIColor(hue: CGFloat(seed >> 8 & 0xFF) / 255, saturation: 0.7, brightness: 0.9, alpha: 0.6).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: x, y: y * 0.75, width: r, height: r))
            }
        }
        return image.jpegData(compressionQuality: 0.85)!
    }()

    private func paste(_ app: XCUIApplication) {
        UIPasteboard.general.setItems([[UTType.jpeg.identifier: Self.cameraPhoto]])
        let field = ProductE2E.composer(app)
        field.tap(); field.press(forDuration: 1.2)
        let item = app.descendants(matching: .any)["Paste"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 6), "no Paste")
        item.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.pendingImage"].firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// One send: the photo first when asked, then the text, then a still second so the tap's 2 s window is the send's own.
    private func send(_ app: XCUIApplication, _ n: Int, photo: Bool, near: Bool) {
        if photo { paste(app) }
        ProductE2E.typeIntoComposer(app, "question \(n)")
        Thread.sleep(forTimeInterval: 1.0)
        ProductE2E.send(app)
        if near {
            Thread.sleep(forTimeInterval: 10)
        } else {
            ProductE2E.waitUntilSettled(app, timeout: 30)
            Thread.sleep(forTimeInterval: 2.5)
        }
    }

    private func runPlain(photo: Bool) throws {
        let server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.02)
        defer { server.stop() }
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<8).map { "Line \($0) of a reply that fills part of the screen." }.joined(separator: "\n\n")]
        let app = ProductE2E.launchLocal(server: server, extraEnv: ["UITEST_SEED_LOCAL_SEES_IMAGES": "1"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        for n in 1...10 { send(app, n, photo: photo && (n == 1 || n == 10), near: false) }
        app.terminate()
    }

    private func runNear(photo: Bool, sends: Int) {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"] + ProductE2E.noReviewAsk
        app.launchEnvironment = ["UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.3-flash", "UITEST_SEED_PLACEHOLDER_KEY": "1",
                                 "UITEST_NO_HOST_KEYS": "1"]
        ProductE2E.start(app, liveBecause: "SendLagUITests: near.ai's real check, a placeholder key, nothing billed")
        XCTAssertTrue(ProductE2E.titleBlock(app).waitForExistence(timeout: 20))
        XCTAssertTrue(ProductE2E.waitUntilVerified(app, timeout: 60), "never verified: \(ProductE2E.titleLabel(app))")
        Thread.sleep(forTimeInterval: 2)
        for n in 1...sends { send(app, n, photo: photo && (n == 1 || n == 10), near: true) }
        app.terminate()
    }

    // MARK: Round 2: the app sends by itself (SendLagDriver), and the runner asks the app nothing while it does.

    /// The eight cases at ten sends each: a first send of a new chat (text, photo), and sends 10 to 19 of one chat
    /// (text; text then photos from the tenth). tenth-text's first ten are also "ten text turns in a row".
    /// TEEMOON_SENDLAG_ONLY (with the TEST_RUNNER_ prefix on the command line) keeps one case: a profiling run.
    static var only: String? { ProcessInfo.processInfo.environment["TEEMOON_SENDLAG_ONLY"] }

    static func plan(gap: Int) -> String {
        let all = ["first-text,10,0,1,\(gap)", "first-photo,10,1,1,\(gap)", "tenth-text,19,0,0,\(gap)",
                   "tenth-photo,19,10,0,\(gap)"]
        return all.filter { only == nil || $0.hasPrefix(only! + ",") }.joined(separator: ";")
    }

    /// Seconds the plan takes: the driver's own waits (SendLagDriver) plus the gap, per send.
    static func planSeconds(gap: Int) -> Double {
        let g = Double(gap)
        let cases: [String: Double] = ["first-text": 10 * (3.5 + 1 + g), "first-photo": 10 * (3.5 + 1.5 + 1 + g),
                                       "tenth-text": 19 * (1 + g), "tenth-photo": 9 * (1 + g) + 10 * (2.5 + g)]
        return cases.filter { only == nil || $0.key == only }.values.reduce(0, +) + 75
    }

    /// Waits without one query: the runner sleeps while the app sends.
    private func idle(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    func testDrivenPlain() throws {
        let server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.02)
        defer { server.stop() }
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<8).map { "Line \($0) of a reply that fills part of the screen." }.joined(separator: "\n\n")]
        let app = ProductE2E.launchLocal(server: server, extraEnv: ["UITEST_SEED_LOCAL_SEES_IMAGES": "1",
                                                                    "UITEST_SENDLAG": Self.plan(gap: 5)])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        idle(Self.planSeconds(gap: 5))
        app.terminate()
    }

    func testDrivenNearAI() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"] + ProductE2E.noReviewAsk
        app.launchEnvironment = ["UITEST_SEED_NEARAI_MODEL": "z-ai/glm-5.3-flash", "UITEST_SEED_PLACEHOLDER_KEY": "1",
                                 "UITEST_NO_HOST_KEYS": "1", "UITEST_SEED_SEES_IMAGES": "1",
                                 "UITEST_SENDLAG": Self.plan(gap: 10)]
        ProductE2E.start(app, liveBecause: "SendLagUITests: near.ai's real check, a placeholder key, nothing billed")
        idle(Self.planSeconds(gap: 10) + 60)
        app.terminate()
    }

    /// 60 sends: three launches per photo case, ten sends each.
    func testPlainProvider() throws {
        for _ in 1...3 {
            try runPlain(photo: false)
            try runPlain(photo: true)
        }
    }

    /// 24 sends: three launches per photo case, the first of each going on to ten.
    func testNearAI() {
        for run in 1...3 {
            runNear(photo: false, sends: run == 1 ? 10 : 1)
            runNear(photo: true, sends: run == 1 ? 10 : 1)
        }
    }
}
#endif
