//
//  BackgroundReplyPolicy.swift
//  teemoon
//
//  What keeps a reply running once the app leaves the screen (pm/features/ios-background-replies.md).
//

import Foundation

enum BackgroundReplyPolicy {
    enum Mechanism: Equatable {
        /// iOS 26+ `BGContinuedProcessingTask`: runs on in the background while it reports progress.
        case continuedProcessing
        /// `beginBackgroundTask`: the short grace period, then the turn stops.
        case graceTask
    }

    /// When the continued-processing request is submitted. The system takes it only from the foreground app, and
    /// resign-active is still foreground. Never at Send: the system's banner is only for a reply the user leaves
    /// (the maintainer 2026-11-29, "Only when needed"). One request per turn; a refusal is not retried.
    enum SubmitMoment: Equatable { case resignActive }

    /// One step of a turn's background-time ending, in order.
    enum ExpiryStep: Equatable {
        /// `ChatGeneration.backgroundTimeExpired`: the reply ends interrupted, never as a user stop.
        case markBackgroundTimeExpired
        case stopTurn
        /// End the grace task, or complete the continued task unsuccessfully.
        case releaseSystemTask
    }

    static let submitAt: SubmitMoment = .resignActive

    /// Phone models need the GPU, which an iPhone app loses in the background: they keep today's abandon and re-ask.
    static func mechanism(onDevice: Bool, continuedProcessingAvailable: Bool) -> Mechanism {
        onDevice || !continuedProcessingAvailable ? .graceTask : .continuedProcessing
    }

    /// The grace task is held from Send; a continued task that launches ends it, a refusal or no request keeps it.
    static func holdsGraceTask(_ mechanism: Mechanism, continuedLaunched: Bool, refused: Bool) -> Bool {
        switch mechanism {
        case .graceTask: true
        case .continuedProcessing: refused || !continuedLaunched
        }
    }

    /// Either mechanism running out ends the turn as today's grace-period expiry does.
    static let onExpiry: [ExpiryStep] = [.markBackgroundTimeExpired, .stopTurn, .releaseSystemTask]

    /// The task identifier. Apple requires the bundle id as its prefix (BGTaskRequest.h), so this is
    /// `<bundle id>.reply.<turn>`, permitted in Info.plist as `$(PRODUCT_BUNDLE_IDENTIFIER).reply.*`.
    static func identifier(bundleID: String, turnID: UUID) -> String {
        "\(bundleID)\(identifierInfix)\(turnID.uuidString)"
    }
    static let identifierInfix = ".reply."

    /// Progress after `ticks` stream events: always moving, never full until the stream ends.
    static func progress(ticks: Int64) -> (completed: Int64, total: Int64) {
        (ticks, ticks + progressHeadroom)
    }
    static let progressHeadroom: Int64 = 64

    /// The system's Live Activity for a running reply. Generic on purpose: it shows on the lock screen, so it
    /// never carries message text, a model or a chat title. StaticString cannot be interpolated.
    enum Wording {
        // Final wording (the maintainer 2026-11-26): change only with his go.
        static let title: StaticString = "finishing a reply"
        static let subtitle: StaticString = "you can switch apps"
    }
}
