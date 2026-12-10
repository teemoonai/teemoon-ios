//
//  LiveKeyOptInTests.swift
//  teemoonTests
//
//  The maintainer, 2026-12-02: an $11 Brave Answers bill "just for testing". Every unit suite run read the host's
//  ~/.X_API_KEY files with no opt-in and called near.ai, Fireworks, xAI, OpenRouter, NVIDIA and Brave for real.
//  Live calls now need TEEMOON_LIVE=1 (TEST_RUNNER_TEEMOON_LIVE=1 through xcodebuild); gates never set it.
//

import Foundation
import Testing
@testable import teemoon

struct LiveKeyOptInTests {
    /// Without the opt-in no test reads a key file, whatever is in ~.
    @Test func noKeyFileIsReadWithoutTheLiveOptIn() throws {
        try #require(ProcessInfo.processInfo.environment["TEEMOON_LIVE"] != "1", "this run opted in; nothing to check")
        for name in [".BRAVE_ANSWERS_API_KEY", ".BRAVE_API_KEY", ".NEAR_AI_API_KEY", ".FIREWORKS_API_KEY",
                     ".XAI_API_KEY", ".OPENROUTER_API_KEY", ".NVIDIA_API_KEY", ".TEEMOON_HOME_BOX"] {
            #expect(hostHomeFile(name) == nil, "\(name) was read without TEEMOON_LIVE=1")
        }
        #expect(UITestHostSecrets.keyFromHostFile(preset: "braveanswers") == nil)
        #expect(UITestHostSecrets.braveGroundingKeyFromHostFile() == nil)
    }

    /// A test source that names a host key file must also name the opt-in, so a new live test can't skip it.
    @Test func everyTestThatNamesAKeyFileNamesTheOptIn() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let keyFile = try Regex(#""\.[A-Za-z_]*(API_KEY|api_key|HOME_BOX)""#)
        // Writes throwaway fake keys into a temp dir; never reads the host's.
        let exempt: Set<String> = ["UITestHostSecretsTests.swift", "LiveKeyOptInTests.swift"]
        var offenders: [String] = []
        for dir in ["teemoonTests", "teemoonUITests", "teemoon/App"] {
            let root = repo.appending(path: dir)
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            #expect(!files.isEmpty, "no sources at \(root.path)")
            for file in files where !exempt.contains(file.lastPathComponent) {
                // A key name handed straight to hostHomeFile is gated there; any other mention must name the opt-in.
                let text = try String(contentsOf: file, encoding: .utf8)
                    .replacing(try Regex(#"hostHomeFile\("[^"]*"\)"#), with: "hostHomeFile(<gated>)")
                if text.contains(keyFile), !text.contains("TEEMOON_LIVE"), !text.contains("liveKeysAllowed") {
                    offenders.append("\(dir)/\(file.lastPathComponent)")
                }
            }
        }
        #expect(offenders.isEmpty, "names a host key file without the TEEMOON_LIVE opt-in: \(offenders.sorted())")
    }
}
