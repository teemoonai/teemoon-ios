//
//  TitleLockTint.swift
//  teemoon
//

import Foundation

/// The title pill's E2EE lock colour (android d8c563d8 `TitleLockTint`): a failure is red whatever else holds; verifying
/// grey; verified the trust page hero's colour. Do not give the near.ai incident a colour here: it is informational.
enum TitleLockTint: Equatable {
    case red, warningMark, grey, green, label

    /// The trust page hero's mark; the verified lock reads it, so the two cannot drift apart.
    static func hero(_ severity: AttestationSummary.HeaderSeverity) -> TitleLockTint {
        switch severity {
        case .ok: return .green
        case .advisory: return .warningMark
        case .failed: return .red
        case .neutral: return .grey
        }
    }

    static func of(chip: TrustChipMode?, state: AttestationState, hero: AttestationSummary.HeaderSeverity) -> TitleLockTint {
        if chip == .hardBlock || chip == .mismatch { return .red }
        switch state {
        case .verifying: return .grey
        // verified: the trust page hero's colour — green only when the hero is (audit 2026-12-09)
        case .ok: return Self.hero(hero)
        default: return .label
        }
    }
}
