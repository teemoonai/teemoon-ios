//
//  TitleLockTintTests.swift
//  teemoonTests
//
//  The title lock is green when verified (the maintainer 2026-12-08 via pm: "Yes lock green on title"; android d8c563d8,
//  TitleLockTintTest). Verifying breathes grey, the near.ai incident is orange, a failure red; red > orange > green.
//  Audit's 1.2.0 pre-cut LOW (2026-12-09): the lock is green only when the trust page's hero is green; the hero's orange
//  (a warning review, unchecked provenance, an everyday incident, a flagged run) and red (a failed run) carry to it.
//

import Foundation
import Testing
@testable import teemoon

struct TitleLockTintTests {
    @Test func verifiedIsTheTrustPagesGreen() {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, incidentOrange: false, hero: .ok) == .green)
    }

    @Test func verifyingBreathesGrey() {
        #expect(TitleLockTint.of(chip: .verifying, state: .verifying, incidentOrange: false, hero: .neutral) == .grey)
    }

    @Test func theIncidentIsOrangeVerifyingOrNot() {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, incidentOrange: true, hero: .ok) == .orange)
        #expect(TitleLockTint.of(chip: .verifying, state: .verifying, incidentOrange: true, hero: .neutral) == .orange)
    }

    @Test func aFailureIsRedWhateverElseHolds() {
        for chip in [TrustChipMode.hardBlock, .mismatch] {
            #expect(TitleLockTint.of(chip: chip, state: .ok, incidentOrange: true, hero: .ok) == .red, "\(chip)")
            #expect(TitleLockTint.of(chip: chip, state: .degraded, incidentOrange: false, hero: .failed) == .red, "\(chip)")
        }
    }

    /// The soft degrade draws its own open lock in the label colour, as before; it is not the verified lock.
    @Test func aDegradedSessionIsNotGreen() {
        #expect(TitleLockTint.of(chip: .softDegrade, state: .degraded, incidentOrange: false, hero: .advisory) == .label)
    }

    // MARK: the hero's colour carries to the lock (audit 2026-12-09)

    /// Each state the hero draws orange: the lock on a verified session is orange too, never green.
    @Test(arguments: [
        ("a LEAKS review", EverydayAuditState.leaks, false, false),
        ("a reviewed-with-caveat (COMPROMISABLE) review", EverydayAuditState.reviewedWithCaveat, false, false),
        ("unchecked provenance", nil, true, false),
        ("an everyday incident", nil, false, true),
    ] as [(String, EverydayAuditState?, Bool, Bool)])
    func theHerosOrangeIsTheLocksOrange(_ c: (String, EverydayAuditState?, Bool, Bool)) {
        let hero = TrustVerdict.heroSeverity(.ok, auditState: c.1, provenanceUnchecked: c.2, incidentEveryday: c.3)
        #expect(hero == .advisory, "\(c.0)")
        #expect(TitleLockTint.of(chip: .verified, state: .ok, incidentOrange: false, hero: hero) == .orange, "\(c.0)")
    }

    /// A flagged run is the hero's orange, a failed run its red, on a session whose attestation state is ok.
    @Test func aFlaggedRunIsOrangeAndAFailedRunRed() {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, incidentOrange: false, hero: .advisory) == .orange)
        #expect(TitleLockTint.of(chip: .verified, state: .ok, incidentOrange: false, hero: .failed) == .red)
    }
}

/// the maintainer 2026-12-09 via pm ("Yes, green after the notice is read"), audit's five conditions: a CLOSED everyday incident
/// demotes the hero (and so the lock) only until its sheet is dismissed on this device; an OPEN one always; a reopened
/// record is a new notice; nothing else feeds the hero differently.
@MainActor
struct IncidentHeroSeenTests {
    static func notices() throws -> [IncidentNotice.Notice] {
        let n = IncidentNotice.all(previewIncidentAudit(), now: Date())
        try #require(!n.isEmpty && n.allSatisfy(\.everyday), "precondition: the preview incident is everyday")
        return n
    }

    @Test func aClosedIncidentDemotesOnlyUntilItsSheetIsSeen() throws {
        let n = try Self.notices().filter { !$0.open }
        try #require(!n.isEmpty, "precondition: a closed record")
        #expect(TrustHero.incidentDemotes(n, seen: { _ in false }), "unseen: orange")
        #expect(!TrustHero.incidentDemotes(n, seen: { _ in true }), "seen: the hero, and so the lock, can be green")
        let hero = TrustVerdict.heroSeverity(.ok, auditState: nil, incidentEveryday: TrustHero.incidentDemotes(n, seen: { _ in true }))
        #expect(TitleLockTint.of(chip: .verified, state: .ok, incidentOrange: false, hero: hero) == .green)
    }

    @Test func aSeenRecordInADifferentStateIsUnseen() throws {
        let n = try Self.notices()
        let seen = IncidentSheetSeen(defaults: UserDefaults(suiteName: "seen-\(UUID().uuidString)")!)
        for notice in n { seen.markSeen(notice) }
        #expect(!TrustHero.incidentDemotes(n, seen: seen.isSeen) || n.contains(where: \.open))
        // the key carries the status and the window: a reopened or re-windowed record is a new notice
        #expect(IncidentSheetSeen.key(n[0]).contains("|\(n[0].incident.status)|"))
    }

    @Test func aWarningReviewStillKeepsTheHeroOrangeAfterTheSheet() {
        for state in [EverydayAuditState.leaks, .reviewedWithCaveat] {
            #expect(TrustVerdict.heroSeverity(.ok, auditState: state, incidentEveryday: false) == .advisory, "\(state)")
        }
        #expect(TrustVerdict.heroSeverity(.ok, auditState: nil, provenanceUnchecked: true, incidentEveryday: false) == .advisory)
        #expect(TrustVerdict.heroSeverity(.failed, auditState: nil, incidentEveryday: false) == .failed)
    }
}
