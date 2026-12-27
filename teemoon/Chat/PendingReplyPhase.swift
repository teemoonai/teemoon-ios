//
//  PendingReplyPhase.swift
//  teemoon
//
//  What the activity chip says, as the pending row and as the streaming view's. Nothing has been sent while the gate
//  waits, so it never reads thinking then (formal/ ThinkingOnlyAfterSend); from the send to the model's first text it
//  waits for the provider, and only then is anything thinking (2026-12-26). PendingReplyPhaseTests, ProviderWaitTests.
//

import Foundation

enum PendingReplyPhase: Equatable {
    case waitingForVerification
    /// Sent, or about to be, and the model has not written yet.
    case waitingForProvider(String)
    case thinking
    case thinkingHarder
    case loadingModel(String)

    /// `gateWaiting`: prepareTurn is holding this turn's send. `loadLine`: an on-device engine load (EngineLoadLine), or a busy
    /// near.ai. `awaited`: the provider whose model has not written yet; nil: it has, or it is the phone's own.
    static func of(gateWaiting: Bool, loadLine: String?, awaited: String?, thinkingHarder: Bool) -> PendingReplyPhase {
        if let loadLine { return .loadingModel(loadLine) }
        if gateWaiting { return .waitingForVerification }
        if let awaited { return .waitingForProvider(awaited) }
        return thinkingHarder ? .thinkingHarder : .thinking
    }
}
