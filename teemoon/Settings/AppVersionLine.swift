//
//  AppVersionLine.swift
//  teemoon
//
//  The quiet line at the bottom of Settings. Reads Bundle.main only: never add a network check or analytics here.
//

import Foundation

enum AppVersionLine {
    /// Keys in TeemoonBuild.plist, a resource the "Stamp git sha" phase (scripts/stamp_git_sha.sh) writes; never
    /// on Archive. Not Info.plist keys: stamping the processed Info.plist made a build cycle.
    static let shaKey = "TeemoonGitSHA"
    static let builtAtKey = "TeemoonBuildTime"
    static let buildPlist = "TeemoonBuild"

    /// Debug (Xcode's Run, the tests) reads as beta even when git gave no sha. Release is beta only with the stamp.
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
        let stamp = stamp(fromBuildPlist: url.flatMap { try? Data(contentsOf: $0) })
        info[shaKey] = stamp.sha
        info[builtAtKey] = stamp.builtAt
        return text(info: info, isDebug: isDebugBuild)
    }

    static func stamp(fromBuildPlist data: Data?) -> (sha: String?, builtAt: Date?) {
        guard let data,
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return (nil, nil) }
        let builtAt = present(dict[builtAtKey] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        return (present(dict[shaKey] as? String), builtAt)
    }

    static func sha(fromBuildPlist data: Data?) -> String? { stamp(fromBuildPlist: data).sha }

    static func text(info: [String: Any]?, isDebug: Bool,
                     timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        text(version: info?["CFBundleShortVersionString"] as? String, build: info?["CFBundleVersion"] as? String,
             isDebug: isDebug, sha: info?[shaKey] as? String, builtAt: info?[builtAtKey] as? Date,
             timeZone: timeZone, locale: locale)
    }

    /// Beta is the stamp (a present, non-blank sha) or a Debug build; anything else keeps "teemoon <version> (<build>)".
    static func text(version: String?, build: String?, isDebug: Bool, sha: String?, builtAt: Date? = nil,
                     timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        let version = present(version) ?? "?"
        let sha = present(sha)
        guard sha != nil || isDebug else { return "teemoon \(version) (\(present(build) ?? "?"))" }
        var parts = ["teemoon \(version) beta"]
        if let builtAt, sha != nil { parts.append(builtAtText(builtAt, timeZone: timeZone, locale: locale)) }
        if let sha { parts.append(String(sha.prefix(7))) }
        return parts.joined(separator: " · ")
    }

    /// Dev-only line, pinned to "MMM d, HH:mm" (en_US_POSIX, 24 h) so it reads the same as Android's on any ICU or
    /// device locale. `locale` is accepted for call-site compatibility and deliberately ignored: do not localize it.
    static func builtAtText(_ date: Date, timeZone: TimeZone, locale: Locale = .autoupdatingCurrent) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "MMM d, HH:mm"
        return f.string(from: date)
    }

    private static func present(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
