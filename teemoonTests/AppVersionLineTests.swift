//
//  AppVersionLineTests.swift
//  teemoonTests
//
//  Backlog #64 (the maintainer, 2026-12-14: "should we add a build number of version number in settings?"): the app showed
//  no version anywhere. Settings now ends on one quiet line. Store and TestFlight read "teemoon 1.2.1 (47)".
//  Dev is the stamp: when the bundle's TeemoonBuild.plist carries `TeemoonGitSHA` the line adds " · dev <sha>", in
//  any configuration. The phone's dev install is a Release build from a `git archive` (no .git), so the Mac passes
//  TEEMOON_GIT_SHA to xcodebuild and the "Stamp git sha" phase (scripts/stamp_git_sha.sh) writes it; a Debug build
//  reads git itself. Archive (ACTION=install) never stamps. A Debug build with no sha still says " · dev".
//  The stamp is its own resource, not a key in the processed Info.plist: editing that after processing made a build
//  cycle with the share extension's embed (Mac nightly, 2026-12-13); tools/test_stamp_git_sha.sh pins the script.
//  Wording is a draft; the maintainer sets it.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Settings version line — what Bundle.main's Info.plist reads as")
struct AppVersionLineTests {
    @Test("store / TestFlight: no key, Release → version and build, nothing else")
    func releaseWithoutKey() {
        #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: false, sha: nil) == "teemoon 1.2.1 (47)")
    }

    @Test("Release with the key (the phone's dev install) reads as dev")
    func releaseWithKey() {
        #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: false, sha: "a1b2c3d4e") == "teemoon 1.2.1 (47) · dev a1b2c3d4e")
    }

    @Test("Debug with the key: the short sha after a middle dot")
    func debugWithKey() {
        #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: true, sha: "a1b2c3d") == "teemoon 1.2.1 (47) · dev a1b2c3d")
    }

    @Test("Debug without the key (no git), or an empty or blank one, still says dev")
    func debugWithoutKey() {
        for sha in [nil, "", "  \n"] as [String?] {
            #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: true, sha: sha) == "teemoon 1.2.1 (47) · dev")
        }
    }

    @Test("an empty or blank key in Release is no key: not dev")
    func releaseBlankKey() {
        for sha in ["", "  \n"] {
            #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: false, sha: sha) == "teemoon 1.2.1 (47)")
        }
    }

    @Test("the sha is trimmed (the build phase writes git's output)")
    func shaTrimmed() {
        #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: false, sha: "a1b2c3d\n") == "teemoon 1.2.1 (47) · dev a1b2c3d")
    }

    @Test("a missing version or build reads as ?, never a blank")
    func missingVersion() {
        #expect(AppVersionLine.text(version: nil, build: nil, isDebug: false, sha: nil) == "teemoon ? (?)")
        #expect(AppVersionLine.text(version: "", build: "47", isDebug: false, sha: nil) == "teemoon ? (47)")
    }

    @Test("reads the plist keys: CFBundleShortVersionString, CFBundleVersion, TeemoonGitSHA")
    func fromInfoDictionary() {
        let withKey: [String: Any] = ["CFBundleShortVersionString": "1.2.1", "CFBundleVersion": "47", "TeemoonGitSHA": "a1b2c3d"]
        let withoutKey: [String: Any] = ["CFBundleShortVersionString": "1.2.1", "CFBundleVersion": "47"]
        #expect(AppVersionLine.text(info: withKey, isDebug: false) == "teemoon 1.2.1 (47) · dev a1b2c3d")
        #expect(AppVersionLine.text(info: withoutKey, isDebug: false) == "teemoon 1.2.1 (47)")
        #expect(AppVersionLine.text(info: withoutKey, isDebug: true) == "teemoon 1.2.1 (47) · dev")
        #expect(AppVersionLine.text(info: nil, isDebug: false) == "teemoon ? (?)")
    }

    @Test("TeemoonBuild.plist: the sha when stamped; none when the dict is empty, the key blank or the data not a plist")
    func shaFromBuildPlist() throws {
        func plist(_ dict: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        }
        #expect(AppVersionLine.sha(fromBuildPlist: try plist(["TeemoonGitSHA": "a1b2c3d4e"])) == "a1b2c3d4e")
        #expect(AppVersionLine.sha(fromBuildPlist: try plist([:])) == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: try plist(["TeemoonGitSHA": " "])) == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: Data("not a plist".utf8)) == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: nil) == nil)
    }

    @Test("this test build is the Debug configuration, so it reads as dev")
    func testHostIsDev() {
        #expect(AppVersionLine.isDebugBuild)
        #expect(AppVersionLine.current.contains(" · dev"))
        #expect(AppVersionLine.current.hasPrefix("teemoon "))
    }
}
