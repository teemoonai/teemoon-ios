//
//  ExpertPresentation.swift
//  teemoon
//
//  An image row's tier, capsule and note as data; ImageRowView only draws them (android ExpertPresentation.kt's
//  ImageRowPresentation). Keep the rules here, not in the view.
//

import Foundation

/// DRAFT (2026-12-24; final wording is the maintainer's).
enum SigstoreKeysDraftCopy {
    static let older = "checked with older sigstore keys; the newest couldn't be fetched."
}

/// An image row's tier and capsule, as ImageRowView draws them (1 sees plaintext … 4 reads logs, 5 holds dstack's socket; nil = ordinary row).
enum ImageRowPresentation {
    static func tier(_ image: ImageEntry) -> Int? {
        if image.kind == .guestOS || image.plaintextRole != nil { return 1 }
        switch image.capability {
        case .processAccess: return 2
        case .devicePrivilege: return 3
        case .logAccess: return 4
        case .proofAccess: return 5
        case nil: return nil
        }
    }

    static func capsuleLabel(_ image: ImageEntry) -> String? {
        image.kind == .guestOS || image.plaintextRole != nil ? "sees your message" : image.capability?.capsule
    }

    /// The quiet line under an image whose proof was checked with older Sigstore keys. The expert view's alone; no colour or verdict reads it.
    static func keysNote(_ image: ImageEntry, rung: TrustRung) -> String? {
        rung.showsValues && image.usedOlderKeys ? SigstoreKeysDraftCopy.older : nil
    }

    static func capNote(_ image: ImageEntry) -> String? {
        if image.kind == .guestOS {
            return GuestOSDraftCopy.seesMemory
        }
        switch image.plaintextRole {
        case .e2eeTerminator: return "decrypts your request sealed to the model key."
        case .modelServer: return "runs the model over your plaintext tokens."
        case nil: return nil
        }
    }
}
