//
//  PublicAttestationCache.swift
//  teemoon
//
//  Intel PCS collateral and NVIDIA's NRAS key set, kept across launches so a cold launch skips those fetches.
//  Public, signed data only: never put a quote, nonce, key, IP or anything per-user in these files.
//  CollateralDiskCacheTests and NRASKeysDiskCacheTests pin the rules.
//

import CryptoKit
import Foundation

/// Wall clock, a monotonic clock that counts sleep, and which boot they belong to. Effective time is the stricter of
/// wall and monotonic, so setting the clock back never extends a stored item's use.
struct AttestationClock: Sendable {
    struct Reading: Sendable, Codable, Equatable {
        var wall: Double
        var mono: Double
        /// nil when the boot can't be named: then no elapsed time is carried across readings.
        var boot: String?
    }

    let read: @Sendable () -> Reading

    static let system = AttestationClock {
        Reading(wall: Date().timeIntervalSince1970,
                mono: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000,
                boot: bootID)
    }

    static func fixed(_ wall: Double, mono: Double = 1_000, boot: String? = "boot-1") -> AttestationClock {
        AttestationClock { Reading(wall: wall, mono: mono, boot: boot) }
    }

    /// kern.bootsessionuuid, else kern.boottime (which moves with a clock change, so a change reads as a new boot).
    static let bootID: String? = {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 { return String(cString: buffer) }
        }
        var boot = timeval()
        size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return nil }
        return "boottime-\(boot.tv_sec)"
    }()

    static func sameBoot(_ stamp: Reading, _ now: Reading) -> Bool {
        stamp.boot != nil && stamp.boot == now.boot && now.mono >= stamp.mono
    }

    /// The latest time `now` can honestly be, given that `stamp` was read earlier. After a reboot only the stamp's
    /// wall time is a floor.
    static func effective(_ now: Reading, since stamp: Reading) -> Double {
        sameBoot(stamp, now) ? max(now.wall, stamp.wall + (now.mono - stamp.mono)) : max(now.wall, stamp.wall)
    }
}

/// The window dcap-qvl holds collateral to, read from the signed bytes on every load: never from a stored date.
struct CollateralWindow: Equatable, Sendable {
    /// Latest issueDate / thisUpdate across the four items.
    let notBefore: Double
    /// Earliest nextUpdate across the four items.
    let notAfter: Double

    /// nil when any item's dates can't be read: such collateral is never kept or served from disk.
    init?(fields: [String: String]) {
        guard let tcb = fields["tcb_info"].flatMap(Self.jsonDates),
              let qe = fields["qe_identity"].flatMap(Self.jsonDates),
              let pck = fields["pck_crl"].flatMap({ try? Data(hexString: $0) }).flatMap(Self.crlDates),
              let root = fields["root_ca_crl"].flatMap({ try? Data(hexString: $0) }).flatMap(Self.crlDates)
        else { return nil }
        let all = [tcb, qe, pck, root]
        notBefore = all.map { $0.issued }.max()!
        notAfter = all.map { $0.next }.min()!
        guard notBefore < notAfter else { return nil }
    }

    /// `issueDate` / `nextUpdate` of a TCB info or QE identity body.
    static func jsonDates(_ raw: String) -> (issued: Double, next: Double)? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let issued = (object["issueDate"] as? String).flatMap(iso8601),
              let next = (object["nextUpdate"] as? String).flatMap(iso8601) else { return nil }
        return (issued, next)
    }

    static func iso8601(_ s: String) -> Double? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: s) { return d.timeIntervalSince1970 }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: s)?.timeIntervalSince1970
    }

    /// thisUpdate / nextUpdate of a DER CRL: CertificateList { TBSCertList { version?, signature, issuer, thisUpdate,
    /// nextUpdate, … } … }. A CRL with no nextUpdate is never kept.
    static func crlDates(_ der: Data) -> (issued: Double, next: Double)? {
        let b = [UInt8](der)
        guard let list = tlv(b, 0, end: b.count), list.tag == 0x30,
              let tbs = tlv(b, list.start, end: list.end), tbs.tag == 0x30,
              var item = tlv(b, tbs.start, end: tbs.end) else { return nil }
        if item.tag == 0x02 {
            guard let next = tlv(b, item.end, end: tbs.end) else { return nil }
            item = next
        }
        guard item.tag == 0x30, let issuer = tlv(b, item.end, end: tbs.end), issuer.tag == 0x30,
              let this = tlv(b, issuer.end, end: tbs.end), let issued = derTime(b, this),
              let nextItem = tlv(b, this.end, end: tbs.end), let next = derTime(b, nextItem) else { return nil }
        return (issued, next)
    }

    private struct TLV { let tag: UInt8; let start: Int; let end: Int }

    private static func tlv(_ b: [UInt8], _ i: Int, end: Int) -> TLV? {
        guard i + 1 < end else { return nil }
        let first = b[i + 1]
        var start = i + 2
        var length = 0
        if first & 0x80 == 0 {
            length = Int(first)
        } else {
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4, start + count <= end else { return nil }
            for j in 0..<count { length = (length << 8) | Int(b[start + j]) }
            start += count
        }
        guard start + length <= end else { return nil }
        return TLV(tag: b[i], start: start, end: start + length)
    }

    /// UTCTime (YYMMDDHHMMSSZ, RFC 5280: YY < 50 is 20YY) or GeneralizedTime (YYYYMMDDHHMMSSZ). Nothing else.
    private static func derTime(_ b: [UInt8], _ t: TLV) -> Double? {
        guard let s = String(bytes: b[t.start..<t.end], encoding: .ascii), s.hasSuffix("Z") else { return nil }
        let digits = Array(s.dropLast())
        guard digits.allSatisfy(\.isNumber) else { return nil }
        func n(_ r: Range<Int>) -> Int { Int(String(digits[r]))! }
        let year: Int
        let rest: Int
        switch (t.tag, digits.count) {
        case (0x17, 12): year = n(0..<2) < 50 ? 2000 + n(0..<2) : 1900 + n(0..<2); rest = 2
        case (0x18, 14): year = n(0..<4); rest = 4
        default: return nil
        }
        var c = DateComponents()
        c.year = year; c.month = n(rest..<rest + 2); c.day = n(rest + 2..<rest + 4)
        c.hour = n(rest + 4..<rest + 6); c.minute = n(rest + 6..<rest + 8); c.second = n(rest + 8..<rest + 10)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: c)?.timeIntervalSince1970
    }
}

/// Intel's per-FMSPC collateral on disk. A hit is only a skipped fetch: dcap-qvl still checks every signature and
/// chain on every use, and gets the same bytes a fetch would have given. Never serve an entry past its window.
struct CollateralDiskCache: Sendable {
    static let maxEntries = 32
    static let maxBytes = 4 << 20
    static let fieldNames: Set<String> = [
        "pck_crl_issuer_chain", "root_ca_crl", "pck_crl", "tcb_info_issuer_chain", "tcb_info", "tcb_info_signature",
        "qe_identity_issuer_chain", "qe_identity", "qe_identity_signature",
    ]
    static let app = CollateralDiskCache(
        file: ProtectedFile(url: URL.applicationSupportDirectory.appending(path: "intel-pcs-collateral.json")))

    let file: ProtectedFile
    var clock: AttestationClock = .system

    /// One lock for every copy: reads and writes are read-modify-write of one file.
    private static let lock = NSLock()

    struct Stored: Codable {
        var version = 1
        /// The latest clock reading any write saw: effective time never goes below it.
        var highWater: AttestationClock.Reading
        var entries: [Entry]
    }

    struct Entry: Codable {
        let key: String
        let fetchedAt: Double
        let fields: [String: String]
        /// SHA-256 of key and fields: a torn or bit-rotted entry is skipped, so it is fetched, not failed.
        let digest: String
    }

    static func digest(key: String, fields: [String: String]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(key.utf8))
        for name in fields.keys.sorted() {
            hasher.update(data: Data([0]))
            hasher.update(data: Data(name.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(fields[name]!.utf8))
        }
        return Data(hasher.finalize()).hexString
    }

    /// An entry read from disk, and the time it was read at: in memory it runs out on the same clocks.
    struct Kept: Sendable {
        let fields: [String: String]
        let notAfter: Double
        let readAt: AttestationClock.Reading
        /// The effective time at `readAt` (wall, monotonic, the file's floor and the items' issue dates).
        let effective: Double

        func expired(at now: AttestationClock.Reading) -> Bool {
            !AttestationClock.sameBoot(readAt, now) || now.wall >= notAfter
                || effective + (now.mono - readAt.mono) >= notAfter
        }
    }

    /// The fields for `key`, or nil (fetch, exactly as with no cache).
    func fields(for key: String) -> Kept? {
        Self.lock.withLock {
            let now = clock.read()
            guard var stored = load() else { return nil }
            let base = AttestationClock.effective(now, since: stored.highWater)
            // The floor follows every launch, so a reboot plus a clock set back can't reach behind the last one.
            if !AttestationClock.sameBoot(stored.highWater, now) || base > stored.highWater.wall + 3600 {
                stored.highWater = AttestationClock.Reading(wall: base, mono: now.mono, boot: now.boot)
                write(&stored)
            }
            guard let entry = stored.entries.last(where: { $0.key == key }),
                  Set(entry.fields.keys) == Self.fieldNames,
                  entry.digest == Self.digest(key: key, fields: entry.fields),
                  let window = CollateralWindow(fields: entry.fields) else { return nil }
            let effective = max(base, entry.fetchedAt, window.notBefore)
            guard effective < window.notAfter else { return nil }
            return Kept(fields: entry.fields, notAfter: window.notAfter, readAt: now, effective: effective)
        }
    }

    /// Keeps a successful fetch. Never call it for a failed or partial fetch.
    func store(_ fields: [String: String], for key: String) {
        guard Set(fields.keys) == Self.fieldNames, let window = CollateralWindow(fields: fields) else { return }
        Self.lock.withLock {
            let now = clock.read()
            var stored = load() ?? Stored(highWater: now, entries: [])
            let effective = AttestationClock.effective(now, since: stored.highWater)
            guard max(effective, window.notBefore) < window.notAfter else { return }
            stored.highWater = AttestationClock.Reading(wall: effective, mono: now.mono, boot: now.boot)
            stored.entries.removeAll { $0.key == key }
            stored.entries.append(Entry(key: key, fetchedAt: effective, fields: fields,
                                        digest: Self.digest(key: key, fields: fields)))
            stored.entries.sort { $0.fetchedAt < $1.fetchedAt }
            if stored.entries.count > Self.maxEntries { stored.entries.removeFirst(stored.entries.count - Self.maxEntries) }
            write(&stored)
        }
    }

    /// dcap-qvl rejected collateral for `key`: the disk copy goes with the memory one.
    func remove(_ key: String) {
        Self.lock.withLock {
            guard var stored = load() else { file.remove(); return }
            stored.entries.removeAll { $0.key == key }
            if stored.entries.isEmpty { file.remove() } else { write(&stored) }
        }
    }

    func clear() { Self.lock.withLock { file.remove() } }

    /// Oldest first out until it fits the byte cap; a write that fails leaves no file rather than a stale one.
    private func write(_ stored: inout Stored) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        while !stored.entries.isEmpty {
            guard let data = try? encoder.encode(stored) else { break }
            if data.count <= Self.maxBytes {
                if (try? file.write(data)) == nil { file.remove() }
                return
            }
            stored.entries.removeFirst()
        }
        file.remove()
    }

    private func load() -> Stored? {
        guard case .data(let data) = file.read(), data.count <= Self.maxBytes,
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1 else { return nil }
        return stored
    }
}

/// NVIDIA's NRAS key set on disk, for the same hour the in-memory copy is kept, and only within the boot it was
/// fetched in. A key in it still has to verify the NRAS token's signature on every use (`NRASService.checkToken`).
struct NRASKeysDiskCache: Sendable {
    static let maxAge: Double = 3600
    static let maxBytes = 256 << 10
    static let app = NRASKeysDiskCache(
        file: ProtectedFile(url: URL.applicationSupportDirectory.appending(path: "nvidia-nras-jwks.json")))

    let file: ProtectedFile
    var clock: AttestationClock = .system

    struct Stored: Codable {
        var version = 1
        let fetched: AttestationClock.Reading
        let jwks: Data
        let digest: String
    }

    /// The key set and when it was fetched, or nil (fetch, exactly as with no cache).
    func keys() -> (data: Data, fetched: AttestationClock.Reading)? {
        let now = clock.read()
        guard case .data(let raw) = file.read(), raw.count <= Self.maxBytes,
              let stored = try? JSONDecoder().decode(Stored.self, from: raw), stored.version == 1,
              stored.digest == SHA256.hash(data: stored.jwks).hexDigest,
              Self.usable(stored.fetched, now: now),
              let object = try? JSONSerialization.jsonObject(with: stored.jwks) as? [String: Any],
              object["keys"] is [[String: Any]] else { return nil }
        return (stored.jwks, stored.fetched)
    }

    func store(_ jwks: Data, fetched: AttestationClock.Reading) {
        guard jwks.count <= Self.maxBytes,
              let data = try? JSONEncoder().encode(Stored(fetched: fetched, jwks: jwks,
                                                          digest: SHA256.hash(data: jwks).hexDigest)) else { return }
        if (try? file.write(data)) == nil { file.remove() }
    }

    func clear() { file.remove() }

    /// The existing 1 h rule, measured on both clocks; a reboot or a clock change since the fetch ends it.
    static func usable(_ fetched: AttestationClock.Reading, now: AttestationClock.Reading) -> Bool {
        AttestationClock.sameBoot(fetched, now)
            && now.wall >= fetched.wall && now.wall - fetched.wall < maxAge
            && now.mono - fetched.mono < maxAge
    }
}

/// Both files. Deleting the last near.ai provider clears them.
struct PublicAttestationCache: Sendable {
    static let app = PublicAttestationCache(collateral: .app, nrasKeys: .app)
    let collateral: CollateralDiskCache
    let nrasKeys: NRASKeysDiskCache

    func clear() {
        collateral.clear()
        nrasKeys.clear()
    }
}

private extension SHA256.Digest {
    var hexDigest: String { Data(self).hexString }
}
