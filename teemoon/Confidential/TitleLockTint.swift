//
//  TitleLockTint.swift
//  teemoon
//

import Foundation

/// The title pill's E2EE lock colour (android d8c563d8 `TitleLockTint`), red > orange > green: a failure is red whatever
/// else holds; the near.ai incident orange, verifying or not; verifying grey; verified the trust page hero's colour.
enum TitleLockTint: Equatable {
    case red, orange, grey, green, label

    static func of(chip: TrustChipMode?, state: AttestationState, incidentOrange: Bool,
                   hero: AttestationSummary.HeaderSeverity) -> TitleLockTint {
        if chip == .hardBlock || chip == .mismatch { return .red }
        if incidentOrange { return .orange }
        switch state {
        case .verifying: return .grey
        // verified: the trust page hero's colour — green only when the hero is (audit 2026-12-09)
        case .ok:
            switch hero {
            case .ok: return .green
            case .advisory: return .orange
            case .failed: return .red
            case .neutral: return .label
            }
        default: return .label
        }
    }
}
