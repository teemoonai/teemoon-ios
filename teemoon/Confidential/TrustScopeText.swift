//
//  TrustScopeText.swift
//  teemoon
//
//  Trust scope's words, as approved on the review page (near-trust-scope, the maintainer 2026-11-06). Android
//  vendors the same lines; change them only through the review page.
//

import Foundation

enum TrustScopeText {
    // (a)
    static let actionLogBound = "action log tied to hardware ✓"
    static let actionLogBoundDetail = "the compose manager's own quote signs this log, inside the model's enclave."
    static let actionLogNotBound = "near.ai gave no signed record of what runs on this enclave, so the list below is what near.ai reports, not proven."
    static let actionLogNotBoundShort = "action log not bound"
    static let actionLogNotChecked = "action log not checked: Intel's check couldn't be completed, so the log below is what near.ai reports, not proven."
    static let actionLogNotCheckedShort = "action log not checked"
    static let actionLogMismatch = "action log doesn't match its quote. do not trust."
    static let actionLogBanner = "the action log doesn't match the compose manager's hardware quote."
    static func actionLogMismatchDetail(_ m: ActionLogBinding.Mismatch) -> String {
        switch m {
        case .quote: "the quote didn't verify."
        case .actionsHash: "the log was changed after it was signed."
        case .nonce: "the quote answers a different request."
        case .sameTD: "the quote comes from a different enclave."
        case .tcbDiffers: "the two quotes disagree about the hardware's patch level."
        }
    }

    // (b)
    /// Approved: the maintainer 2026-12-26. Which report it is about, beside an error about near.ai's list entry or under a quote that doesn't stand.
    static let bootLogNodesOwn = "in the machine's own report, the boot log matches its quote."
    static let bootLogMeasured = "boot log matches quote ✓"
    static let bootLogMeasuredDetail = "rtmr3 replay matches the reported compose file and guest OS."
    static let bootLogAbsent = "boot event log missing: the compose file matches its hash, but that hash isn't tied to the quote."
    static let bootLogMismatch = "boot event log doesn't match the quote. do not trust."
    static let bootLogBanner = "the boot event log doesn't match the model's hardware quote."
    /// A missing boot record is not a mismatch: never show `bootLogBanner` for it.
    static let bootRecordMissingBanner = "near.ai didn't send this enclave's boot record, so teemoon can't check how it started. nothing is sent."
    static let osImageInQuoteSuffix = " · reported in the quote"

    // "signed" only once (a) is bound (near-trust-scope).
    static func seamCaption(_ b: ActionLogBinding.Result?) -> String {
        b == .bound ? "pinned by the signed action log" : "pinned by the action log"
    }
    static func deploymentSuffix(_ b: ActionLogBinding.Result?) -> String {
        b == .bound ? " · per the signed action log" : " · per the action log"
    }
    static func measuredBindingNote(_ b: ActionLogBinding.Result?) -> String {
        b == .bound ? MeasuredConfig.bindingNote
            : "parsed live from the inner compose \u{2014} pinned by the action log and hash-checked on this device. the CPU's boot measurement alone does not cover this file."
    }
    static func recipeDeclaresCaption(_ b: ActionLogBinding.Result?) -> String {
        b == .bound ? "the images the signed action log\u{2019}s recipe declares." : "the images the action log\u{2019}s recipe declares."
    }
    // One line for every binding: even a bound log can pin no recipe.
    static let noActionLogDetail = "the action log pins no engine + proxy recipe for this enclave, so it can\u{2019}t be hash-checked on this device \u{2014} it isn\u{2019}t pinned by anything you can verify here."

    // (2)
    static let runningPerActionLogSuffix = " · running per the action log"
    static func composeManagerDiffers(declared: String, running: String) -> String {
        "declared sha256:\(declared.prefix(8)) · running sha256:\(running.prefix(8))"
    }
    static let composeManagerDiffersDetail = "the action log names the running compose manager. the measured launcher only requires near.ai's signature on it, so this image isn't measured."
    static let composeManagerNoStart = "no start recorded in the action log: showing the declared image."
    // running-manager-unreviewed (the maintainer 2026-11-06). Never gates.
    static let runningManagerUnreviewed = "running manager unaudited: teemoon has no fable miniaudit of this build yet."

    // Changed lines: what the log names is not what it pins.
    static func namesImages(_ n: Int, of m: Int) -> String { "names \(n) of \(m) images by content digest" }
    // Approved 2026-12-26 (the maintainer, "Use this text").
    static let recipeNames = "the images named in the running recipe: engine, proxy and telemetry sidecars."
    /// After either caption, and only once the file was read and matched: before that, and after a mismatch, nothing says it was checked.
    static func recipeChecked(device: String) -> String { " teemoon checked the recipe file against its `file_sha256` on \(device)." }

    // (c)
    static let runningHeader = "running now, per the action log"
    static func runningRow(service: String, file: String, commit: String) -> String {
        "\(service) · \(file) @ \(commit.prefix(7))"
    }
    static func runningCaption(tag: String, since: String) -> String { "\(tag) · since \(since)" }
    static let runningFooter = "what the action log names as up, not a container list. a full restart may have removed services the log can't show."
    static let notFetched = "not fetched"
    // trust-running-undecidable (the maintainer 2026-11-06). Never gates.
    static let undecidable = "the action log can't tell whether this is still running"
    static let undecidableDetail = "a later full redeploy of another model may have removed it"
    static let notPublishedAtCommit = "not published at this commit: near.ai's compose-files repo has no such file, so it can't be checked."
    static let runningMismatchSignedBanner = "the running recipe doesn't match the signed action log, so the launched configuration is unverified."
    /// Approved 2026-12-26. Unconfirmed evidence: never "unverified" or "failed",
    /// and never "nothing is sent": the mismatch can land after a send.
    static let runningMismatchUnsignedBanner = "a running file doesn't match near.ai's log, and hardware didn't confirm that log. sending is blocked."
    /// Approved 2026-12-26. The model is no longer served attested, so nothing can be checked again: name the way out.
    static let runningMismatchCannotRecheckBanner = "a running file didn't match near.ai's log. near.ai no longer serves this model where teemoon can recheck it. sending is blocked. switch models to keep chatting."
    /// DRAFT (same card). While the read scope is out: no claim about the log's binding either way.
    static let runningMismatchCheckingBanner = "a running file doesn't match near.ai's action log, and teemoon is still checking whether hardware confirms that log. sending is blocked."
    // Reused as-is from the recipe card.
    static let fileVerified = "verified on this device ✓"
    static let fileMismatch = "✗ does not match the action log — recipe unverified, do not trust"
    /// DRAFT. The same row under a log no hardware confirms: no "unverified", no "do not trust".
    static let fileMismatchUnconfirmed = "✗ does not match the action log, and that log isn't confirmed by hardware"
    static let fileUnreachable = "source unreachable — could not verify (transient)"
    /// DRAFT. While the read scope is out: no clause about the log either way.
    static let fileMismatchChecking = "✗ does not match the action log"
    /// DRAFT. A mismatch from before this record, not yet re-read as matching: its own row.
    static let recipeKnownMismatch = "✗ did not match the action log when last read — not re-read yet, sending stays blocked"
    /// DRAFT. Over the size cap: not read, so neither a pass nor a mismatch.
    static let recipeTooLarge = "recipe file too large to check on this device"

    /// The recipe's mismatch line on the trust sheet and in the re-check run, by the block's framing.
    static func recipeMismatch(_ wording: RecipeWording) -> String {
        switch wording.framing {
        case .unconfirmed: fileMismatchUnconfirmed
        case .checking, .cannotRecheck: fileMismatchChecking
        case .failed, .couldntCheck, nil: fileMismatch
        }
    }

    // (d)
    static func launcherViaIndex(_ index: String) -> String { "attested via its linux/amd64 index \(index.prefix(8))" }
    static let launcherChecking = "finding the launcher's published index…"
    static let launcherNotFound = "not in any index near.ai published"

    static func runningOutcome(_ o: RunningPairCheck.Outcome) -> String {
        switch o {
        case .verified: fileVerified
        case .mismatch: fileMismatch
        case .unpublished: notPublishedAtCommit
        case .inconclusive: fileUnreachable
        case .notFetched: notFetched
        }
    }
}

/// One trust-scope line as the screen draws it: words, an optional detail, and how sure it is.
struct TrustScopeLine: Equatable {
    enum Tone: Equatable { case proven, caution, broken, quiet }
    let text: String
    var detail: String? = nil
    let tone: Tone

    /// A proven line whose quote doesn't stand: the same words, quiet and with no tick. Every other line is as it was.
    func onlyWhere(_ isProven: Bool) -> TrustScopeLine {
        guard !isProven, tone == .proven else { return self }
        return TrustScopeLine(text: Self.unticked(text), detail: detail, tone: .quiet)
    }

    static func unticked(_ text: String) -> String { text.hasSuffix(" \u{2713}") ? String(text.dropLast(2)) : text }
}

/// Which line each result gets. Pure, so the choice is tested and android maps the same results the same way.
extension TrustScopeText {
    static func actionLogLine(_ b: ActionLogBinding.Result?, proof: CardProof = CardProof()) -> TrustScopeLine? {
        switch b {
        case nil: nil
        case .bound: TrustScopeLine(text: actionLogBound, detail: actionLogBoundDetail, tone: .proven).onlyWhere(proof.actionLog)
        case .notBound: .init(text: actionLogNotBound, tone: .caution)
        case .unchecked: .init(text: actionLogNotChecked, tone: .caution)
        case .mismatch(let m): .init(text: actionLogMismatch, detail: actionLogMismatchDetail(m), tone: .broken)
        }
    }

    static func bootLogLine(_ b: BootLogReplay.Result?, proof: CardProof = CardProof()) -> TrustScopeLine? {
        switch b {
        case nil: nil
        case .matches where proof.bootLog: .init(text: bootLogMeasured, detail: bootLogMeasuredDetail, tone: .proven)
        case .matches: .init(text: bootLogNodesOwn, detail: bootLogMeasuredDetail, tone: .quiet)
        case .absent: .init(text: bootLogAbsent, tone: .broken)   // it blocks the send (TrustScope.hardBreak)
        case .mismatch: .init(text: bootLogMismatch, tone: .broken)
        }
    }

    /// Appended to the guest OS's os_image value when the boot log puts it in the quote.
    static func osImageSuffix(_ b: BootLogReplay.Result?) -> String { b == .matches ? osImageInQuoteSuffix : "" }

    /// The compose manager's row: what the action log says is running. Nothing from an unbound log.
    static func composeManagerLine(_ seat: ActionLogReading.ComposeManagerSeat?, proof: CardProof = CardProof()) -> TrustScopeLine? {
        guard let seat else { return nil }
        guard let running = seat.running else { return .init(text: composeManagerNoStart, tone: .caution) }
        if seat.differs {
            return .init(text: composeManagerDiffers(declared: seat.declared, running: running),
                         detail: composeManagerDiffersDetail, tone: .caution)
        }
        return TrustScopeLine(text: String(runningPerActionLogSuffix.dropFirst(3)), tone: .proven).onlyWhere(proof.actionLog)
    }

    /// Every line under the compose manager's row.
    static func composeManagerLines(_ seat: ActionLogReading.ComposeManagerSeat?, proof: CardProof = CardProof(),
                                    pageFor: (String) -> URL?) -> [TrustScopeLine] {
        var lines = [composeManagerLine(seat, proof: proof)].compactMap { $0 }
        if TrustScope.runningManagerUnreviewed(seat, pageFor: pageFor) {
            lines.append(.init(text: runningManagerUnreviewed, tone: .caution))
        }
        return lines
    }

    struct RunningRowText: Equatable {
        let title: String
        let caption: String?
        let state: TrustScopeLine
        var liveness: TrustScopeLine? = nil
    }

    static func runningRow(_ row: TrustScope.RunningRow, proof: CardProof = CardProof()) -> RunningRowText {
        let s = row.service
        let caption = s.tag.map { runningCaption(tag: $0, since: String((s.since ?? "").prefix(10))) }
        let tone: TrustScopeLine.Tone = switch row.outcome {
        case .verified: .proven
        case .mismatch: .broken
        case .unpublished, .inconclusive: .caution
        case .notFetched: .quiet
        }
        return .init(title: runningRow(service: s.service.isEmpty ? "(whole file)" : s.service, file: s.source.file,
                                       commit: s.source.commit),
                     caption: caption,
                     state: TrustScopeLine(text: row.outcome == .mismatch && !row.logConfirmed ? fileMismatchUnconfirmed : runningOutcome(row.outcome),
                                  tone: tone).onlyWhere(proof.actionLog),
                     liveness: row.undecidable ? .init(text: undecidable, detail: undecidableDetail, tone: .caution) : nil)
    }
}
