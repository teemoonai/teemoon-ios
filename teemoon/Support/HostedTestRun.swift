//
//  HostedTestRun.swift
//  teemoon
//
//  The app is the host process of the unit-test bundle (teemoonTests). Nothing it starts by itself may ask a live
//  host then: not its own session's attestation, not near.ai's directory or model list, not the audit index.
//

import Foundation

enum HostedTestRun {
    /// Read once: the process's environment does not change.
    static let isActive = detect()

    /// Always false in Release. Never read this to change what a shipping build asks, sends or shows.
    static func detect(environment: [String: String] = ProcessInfo.processInfo.environment,
                       arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        #if DEBUG
        // `--uitesting` is the app under a UI test, not a host. TEEMOON_LIVE=1 is a run that exists to reach near.ai.
        if arguments.contains("--uitesting") || environment["TEEMOON_LIVE"] == "1" { return false }
        return ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
        #else
        return false
        #endif
    }
}
