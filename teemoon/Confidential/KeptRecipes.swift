//
//  KeptRecipes.swift
//  teemoon
//
//  The model recipes that hashed to what the action log pins, so GitHub isn't asked for the same file on every check, and the build proofs its
//  images were verified with, so a proof can be checked again without GitHub (`ProvenanceService.lookedAtAgain`).
//

import CryptoKit
import Foundation

/// Public files in the caches folder. The bytes are kept, never the verdict: they are hashed again each time they are read.
struct KeptRecipes: Sendable {
    static let most = 16
    let folder: URL
    var most = KeptRecipes.most

    /// The app's own; nil for a service on a session of its own (a test's stub).
    static func of(_ session: URLSession) -> KeptRecipes? {
        guard session === URLSession.shared, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return KeptRecipes(folder: caches.appending(path: "recipes", directoryHint: .isDirectory))
    }

    /// GitHub's answers with the build proofs, as many as there are verdicts kept.
    static func proofs(of session: URLSession) -> KeptRecipes? {
        of(session).map { KeptRecipes(folder: $0.folder.deletingLastPathComponent().appending(path: "build-proofs", directoryHint: .isDirectory), most: ProvenanceService.mostVerified) }
    }

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// One name per commit, path and pin: the same bytes under another commit were never fetched from it.
    private func file(_ commit: String, _ path: String, _ sha256: String) -> URL {
        folder.appending(path: Self.digest(Data("\(commit)\n\(path)\n\(sha256.lowercased())".utf8)))
    }

    func recipe(commit: String, path: String, sha256: String) -> Data? {
        let file = file(commit, path, sha256)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if Self.digest(data) == sha256.lowercased() { return data }
        try? FileManager.default.removeItem(at: file)
        return nil
    }

    func keep(_ data: Data, commit: String, path: String, sha256: String) {
        guard Self.digest(data) == sha256.lowercased() else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(commit, path, sha256), options: .atomic)
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > most else { return }
        func time(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for old in files.map({ ($0, time($0)) }).sorted(by: { $0.1 > $1.1 }).dropFirst(most) { try? fm.removeItem(at: old.0) }
    }
}
