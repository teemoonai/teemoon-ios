//
//  TitleLockTintTests.swift
//  teemoonTests
//
//  The title lock is green when verified (the maintainer 2026-12-08 via pm: "Yes lock green on title"; android d8c563d8,
//  TitleLockTintTest). Verifying breathes grey, a failure red. Audit's 1.2.0 pre-cut LOW (2026-12-09): the lock is
//  green only when the trust page's hero is green; the hero's orange (a warning review, unchecked provenance, a flagged
//  run) and red (a failed run) carry to it. the maintainer 2026-12-12 (backlog #8, "the hack notice is inforrmational and
//  shouldnt change to orange. the attestation lock and the title lock should have same color"): the near.ai incident
//  is no input to either; IncidentInformationalTests pins it.
//

import Foundation
import Testing
@testable import teemoon

struct TitleLockTintTests {
    @Test func verifiedIsTheTrustPagesGreen() {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: .ok) == .green)
    }

    @Test func verifyingBreathesGrey() {
        #expect(TitleLockTint.of(chip: .verifying, state: .verifying, hero: .neutral) == .grey)
    }

    @Test func aFailureIsRedWhateverElseHolds() {
        for chip in [TrustChipMode.hardBlock, .mismatch] {
            #expect(TitleLockTint.of(chip: chip, state: .ok, hero: .ok) == .red, "\(chip)")
            #expect(TitleLockTint.of(chip: chip, state: .degraded, hero: .failed) == .red, "\(chip)")
        }
    }

    /// The soft degrade draws its own open lock in the label colour, as before; it is not the verified lock.
    @Test func aDegradedSessionIsNotGreen() {
        #expect(TitleLockTint.of(chip: .softDegrade, state: .degraded, hero: .advisory) == .label)
    }

    // MARK: the hero's colour carries to the lock (audit 2026-12-09)

    /// Each state the hero draws orange: the lock on a verified session is orange too, never green.
    @Test(arguments: [
        ("a LEAKS review", EverydayAuditState.leaks, false),
        ("a reviewed-with-caveat (COMPROMISABLE) review", EverydayAuditState.reviewedWithCaveat, false),
        ("unchecked provenance", nil, true),
    ] as [(String, EverydayAuditState?, Bool)])
    func theHerosOrangeIsTheLocksOrange(_ c: (String, EverydayAuditState?, Bool)) {
        let hero = TrustVerdict.heroSeverity(.ok, auditState: c.1, provenanceUnchecked: c.2)
        #expect(hero == .advisory, "\(c.0)")
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: hero) == .warningMark, "\(c.0)")
    }

    /// A flagged run is the hero's orange (the warningMark token, backlog #9), a failed run its red, on a session whose
    /// attestation state is ok.
    @Test func aFlaggedRunIsOrangeAndAFailedRunRed() {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: .advisory) == .warningMark)
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: .failed) == .red)
    }

    /// The verified lock is the trust hero's own colour, drawn from one mapping: never two oranges (backlog #9), and a
    /// neutral hero's grey, not the label (pm 2026-12-12 on the maintainer's "same color").
    @Test(arguments: [AttestationSummary.HeaderSeverity.ok, .advisory, .failed, .neutral])
    func theVerifiedLockIsTheHero(_ hero: AttestationSummary.HeaderSeverity) {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: hero) == TitleLockTint.hero(hero), "\(hero)")
    }

    @Test func aVerifiedLockUnderANeutralHeroIsGrey() {
        #expect(TitleLockTint.of(chip: .verified, state: .ok, hero: .neutral) == .grey)
    }

    @Test func aWarningReviewKeepsTheHeroOrange() {
        for state in [EverydayAuditState.leaks, .reviewedWithCaveat] {
            #expect(TrustVerdict.heroSeverity(.ok, auditState: state) == .advisory, "\(state)")
        }
        #expect(TrustVerdict.heroSeverity(.ok, auditState: nil, provenanceUnchecked: true) == .advisory)
        #expect(TrustVerdict.heroSeverity(.failed, auditState: nil) == .failed)
    }
}
