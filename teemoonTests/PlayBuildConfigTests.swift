//
//  PlayBuildConfigTests.swift
//  teemoonTests
//
//   (the maintainer's call, 2026-12-15): "a new build on iphone dev separate from my dev build thats empty and lets me play w
//  onboarding". The Play configuration is its own app — ai.teemoon.app.play, "teemoon play", its own icon — so it shares
//  no container, app group or keychain group with ai.teemoon.app.dev or ai.teemoon.app. Only Play defines the PLAY
//  compilation condition, which is what compiles "start over" in; the dev install and the store build are Release.
//

import Foundation
import Testing
@testable import teemoon

struct PlayBuildConfigTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    static let playBundle = "ai.teemoon.app.play"

    /// Each XCBuildConfiguration block as (name, body).
    static func configurations(_ project: String) -> [(name: String, body: String)] {
        guard let section = project.components(separatedBy: "/* Begin XCBuildConfiguration section */").dropFirst().first?
            .components(separatedBy: "/* End XCBuildConfiguration section */").first else { return [] }
        return section.components(separatedBy: "isa = XCBuildConfiguration;").dropFirst().compactMap { body in
            guard let line = body.split(separator: "\n").last(where: { $0.contains("name = ") }) else { return nil }
            let name = line.replacingOccurrences(of: "name = ", with: "").trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: ";\""))
            return (name, body)
        }
    }

    private func project() throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent("teemoon.xcodeproj/project.pbxproj"), encoding: .utf8)
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func everyTargetAndTheProjectHaveAPlayConfiguration() throws {
        let configs = Self.configurations(try project())
        #expect(configs.filter { $0.name == "Play" }.count == 5, "project, app, share extension, unit tests, ui tests")
        #expect(configs.filter { $0.name == "Debug" }.count == 5)
        #expect(configs.filter { $0.name == "Release" }.count == 5)
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func onlyPlayDefinesTheFlag() throws {
        for config in Self.configurations(try project()) {
            let defines = config.body.split(separator: "\n").contains {
                $0.contains("SWIFT_ACTIVE_COMPILATION_CONDITIONS") && $0.contains("PLAY")
            }
            if config.name == "Play" {
                if config.body.contains("ALWAYS_SEARCH_USER_PATHS") {
                    #expect(defines, "the project-level Play configuration defines PLAY")
                }
            } else {
                #expect(!defines, "\(config.name) defines PLAY: start over would ship in the dev or store build")
            }
        }
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func playIsItsOwnApp() throws {
        let configs = Self.configurations(try project())
        let app = try #require(configs.first { $0.name == "Play" && $0.body.contains("INFOPLIST_FILE = teemoon/Info.plist;") })
        let bundleLines = app.body.split(separator: "\n").filter { $0.contains("PRODUCT_BUNDLE_IDENTIFIER") }
        #expect(bundleLines.count == 4, "the plain id and the three sdk overrides")
        for line in bundleLines {
            #expect(line.contains("= \(Self.playBundle);"), "every sdk builds ai.teemoon.app.play: \(line)")
        }
        #expect(app.body.contains("APP_DISPLAY_NAME = \"teemoon play\";"))
        #expect(app.body.contains("ASSETCATALOG_COMPILER_APPICON_NAME = AppIconPlay;"))
        #expect(app.body.contains("CODE_SIGN_STYLE = Automatic;"))
        #expect(app.body.contains("DEVELOPMENT_TEAM = 4786V39YGH;"))

        let share = try #require(configs.first { $0.name == "Play" && $0.body.contains("INFOPLIST_FILE = teemoonShare/Info.plist;") })
        let shareLines = share.body.split(separator: "\n").filter { $0.contains("SHARE_APP_BUNDLE_ID") && !$0.contains("PRODUCT_BUNDLE") }
        #expect(shareLines.count == 2)
        for line in shareLines { #expect(line.contains("= \(Self.playBundle);"), "the extension and its app group: \(line)") }
    }

    /// The dev and store builds keep exactly what they had: Play is added beside them, never edited into them.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func devAndStoreConfigurationsAreUntouched() throws {
        for config in Self.configurations(try project()) where config.name != "Play" {
            #expect(!config.body.contains(Self.playBundle), "\(config.name) names the play bundle")
            #expect(!config.body.contains("AppIconPlay"))
            #expect(!config.body.contains("teemoon play"))
        }
    }

    /// The app group and keychain group derive from the bundle id, so Play's are its own.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func groupsFollowTheBundleID() throws {
        let app = try String(contentsOf: Self.root.appendingPathComponent("teemoon/teemoon.entitlements"), encoding: .utf8)
        #expect(app.contains("<string>group.$(PRODUCT_BUNDLE_IDENTIFIER)</string>"))
        #expect(app.contains("<string>$(AppIdentifierPrefix)$(CFBundleIdentifier)</string>"))
        let share = try String(contentsOf: Self.root.appendingPathComponent("teemoonShare/teemoonShare.entitlements"),
                               encoding: .utf8)
        #expect(share.contains("<string>group.$(SHARE_APP_BUNDLE_ID)</string>"))
        #expect(ShareInbox.appGroupID(bundleID: Self.playBundle) == "group.ai.teemoon.app.play")
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func thePlaySchemeBuildsPlay() throws {
        let scheme = try String(contentsOf: Self.root.appendingPathComponent(
            "teemoon.xcodeproj/xcshareddata/xcschemes/teemoon play.xcscheme"), encoding: .utf8)
        for action in ["TestAction", "LaunchAction", "ProfileAction", "AnalyzeAction", "ArchiveAction"] {
            let block = try #require(scheme.components(separatedBy: "<\(action)").dropFirst().first)
            #expect(block.prefix(200).contains("buildConfiguration = \"Play\""), "\(action) builds Play")
        }
        let main = try String(contentsOf: Self.root.appendingPathComponent(
            "teemoon.xcodeproj/xcshareddata/xcschemes/teemoon.xcscheme"), encoding: .utf8)
        #expect(!main.contains("\"Play\""), "the teemoon scheme stays Debug/Release")
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func thePlayIconExists() throws {
        let set = Self.root.appendingPathComponent("teemoon/Assets.xcassets/AppIconPlay.appiconset")
        let contents = try Data(contentsOf: set.appendingPathComponent("Contents.json"))
        let json = try #require(try JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let images = try #require(json["images"] as? [[String: Any]])
        #expect(!images.isEmpty)
        for image in images {
            let file = try #require(image["filename"] as? String)
            #expect(FileManager.default.fileExists(atPath: set.appendingPathComponent(file).path), "\(file) is missing")
        }
    }

    /// Lines naming start over outside an `#if PLAY` block.
    static func unguarded(_ source: String) -> [String] {
        var depth: [Bool] = []
        var out: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("#if") { depth.append(s == "#if PLAY"); continue }
            if s.hasPrefix("#endif") { _ = depth.popLast(); continue }
            if s.hasPrefix("#else") || s.hasPrefix("#elseif") { if !depth.isEmpty { depth[depth.count - 1] = false }; continue }
            let named = s.range(of: #"\bStartOver(View|Copy)?\b"#, options: .regularExpression) != nil
            if named, !s.hasPrefix("//"), !depth.contains(true) { out.append(s) }
        }
        return out
    }

    @Test func theScannerCatchesALeak() {
        #expect(Self.unguarded("#if PLAY\nStartOver.app.runIfPending()\n#endif").isEmpty)
        #expect(Self.unguarded("StartOverView()").count == 1)
        #expect(Self.unguarded("#if PLAY\n#else\nStartOverView()\n#endif").count == 1)
        #expect(Self.unguarded("static var offersStartOver: Bool { isPlay }").isEmpty, "PlayBuild's question is not the type")
    }

    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func everyStartOverUseIsBehindPlay() throws {
        let app = Self.root.appendingPathComponent("teemoon")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        var uses = 0
        for f in files {
            let code = try String(contentsOf: f, encoding: .utf8)
            guard code.contains("StartOver") else { continue }
            uses += 1
            #expect(Self.unguarded(code).isEmpty, "\(f.lastPathComponent): \(Self.unguarded(code))")
        }
        #expect(uses >= 4, "the type, its screen, the settings row, the launch hook")
    }

    /// Run under `teemoon` (Debug) start over is absent; under `teemoon play` it is there. The store build is Release,
    /// which `onlyPlayDefinesTheFlag` covers.
    @Test func startOverIsCompiledOnlyIntoPlay() {
        #if PLAY
        #expect(PlayBuild.isPlay)
        #expect(PlayBuild.offersStartOver)
        #else
        #expect(!PlayBuild.isPlay)
        #expect(!PlayBuild.offersStartOver)
        #endif
    }
}
