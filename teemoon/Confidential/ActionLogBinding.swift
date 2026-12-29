//
//  ActionLogBinding.swift
//  teemoon
//
//  Trust scope (a) and (b), 1.1.0: the compose manager's own quote binds the action log, and the boot
//  event log binds compose_hash and os_image_hash to the model node's quote. Pure checks; the spec and
//  the live fixture are conformance/nearai-trust (audit, 2026-10-30).
//

import CryptoKit
import Foundation

/// The TD report inside a TDX quote: the fields the two checks compare.
struct TDReport: Equatable {
    let mrtd: Data
    let mrConfigID: Data
    let rtmr0: Data
    let rtmr1: Data
    let rtmr2: Data
    let rtmr3: Data
    let reportData: Data

    /// Body = quote[48..<632]; offsets inside it from the TDX spec.
    init?(quote: Data) {
        let q = Data(quote)
        guard q.count >= 632 else { return nil }
        let body = Data(q[48..<632])
        func field(_ r: Range<Int>) -> Data { Data(body[r]) }
        mrtd = field(136..<184)
        mrConfigID = field(184..<232)
        rtmr0 = field(328..<376)
        rtmr1 = field(376..<424)
        rtmr2 = field(424..<472)
        rtmr3 = field(472..<520)
        reportData = field(520..<584)
    }

    /// Same TD: never pinned to constants, they change with every OS or compose change.
    func sameTD(as other: TDReport) -> Bool {
        mrtd == other.mrtd && rtmr0 == other.rtmr0 && rtmr1 == other.rtmr1
            && rtmr2 == other.rtmr2 && rtmr3 == other.rtmr3
    }
}

enum ActionLogBinding {
    enum Mismatch: String, Equatable, Sendable {
        /// DCAP didn't verify the compose manager's quote.
        case quote
        /// report_data[0..<32] isn't SHA256 of the canonical actions.
        case actionsHash
        /// report_data[32..<64] isn't the nonce this app sent.
        case nonce
        /// The two quotes come from different TDs.
        case sameTD
        /// The two quotes' TCB verdicts differ.
        case tcbDiffers
    }

    enum Result: Equatable, Sendable {
        case bound
        /// No compose-manager quote in the report: the log is what near.ai reports, not proven.
        case notBound
        /// Intel couldn't be asked about one of the quotes; every local check passed. Soft, never hard.
        case unchecked
        case mismatch(Mismatch)
    }

    /// DCAP's answer, as (a) needs it.
    enum Hardware: Equatable, Sendable { case verified, failed, unchecked }
    /// The two quotes' TCB verdicts.
    enum TCB: Equatable, Sendable { case agree, differ, unchecked }

    /// JSON of the parsed actions array: keys sorted, compact, raw UTF-8. Built from the parsed value, never
    /// a typed struct, so fields this app doesn't know still count.
    static func canonical(_ actions: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(actions) else { return nil }
        return try? JSONSerialization.data(withJSONObject: actions, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// In the spec's order. `hardware` and `tcb` come from DCAP, run on the compose manager's quote exactly as
    /// on the model node's. `nonce` is what this app sent, never the response's own field. An Intel outage
    /// never reads as a mismatch (near-send-gate-rule); the local checks still break hard.
    static func check(actions: Any?, cmQuote: Data?, nodeQuote: Data?, nonce: Data,
                      hardware: Hardware, tcb: TCB) -> Result {
        guard let cmQuote, let actions else { return .notBound }
        guard hardware != .failed, let cm = TDReport(quote: cmQuote) else { return .mismatch(.quote) }
        guard let preimage = canonical(actions),
              Data(SHA256.hash(data: preimage)) == cm.reportData.prefix(32) else { return .mismatch(.actionsHash) }
        guard cm.reportData.suffix(32) == nonce else { return .mismatch(.nonce) }
        guard let nodeQuote, let node = TDReport(quote: nodeQuote), cm.sameTD(as: node) else { return .mismatch(.sameTD) }
        guard tcb != .differ else { return .mismatch(.tcbDiffers) }
        return hardware == .unchecked || tcb == .unchecked ? .unchecked : .bound
    }
}

/// A boot event log read by near.ai's own rule (its SDK since 2026-12-24; conformance/bootlog.json, formal/BootLog.tla): the
/// measurements are the ones named before `system-ready`. Software goes on writing to RTMR3 after the boot, so never take a
/// name's last event, and never read a log that doesn't say where the boot ended.
enum BootLogReplay {
    enum Mismatch: String, Equatable, Sendable {
        case rtmr3
        /// An event in register 3 that isn't a dstack runtime event (nothing hashes its name), or a name with ":" in it (the
        /// digest joins type, name and payload with ":", so another name and payload have the same one).
        case event
        /// A name that is read, twice before `system-ready`.
        case twice
        case noSystemReady
        case eventDigest
        case composeHash
        case osImageHash
        /// near.ai's SDK verified the report, and the app's own list says something else, or can't be read.
        case otherReading
    }

    enum Result: Equatable, Sendable {
        case matches
        /// No boot event log, or its boot names no compose file.
        case absent
        case mismatch(Mismatch)
    }

    struct Entry: Equatable {
        let imr: Int
        let eventType: UInt32
        let digest: Data
        let event: String
        let payload: Data
    }

    /// What the log measured, in hex as near.ai's SDK gives it. nil: the boot named none, or an empty one.
    struct Measured: Equatable, Sendable {
        var composeHash, osImageHash, instanceID, mrKMS: String?
        /// The payload as served: JSON.
        var keyProvider: Data?
    }

    enum Reading: Equatable, Sendable {
        /// No boot event log.
        case absent
        case mismatch(Mismatch)
        case measured(Measured)

        var measured: Measured? { if case .measured(let m) = self { m } else { nil } }
    }

    /// dstack's runtime event, the only type register 3 holds.
    static let runtimeEventType: UInt32 = 0x0800_0001

    /// One of a report's logs. imr and event_type arrive as numbers or as decimal strings.
    static func entries(from json: Any?) -> [Entry]? {
        guard let rows = json as? [[String: Any]] else { return nil }
        func int(_ v: Any?) -> Int? {
            if let n = v as? NSNumber { return n.intValue }
            if let s = v as? String { return Int(s) }
            return nil
        }
        var out: [Entry] = []
        for row in rows {
            guard let imr = int(row["imr"]), let type = int(row["event_type"]), let t = UInt32(exactly: type),
                  let digest = (row["digest"] as? String).flatMap({ try? Data(hexString: $0) }),
                  let payload = (row["event_payload"] as? String).flatMap({ try? Data(hexString: $0) }) else { return nil }
            out.append(Entry(imr: imr, eventType: t, digest: digest, event: row["event"] as? String ?? "", payload: payload))
        }
        return out
    }

    /// SHA384(u32le(event_type) || ":" || event || ":" || payload).
    static func digest(of e: Entry) -> Data {
        var bytes = withUnsafeBytes(of: e.eventType.littleEndian) { Data($0) }
        bytes.append(Data(":".utf8)); bytes.append(Data(e.event.utf8)); bytes.append(Data(":".utf8)); bytes.append(e.payload)
        return Data(SHA384.hash(data: bytes))
    }

    static func replay(_ entries: [Entry]) -> Data {
        entries.filter { $0.imr == 3 }.reduce(Data(count: 48)) { Data(SHA384.hash(data: $0 + digest(of: $1))) }
    }

    /// The logs a report carries, in the order they are tried: its own `event_log` and `info.tcb_info.event_log`. One it doesn't have,
    /// or has empty, is not there; one nobody can read is nil. The compose manager's log is not one of them: it comes with its own
    /// quote, taken at another moment, so it is rightly longer or shorter.
    private static func logs(of report: [String: Any]) -> [[Entry]?] {
        func decoded(_ log: Any?) -> Any? {
            guard let text = log as? String else { return log }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text
        }
        let tcb = ModelCandidates.tcbInfo(report["info"] as? [String: Any])
        return [report["event_log"], tcb?["event_log"]].map(decoded).filter { log in
            guard let log, !(log is NSNull) else { return false }
            return (log as? [Any])?.isEmpty != true
        }.map { entries(from: $0) }
    }

    /// Whether `log` says nothing against `proven`, the log the quote proves. Over register 3, by type, name and payload (one list
    /// states the digests and another leaves them empty): one is an exact beginning of the other. Where `log` goes on, nothing is read
    /// from the rest, but it may not name an identity, which would be a claim of another guest.
    private static func agrees(_ log: [Entry], with proven: [Entry]) -> Bool {
        let mine = log.filter { $0.imr == 3 }, theirs = proven.filter { $0.imr == 3 }
        return zip(mine, theirs).allSatisfy { a, b in
            a.eventType == b.eventType && Data(a.event.utf8) == Data(b.event.utf8) && a.payload == b.payload
        } && !mine.dropFirst(theirs.count).contains { identityEvents.contains($0.event) }
    }

    /// What a report's boot measured. near.ai sends the log more than once, and a copy can be from before the guest's last events: it
    /// appends one each time a replica's key changes. The first copy that replays to the quote's register 3 is the log and every fact
    /// comes from it; the other may be behind it or go on beyond it (`agrees`). conformance/bootlog.json `reports`.
    static func read(report: [String: Any], nodeRTMR3: Data) -> Reading {
        let logs = logs(of: report)
        guard !logs.isEmpty else { return .absent }
        let readings = logs.map { log in log.map { read(entries: $0, nodeRTMR3: nodeRTMR3) } }
        guard let at = readings.firstIndex(where: { $0?.measured != nil }), let chosen = logs[at], let said = readings[at] else {
            // None replays: what is wrong with info.tcb_info's list, else with the first that can be read.
            let tcb = ModelCandidates.tcbInfo(report["info"] as? [String: Any])
            if let own = entries(from: tcb?["event_log"]), case .mismatch(let why) = read(entries: own, nodeRTMR3: nodeRTMR3) { return .mismatch(why) }
            for case .mismatch(let why)? in readings { return .mismatch(why) }
            return .mismatch(.otherReading)
        }
        for log in logs {
            guard let log else { return .mismatch(.otherReading) }
            if log.contains(where: { $0.imr == 3 && !$0.digest.isEmpty && $0.digest != digest(of: $0) }) { return .mismatch(.eventDigest) }
            guard agrees(log, with: chosen) else { return .mismatch(.otherReading) }
        }
        return said
    }

    static func check(report: [String: Any], nodeRTMR3: Data, appCompose: String?, osImageHash: Data?) -> Result {
        check(read(report: report, nodeRTMR3: nodeRTMR3), appCompose: appCompose, osImageHash: osImageHash)
    }

    /// The events of the boot that name the guest.
    private static let identityEvents: Set<String> = ["compose-hash", "os-image-hash", "instance-id", "mr-kms", "app-id", "key-provider"]

    /// Every entry of register 3 is held to the rule, the ones after `system-ready` too; only the ones before it name anything.
    static func read(entries: [Entry]?, nodeRTMR3: Data) -> Reading {
        guard let entries, !entries.isEmpty else { return .absent }
        var named: [String: Data] = [:], boot = true
        for e in entries where e.imr == 3 {
            guard e.eventType == runtimeEventType, !e.event.utf8.contains(UInt8(ascii: ":")) else { return .mismatch(.event) }
            guard e.digest.isEmpty || e.digest == digest(of: e) else { return .mismatch(.eventDigest) }
            guard boot else { continue }
            switch e.event {
            case "system-ready": boot = false
            case _ where identityEvents.contains(e.event):
                if named.updateValue(e.payload, forKey: e.event) != nil { return .mismatch(.twice) }
            default: break
            }
        }
        guard !boot else { return .mismatch(.noSystemReady) }
        guard replay(entries) == nodeRTMR3 else { return .mismatch(.rtmr3) }
        func value(_ name: String) -> Data? { named[name].flatMap { $0.isEmpty ? nil : $0 } }
        return .measured(Measured(composeHash: value("compose-hash")?.hexString, osImageHash: value("os-image-hash")?.hexString,
                                  instanceID: value("instance-id")?.hexString, mrKMS: value("mr-kms")?.hexString, keyProvider: value("key-provider")))
    }

    /// The enclave's instance id as dstack measured it. nil is no id. Never read `info.instance_id` for this.
    static func instanceID(entries: [Entry]?, nodeRTMR3: Data) -> String? {
        read(entries: entries, nodeRTMR3: nodeRTMR3).measured?.instanceID
    }

    /// A report's logs (`read(report:)`) against its own quote.
    static func read(report: [String: Any], nodeQuoteHex: String?) -> Reading {
        guard let quote = nodeQuoteHex.flatMap({ try? Data(hexString: $0) }), let node = TDReport(quote: quote) else { return .absent }
        return read(report: report, nodeRTMR3: node.rtmr3)
    }

    static func instanceID(report: [String: Any], nodeQuoteHex: String?) -> String? {
        read(report: report, nodeQuoteHex: nodeQuoteHex).measured?.instanceID
    }

    static func check(entries: [Entry]?, nodeRTMR3: Data, appCompose: String?, osImageHash: Data?) -> Result {
        check(read(entries: entries, nodeRTMR3: nodeRTMR3), appCompose: appCompose, osImageHash: osImageHash)
    }

    private static func check(_ reading: Reading, appCompose: String?, osImageHash: Data?) -> Result {
        let measured: Measured
        switch reading {
        case .absent: return .absent
        case .mismatch(let why): return .mismatch(why)
        case .measured(let m): measured = m
        }
        guard let compose = measured.composeHash else { return .absent }
        guard let appCompose, compose == Data(SHA256.hash(data: Data(appCompose.utf8))).hexString else { return .mismatch(.composeHash) }
        if let os = measured.osImageHash, let osImageHash, os != osImageHash.hexString { return .mismatch(.osImageHash) }
        return .matches
    }
}
