//
//  CaptureRig.swift
//  teemoonUITests
//
//  The *CaptureUITests suites and the proof clips whose assertions a gate suite already makes take screenshots or
//  recordings for docs, the site and design review. They run only when asked: TEEMOON_CAPTURE=1 (or
//  TEST_RUNNER_TEEMOON_CAPTURE=1 through xcodebuild). A clip that is the only home of an assertion stays ungated.
//

import XCTest

enum CaptureRig {
    static var asked: Bool {
        let env = ProcessInfo.processInfo.environment
        return (env["TEEMOON_CAPTURE"] ?? env["TEST_RUNNER_TEEMOON_CAPTURE"]) == "1"
    }

    static func skipUnlessAsked() throws {
        try XCTSkipUnless(asked, "a capture rig: set TEEMOON_CAPTURE=1 to run it")
    }
}
