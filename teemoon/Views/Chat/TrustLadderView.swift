//
//  TrustLadderView.swift
//  teemoon
//
//  The "who can read this?" screen — the SwiftUI port of Direction D (trust
//  ladder). It answers one load-bearing question — "what is my message sealed
//  to, and who holds that key" — and backs it with a connected chain of
//  evidence, disclosed at the reader's chosen rung (everyday / expert).
//
//  Everyday (1B): the ladder from `TrustVerdict.everydayLadder` and one slot under it. Expert: 1.1.1's layout (the
//  maintainer, 2026-11-28): the full chain, incidents, known code, hardware, transport, limits, trust, re-verify.
//  Do not regroup the expert rung or fold its sections behind taps. Same verdict at both rungs.
//
//  Presentation pieces (TrustRung, ChainNode, ChainRailView, RungPicker) live
//  in TrustLadder.swift; this file is the data binding.
//

import SwiftUI

// UN-GATED. This screen is the product's central claim; it was iOS-only
// for four platform-specific calls, not for its design.

struct TrustLadderView: View {
    @Environment(ConfidentialSession.self) var session
    @Environment(ProviderStore.self) var providerStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    /// Phones open on `everyday` (the plain-language front door); the reader can
    /// flip up to `expert`. The verdict is identical at every rung — only the
    /// amount of exposed proof changes. `initialRung` lets previews/tours seed a
    /// rung; production passes nil.
    @State var rung: TrustRung
    @State var timedOut = false
    @State var showEncryptedModelPicker = false
    @State var showNearAIKeyForm = false
    /// A snapshot, not a binding: `hasCredential` is a Keychain round trip, so
    /// it is not read on every body pass. Anything that can add or remove the
    /// key while this screen is up must call `refreshNearAIKey()` — the key
    /// form it presents does, or the CTA keeps offering a key that now exists.
    @State var nearAIHasKey = false
    @State var pickedEncryptedModel = ""
    /// Q1's way to the filtered chats list; absent in the Mac windows and previews.
    @Environment(ExposureWatch.self) var exposureWatch: ExposureWatch?

    /// The audits index the incidents and reviews read; previews pass a fixed one.
    let audit: AuditIndex

    /// Optional scroll-to-id for previews/tours (e.g. "reverify"). Production nil.
    let initialScroll: String?

    /// Whether this instance draws its own everyday/expert picker.
    ///
    /// FALSE when embedded in the Mac trust popover. The popover ends in a
    /// `show the proof…` push button instead, because both rungs do not fit a
    /// popover — and a segmented control swaps content INSIDE a container, it
    /// never dissolves the container it lives in. The segments belong in the
    /// inspector window, where both rungs actually fit.
    let showsRungPicker: Bool

    /// Set in the regular-width inspector, whose close is InspectorHeader (ChatView owns its flag); nil: a sheet.
    let onClose: (() -> Void)?

    @MainActor init(initialRung: TrustRung? = nil, initialScroll: String? = nil, showsRungPicker: Bool = true, audit: AuditIndex = .shared,
                    onClose: (() -> Void)? = nil) {
        self.showsRungPicker = showsRungPicker
        self.onClose = onClose
        self.audit = audit
        #if os(iOS) && DEBUG
        _rung = State(initialValue: initialRung ?? DesignTour.initialRung ?? .everyday)
        #else
        _rung = State(initialValue: initialRung ?? .everyday)
        #endif
        self.initialScroll = initialScroll
    }

    var summary: AttestationSummary {
        TrustHero.summary(session, provider: providerStore.activeProvider, timedOut: session.firstCheckStuck(waited: timedOut))
    }

    /// Everyday claims live on `TrustVerdict`. This view renders them.
    var verdict: TrustVerdict {
        session.trustVerdict(summary: summary, audit: modelNodeAudit, providerDisplayName: providerDisplayName,
                             isLocal: isOnDevice, isSelfHosted: isSelfHosted)
    }

    var modelName: String { session.trustModelName }

    /// Quantization of the pinned weights (from the model path, never the
    /// served alias). nil until the model-layer YAML is parsed.
    var quant: String? { session.modelArtifact?.quant }

    /// Whether sending is actually blocked pending re-verification. This is the
    /// REAL gate — `ConfidentialSession.requiresE2EEConfirmation` (attestation
    /// degraded) — nothing else. A reply-signature mismatch demotes the run to
    /// `.failed` (red) but does NOT block sending, so it must not read as
    /// "paused": conflating the two produced a hero that claimed "sending
    /// paused" while sending was in fact open, with a mis-attributed cause.
    var isPaused: Bool {
        session.requiresE2EEConfirmation
    }

    var body: some View {
        setupPages(ladder)
    }

    private var ladder: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // EAGER, AND IT MUST STAY THAT WAY. A LazyVStack estimates the
                // height of every off-screen section and revises it on
                // realization; these sections vary far too much for that. The
                // offset lurched while scrolling toward the script and once
                // wedged the main thread for 18 minutes in a layout pass that
                // never converged. Laziness bought ~37 ms of warm render here
                // (measured) — nowhere near the price. See
                // `TrustLadderLayoutTests`.
                VStack(alignment: .leading, spacing: 26) {
                    // `.none` = nothing to attest (a non-attestation provider, or
                    // a near.ai model with no confidential endpoint). Show the
                    // honest "not encrypted" state — NEVER the chain, which would
                    // fabricate a proof the provider can't back.
                    // On device FIRST, and it cannot be folded into the
                    // self-hosted branch below: a local provider's endpoint is
                    // the literal string "on-device", which has no host, so
                    // `isSelfHosted` is false for it (see `WhereLocality`, and
                    // the same trap filed every downloaded model under CLOUD in
                    // the picker).
                    if session.attestationState == .none && isOnDevice {
                        onDeviceView
                    } else if session.attestationState == .none && isSelfHosted {
                        selfHostedView
                    } else if session.attestationState == .none {
                        notAttestableView
                    } else {
                        let incidents = self.incidents
                        hero()
                        // 3A: an incident in its everyday period is a card above the proof, its summary verbatim.
                        if rung == .everyday, let notice = IncidentCardDismissal.shared.card(incidents) {
                            IncidentCard(notice: notice)
                        }
                        if showsRungPicker { RungPicker(rung: $rung) }
                        ForEach(TrustLadderSection.allCases, id: \.self) { section($0, proxy, incidents) }
                    }
                }
                .padding(20)
                // Pin the document to exactly the scroll view's width. Left to
                // itself it measured 402.667pt inside a 402.333pt viewport —
                // sub-pixel, but UIScrollView enables an axis on ANY overflow,
                // so the whole sheet rubber-banded sideways. No test can hold
                // this: a hosted window lays out on integral widths, so the
                // overflow is zero there by construction. Check it on device.
                .containerRelativeFrame(.horizontal)
            }
            // Preview/tour convenience: `initialScroll` starts the view at the
            // bottom so the re-verify block is snapshot-visible without waiting
            // on the async scroll. Production (nil) keeps the natural top anchor.
            .defaultScrollAnchor(initialScroll == nil ? .top : .bottom)
            .themeGroupedGround()
            .systemBar { page in
                page
                    .navigationTitle("who can read this?")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    #if os(iOS)
                    // The Mac shows this in its own window, which carries a close
                    // control already — an in-content ✕ beside it is the same mistake
                    // the Where picker and the settings window both had removed.
                    .toolbar {
                        // In the inspector (onClose set) the close is InspectorHeader; a toolbar item lands in the chat's bar.
                        if onClose == nil {
                            ToolbarItem(placement: .barLeading) {
                                Button { dismiss() } label: { Image(systemName: "xmark") }
                                    .accessibilityIdentifier("attestation.close")
                                    .sheetControl()
                            }
                        }
                    }
                    #endif
            }
            .task { refreshNearAIKey() }
            .task(id: session.firstRecordWaitID) {
                timedOut = false
                guard session.awaitsFirstRecord else { return }
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if !Task.isCancelled && session.awaitsFirstRecord { timedOut = true }
            }
            // inert in normal runs; -DesignTourBottom scrolls to the known-code
            // section so the capture pipeline can screenshot it.
            #if TEEMOON_FRAME_LOG
            .onAppear {
                RowFrameLog.transcript("trust-sheet", "appear")
                DispatchQueue.main.async { RowFrameLog.transcript("trust-sheet", "first-frame") }
            }
            #endif
            .task {
                // fetch the audit index so digest-gated "audit" links can
                // appear on known-code rows (no entry -> no link, fail closed)
                audit.loadIfNeeded()
                #if os(iOS) && DEBUG
                let target = DesignTour.scrollTarget ?? initialScroll ?? (DesignTour.scrollToBottom ? "known code" : nil)
                #else
                let target = initialScroll
                #endif
                guard let target else { return }
                try? await Task.sleep(nanoseconds: 900_000_000)
                withAnimation(Motion.scroll(reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: .top) }
            }
        }
        .modifier(InspectorHeaderBar(pane: .trust, applies: onClose != nil, onClose: { onClose?() }))
    }
}
