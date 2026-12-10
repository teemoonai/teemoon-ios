//
//  TrustHero.swift
//  teemoon
//

import Foundation

/// The trust page hero's inputs and severity, from the session. The trust page draws its hero from these and the title
/// lock reads the same severity, so the lock is never greener than the hero (audit, 1.2.0 pre-cut LOW, 2026-12-09).
@MainActor
enum TrustHero {
    static func summary(_ session: ConfidentialSession, provider: Provider?, timedOut: Bool) -> AttestationSummary {
        AttestationSummary(
            attestation: session.attestation, state: session.attestationState, timedOut: timedOut,
            provider: provider,
            lastRequestUsedE2EE: session.lastRequestUsedE2EE, lastE2EEFailReason: session.lastE2EEFailReason,
            verifiedResponseCount: session.verifiedResponseCount, mismatchedResponseCount: session.effectiveMismatchCount,
            gatewayTrustResponseCount: session.gatewayTrustResponseCount,
            attestationFetchFailed: session.attestationFetchFailed, imageProvenance: session.imageProvenance,
            dcapVerification: session.dcapVerification, nrasVerification: session.gpuAttestation,
            listedTrustScopes: session.listedTrustScopes,
            tlsAttestation: session.tlsAttestation,
            modelLayerVerification: session.modelLayerVerification,
            degradeIsHardFailure: session.degradeIsHardFailure,
            e2eeIntact: session.e2eeBindingIntact,
            provenanceInconclusive: session.provenanceInconclusive, deadlinePassed: session.deadlinePassed)
    }

    static func grouping(_ session: ConfidentialSession, audit: AuditIndex) -> EnclaveGrouping {
        EnclaveGrouping(
            attestation: session.attestation,
            imageProvenance: session.imageProvenance,
            modelLayerManifest: session.modelLayerManifest,
            modelLayerVerification: session.modelLayerVerification,
            audit: audit,
            hardwarePending: session.verdictsPending,
            dcapVerification: session.dcapVerification
        )
    }

    /// Worst-verdict rollup for the model node (the slot and the hero read it); nil = no basis to speak.
    static func modelNodeAudit(_ session: ConfidentialSession, audit: AuditIndex) -> (state: EverydayAuditState?, leaksExposure: String?) {
        ModelNodeAudit.state(groups: grouping(session, audit: audit).groups(), hasAttestation: session.attestation != nil,
                             chatPath: session.trustScope?.chatPath,
                             runningSources: session.trustScope?.running.map(\.service.source) ?? [],
                             composeManager: session.trustScope?.composeManager,
                             listed: session.attestation?.modelCandidates,
                             listFailed: session.attestation?.modelCandidatesListFailed == true,
                             listedScopes: session.listedTrustScopes, audit: audit)
    }

    /// The incident input to the hero (and so the lock): an everyday record that is open, or closed and its sheet not
    /// yet dismissed on this device (the maintainer 2026-12-09 via pm: "Yes, green after the notice is read"). The card and the
    /// filter stay for the whole everyday period; only the hero's colour reads this.
    static func incidentDemotes(_ notices: [IncidentNotice.Notice], seen: (IncidentNotice.Notice) -> Bool) -> Bool {
        notices.contains { $0.everyday && ($0.open || !seen($0)) }
    }

    static func severity(_ session: ConfidentialSession, provider: Provider?, audit: AuditIndex, timedOut: Bool,
                         incidentEveryday: Bool) -> AttestationSummary.HeaderSeverity {
        let s = summary(session, provider: provider, timedOut: timedOut)
        return TrustVerdict.heroSeverity(s.headerSeverity, auditState: modelNodeAudit(session, audit: audit).state,
                                         provenanceUnchecked: s.provenanceState == .unchecked, incidentEveryday: incidentEveryday)
    }
}
