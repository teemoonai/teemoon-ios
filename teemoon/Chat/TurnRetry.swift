//
//  TurnRetry.swift
//  teemoon
//
//  The one retry of a turn that failed, was stopped before a word, or never left: where it is drawn.
//

import Foundation

/// Exactly one of the error card, the line under the reply and the question's row offers the newest turn's retry. The transcript draws
/// this: never decide a retry in a view, or two show up, or none (a photo without text has no bubble for the ring).
struct TurnRetry {
    /// What the error card under the chat offers. `ownAction`: a new key is the only way on; its card sends again.
    enum Card: Equatable { case none, plain, ownAction }

    /// Only a missing key or a 401 is about the key for certain. A 403 can be a region or a model the account may not use, and a 400
    /// can be anything: beside the key card or "turn off web search" they keep the plain retry, or a wrong guess is a dead end.
    static func card(for error: LLMError?, keyFix: KeyFixModel.Kind?) -> Card {
        guard let error else { return .none }
        switch keyFix {
        case .missing?: return .ownAction
        case .rejected?: return error.httpStatus == 403 ? .plain : .ownAction
        case nil: return .plain
        }
    }

    struct Target: Equatable {
        let question: UUID
        /// "retry on gemma 4 e2b" for a phone-only question; nil: the ordinary retry.
        let label: String?
    }

    /// The error card's retry; nil: it draws none.
    let card: Target?
    /// The card says how the turn ended and how to go on: no ring and no "didn't finish" line beside it.
    let saidByCard: Bool

    private let heldRows: ChatViewModel.HeldRows
    private let failed: UUID?
    private let newest: Message?
    /// The question the newest reply's line asks again.
    private let lined: UUID?
    /// The question that wears the ring.
    let ring: UUID?
    private let underWay: Bool

    /// `failed`: ChatViewModel.errorRetryQuestionID. `unsent`: ChatViewModel.unsentQuestionID. `underWay`: ChatViewModel.turnUnderWay,
    /// the condition a tap is refused by: no retry is drawn then, and the card still says how the turn ended.
    init(messages: [Message], heldRows: ChatViewModel.HeldRows, card kind: Card, failed: UUID?, unsent: UUID?, underWay: Bool) {
        let target = kind != .plain ? nil : failed.flatMap { id in
            heldRows.offersRetry(id, ordinary: true) ? Target(question: id, label: heldRows.retryLabels[id]) : nil
        }
        let said = target != nil || kind == .ownAction
        let line = said || underWay ? nil : messages.last.flatMap { reply in
            ReplyMarkerWords.question(of: reply, isNewest: true, before: messages.dropLast(), notSent: heldRows.notSent)?.id
        }.flatMap { heldRows.offersRetry($0, ordinary: true) ? $0 : nil }
        // A reply that is a raw tool call came with HTTP 200 and no card.
        let malformed = messages.last.map { $0.role == .assistant && $0.content.contains("<tool_call>") } ?? false
        card = underWay ? nil : target
        saidByCard = said
        lined = line
        ring = said || underWay || line != nil ? nil : unsent ?? (kind == .plain || malformed ? failed : nil)
        newest = messages.last
        self.underWay = underWay
        self.heldRows = heldRows
        self.failed = failed
    }

    /// What `message`'s row draws. A phone-only question of an earlier turn keeps its own retry.
    func row(_ message: Message) -> ChatViewModel.HeldRows.Row {
        var row = heldRows.row(message.id, ordinary: message.id == ring, didntFinishOf: message.id == newest?.id ? lined : nil)
        if underWay || row.retryOf == message.id && (message.id == lined || saidByCard && message.id == failed) { row.retryOf = nil }
        return row
    }

    /// Everything this type decides about a row: a row on screen is built again when it changes.
    struct Drawn: Equatable {
        let row: ChatViewModel.HeldRows.Row
        let endHidden: Bool
    }
    func drawn(_ message: Message) -> Drawn { Drawn(row: row(message), endHidden: hidesEnd(of: message)) }

    /// The reply's "didn't finish" line is the card's to say.
    func hidesEnd(of message: Message) -> Bool {
        saidByCard && message.id == newest?.id && ReplyMarkerWords.offersRetry(message, isNewest: true)
    }
}
