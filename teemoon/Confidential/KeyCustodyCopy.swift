//
//  KeyCustodyCopy.swift
//  teemoon
//
//  What the trust screens say about the model key. near.ai's key service derives it from the app id and decides which
//  sealed chips get it (dstack kms derive_k256_key); one listed holder serves other models too. Never say the key
//  "never leaves" a chip or that only one chip holds it (KeyCustodyCopyTests).
//

enum KeyCustodyCopy {
    /// What teemoon knows about the enclaves near.ai lists for the model (audit 1.1.1 A7, 1.1.2): "checked" only when the
    /// list was read and every entry passed the hardware and key checks: its own checks, its DCAP verdict, the GPU verdict
    /// (A3) and trust scope (a)(b) (A4), and the read enclave is one of them. Never read a running row's outage, cap or budget here (sendgate.json listedStates).
    enum Listed: Equatable, Sendable { case checked, listFailed, checking, unfinished, failed }

    static func listed(record: AttestationRecord?, dcap: RecordDCAPVerification?, gpu: NRASVerification?,
                       scopes: [TrustScope]?, deadlinePassed: Bool = false) -> Listed {
        // Past the verdict deadline the send ask says the checks didn't finish: a missing input never reads "checking".
        let waiting: Listed = deadlinePassed ? .unfinished : .checking
        guard let record else { return waiting }
        if record.modelCandidatesListFailed { return .listFailed }
        if record.candidatesBroken || record.readInstanceBroken || dcap?.listed.contains(where: \.isHardFailure) == true || gpu?.isHardFailure == true
            || scopes?.contains(where: \.hardBreak) == true {
            return .failed
        }
        // The read node never answered: it can't be matched to a listed entry, so never "checked".
        if record.readReportUnreached { return .unfinished }
        guard let enclaves = record.modelCandidates?.enclaves, let dcap, dcap.listed.count == enclaves.count, let gpu,
              let scopes, scopes.count == enclaves.count else {
            return waiting
        }
        let scopeUnfinished = scopes.contains { $0.binding == .unchecked }
        return dcap.listed.contains(where: \.isUnchecked) || !gpu.isVerified || scopeUnfinished ? .unfinished : .checked
    }

    // Approved 2026-12-26 (the maintainer, "Use this text"): everyday = expert.
    static func listedSentence(_ state: Listed) -> String {
        switch state {
        case .checked: "teemoon checked the hardware and key of each enclave near.ai listed."
        case .listFailed: "teemoon couldn't load near.ai's list of enclaves, so it couldn't check them."
        case .checking: "teemoon is checking the enclaves near.ai listed…"
        case .unfinished: "teemoon couldn't finish checking the enclaves near.ai listed."
        case .failed: "an enclave near.ai listed failed teemoon's check."
        }
    }

    /// `text` with `listedSentence` after it, but not "teemoon checked … each enclave" while sending is held: under a header that names a check
    /// that failed or didn't finish, it reads as a contradiction.
    private static func withListed(_ text: String, _ listed: Listed, isHeld: Bool, _ sentence: (Listed) -> String = listedSentence) -> String {
        isHeld && listed == .checked ? text : "\(text) \(sentence(listed))"
    }

    static func listedTail(_ state: Listed) -> String {
        switch state {
        case .checked: "teemoon checked the hardware and key of each one near.ai listed."
        case .listFailed: "teemoon couldn't load near.ai's list, so it couldn't check them."
        case .checking: "teemoon is checking each one near.ai listed…"
        case .unfinished: "teemoon couldn't finish checking the ones near.ai listed."
        case .failed: "one near.ai listed failed teemoon's check."
        }
    }

    /// Wording go (the maintainer in 2026-12-06, review 905f2da features/1.1.2-plan.md): the version actually sent, never
    /// "latest"; nothing when the send named no version.
    static func encryptionVersion(_ v: String?) -> String {
        guard let v, !v.isEmpty, v.allSatisfy(\.isNumber) else { return "" }
        return " using near.ai's encryption (v\(v))"
    }

    // Approved 2026-12-26 (the maintainer, "Use this text"), here to `lockRefused`.
    static func sealedTitle(model: String) -> String { "locked to \(model)'s key" }
    static func sealedDetail(device: String, model: String, e2eeVersion: String? = nil) -> String {
        "\(device) locks each message to \(model)'s key\(encryptionVersion(e2eeVersion)) before sending it. the network and near.ai's gateway can't open it."
    }
    /// The key step's second part, under its own small title: said only of a key that is proven.
    static func whoGetsTheKey(listed: Listed, isHeld: Bool = false) -> TrustPart {
        TrustPart(title: whoTitle, detail: withListed("near.ai's key service picks which secure enclaves can open it. teemoon can't check that choice.", listed, isHeld: isHeld))
    }
    static func whoGetsTheKeyExpert(listed: Listed, isHeld: Bool = false) -> TrustPart {
        TrustPart(title: whoTitle, detail: withListed("near.ai's key service picks which enclaves get the private key. teemoon can't check that choice.", listed, isHeld: isHeld)
            + " near.ai's gateway doesn't have the private key.")
    }
    static let whoTitle = "who gets the key"
    static func lockRefused(device: String, model: String) -> String { "nothing was sent. \(device) couldn't confirm \(model)'s key." }
    /// DRAFT (2026-12-26): the everyday step while the key's hardware check is out and the question still offers a send.
    static func unconfirmedTitle(model: String) -> String { "\(model)'s key isn't confirmed" }
    static func sealingPending(model: String) -> String { "locking it to \(model)'s key…" }
    /// No key and nothing in flight (a fetch that failed): android TrustChain.kt's words, pinned in ApprovedTrustUi112Tests.
    static let lockFailed = "couldn't lock this chat"
    static func keyUnavailable(model: String) -> String { "\(model)'s key wasn't available, so nothing was sealed to it." }
    /// A key came with no Intel quote behind it: never say the key was unavailable. Draft 2026-12-17, not approved wording.
    static func keyUnproven(model: String) -> String {
        "near.ai sent no Intel TDX quote for \(model)'s key, so teemoon couldn't check the hardware holding it. nothing was sealed to it."
    }
    /// The step before any reply's signature was checked: the expert page's title and the re-check run's words, no claim in them.
    static let signedReplies = "signed replies"
    static let noSignedReplies = "no signed responses yet"
    static let waitingForSignedReply = "waiting for a signed response…"
    // Approved 2026-12-26. Only once a reply's signature was verified.
    static func replySignedTitle(model: String) -> String { "replies are signed by \(model)" }
    static func replySigned(model: String) -> String { "each reply carries \(model)'s signature. that shows it came from near.ai's enclaves." }
    static func replySignatureFailed(model: String) -> String {
        "one answer didn't carry a valid signature from \(model)'s enclave key."
    }
    static func quoteFailedTitle(amd: Bool) -> String { amd ? "key matched, hardware report failed" : "key matched, quote failed" }
    /// `chain`: its signature or certificate chain is what failed; else only that its check did.
    static func quoteFailed(amd: Bool, chain: Bool) -> String {
        "this key isn't proven to belong to an enclave. `report_data` matched, but the \(amd ? "hardware report" : "quote")"
            + (chain ? "'s signature or certificate chain failed." : " failed its hardware check.")
    }
    static func keyNotFoundTitle(amd: Bool) -> String { amd ? "key not found in the hardware report" : "key not found in the quote" }
    /// Only where the quote stands and the key is in it. `amd`: AMD's report carries the key, never a TDX quote. Approved 2026-12-26.
    static func keyInQuoteTitle(amd: Bool) -> String { amd ? "key in AMD's hardware report" : "key in the TDX quote" }
    static func keyInQuoteExpert(model: String, amd: Bool = false) -> String {
        "\(model)'s public key belongs to a secure enclave on a genuine chip. the chip signed \(amd ? "a hardware report" : "a TDX quote") with the key in `report_data`."
    }
    static func keyHeldEveryday(listed: Listed, isHeld: Bool = false) -> String {
        withListed("the key to open your chat is held in near.ai's secure enclaves — near.ai's key service decides which ones — not by the network or near.ai's gateway.", listed, isHeld: isHeld, listedTail)
    }
    static let replySignedExpert = "the enclave's key signs each reply. you can check any signature yourself."

    // Approved 2026-11-19 (card key-custody-copy-2).
    static let keyHeldEverydayTitle = "near.ai's secure enclaves hold the key"
    static let keyNotHeldRow = "the network and gateway don't hold the key"
}

/// A step's second short part: a small title and its text inside the same step, with no mark of its own.
struct TrustPart: Equatable {
    let title: String
    let detail: String
}
