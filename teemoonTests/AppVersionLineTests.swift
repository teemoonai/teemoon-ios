//
//  AppVersionLineTests.swift
//  teemoonTests
//
//   (the maintainer, 2026-12-14: "should we add a build number of version number in settings?"): the app showed
//  no version anywhere. Settings now ends on one quiet line. Store and TestFlight read "teemoon 1.2.1 (47)".
//  Dev is the stamp: when the bundle's TeemoonBuild.plist carries `TeemoonGitSHA` the line reads
//  "teemoon <version> beta · <build time> · <7-char sha>" in any configuration (the maintainer's call, 2026-12-18:
//  "dev an earlier commit" did not say which build it was). The time is TeemoonBuildTime, written beside the sha, shown in the
//  phone's time zone, in a fixed "MMM d, HH:mm" (not localized). The phone's dev install is a Release build from a `git archive` (no .git), so the Mac
//  passes TEEMOON_GIT_SHA to xcodebuild and the "Stamp git sha" phase (scripts/stamp_git_sha.sh) writes it; a Debug
//  build reads git itself. Archive (ACTION=install) never stamps. A Debug build with no sha still says "beta".
//  The stamp is its own resource, not a key in the processed Info.plist: editing that after processing made a build
//  cycle with the share extension's embed (Mac nightly, 2026-12-13); tools/test_stamp_git_sha.sh pins the script.
//  Wording is a draft; the maintainer sets it.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Settings version line — what Bundle.main's Info.plist reads as")
struct AppVersionLineTests {
    /// 08:10 on Dec 18 in Tokyo; 23:10 on Dec 17 in UTC.
    static let built = Date(timeIntervalSince1970: 1_797_549_000)
    static let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    static let utc = TimeZone(identifier: "UTC")!
    static let us = Locale(identifier: "en_US")
    static let us24: Locale = {
        var c = Locale.Components(locale: Locale(identifier: "en_US"))
        c.hourCycle = .zeroToTwentyThree
        return Locale(components: c)
    }()

    /// ICU puts a narrow no-break space before AM/PM; compare as plain spaces.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    static func line(sha: String? = "90c1950abc", builtAt: Date? = built, isDebug: Bool = false,
                     timeZone: TimeZone = tokyo, locale: Locale = us24) -> String {
        plain(AppVersionLine.text(version: "1.2.2", build: "74", isDebug: isDebug, sha: sha, builtAt: builtAt,
                                  timeZone: timeZone, locale: locale))
    }

    @Test("store / TestFlight: no stamp → today's format, version and build, nothing else")
    func releaseWithoutKey() {
        #expect(AppVersionLine.text(version: "1.2.1", build: "47", isDebug: false, sha: nil) == "teemoon 1.2.1 (47)")
        #expect(Self.line(sha: nil, builtAt: nil) == "teemoon 1.2.2 (74)")
    }

    @Test("a time without a sha is no stamp: a Release build keeps today's format")
    func timeWithoutShaIsUnstamped() {
        #expect(Self.line(sha: nil) == "teemoon 1.2.2 (74)")
        #expect(Self.line(sha: "  ") == "teemoon 1.2.2 (74)")
    }

    @Test("stamped: version, beta, the build time, a 7-char sha — no build number, no 'dev'")
    func stamped() {
        #expect(Self.line() == "teemoon 1.2.2 beta · Dec 18, 08:10 · 90c1950")
        #expect(!Self.line().contains("(74)"))
        #expect(!Self.line().contains("dev"))
    }

    @Test("the time is in the phone's time zone")
    func timeZone() {
        #expect(Self.line(timeZone: Self.utc) == "teemoon 1.2.2 beta · Dec 17, 23:10 · 90c1950")
        #expect(Self.line(timeZone: TimeZone(identifier: "America/Los_Angeles")!) == "teemoon 1.2.2 beta · Dec 17, 15:10 · 90c1950")
    }

    @Test("the time text is pinned: same for any locale, 12/24 h setting or ICU version")
    func fixedForAnyLocale() {
        for locale in [Self.us, Self.us24, Locale(identifier: "en_GB"), Locale(identifier: "ja_JP")] {
            #expect(Self.line(locale: locale) == "teemoon 1.2.2 beta · Dec 18, 08:10 · 90c1950")
        }
        #expect(AppVersionLine.builtAtText(Self.built, timeZone: Self.tokyo, locale: Locale(identifier: "ja_JP")) == "Dec 18, 08:10")
        #expect(AppVersionLine.builtAtText(Self.built, timeZone: Self.tokyo, locale: Locale(identifier: "en_GB")) == "Dec 18, 08:10")
    }

    @Test("an old stamp with a sha and no time drops only the time")
    func stampWithoutTime() {
        #expect(Self.line(builtAt: nil) == "teemoon 1.2.2 beta · 90c1950")
    }

    @Test("the sha is cut to 7 and trimmed (the build phase writes git's output)")
    func shaSevenAndTrimmed() {
        #expect(Self.line(sha: "a1b2c3d4e\n", builtAt: nil) == "teemoon 1.2.2 beta · a1b2c3d")
        #expect(Self.line(sha: "a1b2c", builtAt: nil) == "teemoon 1.2.2 beta · a1b2c")
    }

    @Test("Debug without the key (no git), or an empty or blank one, still says beta")
    func debugWithoutKey() {
        for sha in [nil, "", "  \n"] as [String?] {
            #expect(Self.line(sha: sha, builtAt: nil, isDebug: true) == "teemoon 1.2.2 beta")
        }
    }

    @Test("a missing version or build reads as ?, never a blank")
    func missingVersion() {
        #expect(AppVersionLine.text(version: nil, build: nil, isDebug: false, sha: nil) == "teemoon ? (?)")
        #expect(AppVersionLine.text(version: "", build: "47", isDebug: false, sha: nil) == "teemoon ? (47)")
        #expect(AppVersionLine.text(version: nil, build: nil, isDebug: true, sha: nil) == "teemoon ? beta")
    }

    @Test("reads the plist keys: CFBundleShortVersionString, CFBundleVersion, TeemoonGitSHA, TeemoonBuildTime")
    func fromInfoDictionary() {
        let stamped: [String: Any] = ["CFBundleShortVersionString": "1.2.2", "CFBundleVersion": "74",
                                      "TeemoonGitSHA": "90c1950", "TeemoonBuildTime": Self.built]
        let unstamped: [String: Any] = ["CFBundleShortVersionString": "1.2.2", "CFBundleVersion": "74"]
        #expect(Self.plain(AppVersionLine.text(info: stamped, isDebug: false, timeZone: Self.tokyo, locale: Self.us24))
                == "teemoon 1.2.2 beta · Dec 18, 08:10 · 90c1950")
        #expect(AppVersionLine.text(info: unstamped, isDebug: false) == "teemoon 1.2.2 (74)")
        #expect(AppVersionLine.text(info: unstamped, isDebug: true) == "teemoon 1.2.2 beta")
        #expect(AppVersionLine.text(info: nil, isDebug: false) == "teemoon ? (?)")
    }

    @Test("TeemoonBuild.plist: sha and UTC time when stamped; none when empty, blank, malformed or not a plist")
    func stampFromBuildPlist() throws {
        func plist(_ dict: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        }
        let full = AppVersionLine.stamp(fromBuildPlist: try plist(["TeemoonGitSHA": "a1b2c3d4e",
                                                                   "TeemoonBuildTime": "2026-12-17T23:10:00Z"]))
        #expect(full.sha == "a1b2c3d4e")
        #expect(full.builtAt == Self.built)
        #expect(AppVersionLine.stamp(fromBuildPlist: try plist(["TeemoonGitSHA": "a1b2c3d"])).builtAt == nil)
        #expect(AppVersionLine.stamp(fromBuildPlist: try plist(["TeemoonGitSHA": "a1b2c3d", "TeemoonBuildTime": "yesterday"])).builtAt == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: try plist([:])) == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: try plist(["TeemoonGitSHA": " "])) == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: Data("not a plist".utf8)) == nil)
        #expect(AppVersionLine.sha(fromBuildPlist: nil) == nil)
    }

    @Test("this test build is the Debug configuration, so it reads as beta")
    func testHostIsBeta() {
        #expect(AppVersionLine.isDebugBuild)
        #expect(AppVersionLine.current.contains(" beta"))
        #expect(AppVersionLine.current.hasPrefix("teemoon "))
        #expect(!AppVersionLine.current.contains(" · dev"))
    }
}
