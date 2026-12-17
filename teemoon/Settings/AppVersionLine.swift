//
//  AppVersionLine.swift
//  teemoon
//
//  The quiet line at the bottom of Settings. Reads Bundle.main only: never add a network check or analytics here.
//

import Foundation

enum AppVersionLine {
    /// The key in TeemoonBuild.plist, a resource the "Stamp git sha" phase (scripts/stamp_git_sha.sh) writes; never
    /// on Archive. Not an Info.plist key: stamping the processed Info.plist made a build cycle.
    static let shaKey = "TeemoonGitSHA"
    static let buildPlist = "TeemoonBuild"

    /// Debug (Xcode's Run, the tests) reads as dev even when git gave no sha. Release is dev only with the stamp.
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static var current: String {
        var info = Bundle.main.infoDictionary ?? [:]
        let url = Bundle.main.url(forResource: buildPlist, withExtension: "plist")
        info[shaKey] = sha(fromBuildPlist: url.flatMap { try? Data(contentsOf: $0) })
        return text(info: info, isDebug: isDebugBuild)
    }

    static func sha(fromBuildPlist data: Data?) -> String? {
        guard let data,
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return present(dict[shaKey] as? String)
    }

    static func text(info: [String: Any]?, isDebug: Bool) -> String {
        text(version: info?["CFBundleShortVersionString"] as? String, build: info?["CFBundleVersion"] as? String,
             isDebug: isDebug, sha: info?[shaKey] as? String)
    }

    /// Dev is the stamp (a present, non-blank sha) or a Debug build.
    static func text(version: String?, build: String?, isDebug: Bool, sha: String?) -> String {
        let line = "teemoon \(present(version) ?? "?") (\(present(build) ?? "?"))"
        if let sha = present(sha) { return line + " · dev " + sha }
        return isDebug ? line + " · dev" : line
    }

    private static func present(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
