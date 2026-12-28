import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import SEVSNPVerifier

/// One failed or unfinished check as the trust page may show it: near.ai's SDK's own code and details, or a rule of teemoon's.
/// Display only. Never read one in a gate: `NearSDK.outcome` is the verdict, and it is made without this type.
/// Every text in it went through `NearFailureText`: draw it as it is, never as markdown and never as a link.
public struct NearFailure: Sendable, Equatable {
    public enum Maker: Sendable { case intel, amd, nvidia }

    /// `value` nil: a detail this build has no rule for. Its name is shown and its value never is.
    public struct Field: Sendable, Equatable {
        public let name: String
        public let value: String?
    }

    /// The everyday sentence, by its name in conformance/sdkerrors.json. The words are the app's (`NearFailureCopy`).
    public enum Sentence: String, Sendable, CaseIterable {
        case gatewayUnread, listUnread, keyRejected
        case intelUnreachable, intelBusy, intelRevocation, quoteHere
        case amdUnreachable, amdBusy, amdUnusable, amdRevocation, amdHere, amdNotJudged, amdRefused
        case nvidiaUnreachable, nvidiaBusy, nvidiaUnusable, nvidiaClock, gpuRefused, nvidiaAnswer
        case notLoaded, unfinished
        case gatewayQuote, gatewayCertificate, gatewayBootLog, listedQuote, listedFailed, listedBootLog
        case readQuote, code, codeMismatch, keyNotBound, nodeCertificate, nonce
    }

    /// The SDK's code as it is; nil when the SDK gave none (`isTeemoons`).
    public let code: String?
    /// A rule teemoon keeps itself: never shown as the SDK's.
    public let isTeemoons: Bool
    public let maker: Maker?
    public let fields: [Field]
    /// The SDK's word on whether asking again can help; nil for teemoon's own rules.
    public let isRetryable: Bool?
    /// The verifier's words for a refusal, or the network's name for a failed request.
    public let words: String?
    public let sentence: Sentence
    /// Nothing was decided about the evidence.
    public let isUnfinished: Bool
    /// Where a rule of teemoon's with no code belongs; nil: its maker's row.
    let ownHome: NearHome?

    /// What an SDK error says on `leg`. `amd`: the verdict teemoon made of it, for an SEV-SNP report.
    init(_ error: NearAIError, on leg: NearSDK.Leg, amd: SNPEnclavePolicy.Verdict? = nil) {
        code = NearFailureText.clean(error.code.rawValue, limit: NearFailureText.nameLimit)
        isTeemoons = error.cause is TeemoonsRule
        maker = leg == .nvidia ? .nvidia : amd != nil || error.text("service") == "amd_kds" ? .amd : .intel
        fields = Self.fields(error.details)
        isRetryable = isTeemoons ? nil : error.isRetryable
        words = Self.words(error.cause)
        sentence = Self.sentence(error, on: leg, amd: amd)
        isUnfinished = amd?.isUnchecked ?? (NearSDK.outcome(error, on: leg) != .hard)
        ownHome = nil
    }

    /// A rule of teemoon's own, in its own words.
    public init(teemoons words: String, sentence: Sentence, maker: Maker? = nil, isUnfinished: Bool = false, home: NearHome? = nil) {
        code = nil; isTeemoons = true; self.maker = maker; fields = []; isRetryable = nil
        self.words = NearFailureText.clean(words, limit: NearFailureText.wordsLimit)
        self.sentence = sentence; self.isUnfinished = isUnfinished; ownHome = home
    }

    init(teemoons verdict: SNPEnclavePolicy.Verdict) {
        self.init(teemoons: Self.described(verdict), sentence: Self.sentence(amd: verdict), maker: .amd, isUnfinished: verdict.isUnchecked)
    }

    /// Every line of an SEV-SNP check that ended on `verdict`. `said`: the verdict of the SDK's `error` alone, when it isn't that one.
    static func all(_ verdict: SNPEnclavePolicy.Verdict, _ error: NearAIError?, said: SNPEnclavePolicy.Verdict? = nil, on leg: NearSDK.Leg) -> [NearFailure] {
        guard let error else { return [NearFailure(teemoons: verdict)] }
        let theirs = NearFailure(error, on: leg, amd: said ?? verdict)
        return said == nil || said == verdict ? [theirs] : [NearFailure(teemoons: verdict), theirs]
    }

    // MARK: The details

    /// The details shown with their value, in this order. Never add one that can hold a reply's body, a key or a message: an
    /// unlisted detail is shown by name alone.
    static let shown = ["service", "collateral", "reason", "status", "rejectionCode", "verifier", "kid", "expected", "actual", "expectedBytes", "actualBytes",
                        "limit", "field", "resource", "source", "matches", "sigstore", "trusted_root", "trusted_root_store", "retryAfterMs"]
    private static let mostUnknown = 8

    private static func fields(_ details: [String: DetailValue]) -> [Field] {
        let known = shown.compactMap { name in details[name].map { Field(name: name, value: text($0)) } }
        let unknown = details.keys.filter { !shown.contains($0) }.map { NearFailureText.value($0, limit: NearFailureText.nameLimit) }.sorted()
        return known + unknown.prefix(mostUnknown).map { Field(name: $0, value: nil) }
    }

    private static func text(_ value: DetailValue) -> String {
        func one(_ value: DetailValue) -> String {
            switch value {
            case .string(let text): text
            case .int(let number): String(number)
            case .bool(let flag): flag ? "true" : "false"
            case .list: "…"
            }
        }
        if case .list(let all) = value { return NearFailureText.value(all.prefix(10).map(one).joined(separator: ", ")) }
        return NearFailureText.value(one(value))
    }

    /// Only causes whose words are known to be a verifier's or the network's: any other may quote a reply, and is left out.
    private static func words(_ cause: (any Error)?) -> String? {
        let text: String? = switch cause {
        case let error as VerifierError:
            switch error {
            case .rejected(let message), .invalidInput(let message): message
            case .check(_, let reason, _): reason
            default: nil
            }
        case let error as URLError: network(error)
        default: nil
        }
        return text.map { NearFailureText.clean($0, limit: NearFailureText.wordsLimit) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func network(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: "timedOut"
        case .notConnectedToInternet: "offline"
        case .cannotFindHost: "cannotFindHost"
        case .cannotConnectToHost: "cannotConnect"
        case .cancelled: "cancelled"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: "tlsFailed"
        default: "other"
        }
    }

    // MARK: The everyday sentence

    /// An AMD report's own sentence, but one refused for what the report holds, its key or its code, says that: the report itself stood.
    private static func sentence(_ error: NearAIError, on leg: NearSDK.Leg, amd: SNPEnclavePolicy.Verdict?) -> Sentence {
        guard let amd else { return sentence(error, on: leg) }
        if case .evidence = amd, ["binding.", "measurement."].contains(where: error.code.rawValue.hasPrefix) { return refused(error.code, on: leg) }
        return sentence(amd: amd)
    }

    /// Asking again may still end it: a service that didn't answer, or an error the SDK calls retryable.
    public var mayResolve: Bool { isUnfinished && (isRetryable == true || Self.outages.contains(sentence)) }
    public static let outages: Set<Sentence> = [.gatewayUnread, .listUnread, .intelUnreachable, .intelBusy, .amdUnreachable, .amdBusy, .nvidiaUnreachable, .nvidiaBusy]

    /// Total over every code, one added upstream included: that one is `unfinished`, "couldn't check", never a pass.
    static func sentence(_ error: NearAIError, on leg: NearSDK.Leg) -> Sentence {
        let outcome = NearSDK.outcome(error, on: leg)
        switch leg {
        case .nvidia: return nvidia(error, outcome)
        case .send: return .unfinished
        case .gateway, .listed, .hardware: break
        }
        switch outcome {
        case .fetch: return leg == .gateway ? .gatewayUnread : .listUnread
        case .key: return .keyRejected
        case .hard: return refused(error.code, on: leg)
        case .pinRefused, .turn: return .unfinished
        case .cant, .soft: break
        }
        if error.code == .quoteCollateralUnavailable {
            switch error.text("reason") {
            case "body_too_large": return .quoteHere
            case "busy": return .intelBusy
            default: return .intelUnreachable
            }
        }
        if NearSDK.modulesNotLoaded(error) { return .notLoaded }
        if NearSDK.couldntRun(error) { return .quoteHere }
        if NearSDK.revocationUnchecked(error) { return .intelRevocation }
        // near.ai's answer was no report of its gateway's, or named no TLS key.
        if leg == .gateway, [.bindingSPKIFingerprintRequired, .apiInvalidResponse].contains(error.code) { return .gatewayUnread }
        return .unfinished
    }

    private static func refused(_ code: ErrorCode, on leg: NearSDK.Leg) -> Sentence {
        let quote = code.rawValue.hasPrefix("quote.") || code.rawValue.hasPrefix("policy.")
        let bootLog = code == .measurementEventLogInvalid || code == .measurementRTMR3Mismatch
        switch leg {
        case .gateway:
            if quote { return .gatewayQuote }
            if bootLog { return .gatewayBootLog }
            if code == .bindingNonceMismatch { return .nonce }
            return code == .measurementAppComposeMRConfigIDMismatch ? .code : .gatewayCertificate
        case .listed: return quote ? .listedQuote : bootLog ? .listedBootLog : .listedFailed
        case .hardware, .nvidia, .send:
            if quote { return .readQuote }
            switch code {
            case .bindingNonceMismatch: return .nonce
            case .bindingReportDataMismatch, .bindingModelPublicKeyMismatch: return .keyNotBound
            case .bindingSPKIFingerprintMismatch: return .nodeCertificate
            default: return .codeMismatch
            }
        }
    }

    private static func nvidia(_ error: NearAIError, _ outcome: NearSDK.Outcome) -> Sentence {
        switch outcome {
        case .soft:
            if error.status == 429 || error.text("reason") == "busy" { return .nvidiaBusy }
            let answered = NearSDK.unknownNVIDIAKey(error) || [.apiInvalidJSON, .apiBodyTooLarge].contains(error.code) || error.text("reason") == "invalid"
            return answered ? .nvidiaUnusable : .nvidiaUnreachable
        // Only NVIDIA's own "no" is about the evidence near.ai sent; a token or an answer that doesn't hold says nothing of it.
        case .hard: return error.code == .gpuAttestationRejected ? .gpuRefused : .nvidiaAnswer
        default: return error.code == .gpuJWTVerificationFailed ? .nvidiaClock : .unfinished
        }
    }

    static func sentence(amd verdict: SNPEnclavePolicy.Verdict) -> Sentence {
        switch verdict {
        case .evidence: .amdRefused
        case .tcbNotJudged: .amdNotJudged
        case .keyServerBusy: .amdBusy
        case .couldntCheck(NearAMDWords.outOfDate): .amdRevocation
        case .couldntCheck(let why): why.hasPrefix(NearAMDWords.unusable) ? .amdUnusable : .amdUnreachable
        case .couldntCheckHere(let why): ModuleLoadFailure.names(why) ? .notLoaded : .amdHere
        case .verified: .unfinished
        }
    }

    private static func described(_ verdict: SNPEnclavePolicy.Verdict) -> String {
        switch verdict {
        case .evidence(let evidence): told(evidence)
        case .tcbNotJudged: "amd sev-snp: no minimum firmware level is listed for this cpu"
        case .couldntCheck(let why), .keyServerBusy(let why), .couldntCheckHere(let why): why
        case .verified: ""
        }
    }

    /// A rule of teemoon's on an AMD report, in words, as Android tells it.
    public static func told(_ evidence: SNPEnclavePolicy.Evidence) -> String {
        /// The reader's error inside a case, without its name in the code.
        func words(_ why: String) -> String {
            guard why.hasSuffix("\")"), let open = why.range(of: "(\"") , why[..<open.lowerBound].allSatisfy({ $0.isASCII && $0.isLetter }) else { return why }
            return String(why[open.upperBound...].dropLast(2))
        }
        let why = switch evidence {
        case .malformed(let why), .chain(let why), .vcekNotThisReports(let why), .guestPolicy(let why), .launchNotThisImage(let why), .appNotBound(let why): words(why)
        case .reportSignature: "the report's signature doesn't hold"
        case .keyOrNonceNotBound: "the report doesn't hold this key and nonce"
        case .composeNotBound: "the launch names another compose file"
        case .tcbBelowFloor: "the firmware is below teemoon's minimum"
        case .intermediateRevoked: "amd revoked this chip's certificate"
        case .keyNotFromKeyService: "the key didn't come from near.ai's key service"
        case .keyServiceDiffers: "the listed enclaves name different key services"
        case .keyServicePartlyNamed: "only some of the listed enclaves name their key service"
        case .keyServiceNotComparable: "the list mixes intel and amd enclaves, whose key services can't be compared"
        case .notAListedGuest: "it's none of the enclaves near.ai lists"
        }
        return "amd sev-snp: \(why)"
    }

    // MARK: Its section

    private static let ofTheHardware: Set<String> = Set([ErrorCode.quoteCollateralUnavailable, .quoteVerificationFailed, .quoteInvalidResult, .quoteUnsupportedReportType,
                                                         .policyDebugEnabled, .policyTCBStatusNotAllowed, .verifierEngineUnavailable].map(\.rawValue))
    private static let ofTheKey: Set<String> = ["api.stale_model_key", "binding.nonce_mismatch", "binding.report_data_mismatch", "binding.spki_fingerprint_mismatch",
                                                "binding.spki_fingerprint_required", "binding.model_public_key_mismatch", "e2ee.model_public_key_invalid", "e2ee.model_public_key_required"]
    private static let ofTheEnclave: Set<String> = ["binding.compose_manager_actions_mismatch", "binding.compose_manager_boot_mismatch",
                                                    "measurement.app_compose_mrconfigid_mismatch", "measurement.event_log_invalid", "measurement.rtmr3_mismatch"]

    /// The expert view's one section for it, by its code and `place` (conformance/sdkerrors.json, `home`). Total: a code this
    /// build doesn't know has one too.
    public func home(at place: NearReportPlace) -> NearHome {
        let hardware: NearHome = maker == .amd ? .amd : .intel
        if maker == .nvidia { return .gpu }
        switch place {
        case .probe: return .tls
        case .list: return .target
        case .nodeManager: return .modelEnclave
        case .gateway, .machine, .node: break
        }
        guard let code else { return ownHome ?? hardware }
        if place == .gateway { return Self.ofTheHardware.contains(code) ? hardware : .gatewayEnclave }
        return Self.ofTheKey.contains(code) ? .key : Self.ofTheEnclave.contains(code) ? .modelEnclave : hardware
    }
}

/// The expert view's sections, each with the errors its own check raised: every error in exactly one (conformance/sdkerrors.json, `homes`).
public enum NearHome: Sendable, CaseIterable {
    case target, key, intel, amd, gpu, modelEnclave, gatewayEnclave, tls
}

/// The mark on an SDK error teemoon raised itself, with a code of the SDK's so the outcome table reads both alike. Its words are the
/// code's, as an error with no cause has them.
struct TeemoonsRule: Error, CustomStringConvertible {
    let code: ErrorCode
    var description: String { code.rawValue }
}

extension NearAIError {
    static func teemoons(_ code: ErrorCode, details: [String: DetailValue] = [:]) -> NearAIError {
        NearAIError(code, details: details, cause: TeemoonsRule(code: code))
    }
}

/// Makes a text that may come from a server safe to show and to copy. Every text of a `NearFailure` goes through `clean`.
public enum NearFailureText {
    static let nameLimit = 80, valueLimit = 120
    public static let wordsLimit = 300
    /// Read no further than this: what follows is past every limit.
    private static let read = 4000
    private static let hidden = "[hidden]"
    /// No script stacks more than this on one letter; a server's text could, over the lines around it.
    private static let marksLimit = 4
    /// The middle dot between two details, and what looks like it.
    private static let separators: Set<Unicode.Scalar> = ["\u{B7}", "\u{387}", "\u{1427}", "\u{2022}", "\u{2027}", "\u{2219}", "\u{22C5}", "\u{2E31}", "\u{30FB}", "\u{FF65}"]

    /// A detail's value or its name: `clean`, and never the mark that separates two details, so one can't read as two.
    static func value(_ text: String, limit: Int = valueLimit) -> String {
        clean(text, limit: limit).unicodeScalars.split(whereSeparator: separators.contains)
            .map { String(String.UnicodeScalarView($0)).trimmingCharacters(in: CharacterSet(charactersIn: " ")) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// One line of at most `limit` characters: no control, bidirectional or invisible character, and nothing that looks like a key.
    /// Kept the same as Android's, scalar by scalar (conformance/sdkerrors.json `clean`).
    public static func clean(_ text: String, limit: Int = wordsLimit) -> String {
        var line = String.UnicodeScalarView(), marks = marksLimit   // no letter yet: nothing for a mark to stand on
        for scalar in text.unicodeScalars.prefix(read) {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                marks = marksLimit
                if line.last != " " { line.append(" ") }
            case .format, .surrogate, .privateUse, .unassigned: continue
            case .nonspacingMark, .enclosingMark:
                if marks < marksLimit { line.append(scalar) }
                marks += 1
            case .spacingMark: line.append(scalar)
            default:
                marks = 0
                line.append(scalar)
            }
        }
        var out = String(line)
        for (pattern, kept) in secrets { out = out.replacingOccurrences(of: pattern, with: kept + hidden, options: .regularExpression) }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard out.unicodeScalars.count > limit else { return out }
        return String(String.UnicodeScalarView(out.unicodeScalars.prefix(limit - 1))) + "…"
    }

    /// A name starts after anything but an ASCII letter or digit, so access_token counts.
    private static let secrets: [(String, String)] = [
        ("(?i)(?<![A-Za-z0-9])(bearer|basic) +[^ \"',;]+", "$1 "),
        ("eyJ[A-Za-z0-9_-]{8,}[A-Za-z0-9_.-]*", ""),
        ("(?i)(?<![A-Za-z0-9])(sk|pk|rk|key|nvapi)-[A-Za-z0-9_-]{8,}", ""),
        ("(?i)(?<![A-Za-z0-9])(authorization|api[-_]?key|x-api-key|token|secret|password)[\"']? *[:=] *[\"']?[^ \"',;]+", "$1 "),
    ]
}
