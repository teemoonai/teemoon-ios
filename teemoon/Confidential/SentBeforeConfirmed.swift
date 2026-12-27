//
//  SentBeforeConfirmed.swift
//  teemoon
//
//  Message.sentBeforeConfirmed: a sealed send that left before its attestation record was confirmed. The reply
//  machine writes it once; only `settle` rewrites it, when that record's verdict settles (reply-machine.json).
//

import Foundation
import SwiftData

enum SentBeforeConfirmed {
    enum Outcome: String, CaseIterable, Sendable {
        case pass, hardFail, unsettled
        /// Of the record's own checks once they have ended (reply-machine.json `settles`). Only evidence of a failure is one: a block worded as unconfirmed,
        /// still checking or couldn't check leaves the mark as it is.
        init(policy: TrustSendPolicy, framing: BlockFraming?) {
            self = policy == .block && framing == .failed ? .hardFail : policy == .allow ? .pass : .unsettled
        }
    }

    /// Mark ids; their words live with the view that shows them.
    enum Mark: String, CaseIterable, Sendable {
        case sentWhileChecking = "mark.sentWhileChecking"
        case sentUnconfirmed = "mark.sentUnconfirmed"
        case checkFailedAfterSend = "mark.checkFailedAfterSend"
    }

    /// `<fetchedAt, epoch ms>|<nonce>`, the record a send went out on.
    static func recordKey(fetchedAt: Date, nonce: String) -> String {
        "\(Int64((fetchedAt.timeIntervalSince1970 * 1000).rounded(.down)))|\(nonce)"
    }

    /// The key of the record a send went out on (Android: gatewayNonce, else gpuNonce).
    static func recordKey(for record: AttestationRecord) -> String {
        recordKey(fetchedAt: record.fetchedAt, nonce: record.gatewayNonce ?? record.gpuNonce ?? record.modelNonce ?? "-")
    }

    /// What a sealed send writes when the gate lets it go, which is what was known then: pending = its verdicts were
    /// still out (the user confirmed); unconfirmed = the checks had ended without confirming the hardware and the user
    /// sent anyway; nil = a confirmed record. Never a failure: a hard failure sends nothing.
    static func atSend(sealed: Bool, pending: Bool, policy: TrustSendPolicy, record: AttestationRecord?) -> String? {
        guard sealed, let record else { return nil }
        let key = recordKey(for: record)
        if pending { return Self.pending(key) }
        return policy == .confirm ? unconfirmed(key) : nil
    }

    static func pending(_ recordKey: String) -> String { "pending|\(recordKey)" }
    /// A version before 1.2.2 doesn't know the word: no line, and not counted as end-to-end encrypted.
    static func unconfirmed(_ recordKey: String) -> String { "unconfirmed|\(recordKey)" }
    /// Written by a real failure alone. 1.2.1 and before wrote it for "send anyway" too, and nothing stored tells the two apart: such a row stays.
    static func failed(_ recordKey: String) -> String { "failed|\(recordKey)" }

    /// The value after `recordKey`'s verdict settles. Rows of other records, nil and failed rows never change.
    static func resolved(_ value: String?, recordKey: String, outcome: Outcome) -> String? {
        guard value == pending(recordKey) || value == unconfirmed(recordKey) else { return value }
        switch outcome {
        case .pass: return nil
        case .hardFail: return failed(recordKey)
        case .unsettled: return value
        }
    }

    static func mark(_ value: String?) -> Mark? {
        guard let value else { return nil }
        if value.hasPrefix("pending|") { return .sentWhileChecking }
        if value.hasPrefix("unconfirmed|") { return .sentUnconfirmed }
        if value.hasPrefix("failed|") { return .checkFailedAfterSend }
        return nil
    }

    /// The report and counters count a message as end-to-end encrypted only when this is nil.
    static func countsAsE2EE(_ value: String?) -> Bool { value == nil }

    /// The session's count of end-to-end encrypted messages (reply-machine.json `counting`). A reply that went out before its record was confirmed counts once
    /// that record, and no other, passes.
    struct Count: Equatable, Sendable {
        private(set) var messages = 0
        /// By the stored mark's own record; one whose record was replaced stays here, uncounted.
        private var held: [String: Int] = [:]

        /// A sealed reply ended; `mark`: what is stored on it now. The question and the reply: two messages.
        mutating func ended(mark: String?) {
            if countsAsE2EE(mark) { messages += 2 }
            else if let mark, mark.hasPrefix("pending|") || mark.hasPrefix("unconfirmed|"), let bar = mark.firstIndex(of: "|") {
                held[String(mark[mark.index(after: bar)...]), default: 0] += 2
            }
        }

        mutating func settled(recordKey: String, outcome: Outcome) {
            guard outcome != .unsettled, let waiting = held.removeValue(forKey: recordKey), outcome == .pass else { return }
            messages += waiting
        }
    }

    /// Rewrites every stored row still pending or unconfirmed on `recordKey`. Returns how many changed.
    @MainActor @discardableResult
    static func settle(recordKey: String, outcome: Outcome, in context: ModelContext) throws -> Int {
        guard outcome != .unsettled else { return 0 }
        let out: String? = pending(recordKey), unsure: String? = unconfirmed(recordKey)
        let rows = try context.fetch(FetchDescriptor<Message>(predicate: #Predicate {
            $0.sentBeforeConfirmed == out || $0.sentBeforeConfirmed == unsure
        }))
        for row in rows { row.sentBeforeConfirmed = resolved(row.sentBeforeConfirmed, recordKey: recordKey, outcome: outcome) }
        if !rows.isEmpty { try context.save() }
        return rows.count
    }
}
