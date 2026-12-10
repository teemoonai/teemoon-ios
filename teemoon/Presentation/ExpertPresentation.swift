//
//  ExpertPresentation.swift
//  teemoon
//
//  An image row's tier, capsule and note as data; ImageRowView only draws them (android ExpertPresentation.kt's
//  ImageRowPresentation). Keep the rules here, not in the view.
//

import Foundation

/// An image row's tier and capsule, as ImageRowView draws them (1 sees plaintext … 4 reads logs; nil = ordinary row).
enum ImageRowPresentation {
    static func tier(_ image: ImageEntry) -> Int? {
        if image.kind == .guestOS || image.plaintextRole != nil { return 1 }
        switch image.capability {
        case .processAccess: return 2
        case .devicePrivilege: return 3
        case .logAccess: return 4
        case nil: return nil
        }
    }

    static func capsuleLabel(_ image: ImageEntry) -> String? {
        image.kind == .guestOS || image.plaintextRole != nil ? "sees your message" : image.capability?.capsule
    }

    static func capNote(_ image: ImageEntry) -> String? {
        if image.kind == .guestOS {
            return "as the kernel it manages every container\u{2019}s memory, so your plaintext is unavoidably visible to it — intrinsic to any OS, which is why its image is measured into the quote."
        }
        switch image.plaintextRole {
        case .e2eeTerminator: return "decrypts your request sealed to the model key."
        case .modelServer: return "runs the model over your plaintext tokens."
        case nil: return nil
        }
    }
}
