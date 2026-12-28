//
//  GuestOSProvenance.swift
//  teemoon
//
//  Maps a model node's measured guest-OS hash (`os_image_hash`) to the exact
//  published release it was proven to come from: near.ai's `private-ml-sdk`, or dstack's own.
//
//  Unlike container images — whose digest→commit provenance the app resolves
//  live via GitHub build attestations — the guest OS has no such attestation:
//  `os_image_hash` is a boot measurement, not an OCI digest. The only way to
//  tie it to source is the reproduce-and-match check documented in
//  To reproduce: download a release, read the `digest.txt`
//  it ships (which IS the `os_image_hash`), and compare.
//
//  So this is a **small, verified, fail-closed** table: an entry exists only
//  for a hash whose match to a published release was actually confirmed. An
//  unknown hash yields no source link (never a looks-like-proof link to an
//  unpinned repo). When near.ai ships a new guest image, the row shows the new
//  hash with no source link until someone re-runs the match and adds it here.
//
import Foundation

enum GuestOSProvenance {

    enum Maker { case nearAI, dstack }

    /// A published release a measured `os_image_hash` maps to.
    struct Source {
        /// Whose release it is: the row names it, so never near.ai for an image dstack published.
        let maker: Maker
        /// Release tag, e.g. `v0.5.5`.
        let tag: String
        /// Full git revision the release was built from (`metadata.json`
        /// `git_revision` / `reproduce.sh` checkout).
        let commit: String
        /// The release page — carries the prebuilt image (whose `digest.txt`
        /// equals this hash), `reproduce.sh`, and the commit reference, so a
        /// user can re-run the match themselves.
        let releaseURL: String
    }

    /// Verified `os_image_hash` (bare sha256 hex) → published release.
    ///
    /// Each entry was confirmed by downloading the release's prod image and
    /// matching its `digest.txt` to this exact hash (2026-07-20). Add a row
    /// only after actually running that match — never by assumption.
    static let bySHA: [String: Source] = [
        // GLM-5.1 fleet model node, live 2026-07-20.
        "9b69bb1698bacbb6985409a2c272bcb892e09cdcea63d5399c6768b67d3ff677":
            Source(maker: .nearAI, tag: "v0.5.5",
                   commit: "25c25025c556ab2f797eeda3bab433f38a8ffb7a",
                   releaseURL: "https://github.com/nearai/private-ml-sdk/releases/tag/v0.5.5"),
        // The four below, matched 2026-12-24: release asset <name>.tar.gz, digest.txt and sha256(sha256sum.txt), and every
        // file in it that sha256sum.txt lists. dstack's own releases, not near.ai's; the commit is metadata.json's.
        // dstack-nvidia-0.5.15: GLM-5.3-Flash and most other Intel model nodes, live 2026-12-22.
        "3bb7d262416f47db06855d7b7cf7d380538747206014b3c0adcddfef9b7c4ef2":
            Source(maker: .dstack, tag: "v0.5.15",
                   commit: "ee82bd6a4fb5a33cb0cfe52df54b31d665f0488a",
                   releaseURL: "https://github.com/Dstack-TEE/meta-dstack/releases/tag/v0.5.15"),
        // dstack-nvidia-0.5.12: some Intel model nodes, live 2026-12-22.
        "91fd5d69ccee3e5ea4f2aeb8c9b632c4358c4ecfc29ba1aa6fb1e402af209829":
            Source(maker: .dstack, tag: "v0.5.12",
                   commit: "7f7b2762d4353943eb2c004d89025977794d7d24",
                   releaseURL: "https://github.com/Dstack-TEE/meta-dstack/releases/tag/v0.5.12"),
        // dstack-0.5.15: gateways, live 2026-12-22.
        "4597735f1a38ad8ec9f781356b88737fc052062deb7c9aaa4be89bf1b35643ca":
            Source(maker: .dstack, tag: "v0.5.15",
                   commit: "ee82bd6a4fb5a33cb0cfe52df54b31d665f0488a",
                   releaseURL: "https://github.com/Dstack-TEE/meta-dstack/releases/tag/v0.5.15"),
        // dstack-0.5.12: gateways, live 2026-11-24.
        "8db40cb23008d6213668b5816702d100b37b859a8a5bfd18d938ae3a1b3715bd":
            Source(maker: .dstack, tag: "v0.5.12",
                   commit: "7f7b2762d4353943eb2c004d89025977794d7d24",
                   releaseURL: "https://github.com/Dstack-TEE/meta-dstack/releases/tag/v0.5.12"),
        // dstack 0.6.8, the image near.ai's AMD SEV-SNP hosts name (DeepSeek-V4.1-Flash-1214), matched 2026-12-17:
        // release asset dstack-0.6.8.tar.gz, digest.txt and sha256(sha256sum.txt). dstack's own release, not near.ai's.
        "c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b":
            Source(maker: .dstack, tag: "os-v0.6.8",
                   commit: "5c93a28b3ee73f0da5c74686d4d80425afcf78bf",
                   releaseURL: "https://github.com/Dstack-TEE/dstack/releases/tag/os-v0.6.8"),
    ]

    /// The row's recorded release. `measured` false (an AMD entry whose launch measurement AMD's root has not
    /// verified) names none: the hash is then only what the report says about itself.
    static func source(forOSImageHash hash: String, measured: Bool) -> Source? {
        measured ? source(forOSImageHash: hash) : nil
    }

    /// The verified source for a measured guest-OS hash, or nil (fail-closed).
    /// Accepts a bare hex or a `sha256:`-prefixed value, case-insensitively.
    static func source(forOSImageHash hash: String) -> Source? {
        let bare = hash
            .replacingOccurrences(of: "sha256:", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return bySHA[bare]
    }
}

/// The guest-OS row's name and sentence. Its maker is named only where the hash matches that maker's release.
enum GuestOSCopy {
    static let nearAIName = "nearai/private-ml-sdk"

    static func name(_ source: GuestOSProvenance.Source?) -> String {
        switch source?.maker {
        case .nearAI: nearAIName
        case .dstack: GuestOSDraftCopy.dstackName
        case nil: GuestOSDraftCopy.unmatchedName
        }
    }

    /// `recomputed`: AMD's chip measured the launch and it was recomputed for this image. Never for an Intel enclave: teemoon doesn't
    /// compare its boot registers (MRTD, RTMR0-2) with a published build, so there the hash is the guest's own word.
    static func note(_ source: GuestOSProvenance.Source?, recomputed: Bool) -> String {
        guard !recomputed else {
            return switch source?.maker {
            case .nearAI: GuestOSDraftCopy.nearAIRecomputed
            case .dstack: GuestOSDraftCopy.dstackRecomputed
            case nil: GuestOSDraftCopy.unmatchedRecomputed
            }
        }
        return switch source?.maker {
        case .nearAI: GuestOSDraftCopy.nearAINote
        case .dstack: GuestOSDraftCopy.dstackNote
        case nil: GuestOSDraftCopy.unmatchedNote
        }
    }
}

/// Draft wording, not yet signed off by the maintainer (2026-12-24). Android shows the same lines.
enum GuestOSDraftCopy {
    /// DRAFT.
    static let dstackName = "dstack guest os"
    /// DRAFT. No release matches: nobody is named as its maker.
    static let unmatchedName = "guest os"
    /// DRAFT.
    static let nearAINote = "the guest image this enclave reports (kernel + rootfs) has the same hash as near.ai's private-ml-sdk release."
    /// DRAFT.
    static let dstackNote = "the guest image this enclave reports (kernel + rootfs) has the same hash as dstack's published release."
    /// DRAFT.
    static let unmatchedNote = "the guest image (kernel + rootfs) this enclave reports it booted."
    /// DRAFT.
    static let nearAIRecomputed = "the guest image (kernel + rootfs) this enclave booted: near.ai\u{2019}s private-ml-sdk release. AMD\u{2019}s chip measured the launch, and the measurement was recomputed for this image."
    /// DRAFT.
    static let dstackRecomputed = "the guest image (kernel + rootfs) this enclave booted: dstack\u{2019}s published release. AMD\u{2019}s chip measured the launch, and the measurement was recomputed for this image."
    /// DRAFT.
    static let unmatchedRecomputed = "the guest image (kernel + rootfs) this enclave booted. AMD\u{2019}s chip measured the launch, and the measurement was recomputed for this image."
    /// DRAFT. The caution under a row no release matches.
    static let unmatchedCaution = "teemoon hasn\u{2019}t matched this guest OS build to a published release — it may be newer than this app\u{2019}s records, or a build outside the public releases. it can\u{2019}t confirm this is a known-good image."
    /// DRAFT. Beside a release that matches.
    static let recordedMatch = "recorded match, not a live check: teemoon doesn't check this again each session. anyone can compare the hash with the release's digest.txt."
    /// DRAFT. Why the guest os sees a message.
    static let seesMemory = "the kernel manages all container memory, so it can see your plaintext. that's why the enclave must report which image it runs."
}

/// What the lock page says about the code an enclave runs. The hardware proof carries the compose file's fingerprint; on Intel hardware
/// what runs from that file depends on the guest system being the one it reports. DRAFT wording (2026-12-24); Android shows the same lines.
enum RunningCodeDraftCopy {
    /// DRAFT.
    static let binding = "the hardware proof includes `mr_config`, a fingerprint of this enclave's compose file, which names the images below. what really runs depends on the guest system being the one it reports."
    /// DRAFT. Beside a start script.
    static let bindingWithScript = "the hardware proof includes `mr_config`, a fingerprint of this enclave's compose file and its start script. what really runs depends on the guest system being the one it reports."
    /// DRAFT. Only when AMD's root verified the report: the launch measurement was recomputed for the guest image, and the report commits to the file.
    static let bindingAMD = "AMD's hardware report covers the guest system this enclave booted and a fingerprint of its compose file, which names the images below. the operator can't boot another guest system or another file without changing that report."
    /// DRAFT.
    static func caption(model: String) -> String { "this enclave reports \(model)'s pinned, published build." }
    /// DRAFT.
    static func claimTitle(model: String) -> String { "the enclave reports the published \(model)" }
    /// DRAFT.
    static let claim = "its setup file names the pinned, published build, and the hardware proof carries that file's fingerprint. what runs from it depends on the guest system being the one it reports."
    /// DRAFT.
    static let claimWithScript = "its setup file names pinned, published builds for the listed programs, and the hardware proof carries that file's fingerprint. what runs from it depends on the guest system being the one it reports."
    /// DRAFT.
    static func checking(model: String) -> String { "checking for the published \(model)" }
    /// DRAFT.
    static let modelProof = "proves the AI model runs inside sealed hardware, and shows which code that machine reports."
    /// DRAFT. The copied report.
    static let manifestCommitted = "The hardware proof commits to exactly this manifest"
    /// DRAFT.
    static let manifestDiffers = "Manifest does not match the hardware proof"
    /// DRAFT.
    static func recipeTitle(model: String) -> String { "it names the pinned, published \(model) build" }
    /// DRAFT.
    static let recipeDetail = "the version is pinned to an immutable release, and teemoon checked the file's hash."
}
