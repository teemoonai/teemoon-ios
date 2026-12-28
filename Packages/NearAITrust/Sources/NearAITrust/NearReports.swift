import Foundation
import NearAIInferenceSDK
import SEVSNPVerifier
import Synchronization

/// What one report's check ended in. `verified` is the only pass, and the only source of a key to seal to, of a pin and
/// of a receipt's signer: the SDK alone makes one, after every check.
public struct NearReportCheck: Sendable {
    public let verified: VerifiedAttestation?
    /// What the failure means to the gate; nil when it passed. Never a value that sends.
    public let outcome: NearSDK.Outcome?
    /// The report's own Intel quote; nil when it carries an SEV-SNP report instead.
    public let quote: NearQuoteVerdict?
    /// AMD's verdict, teemoon's policy included, when the evidence is an SEV-SNP report.
    public let amd: SNPEnclavePolicy.Verdict?
    /// What a listed entry failed; nil when it passed or its hardware wasn't refused.
    public let why: Why?
    public let code: ErrorCode?
    /// The failure was a service that didn't answer.
    public let unanswered: Bool
    /// Intel or AMD was busy: how long until it may be asked again, zero when it named no time. nil: neither was.
    public let busyFor: Duration?
    /// What the SDK, or a rule of teemoon's, said of a check that didn't pass. For the trust page alone: never read it in a gate.
    public let failures: [NearFailure]

    public enum Why: Sendable, Equatable { case quote, key, nonce, compose, bootLog, policy, unchecked }

    /// The codes the SDK gives a report only after its quote passed and the key was found in it (`AttestationVerifier.verify`'s order).
    public static let pastTheKey: Set<String> = Set([ErrorCode.measurementAppComposeMRConfigIDMismatch, .measurementEventLogInvalid, .measurementRTMR3Mismatch,
                                                              .bindingComposeManagerActionsMismatch, .bindingComposeManagerBootMismatch].map(\.rawValue))

    /// The SDK's code for a log or a detail line: never the reason a person reads.
    public var codeName: String? { code?.rawValue }

    /// Intel's notices for the machine of a report that passed. For the trust page alone.
    public var notices: [String] { (verified?.advisoryIDs ?? []) + (verified?.deployment.composeManager?.advisoryIDs ?? []) }

    init(verified: VerifiedAttestation? = nil, outcome: NearSDK.Outcome? = nil, quote: NearQuoteVerdict? = nil, amd: SNPEnclavePolicy.Verdict? = nil,
         why: Why? = nil, code: ErrorCode? = nil, unanswered: Bool = false, busyFor: Duration? = nil, failures: [NearFailure] = []) {
        // A check that neither passed nor failed must not exist: it would read as nothing to hold a send for.
        self.verified = outcome == nil ? verified : nil
        self.outcome = verified == nil && outcome == nil ? .cant : outcome
        self.quote = quote; self.amd = amd; self.why = why; self.code = code; self.unanswered = unanswered; self.busyFor = busyFor
        self.failures = failures
    }
}

extension NearReportCheck: Equatable {
    public static func == (a: NearReportCheck, b: NearReportCheck) -> Bool {
        a.outcome == b.outcome && a.quote == b.quote && a.amd == b.amd && a.why == b.why && a.code == b.code && a.unanswered == b.unanswered && a.busyFor == b.busyFor && a.failures == b.failures
            && a.verified?.report.signingPublicKey == b.verified?.report.signingPublicKey && a.verified?.report.intelQuote == b.verified?.report.intelQuote
    }
}

/// The two clocks a check's hour is read on: the wall, and one that counts the phone's sleep.
public struct NearClock: Sendable {
    public struct Reading: Sendable, Equatable {
        public let wall: Date
        public let boot: Duration
        public init(wall: Date, boot: Duration) { self.wall = wall; self.boot = boot }
    }

    public let read: @Sendable () -> Reading
    public init(read: @escaping @Sendable () -> Reading) { self.read = read }

    // Swift's ContinuousClock keeps running while the phone sleeps. Never SuspendingClock: a check would outlive its hour.
    private static let start = ContinuousClock.now
    public static let system = NearClock { Reading(wall: Date(), boot: ContinuousClock.now - start) }

    /// How long a check counts (the maintainer's call, 2026-12-22).
    public static let hour: Duration = .seconds(3600)

    /// `then` is under `limit` old on both clocks. A wall clock set back reads as past it: it can't stretch the hour.
    public static func within(_ limit: Duration, since then: Reading, now: Reading) -> Bool {
        let wall = now.wall.timeIntervalSince(then.wall), boot = now.boot - then.boot
        return wall >= 0 && wall <= Double(limit.components.seconds) && boot >= .zero && boot <= limit
    }
}

/// near.ai's reports through its SDK: the gateway's own, and one for every enclave near.ai lists for a model. The SDK
/// fetches (a fresh nonce each time, no redirect) and verifies; here is what teemoon puts around it: how often it asks
/// again, who gets the API key (`listAsked`, `toVerifiedGateway`), and what each refusal means (`NearReportCheck`).
public final class NearReports: Sendable {
    let services: NearServices
    let clock: NearClock
    private let sleep: @Sendable (Duration) async throws -> Void
    private let verifier: any ReportVerifier
    private let client: MakeClient
    private let appTakes: AppTakes
    /// The app's own reading of a gateway's report (as served) that the SDK passed, and of the key of the connection it came
    /// over: false refuses the gateway the API key. It is asked before anything can ask for that key.
    public typealias AppTakes = @Sendable (_ report: Data, _ peerSPKI: String) -> Bool
    typealias MakeClient = @Sendable (_ leg: NearSDK.Leg, _ apiKey: String?, _ base: URL, _ environment: SDKEnvironment) throws -> AttestationClient

    public static let attempts = 3
    /// One attempt, whole (`within`): the SDK's own limit is between bytes.
    static let callLimit: Duration = .seconds(15)
    private let attemptLimit: Duration
    static let backoff: [Duration] = [.seconds(1), .seconds(2)]
    /// A list larger than this is a list that didn't load: every entry costs a hardware check inside the send's hold.
    public static let maxListed = 8
    public static let maxBytes = 4_000_000

    /// `appTakes` has no default: a gateway with the SDK's yes alone got the key of a key save (security review, 2026-12-23).
    public convenience init(services: NearServices, clock: NearClock = .system, appTakes: @escaping AppTakes) {
        self.init(services: services, clock: clock, sleep: { try await Task.sleep(for: $0) }, verifier: SDKReportVerifier(services: services), appTakes: appTakes)
    }

    /// Tests stand in the wait, the hardware's verdict and a client that asks with a recorded nonce.
    init(services: NearServices, clock: NearClock, sleep: @escaping @Sendable (Duration) async throws -> Void, verifier: any ReportVerifier,
         attemptLimit: Duration = NearReports.callLimit, appTakes: @escaping AppTakes,
         client: @escaping MakeClient = { try AttestationClient(apiKey: $1, baseURL: $2, environment: $3) }) {
        self.services = services; self.clock = clock; self.sleep = sleep; self.verifier = verifier; self.client = client
        self.attemptLimit = attemptLimit; self.appTakes = appTakes
    }

    // MARK: The gateway

    public struct Gateway: Sendable {
        /// The answer as served, for the app's own reads. nil, as `nonce` and `peerSPKI`, when it was no report the SDK reads.
        public let body: Data?
        public let nonce: String?
        /// The key of the connection that answered, hex.
        public let peerSPKI: String?
        /// The SDK's check alone: the app's own reading is the record's to say.
        public let check: NearReportCheck
        /// The TLS key a request with the API key may be pinned to: only when the SDK's check and the app's own both passed.
        public let pin: Data?
    }

    /// The gateway's report over `transport`, checked. Without the API key, always. nil: near.ai gave no report.
    public func gateway(_ base: URL, over transport: any NearAIInferenceSDK.HTTPTransport, attempts: Int = NearReports.attempts) async -> Gateway? {
        switch await ask(.gateway, over: transport, attempts: attempts, { try await $0(nil, base).fetchGatewayAttestation(signingAlgorithm: .ecdsa, tlsBinding: true) }) {
        case .refused(let error, _):
            services.failures.note(.gateway(base), [NearFailure(error, on: .gateway)])
            if NearSDK.outcome(error, on: .gateway) == .fetch { return nil }
            // An answer that is no report, or one that names no TLS key: it couldn't be checked, and that blocks.
            forgetGateway(base)
            return Gateway(body: nil, nonce: nil, peerSPKI: nil, check: NearReportCheck(outcome: NearSDK.outcome(error, on: .gateway), why: .unchecked, code: error.code,
                                                                                            failures: [NearFailure(error, on: .gateway)]), pin: nil)
        case .given(let fetched, let body):
            services.failures.note(.gateway(base), [])
            let check = await check(fetched.attestation, fetched.clientBinding, on: .gateway), peer = fetched.clientBinding.spkiFingerprint
            // THE KEY GOES ONLY TO A GATEWAY BOTH CHECKS PASS: decided here, before anything can ask for it.
            let pin = check.verified == nil ? nil : peer.flatMap { appTakes(body, $0) ? bytes(ofHex: $0) : nil }
            if let pin { known.withLock { $0[base] = Known(spki: pin, at: clock.read()) } } else { forgetGateway(base) }
            return Gateway(body: body, nonce: fetched.clientBinding.nonce, peerSPKI: peer, check: check, pin: pin)
        }
    }

    private struct Known { let spki: Data; let at: NearClock.Reading }
    /// The gateway verified last, by address, in memory. Only ever the pin of a request: never a verdict, and nothing gates on it.
    private let known = Mutex<[URL: Known]>([:])

    /// The key of the gateway verified under an hour ago, on both clocks.
    func knownGateway(_ base: URL) -> Data? {
        let now = clock.read()
        return known.withLock { $0[base] }.flatMap { NearClock.within(NearClock.hour, since: $0.at, now: now) ? $0.spki : nil }
    }

    private func forgetGateway(_ base: URL) { known.withLock { $0[base] = nil } }

    /// `send`, a request with the key, pinned to a verified gateway: the one verified under an hour ago, else one verified
    /// here first, in one attempt. nil: none verified, and `send` was not called. A pin refused within the hour wrote no
    /// byte: the gateway is verified again; one refused right after that is thrown.
    public func toVerifiedGateway<T: Sendable>(_ base: URL, over transport: any NearAIInferenceSDK.HTTPTransport,
                                               send: @Sendable (any NearAIInferenceSDK.HTTPTransport) async throws -> T) async throws -> T? {
        if let spki = knownGateway(base) {
            do { return try await send(PinnedTransport(base: transport, spkiSHA256: spki)) }
            catch let error as NearAIError where error.code == .bindingSPKIFingerprintMismatch { forgetGateway(base) }
        }
        guard let pin = await gateway(base, over: transport, attempts: 1)?.pin else { return nil }
        return try await send(PinnedTransport(base: transport, spkiSHA256: pin))
    }

    /// One GET that carries the key, to a verified gateway only (`toVerifiedGateway`). nil: no gateway verified, so the key
    /// went nowhere, or no answer.
    public func keyed(_ base: URL, get url: URL, apiKey: String, over transport: any NearAIInferenceSDK.HTTPTransport = NearServices.freshTransport()) async -> (status: Int, body: Data)? {
        guard url.scheme == base.scheme, url.host == base.host, url.port == base.port, Self.isKey(apiKey),
              let request = try? TransportRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \(apiKey)"], timeout: Self.callLimit,
                                                  maxResponseBytes: Self.maxBytes, purpose: .attestation) else { return nil }
        return try? await toVerifiedGateway(base, over: transport) { pinned in
            let answer = try await pinned.send(request)
            return (status: answer.status, body: answer.body)
        }
    }

    /// One word. A text with a space, a line break or a control character inside is no key and never goes into a header, as in
    /// the app's own rule (KeyEntry).
    static func isKey(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }
    }

    // MARK: The list

    public enum Listed: Sendable {
        case given(List)
        /// near.ai rejected the API key on a request that carried it.
        case keyRejected(status: Int)
        /// No list: an outage, an answer that is none, or one over the limits. Never a verdict.
        case none(unanswered: Bool)
    }

    /// A 401 or 403 is the key's only when the request carried one: near.ai serves the list to anyone.
    public static func rejectsKey(status: Int, keyed: Bool) -> Bool { keyed && [401, 403].contains(status) }

    public struct List: Sendable {
        /// `body` as served; `reports` as the SDK read its `model_attestations`, in the same order.
        public let body: Data
        public let reports: [AttestationReport]
        let binding: ClientBinding
        public var nonce: String { binding.nonce }
    }

    /// Every enclave near.ai lists for `model`, unverified. `verifiedGateway` waits for this fetch's own gateway check and
    /// gives its pin, or nil when it did not verify. `landed` gets the answer's bytes and the nonce it was asked with
    /// before the SDK reads them: nothing may be decided there.
    public func list(_ base: URL, model: String, apiKey: String, over transport: any NearAIInferenceSDK.HTTPTransport,
                     landed: (@Sendable (_ body: Data, _ nonce: String) -> Void)? = nil,
                     verifiedGateway: @escaping @Sendable () async -> Data?) async -> Listed {
        switch await listAsked(base, model: model, apiKey: apiKey, over: transport, landed: landed, verifiedGateway: verifiedGateway) {
        case .refused(let error, let keyed):
            services.failures.note(.list(base, model: model), [NearFailure(error, on: .listed)])
            if error.code == .apiHTTPStatus, Self.rejectsKey(status: error.status, keyed: keyed) { return .keyRejected(status: error.status) }
            return .none(unanswered: error.code == .apiTransportFailed)
        case .given(let fetched, let body):
            guard (1...Self.maxListed).contains(fetched.attestations.count), Self.sameEntries(body, fetched.attestations) else {
                let why = fetched.attestations.isEmpty ? "near.ai's list names no machine" : fetched.attestations.count > Self.maxListed
                    ? "near.ai's list names more than \(Self.maxListed) machines" : "teemoon and near.ai's sdk read different entries in near.ai's list"
                services.failures.note(.list(base, model: model), [NearFailure(teemoons: why, sentence: .listUnread, isUnfinished: true)])
                return .none(unanswered: false)
            }
            services.failures.note(.list(base, model: model), [])
            return .given(List(body: body, reports: fetched.attestations, binding: fetched.clientBinding))
        }
    }

    /// THE API KEY NEVER GOES TO A GATEWAY THAT ISN'T VERIFIED (the maintainer's call, 2026-12-22), and for the list this
    /// is the one place that decides it:
    ///  1. a gateway verified under an hour ago: the key goes at once, pinned to that gateway's attested TLS key. A
    ///     refused pin wrote no byte: on to 2.
    ///  2. otherwise the list is asked for without the key, beside the gateway's own report.
    ///  3. near.ai answers 401 or 403 to that: it gets the key once this fetch's gateway verified, pinned to it. A keyless
    ///     refusal is never "your key was rejected"; a gateway that did not verify gets no key, and there is no list.
    private func listAsked(_ base: URL, model: String, apiKey: String, over transport: any NearAIInferenceSDK.HTTPTransport,
                           landed: (@Sendable (Data, String) -> Void)?, verifiedGateway: @Sendable () async -> Data?) async -> Asked<FetchedModelAttestations> {
        func fetch(_ key: String?, pin: Data?) async -> Asked<FetchedModelAttestations> {
            await ask(.listed, over: transport, pin: pin, keyed: key != nil, landed: landed) { try await $0(key, base).fetchModelAttestations(model: model, signingAlgorithm: .ed25519) }
        }
        if !apiKey.isEmpty, let spki = knownGateway(base) {
            let answer = await fetch(apiKey, pin: spki)
            guard case .refused(let error, _) = answer, error.code == .bindingSPKIFingerprintMismatch else { return answer }
            forgetGateway(base)
        }
        let open = await fetch(nil, pin: nil)
        guard !apiKey.isEmpty, case .refused(let error, _) = open, error.code == .apiHTTPStatus, [401, 403].contains(error.status),
              let pin = await verifiedGateway() else { return open }
        return await fetch(apiKey, pin: pin)
    }

    /// The enclaves near.ai lists for `model` by the key they sign answers with in ECDSA, each verified like any report.
    /// With the key, so only pinned. Empty when there is no answer or none verified: it never gates a send.
    /// This list's GPU evidence is never sent to NVIDIA, and nothing in the SDK waits for it: `named` says whether the record's own
    /// list, whose evidence is, names the machine of an entry (its JSON). Any other is `gpuUnasked`.
    public func ecdsaSigners(_ base: URL, model: String, apiKey: String, pin: Data, over transport: any NearAIInferenceSDK.HTTPTransport = NearServices.freshTransport(),
                             named: @Sendable (_ entry: Data) -> Bool) async -> NearReceipt.Signers {
        let asked = await ask(.listed, over: transport, pin: pin, keyed: !apiKey.isEmpty) {
            try await $0(apiKey.isEmpty ? nil : apiKey, base).fetchModelAttestations(model: model, signingAlgorithm: .ecdsa)
        }
        guard case .given(let fetched, let body) = asked, (1...Self.maxListed).contains(fetched.attestations.count), Self.sameEntries(body, fetched.attestations),
              let entries = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["model_attestations"] as? [[String: Any]] else { return .init([] as [VerifiedAttestation]) }
        let verified = await withTaskGroup(of: (Int, VerifiedAttestation?).self) { group in
            for (i, report) in fetched.attestations.enumerated() { group.addTask { (i, await self.check(report, fetched.clientBinding, on: .listed).verified) } }
            return await group.reduce(into: [Int: VerifiedAttestation]()) { if let one = $1.1 { $0[$1.0] = one } }
        }
        let asks = Set(verified.keys.filter { i in (try? JSONSerialization.data(withJSONObject: entries[i])).map(named) == true })
        return .init(verified.filter { asks.contains($0.key) }.map(\.value), unasked: verified.filter { !asks.contains($0.key) }.map(\.value))
    }

    /// teemoon's own reading of the bytes must be the same entries, or its checks would speak of another report.
    static func sameEntries(_ body: Data, _ reports: [AttestationReport]) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let entries = root["model_attestations"] as? [[String: Any]], entries.count == reports.count else { return false }
        return zip(entries, reports).allSatisfy { entry, report in
            func text(_ key: String) -> String { entry[key] as? String ?? "" }
            return text("intel_quote") == report.intelQuote && text("dstack_attestation") == report.dstackAttestation
                && text("signing_public_key") == report.signingPublicKey
        }
    }

    // MARK: Asking near.ai

    private enum Asked<T: Sendable>: Sendable {
        case given(T, body: Data)
        case refused(NearAIError, keyed: Bool)
    }

    /// Up to three attempts around the SDK's single one: a transport failure or a 5xx after 1 s, then 2 s; 408, 425 and
    /// 429 once, after near.ai's own wait when it fits (`NearRetry`); anything else is final. A new nonce every time.
    private func ask<T: Sendable>(_ leg: NearSDK.Leg, over transport: any NearAIInferenceSDK.HTTPTransport, pin: Data? = nil, keyed: Bool = false, attempts: Int = NearReports.attempts,
                                  landed: (@Sendable (Data, String) -> Void)? = nil,
                                  _ fetch: @escaping @Sendable (_ client: @Sendable (String?, URL) throws -> AttestationClient) async throws -> T) async -> Asked<T> {
        var last = NearAIError(.apiTransportFailed, isRetryable: true)
        var retry = NearRetry()
        for attempt in 0..<attempts {
            if attempt > 0 {
                do { try await sleep(retry.wait(orBackoff: Self.backoff[min(attempt - 1, Self.backoff.count - 1)])) } catch { break }
            }
            let tap: AnswerTap
            do { tap = AnswerTap(over: try pin.map { try PinnedTransport(base: transport, spkiSHA256: $0) } ?? transport, landed: landed) }
            catch { return .refused(error as? NearAIError ?? last, keyed: keyed) }
            var environment = services.environment
            environment.transport = tap
            environment.timeouts.attestation = Self.callLimit
            let asked = environment, client = client
            do {
                let value = try await Self.within(attemptLimit) { try await fetch { key, base in try client(leg, key, base, asked) } }
                return .given(value, body: tap.body ?? Data())
            } catch let error as NearAIError { last = error
            } catch { last = NearAIError(.apiTransportFailed, isRetryable: true, cause: error) }
            if Task.isCancelled { break }
            if last.code == .apiTransportFailed || (last.code == .apiHTTPStatus && last.status >= 500) { continue }
            guard last.code == .apiHTTPStatus, attempt < attempts - 1,
                  retry.takes(status: last.status, headers: tap.headers, now: clock.read().wall) else { break }
        }
        return .refused(last, keyed: keyed)
    }

    /// `work`, or a transport failure once `limit` has passed: an answer that drips a byte at a time stays inside every limit
    /// between bytes, and its fetch would never end. Never wait for `work` past the limit: it is cancelled, and its connection closes.
    static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work() }
            group.addTask { try await Task.sleep(for: limit); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                throw NearAIError(.apiTransportFailed, isRetryable: true, cause: URLError(.timedOut))
            }
            return value
        }
    }

    /// Keeps the answer the SDK was handed: teemoon reads its own fields and the retry headers from it.
    private final class AnswerTap: NearAIInferenceSDK.HTTPTransport {
        private let over: any NearAIInferenceSDK.HTTPTransport
        private let landed: (@Sendable (Data, String) -> Void)?
        private let last = Mutex<TransportResponse?>(nil)

        init(over: any NearAIInferenceSDK.HTTPTransport, landed: (@Sendable (Data, String) -> Void)?) { self.over = over; self.landed = landed }

        var body: Data? { last.withLock { $0?.body } }
        var headers: HTTPHeaders { last.withLock { $0?.headers } ?? [:] }

        func send(_ request: TransportRequest) async throws -> TransportResponse {
            var request = request
            request.maxResponseBytes = min(request.maxResponseBytes, NearReports.maxBytes)
            // An encoded body would reach the app's own reader as bytes it can't read.
            request.headers = request.headers.with("Accept-Encoding", "identity")
            let answer = try await over.send(request)
            last.withLock { $0 = answer }
            if (200..<300).contains(answer.status), let landed,
               let nonce = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "nonce" })?.value {
                landed(answer.body, nonce)
            }
            return answer
        }

        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { try await over.stream(request) }
    }

    // MARK: Checking a report

    /// Every report of one list, at once: at most `maxListed`.
    public func checks(_ list: List) async -> [NearReportCheck] {
        await withTaskGroup(of: (Int, NearReportCheck).self) { group in
            for (index, report) in list.reports.enumerated() {
                group.addTask { (index, await self.check(report, list.binding, on: .listed)) }
            }
            var out = [NearReportCheck](repeating: NearReportCheck(outcome: .cant, why: .unchecked), count: list.reports.count)
            for await (index, check) in group { out[index] = check }
            return out
        }
    }

    /// `checks` of this list, where one that ended on a busy AMD is made once more if every document it needs is held by
    /// now: another part of the same check got them after this one had given up (2026-12-24). Any other answer stays, a
    /// refusal of evidence above all, and nobody is asked for a document that is missing.
    public func again(_ list: List, _ checks: [NearReportCheck]) async -> [NearReportCheck] {
        guard checks.count == list.reports.count else { return checks }
        return await withTaskGroup(of: (Int, NearReportCheck).self) { group in
            for (index, report) in list.reports.enumerated() where checks[index].outcome == .cant && checks[index].busyFor != nil && report.isAMD {
                guard let data = bytes(ofHex: report.dstackAttestation), case .reading(let reading) = NearAMDCheck.read(data), services.holds(reading.documents) else { continue }
                group.addTask { (index, await self.check(report, list.binding, on: .listed)) }
            }
            var out = checks
            for await (index, check) in group { out[index] = check }
            return out
        }
    }

    func check(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg) async -> NearReportCheck {
        if report.isAMD { return await checkAMD(report, binding, on: leg) }
        do {
            // Before any request: each quote carries its own PCK chain. The SDK would look one up by an encrypted id.
            var documents = [report.intelQuote: try await verifier.carriesItsChain(report.intelQuote)]
            if leg == .listed, let manager = report.composeManagerAttestation {
                do { documents[manager.intelQuote] = try await verifier.carriesItsChain(manager.intelQuote) } catch let error as NearAIError where !NearSDK.couldntRun(error) {
                    return NearReportCheck(outcome: .hard, quote: .failed("the compose manager's quote carries no certificate chain"), why: .compose, code: error.code,
                                           failures: [NearFailure(error, on: leg)])
                }
            }
            let verified = try await verifier.verify(report, binding, on: leg, documents: documents)
            guard case .tdx(let reportData, let mrConfigID)? = verified.hardware, mrConfigID.count == 48 else {
                return NearReportCheck(outcome: .hard, quote: .failed("near.ai's verifier read another kind of hardware"), why: .policy,
                                       failures: [NearFailure(teemoons: "near.ai's verifier read another kind of hardware", sentence: leg == .gateway ? .gatewayQuote : .listedQuote, maker: .intel)])
            }
            return NearReportCheck(verified: verified.report, quote: .verified(tcbStatus: verified.report.tcbStatus.rawValue, mrConfigIDHex: lowerHex(mrConfigID),
                                                                              reportDataHex: lowerHex(reportData)))
        } catch let error as NearAIError {
            return Self.failed(error, on: leg)
        } catch {
            return NearReportCheck(outcome: .cant, quote: .notCheckedHere("\(error)", modulesNotLoaded: false), why: .unchecked,
                                   failures: [NearFailure(teemoons: "the check broke off on this phone", sentence: .quoteHere, maker: .intel, isUnfinished: true)])
        }
    }

    private func checkAMD(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg) async -> NearReportCheck {
        // `said`: the verdict made of the SDK's error alone. When `verdict` is another one, a rule of teemoon's decided, and both are shown.
        func failed(_ verdict: SNPEnclavePolicy.Verdict, _ error: NearAIError? = nil, said: SNPEnclavePolicy.Verdict? = nil, why: NearReportCheck.Why = .quote) -> NearReportCheck {
            NearReportCheck(outcome: verdict.isUnchecked ? .cant : .hard, amd: verdict, why: verdict.isUnchecked ? .unchecked : why, code: error?.code,
                            unanswered: error.map(Self.unanswered) ?? false, busyFor: error.flatMap(Self.busyFor),
                            failures: NearFailure.all(verdict, error, said: said, on: leg))
        }
        guard let data = bytes(ofHex: report.dstackAttestation) else { return failed(.evidence(.malformed("the attestation is not hex"))) }
        let reading: NearAMDCheck.Reading
        switch NearAMDCheck.read(data) {
        case .reading(let read): reading = read
        case .refused(let verdict): return failed(verdict)
        }
        if let verdict = await verifier.unlikeTeemoons(reading, data) { return failed(verdict) }
        let key = bytes(ofHex: report.signingPublicKey) ?? Data(), nonce = bytes(ofHex: binding.nonce) ?? Data()
        let own = SNPEnclavePolicy.judge(reading.attestation, report: reading.report, key: key, nonce: nonce, appCompose: report.appCompose)
        do {
            let verified = try await verifier.verify(report, binding, on: leg, documents: [report.dstackAttestation: reading.documents])
            guard NearAMDCheck.sameReport(reading, in: data, verified.hardware) else {
                return failed(.evidence(.malformed("near.ai's verifier and teemoon read different reports")))
            }
            guard case .verified(let launch) = own else { return failed(own) }
            if let verdict = NearAMDCheck.deployment(verified.report.deployment.runtimeMeasurements, agreesWith: launch, report: reading.report) { return failed(verdict) }
            return NearReportCheck(verified: verified.report, amd: own)
        } catch let error as NearAIError {
            let aboutTheHardware: Set<ErrorCode> = [.quoteCollateralUnavailable, .quoteVerificationFailed, .quoteInvalidResult, .quoteUnsupportedReportType,
                                                    .verifierEngineUnavailable]
            guard aboutTheHardware.contains(error.code) else {
                let said = SNPEnclavePolicy.Verdict.evidence(.appNotBound(error.code.rawValue))
                return NearSDK.outcome(error, on: leg) == .hard
                    ? failed(own.isVerified || own.isUnchecked ? said : own, error, said: said, why: Self.why(error))
                    : failed(NearAMDCheck.local(error), error)
            }
            let refusal = NearAMDCheck.refused(error, attached: reading.attached)
            // AMD's documents were had, or only its list wasn't: a report that breaks one of teemoon's rules is evidence, whatever
            // words the module's one refusal has (a changed compose file comes back as a refused quote).
            let ownDecides = error.code == .quoteVerificationFailed || (error.code == .quoteCollateralUnavailable && error.text("collateral") == "crl")
            return failed(ownDecides && refusal.isUnchecked && !own.isVerified ? own : refusal, error, said: refusal)
        } catch {
            return failed(.couldntCheckHere("near.ai's verifier could not run here: \(error)"))
        }
    }

    static func unanswered(_ error: NearAIError) -> Bool {
        error.code == .quoteCollateralUnavailable && ["unreachable", "timeout"].contains(error.text("reason") ?? "")
    }

    static func busyFor(_ error: NearAIError) -> Duration? {
        guard error.code == .quoteCollateralUnavailable, error.text("reason") == "busy" else { return nil }
        guard case .int(let named)? = error.details["retryAfterMs"], named > 0 else { return .zero }
        return .milliseconds(named)
    }

    static func failed(_ error: NearAIError, on leg: NearSDK.Leg) -> NearReportCheck {
        let outcome = NearSDK.outcome(error, on: leg)
        let aboutTheQuote: Set<ErrorCode> = [.quoteCollateralUnavailable, .quoteVerificationFailed, .quoteInvalidResult, .quoteUnsupportedReportType,
                                             .policyDebugEnabled, .policyTCBStatusNotAllowed, .verifierEngineUnavailable]
        let quote: NearQuoteVerdict = aboutTheQuote.contains(error.code) ? .refused(error, on: leg)
            : outcome == .hard ? .failed(error.code.rawValue) : .notCheckedHere(error.words, modulesNotLoaded: false)
        return NearReportCheck(outcome: outcome, quote: quote, why: outcome == .hard ? why(error) : .unchecked, code: error.code, unanswered: unanswered(error),
                               busyFor: busyFor(error), failures: [NearFailure(error, on: leg)])
    }

    static func why(_ error: NearAIError) -> NearReportCheck.Why {
        switch error.code {
        case .bindingNonceMismatch: .nonce
        case .bindingComposeManagerActionsMismatch, .bindingComposeManagerBootMismatch, .measurementAppComposeMRConfigIDMismatch: .compose
        case .measurementEventLogInvalid, .measurementRTMR3Mismatch: .bootLog
        case .policyDebugEnabled, .policyTCBStatusNotAllowed: .policy
        case .bindingReportDataMismatch, .bindingModelPublicKeyMismatch, .bindingSPKIFingerprintMismatch, .e2eeModelPublicKeyInvalid, .e2eeModelPublicKeyRequired: .key
        default: .quote
        }
    }
}

extension AttestationReport {
    /// An SEV-SNP guest's report: no Intel quote, and an envelope. A quote, when present, is the root.
    var isAMD: Bool { intelQuote.isEmpty && !dstackAttestation.isEmpty }
}

/// The SDK's own verification behind one seam: a test stands its hardware verdict in, and every other check stays.
protocol ReportVerifier: Sendable {
    /// Throws unless so. Gives the documents Intel is asked for to check the quote.
    func carriesItsChain(_ quoteHex: String) async throws -> Set<String>
    /// `documents`: what is asked of Intel or AMD, by the quote or attestation (hex) it is for.
    func verify(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg, documents: [String: Set<String>]) async throws -> NearVerified
    /// near.ai's module reads the SEV-SNP report teemoon reads; nil when so.
    func unlikeTeemoons(_ reading: NearAMDCheck.Reading, _ data: Data) async -> SNPEnclavePolicy.Verdict?
}

struct SDKReportVerifier: ReportVerifier {
    let services: NearServices

    func carriesItsChain(_ quoteHex: String) async throws -> Set<String> {
        let lookup = try await AttestationVerifier(environment: services.environment).intelCollateralParams(quoteHex: quoteHex)
        return KeptDocuments.ofIntel(fmspc: lookup.fmspc, ca: lookup.ca)
    }

    func verify(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg, documents: [String: Set<String>]) async throws -> NearVerified {
        let sdk = AttestationVerifier(environment: services.environment, nvidiaClockLeeway: NVIDIAGPUVerifier.maxClockLeeway)
        let shown = leg == .gateway ? report : try NearGPUEvidence.takenOut(of: report, asked: binding.nonce)
        return try await services.watched(report, documents: documents) { cpu in
            if leg == .gateway { return try await sdk.verifyGatewayAttestation(shown, binding: binding, acceptedTCBStatuses: NearSDK.acceptedTCB, cpu: cpu) }
            return try NearGPUEvidence.unvouched(try await sdk.verifyModelAttestation(shown, binding: binding, acceptedTCBStatuses: NearSDK.acceptedTCB, requireGPUEvidence: false, cpu: cpu))
        }
    }

    func unlikeTeemoons(_ reading: NearAMDCheck.Reading, _ data: Data) async -> SNPEnclavePolicy.Verdict? {
        let loaded: NearAIModules
        switch NearAIModules.shared {
        case .success(let modules): loaded = modules
        case .failure(let failure): return .couldntCheckHere(failure.description)
        }
        return await NearAIWorker.shared.run(cancelled: { NearAMDCheck.unread(.verifier(.cancelled)) }) { _ in
            do throws(ChainFailure) { return NearAMDCheck.unlikeTeemoons(reading, prepared: try DeploymentChain.prepare(DstackAttestationInput(bytes: data), modules: loaded)) }
            catch { return NearAMDCheck.unread(error) }
        }
    }
}
