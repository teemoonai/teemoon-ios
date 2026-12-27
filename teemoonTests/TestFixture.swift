//
//  TestFixture.swift
//  teemoonTests
//
//  Resolves a file under `teemoonTests/Fixtures/`.
//
//  Every loader used to compute the path from `#filePath`, which is the path of
//  the SOURCE FILE ON THE BUILD MACHINE. That works on a Mac and in a simulator,
//  which share the host filesystem, and fails on a device — where it produced 60+
//  "couldn't be opened because there is no such file" errors naming
//  /Users/someone/dev/... on a phone that has no such directory.
//
//  The Fixtures folder is already copied into the test bundle by the target's
//  Resources phase (the synchronized group picks it up), FLATTENED — every file
//  lands at the bundle root regardless of the subdirectory it lives in. So the
//  bundle is the one copy that exists everywhere, and it is tried first.
//
//  The `#filePath` route stays as a fallback for the things that genuinely are
//  host-only: tests that read teemoon's own SOURCE (LocalModelCatalogTests,
//  LocalInferenceOracleTests) can never work from a bundle, and should skip on
//  device rather than pretend.
//

import Foundation

enum TestFixture {

    /// The bytes of a fixture, by name — `"dcap_pcs_snapshot.json"`, or
    /// `"parsing/whatever.jsonl"` (the subdirectory is ignored in the bundle).
    static func data(_ name: String, file: String = #filePath) throws -> Data {
        try Data(contentsOf: try url(name, file: file))
    }

    /// A fixture stored gzipped (`name` ends in ".gz"), unpacked. Written with `gzip -n`: a ten-byte header, the
    /// deflate stream, crc and length. The length is checked; a header with extra fields is refused.
    static func gunzipped(_ name: String, file: String = #filePath) throws -> Data {
        let packed = try data(name, file: file)
        guard packed.count > 18, packed.prefix(4).elementsEqual([0x1f, 0x8b, 8, 0]) else { throw NotGzip(name: name) }
        let body = packed.subdata(in: packed.startIndex + 10 ..< packed.endIndex - 8)
        let whole = try (body as NSData).decompressed(using: .zlib) as Data
        let length = packed.suffix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard UInt32(truncatingIfNeeded: whole.count) == length else { throw NotGzip(name: name) }
        return whole
    }

    struct NotGzip: Error, CustomStringConvertible {
        let name: String
        var description: String { "fixture '\(name)' is not a plain gzip file, or is cut short" }
    }

    static func string(_ name: String, file: String = #filePath) throws -> String {
        try String(contentsOf: try url(name, file: file), encoding: .utf8)
    }

    /// Bundle first, source tree second.
    static func url(_ name: String, file: String = #filePath) throws -> URL {
        if let bundled = bundled(name) { return bundled }
        let onDisk = URL(fileURLWithPath: file)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        guard FileManager.default.fileExists(atPath: onDisk.path) else {
            throw Missing(name: name)
        }
        return onDisk
    }

    /// Whether a fixture is reachable at all — for tests that must skip rather
    /// than fail where their input cannot exist.
    static func exists(_ name: String, file: String = #filePath) -> Bool {
        (try? url(name, file: file)) != nil
    }

    /// True when teemoon's own SOURCE is reachable.
    ///
    /// A handful of tests read the source itself — "every `supportsTools: true`
    /// carries a note of what was measured", "every error literal is in the
    /// catalog". Those cannot work from a bundle, and on a device there is no
    /// source tree at all, so they are `.enabled(if:)` on this rather than
    /// failing with a path from someone else's Mac.
    static func sourceTreeAvailable(file: String = #filePath) -> Bool {
        FileManager.default.fileExists(atPath: file)
    }

    /// A shared table of `conformance/`, which no bundle carries. A missing one throws: a test that reads none must fail, not pass with no rows
    /// (2026-12-24). Where there is no source tree at all the test is skipped, in the open: `.enabled(if: TestFixture.sourceTreeAvailable())`.
    static func conformance(_ name: String, file: String = #filePath) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("conformance/\(name)"))
    }

    /// Every bundled fixture with this extension. Replaces directory walks,
    /// which have nothing to walk once the resources are flattened.
    static func all(withExtension ext: String) -> [URL] {
        Bundle(for: BundleToken.self)
            .urls(forResourcesWithExtension: ext, subdirectory: nil) ?? []
    }

    private static func bundled(_ name: String) -> URL? {
        let leaf = (name as NSString).lastPathComponent          // drop any subdirectory
        let ext = (leaf as NSString).pathExtension
        let base = (leaf as NSString).deletingPathExtension
        return Bundle(for: BundleToken.self).url(forResource: base, withExtension: ext)
    }

    struct Missing: Error, CustomStringConvertible {
        let name: String
        var description: String {
            "fixture '\(name)' is in neither the test bundle nor the source tree"
        }
    }

    /// Locates the test bundle. `Bundle.main` is the app host, not this bundle.
    private final class BundleToken {}
}
