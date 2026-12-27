//
//  LateCardFollowUITests.swift
//  teemoonUITests
//
//  The maintainer 2026-12-06 (near.ai, developer mode): after a turn the debug card's foot sat under the composer. The hosted
//  transcript harness never reproduced it (fix/late-card-follow-2); the app on the simulator does (the late-card clip,
//  MotionClipsUITests.test15LateCardFollow). The card is one combined accessibility element whose frame is a sliver, so
//  this reads the dev-only transcript trace (TEEMOON_FRAME_LOG) the app writes: 1 s after the turn and its title row,
//  the reader must be on the end (the trace's off == end). Without the flag the app writes no trace and this skips.
//

#if os(iOS)
import XCTest

final class LateCardFollowUITests: XCTestCase {

    func testTheTurnsCardIsShownToItsFootAfterTheTitleLands() throws {
        let server = try EmbeddedFakeSSEServer(lines: 2, delay: 0.01)
        defer { server.stop() }
        server.modelIDs = ["fake-model"]
        server.replies = [(0..<14).map { "Line \($0) of an answer that fills the screen." }.joined(separator: "\n\n")]
        server.titleReply = "late card title"
        let started = Date()
        let app = ProductE2E.launchLocal(server: server, extraEnv: ["UITEST_DEVELOPER_MODE": "1"])
        XCTAssertTrue(ProductE2E.composer(app).waitForExistence(timeout: 20))
        ProductE2E.sendAndWait(app, "a long answer, please")
        let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS[c] %@", "late card title"),
                                               object: app.descendants(matching: .any)["chat.titleBlock"].firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [titled], timeout: 20), .completed, "the title never arrived")
        Thread.sleep(forTimeInterval: 1.0)
        XCUIDevice.shared.press(.home)   // resign active: the app writes its trace
        Thread.sleep(forTimeInterval: 1.5)

        // Outside XCTUnwrap: an XCTSkip thrown inside its autoclosure is recorded as a failure, not a skip.
        let written = try Self.appTrace(newerThan: started)
        let trace = try XCTUnwrap(written,
                                  "no transcripttrace.log: build with OTHER_SWIFT_FLAGS='$(inherited) -DTEEMOON_FRAME_LOG'")
        let last = try XCTUnwrap(trace.split(separator: "\n").last { $0.contains(" off=") && $0.contains(" end=") },
                                 "the trace has no geometry line")
        let off = try XCTUnwrap(Self.field("off", in: last)), end = try XCTUnwrap(Self.field("end", in: last))
        let card = Self.field("card", in: last) ?? -1
        print("[late-card] last state: off=\(off) end=\(end) card=\(card)")
        XCTAssertGreaterThan(card, 0, "no card in the transcript at the end")
        XCTAssertLessThanOrEqual(end - off, 1,
                                 "the reader stopped \(end - off) pt short of the card's foot (off \(off), end \(end))")
    }

    static func field(_ name: String, in line: Substring) -> Int? {
        line.split(separator: " ").first { $0.hasPrefix(name + "=") }.flatMap { Int($0.dropFirst(name.count + 1)) }
    }

    /// The app's Documents/transcripttrace.log: on the simulator the runner's data container sits beside the app's.
    static func appTrace(newerThan date: Date) throws -> String? {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil, "simulator only")
        let containers = URL(fileURLWithPath: NSHomeDirectory()).deletingLastPathComponent()
        let fm = FileManager.default
        let logs = ((try? fm.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent("Documents/transcripttrace.log") }
            .compactMap { url -> (URL, Date)? in
                guard let m = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, m > date else { return nil }
                return (url, m)
            }
        guard let newest = logs.max(by: { $0.1 < $1.1 }) else {
            throw XCTSkip("no transcript trace written: this build has no TEEMOON_FRAME_LOG recorder")
        }
        return try String(contentsOf: newest.0, encoding: .utf8)
    }
}
#endif
