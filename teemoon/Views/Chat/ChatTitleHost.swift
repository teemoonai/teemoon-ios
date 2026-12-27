//
//  ChatTitleHost.swift
//  teemoon
//
//  The chat's title block with the check's state read here, not in ChatView.body ( round 2): a check that changes
//  while a message glides redraws this title only, never the whole chat screen with its transcript and composer.
//

import SwiftUI

struct ChatTitleHost: View {
    @Environment(ConfidentialSession.self) private var confidentialSession
    @Environment(ProviderStore.self) private var providerStore
    let title: String
    /// The trust ask's "retry check" is running: the lock reads verifying.
    let retrying: Bool
    let onRename: (() -> Void)?
    let slotWidth: CGFloat?
    let windowLayout: WindowLayout
    let onOpenTrust: (() -> Void)?

    var body: some View {
        #if DEBUG
        let _ = RedrawCounts.titleBlock += 1
        #endif
        E2EETitleBlock(
            title: title,
            state: retrying ? .verifying : confidentialSession.chipState,
            provider: providerStore.activeProvider,
            // Surface the RED states the plain attestationState can't:
            // a hard integrity break (sending blocked) and a reply
            // signature mismatch — so the header never reads greener
            // than the sheet's hero.
            isHardFailure: confidentialSession.degradeIsHardFailure || confidentialSession.standingBlock,
            blockFraming: confidentialSession.blockFraming,
            hardwareUnconfirmedButSealed: confidentialSession.sealedButHardwareUnconfirmed,
            mismatchCount: confidentialSession.effectiveMismatchCount,
            heroSeverity: TrustHero.severity(confidentialSession, provider: providerStore.activeProvider, audit: .shared, timedOut: false),
            // The WhereChip above the composer owns the model name.
            showsModel: false,
            onRename: onRename,
            slotWidth: slotWidth,
            windowLayout: windowLayout,
            onOpenTrust: onOpenTrust
        )
    }
}
