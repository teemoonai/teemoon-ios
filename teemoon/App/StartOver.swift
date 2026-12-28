//
//  StartOver.swift
//  teemoon
//
//  teemoon play only: settings → start over. Never remove the `#if PLAY` — this deletes every chat and key.
//  The row writes a marker and quits; the wipe runs at the next launch, before any store is open (StartOverTests).
//

#if PLAY
import Foundation
import Security
import os

struct StartOver {
    /// "keep downloaded gemma" starts on: the weights are gigabytes and re-downloading them tests nothing.
    static let keepModelsByDefault = true

    private struct Request: Codable { var keepModels: Bool }

    let marker: URL
    /// Directories whose CONTENTS go; the directories stay.
    let roots: [URL]
    /// Kept, with everything under them, when the request keeps models.
    let keptWhenKeepingModels: [URL]
    let defaults: UserDefaults
    let defaultsDomains: [String]
    let wipeKeychain: () -> Void

    private static let log = Logger(subsystem: "ai.teemoon", category: "start-over")

    /// This app's container and app group.
    static var app: StartOver {
        let fm = FileManager.default
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let bundleID = Bundle.main.bundleIdentifier ?? "ai.teemoon.app.play"
        let groupID = ShareInbox.appGroupID(bundleID: bundleID)
        var roots = [support,
                     fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                     fm.urls(for: .cachesDirectory, in: .userDomainMask)[0],
                     fm.temporaryDirectory]
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) { roots.append(group) }
        return StartOver(marker: library.appending(path: "teemoon-start-over.json"), roots: roots,
                         keptWhenKeepingModels: [support.appending(path: "LocalModels")],
                         defaults: .standard, defaultsDomains: [bundleID, groupID],
                         wipeKeychain: wipeAppKeychain)
    }

    /// The row: remember what was asked. Nothing is deleted while the stores are open.
    func request(keepModels: Bool) throws {
        try JSONEncoder().encode(Request(keepModels: keepModels)).write(to: marker, options: .atomic)
    }

    /// At launch, before anything opens a file: wipe if a request is waiting. Returns whether it wiped.
    @discardableResult
    func runIfPending() -> Bool {
        guard let data = try? Data(contentsOf: marker) else { return false }
        let keep = (try? JSONDecoder().decode(Request.self, from: data))?.keepModels ?? Self.keepModelsByDefault
        for url in Self.plan(roots: roots, keep: keep ? keptWhenKeepingModels : []) {
            do { try FileManager.default.removeItem(at: url) } catch { Self.log.error("could not delete \(url.lastPathComponent): \(error)") }
        }
        for domain in defaultsDomains {
            defaults.removePersistentDomain(forName: domain)
            UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
        }
        wipeKeychain()
        try? FileManager.default.removeItem(at: marker)
        Self.log.notice("started over (kept models: \(keep))")
        return true
    }

    /// Everything under `roots` except `keep` and the directories on the way to it.
    static func plan(roots: [URL], keep: [URL], fileManager fm: FileManager = .default) -> [URL] {
        let kept = keep.map { $0.standardizedFileURL.path }
        func walk(_ dir: URL) -> [URL] {
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            return children.flatMap { child -> [URL] in
                let path = child.standardizedFileURL.path
                if kept.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return [] }
                if kept.contains(where: { $0.hasPrefix(path + "/") }) { return walk(child) }
                return [child]
            }
        }
        return roots.flatMap(walk)
    }

    /// Every item this app's keychain groups hold. Play's groups are its own (bundle-derived), so no other app's.
    static func wipeAppKeychain() {
        for itemClass in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassKey, kSecClassCertificate,
                          kSecClassIdentity] {
            let status = SecItemDelete([kSecClass: itemClass] as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                log.error("keychain wipe failed for a class: \(status)")
            }
        }
    }
}
#endif
