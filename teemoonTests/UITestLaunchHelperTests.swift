//
//  UITestLaunchHelperTests.swift
//  teemoonTests
//
//   (1.2.2): ProductE2E.launch passed `-teemoonNoLiveNet YES`, but 104 launches in teemoonUITests built their own
//  XCUIApplication and called `.launch()` themselves, so their app process had no guard. Every launch now goes through
//  ProductE2E.start. Red before: 104 offenders.
//

import Foundation
import Testing

struct UITestLaunchHelperTests {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static let helperFile = "ProductE2ESupport.swift"

    /// Each uncommented line of each UI-test source, with its file name.
    private static func codeLines() throws -> [(file: String, line: String)] {
        let root = repo.appending(path: "teemoonUITests")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty, "no sources at \(root.path)")
        return try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .map { (file.lastPathComponent, $0) }
        }
    }

    @Test func everyUITestLaunchGoesThroughTheOneHelper() throws {
        let launch = try Regex(#"\.launch\(\)"#)
        let offenders = try Self.codeLines().filter { $0.file != Self.helperFile && $0.line.contains(launch) }
        #expect(offenders.isEmpty, "launches the app around ProductE2E.start: \(offenders.map { "\($0.file): \($0.line.trimmingCharacters(in: .whitespaces))" })")
    }

    /// A kept live network is for a run a person drives on purpose, each behind its own opt-in flag.
    @Test func onlyOptedInDriversKeepTheLiveNetwork() throws {
        let allowed: Set<String> = [Self.helperFile, "DeviceCheckUITests.swift", "RemoteDriverUITests.swift",
                                     "SendLagUITests.swift"]
        let users = try Self.codeLines().filter { $0.line.contains("liveBecause:") }.map(\.file)
        #expect(Set(users).subtracting(allowed).isEmpty, "keeps the live network without an opt-in: \(Set(users).subtracting(allowed).sorted())")
    }

    /// A refusal a test may ignore is a journey that saves a near.ai key, or the one that shows iOS refusing http to a
    /// public host, declared line by line, never a host.
    @Test func onlyNamedJourneysExpectRefusals() throws {
        let allowed: Set<String> = [Self.helperFile, "UseCaseJourneysTests.swift", "ProductE2ETests.swift"]
        let lines = try Self.codeLines().filter { $0.line.contains("expectRefusals(") }
        #expect(Set(lines.map(\.file)).subtracting(allowed).isEmpty, "expects refusals outside the key-saving journeys: \(lines.map(\.file))")
        let calls = lines.filter { $0.file != Self.helperFile }
        let keySaves = calls.filter { $0.line.contains("ProductE2E.expectRefusals(ProductE2E.nearAIAttestationOnKeySave)") }
        let http = calls.filter { $0.line.contains("ProductE2E.expectRefusals(ProductE2E.publicHTTPHostOnConnect)") }
        #expect(keySaves.count == 2 && http.count == 1 && calls.count == 3,
                "a journey declares refusals other than near.ai's attestation reports and the one public http list")
    }
}
