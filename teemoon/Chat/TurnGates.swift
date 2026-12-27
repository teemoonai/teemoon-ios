//
//  TurnGates.swift
//  teemoon
//
//  What a turn reads again right before each of its requests, for the chat and for Shortcuts.
//

import Foundation

/// The record a turn's next request is sealed to: the one the gate before it read. Never seal to a context captured earlier.
final class TurnSeal: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TEEContext?
    private var movedOn = false
    init(_ context: TEEContext?) { current = context }
    var context: TEEContext? { lock.withLock { current } }
    /// Another record than the turn began with is sealed to: what was said about that one's age is not about this one.
    var hasMoved: Bool { lock.withLock { movedOn } }
    func move(to context: TEEContext) { lock.withLock { current = context; movedOn = true } }
}

@MainActor
struct TurnGates {
    let session: ConfidentialSession
    let place: ConfidentialSession.TurnPlace
    /// The tap's place, address and key; nil only where a test has no store to read it from.
    var sentTo: SendTap.Place?
    var providers: ProviderStore?
    var seal = TurnSeal(nil)
    /// "Send anyway" answered an ask that was about the age of the record the turn began with. Read `coversAge`.
    var ageAccepted = false
    /// An answer about a record's age is about that record: never for the one that took over between two requests.
    private var coversAge: Bool { ageAccepted && !seal.hasMoved }

    /// Approved 2026-12-26 ( 3d): the place a turn was tapped for changed before it went.
    static let placeChangedRefusal = "your setup changed before sending, so nothing was sent. send again."
    /// Approved 2026-12-26: the same between two requests of a turn. Never "nothing was sent".
    static let placeChangedMidTurn = "your setup changed during the reply, so teemoon stopped. send again."

    var placeStillSaved: Bool {
        guard let sentTo, let providers else { return true }
        return sentTo.stillSaved(in: providers) != nil
    }

    private var sealedRecord: AttestationRecord? { seal.context.flatMap { $0.e2eePeer == nil ? nil : $0.attestation } }

    private static func key(_ record: AttestationRecord) -> String { SentBeforeConfirmed.recordKey(for: record) }

    // MARK: Before the first request

    /// The refusal, nil to send. A block stops it; so does a soft change ("couldn't confirm") nobody said "send anyway" to,
    /// which asks on the next send instead of sending now ( 3d); so do its place edited, re-keyed or deleted since the
    /// tap, a record past its hour, and another record than the one the gate marked this send under.
    func beforeFirst() -> String? {
        guard placeStillSaved else { return Self.placeChangedRefusal }
        guard session.ownsTurn(place) else {
            // Another place's session says nothing about this turn's checks; its own record's hour still counts.
            guard let sealedTo = sealedRecord, !coversAge, session.recordExpired(sealedTo) else { return nil }
            return ChatViewModel.postPrepareRefusal(policy: .confirm, acceptedDegrade: false, verdictsPending: false)
        }
        if let refusal = ChatViewModel.postPrepareRefusal(
            policy: session.sendPolicy, acceptedDegrade: session.sendPolicy == .confirm && session.hasConfirmed(pending: session.sendPending),
            verdictsPending: false, framing: session.sendPolicy == .block ? session.blockFraming : nil) { return refusal }
        guard let sealedTo = sealedRecord else { return nil }
        let expired = !coversAge && session.recordExpired(sealedTo)
        if expired { session.refreshAttestationIfStale() }
        guard !expired, let now = session.attestation, Self.key(now) == Self.key(sealedTo) else {
            return ChatViewModel.postPrepareRefusal(policy: .confirm, acceptedDegrade: false, verdictsPending: false)
        }
        return nil
    }

    // MARK: Between two requests

    /// Why the turn ends here, nil to go on. Only a hard failure of this place's own checks stops it, or what makes its
    /// record unusable: a rejected key, a refused pin, its hour (the maintainer's call, 2026-12-22). A newer record that passed
    /// takes the next request over. A session that is another place's by then says nothing about this turn's checks.
    func beforeNext() async -> String? {
        var settled = false
        while true {
            guard placeStillSaved else { return Self.placeChangedMidTurn }
            if session.ownsTurn(place) {
                if session.degradeIsHardFailure {
                    return E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false,
                                        cause: session.e2eeDegradedReason, framing: session.blockFraming).message
                }
                // NVIDIA's answer landed and couldn't be checked here: no evidence, and no next request either.
                if session.gpuAttestation?.uncheckedNoSend == true { return Self.unavailable }
                if let sealedTo = sealedRecord {
                    guard !session.keyRejectedAsks, !session.heldPinRefused, let now = session.attestation else { return Self.unavailable }
                    if Self.key(now) != Self.key(sealedTo) {
                        // Its checks may still run: waited for as a send waits, then everything is read again.
                        if session.sendPending, !settled {
                            await session.settleVerifiers(waitingUpTo: ConfidentialSession.verifierSettleTimeout)
                            settled = true
                            continue
                        }
                        guard session.sendPolicy == .allow, !session.sendPending, ModelCandidates.sameKeyService(now.modelCandidates, sealedTo.modelCandidates),
                              let fresh = session.currentTEEContext(), fresh.e2eePeer != nil else { return Self.unavailable }
                        seal.move(to: fresh)
                    }
                }
            }
            if let sealedTo = sealedRecord, !coversAge, session.recordExpired(sealedTo) { return Self.unavailable }
            return nil
        }
    }

    /// Its own words, not the ask's title: an earlier request of this turn went out, so never "couldn't lock this message".
    private static let unavailable = "end-to-end encryption unavailable"

    // MARK: Before the same message goes to a busy near.ai again

    var placeLeft: Bool { !placeStillSaved || !session.ownsTurn(place) }

    /// Everything a first send asks, since the wait may have outlived any of it: the place, a check past its hour (asked for
    /// again and waited for, as a send does), its verdicts, the ask. nil: try. Never "nothing was sent": earlier tries went out.
    func beforeRetry() async -> String? {
        guard !placeLeft else { return BusyCopy.placeChanged }
        if let record = session.attestation, sealedRecord != nil, session.recordNeedsRefetch(record) {
            _ = await session.prepareTurn(for: place)
            guard !placeLeft else { return BusyCopy.placeChanged }
        }
        // A hard failure says its own line; the rest is what changed while it waited.
        if let why = await beforeNext() { return why == Self.unavailable ? BusyCopy.checksChanged : why == Self.placeChangedMidTurn ? BusyCopy.placeChanged : why }
        guard !placeLeft else { return BusyCopy.placeChanged }
        guard sealedRecord != nil else { return session.sendPolicy == .allow ? nil : BusyCopy.checksChanged }
        let pending = session.sendPending
        let clear = session.sendPolicy == .allow && !pending || session.sendPolicy != .block && session.hasConfirmed(pending: pending)
        return clear ? nil : BusyCopy.checksChanged
    }
}
