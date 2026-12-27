import Foundation
import SEVSNPVerifier

// This file imports only SEVSNPVerifier: both modules name a type `SNPCollateral`.

/// The VCEK path teemoon asks AMD's key server for, as `prepare` writes `vcek_path` (`/vcek/v1/Turin/<chip>?fmcSPL=…`).
func teemoonVCEKPath(for report: SNPReport) -> String? {
    guard let url = SNPCollateral.vcekURL(for: report), let query = url.query else { return nil }
    return "\(url.path)?\(query)"
}
