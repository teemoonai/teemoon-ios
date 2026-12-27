// Ported from nearai/inference-sdk go/client.go and go/retry.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier
import Synchronization

struct InferenceConfig: Sendable {
    var apiKey: String?
    var baseURL: String
    var headers: HTTPHeaders = [:]
    var maxRetries = 0
    var signingAlgorithm = SigningAlgorithm.ed25519
    var e2ee = false
    var e2eeVersion = E2EEVersion.v4
    var modelKeyMode: E2EEKeyMode?
    var ohttp = false
    var tlsBinding = true
    var attestationTTL: Duration = .seconds(3600)
    var responseTTL: Duration = .seconds(3600)
    var maxResponseBytes = 16 << 20
    var gatewayAcceptedTCBStatuses: [TCBStatus]?
    var gatewayDeploymentVerifier: DeploymentVerifier?
    var gatewayCPU = CPUVerifiers()
    var modelAcceptedTCBStatuses: [TCBStatus]?
    var requireGPUEvidence = false
    var modelDeploymentVerifier: DeploymentVerifier?
    var modelCPU = CPUVerifiers()
    var modelGPU = GPUVerifiers()
    var deploymentPolicy: (@Sendable (String, MeasuredDeployment) async throws -> Void)?
}

final class InferenceSession: Sendable {
    let gateway: VerifiedAttestation
    let models: [VerifiedAttestation]
    let selectedIndex: Int?
    let retiredKeys: [String]
    let transport: any HTTPTransport
    let api: AttestationClient
    let verifiedAt: Date
    let pin: Data?

    var selected: VerifiedAttestation? { selectedIndex.map { models[$0] } }

    init(
        gateway: VerifiedAttestation, models: [VerifiedAttestation], selectedIndex: Int?, retiredKeys: [String], transport: any HTTPTransport,
        api: AttestationClient, verifiedAt: Date, pin: Data?
    ) {
        self.gateway = gateway
        self.models = models
        self.selectedIndex = selectedIndex
        self.retiredKeys = retiredKeys
        self.transport = transport
        self.api = api
        self.verifiedAt = verifiedAt
        self.pin = pin
    }
}

struct InferenceReply: Sendable {
    enum Body: Sendable {
        case complete(Data)
        case events(InferenceEventReader)
    }

    let status: Int
    let headers: HTTPHeaders
    let peerSPKISHA256: Data?
    let body: Body
}

enum InferenceEndpoint: String, Sendable {
    case chatCompletions = "chat/completions"
    case responses
    case messages

    var gatewayOnly: Bool { self != .chatCompletions }
}

struct TransientSend: Error {
    let underlying: any Error
}

final class InferenceEngine: Sendable {
    struct ResponseRecord: Sendable {
        var token: UInt64
        var request: [UInt8]?
        var response: [UInt8]?
        var session: InferenceSession?
        var expires: ContinuousClock.Instant
        var invalidStream = false
        var verifying: SharedFlight<VerifiedCompletionResult>?
        var gatewayOnly = false
    }

    struct Active: Sendable {
        let cancel: @Sendable () -> Void
        let finished: @Sendable () async -> Void
    }

    private struct WeakReader: Sendable {
        weak var reader: InferenceEventReader?
    }

    private struct State: Sendable {
        var sessions: [String: (session: InferenceSession, expires: ContinuousClock.Instant)] = [:]
        var pending: [String: SharedFlight<InferenceSession>] = [:]
        var responses: [String: ResponseRecord] = [:]
        var responseGeneration: UInt64 = 0
        var closed = false
        var nextID: UInt64 = 0
        var active: [UInt64: Active] = [:]
        var flights: [UInt64: Active] = [:]
        var streams: [UInt64: WeakReader] = [:]
        var pruner: Task<Void, Never>?
        var prunerDeadline: ContinuousClock.Instant?
    }

    let config: InferenceConfig
    let environment: SDKEnvironment
    let api: AttestationClient
    private let verifier: AttestationVerifier
    private let entropy: any Entropy
    private let random: @Sendable () -> Double
    private let choose: @Sendable (Int) -> Int
    private let state = Mutex(State())

    private var clock: any SDKClock { environment.clock }

    init(
        config: InferenceConfig, environment: SDKEnvironment, verifier: AttestationVerifier, entropy: any Entropy = SystemEntropy(),
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        choose: @escaping @Sendable (Int) -> Int = { Int.random(in: 0..<$0) }
    ) throws {
        if config.maxRetries < 0 { throw NearAIError.detail(.apiInvalidInput, "field", "MaxRetries") }
        if config.ohttp && config.signingAlgorithm != .ed25519 { throw NearAIError(.apiInvalidInput) }
        if config.modelKeyMode != nil && (!config.e2ee || config.e2eeVersion != .v4) { throw NearAIError(.apiInvalidInput) }
        if config.attestationTTL < .zero || config.responseTTL < .zero || config.maxResponseBytes < 0 { throw NearAIError(.apiInvalidInput) }
        self.config = config
        self.environment = environment
        self.verifier = verifier
        self.entropy = entropy
        self.random = random
        self.choose = choose
        api = try AttestationClient(
            apiKey: config.apiKey, baseURL: config.baseURL, headers: config.headers, environment: environment, entropy: entropy)
    }

    var baseURL: String { String(api.base.dropLast()) }

    static func closedError() -> NearAIError { NearAIError(.apiClientClosed) }

    func run<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let (id, task) = try state.withLock { s -> (UInt64, Task<T, any Error>) in
            if s.closed { throw Self.closedError() }
            s.nextID += 1
            let task = Task { try await operation() }
            s.active[s.nextID] = Active(cancel: { task.cancel() }, finished: { _ = await task.result })
            return (s.nextID, task)
        }
        defer { state.withLock { _ = $0.active.removeValue(forKey: id) } }
        return try await withTaskCancellationHandler {
            do {
                return try await task.value
            } catch is CancellationError {
                if Task.isCancelled { throw CancellationError() }
                if state.withLock({ $0.closed }) { throw Self.closedError() }
                // The transport cancelled itself, not the caller. Report a failed transport.
                throw NearAIError(.apiTransportFailed, details: ["reason": "cancelled"], isRetryable: true, cause: CancellationError())
            } catch let error as NearAIError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw NearAIError(.apiTransportFailed, isRetryable: true, cause: error)
            }
        } onCancel: {
            task.cancel()
        }
    }

    func close() async {
        let (active, pruner) = shutDown()
        for work in active { await work.finished() }
        await pruner?.value
    }

    @discardableResult
    func shutDown() -> (active: [Active], pruner: Task<Void, Never>?) {
        let (active, readers, pruner) = state.withLock { s -> ([Active], [InferenceEventReader], Task<Void, Never>?) in
            s.closed = true
            s.sessions = [:]
            s.responses = [:]
            s.pending = [:]
            let all = Array(s.active.values) + Array(s.flights.values)
            let readers = s.streams.values.compactMap(\.reader)
            s.streams = [:]
            let pruner = s.pruner
            s.pruner = nil
            s.prunerDeadline = nil
            return (all, readers, pruner)
        }
        pruner?.cancel()
        for reader in readers { reader.abort(Self.closedError()) }
        for work in active { work.cancel() }
        return (active, pruner)
    }

    var isClosed: Bool { state.withLock { $0.closed } }

    func ensureOpen() throws {
        try Task.checkCancellation()
        if isClosed { throw Self.closedError() }
    }

    private func track<V>(_ flight: SharedFlight<V>, in s: inout State) -> UInt64 {
        s.nextID += 1
        s.flights[s.nextID] = Active(cancel: { flight.cancel() }, finished: { await flight.finished() })
        return s.nextID
    }

    private func prune(_ s: inout State, now: ContinuousClock.Instant) {
        s.sessions = s.sessions.filter { now < $0.value.expires }
        s.responses = s.responses.filter { now < $0.value.expires }
    }

    private func schedulePrune(_ s: inout State) {
        if s.closed { return }
        let earliest = (s.sessions.values.map(\.expires) + s.responses.values.map(\.expires)).min()
        guard let earliest else { return }
        if let deadline = s.prunerDeadline, s.pruner != nil, deadline <= earliest { return }
        s.pruner?.cancel()
        s.prunerDeadline = earliest
        let clock = self.clock
        s.pruner = Task { [weak self] in
            do { try await clock.wait(until: earliest) } catch { return }
            guard let self else { return }
            self.state.withLock { s in
                guard s.prunerDeadline == earliest else { return }
                s.pruner = nil
                s.prunerDeadline = nil
                self.prune(&s, now: clock.monotonic())
                self.schedulePrune(&s)
            }
        }
    }

    func verify(model: String, forceRefresh: Bool) async throws -> AttestationVerificationResult {
        let session = try await run { try await self.session(model: model, forceRefresh: forceRefresh) }
        return AttestationVerificationResult(gateway: session.gateway, models: session.models, verifiedAt: session.verifiedAt)
    }

    func session(model: String, forceRefresh: Bool = false) async throws -> InferenceSession {
        if model.isEmpty || sameBytes(model, ".") || sameBytes(model, "..") { throw NearAIError(.apiInvalidInput) }
        try Task.checkCancellation()
        enum Found { case session(InferenceSession), flight(SharedFlight<InferenceSession>) }
        let found: Found = try state.withLock { s in
            if s.closed { throw Self.closedError() }
            if !forceRefresh, let cached = s.sessions[model], clock.monotonic() < cached.expires { return .session(cached.session) }
            if let flight = s.pending[model], flight.join() { return .flight(flight) }
            let flight = SharedFlight<InferenceSession>()
            _ = flight.join()
            s.pending[model] = flight
            let tracked = track(flight, in: &s)
            let deadline = clock.monotonic().advanced(by: environment.timeouts.session)
            flight.start {
                do {
                    return try await withBudget(clock: self.clock, until: deadline) { try await self.createSession(model: model) }
                } catch is BudgetExceeded {
                    throw NearAIError(.apiTransportFailed, details: ["reason": "timeout"], isRetryable: true)
                }
            } completed: { result in
                self.state.withLock { s in
                    s.flights.removeValue(forKey: tracked)
                    if s.pending[model] === flight { s.pending.removeValue(forKey: model) }
                    // Keep only complete, successful sessions of an open client.
                    guard case .success(let session) = result, !s.closed, !flight.isAbandoned, self.config.attestationTTL > .zero else { return }
                    let now = self.clock.monotonic()
                    self.prune(&s, now: now)
                    s.sessions[model] = (session, now.advanced(by: self.config.attestationTTL))
                    self.schedulePrune(&s)
                }
            }
            return .flight(flight)
        }
        switch found {
        case .session(let session): return session
        case .flight(let flight):
            return try await flight.wait {
                self.state.withLock { s in
                    if s.pending[model] === flight { s.pending.removeValue(forKey: model) }
                }
            }
        }
    }

    private func createSession(model: String) async throws -> InferenceSession {
        let algorithm = config.signingAlgorithm
        let fetched = try await api.fetchGatewayAttestation(signingAlgorithm: algorithm, tlsBinding: config.tlsBinding)
        let gateway = try await verifier.verifyGatewayAttestation(
            fetched.attestation, binding: fetched.clientBinding,
            acceptedTCBStatuses: config.gatewayAcceptedTCBStatuses ?? AttestationVerifier.defaultAcceptedTCBStatuses,
            cpu: config.gatewayCPU, deploymentVerifier: config.gatewayDeploymentVerifier)
        guard gateway.signer.signingAlgorithm == algorithm else { throw NearAIError(.signatureSignerMismatch) }

        var pinned: any HTTPTransport = environment.transport
        var sessionAPI = api
        var pin: Data?
        if config.tlsBinding {
            guard let hex = gateway.spkiFingerprint, let bytes = Hex.decode(hex) else { throw NearAIError(.bindingSPKIFingerprintRequired) }
            pin = Data(bytes)
            pinned = try PinnedTransport(base: environment.transport, spkiSHA256: Data(bytes))
            var pinnedEnvironment = environment
            pinnedEnvironment.transport = pinned
            sessionAPI = try AttestationClient(
                apiKey: config.apiKey, baseURL: config.baseURL, headers: config.headers, environment: pinnedEnvironment, entropy: entropy)
        }
        var transport = pinned
        if config.ohttp {
            guard let attestation = fetched.ohttpAttestation else { throw NearAIError(.ohttpAttestationRequired) }
            let keyConfig = try gateway.verifyOHTTPKeyConfig(attestation)
            guard let base = URL(string: baseURL) else { throw NearAIError(.apiInvalidInput) }
            transport = try OHTTPTransport(
                keyConfig: [UInt8](keyConfig.bytes), baseURL: base, base: pinned, forwardedHeaders: api.headers.map(\.name), entropy: entropy)
        }

        let policy = config.deploymentPolicy
        let original = config.modelDeploymentVerifier
        let deploymentVerifier = modelDeploymentVerifier(model: model)
        let keyMode = config.modelKeyMode
        let fetchingAPI = sessionAPI
        func fetch() async throws -> FetchedModelAttestations? {
            async let reports: Result<FetchedModelAttestations, any Error> = Self.outcome {
                try await fetchingAPI.fetchModelAttestations(model: model, keyMode: keyMode, signingAlgorithm: algorithm)
            }
            let metadata = try await fetchingAPI.fetchModelMetadata(model: model)
            guard metadata.supportsNearModelAttestation else { return nil }
            return try await reports.get()
        }
        var models: [VerifiedAttestation] = []
        if let reports = try await fetch() {
            if reports.attestations.isEmpty { throw NearAIError(.policyModelAttestationRequired) }
            let verifier = self.verifier
            let cpu = config.modelCPU, gpu = config.modelGPU
            let accepted = config.modelAcceptedTCBStatuses ?? AttestationVerifier.defaultAcceptedTCBStatuses
            let requireGPU = config.requireGPUEvidence
            let binding = reports.clientBinding
            let outcomes = await Self.inOrder(reports.attestations, atMost: Self.reportsVerifiedAtOnce, stopAtFailure: config.modelKeyMode != .ephemeral) { report in
                try await verifier.verifyModelAttestation(
                    report, binding: binding, acceptedTCBStatuses: accepted, requireGPUEvidence: requireGPU, cpu: cpu, gpu: gpu,
                    deploymentVerifier: deploymentVerifier)
            }
            try Task.checkCancellation()
            var first: (any Error)?
            for outcome in outcomes {
                switch outcome {
                case .success(let verified): models.append(verified)
                case .failure(let error):
                    if error is CancellationError { throw CancellationError() }
                    // Default mode needs every report to verify. Ephemeral mode needs one.
                    if config.modelKeyMode != .ephemeral { throw error }
                    if first == nil { first = error }
                }
            }
            if models.isEmpty { throw first ?? NearAIError(.policyModelAttestationRequired) }
        } else if config.e2ee || policy != nil || original != nil || config.modelAcceptedTCBStatuses != nil || config.requireGPUEvidence {
            throw NearAIError(.policyModelAttestationRequired)
        }
        let selected = selectModelAttestation(models, retired: [])
        if !models.isEmpty && selected == nil { throw NearAIError(.e2eeModelPublicKeyRequired) }
        return InferenceSession(
            gateway: gateway, models: models, selectedIndex: selected, retiredKeys: [], transport: transport, api: sessionAPI,
            verifiedAt: clock.now(), pin: pin)
    }

    private func modelDeploymentVerifier(model: String) -> DeploymentVerifier? {
        let original = config.modelDeploymentVerifier
        guard let policy = config.deploymentPolicy else { return original }
        return { deployment in
            try await original?(deployment)
            try await policy(model, deployment)
        }
    }

    static let reportsVerifiedAtOnce = 4

    private static func outcome<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, any Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    static func inOrder<Item: Sendable, Value: Sendable>(
        _ items: [Item], atMost: Int, stopAtFailure: Bool, _ work: @escaping @Sendable (Item) async throws -> Value
    ) async -> [Result<Value, any Error>] {
        await withTaskGroup(of: (Int, Result<Value, any Error>).self) { group in
            var outcomes: [Int: Result<Value, any Error>] = [:]
            var next = 0
            var running = 0
            var firstFailure = Int.max
            func start() {
                while running < max(atMost, 1), next < items.count, !(stopAtFailure && next > firstFailure) {
                    let index = next
                    let item = items[index]
                    group.addTask { (index, await outcome { try await work(item) }) }
                    next += 1
                    running += 1
                }
            }
            start()
            while let (index, result) = await group.next() {
                running -= 1
                outcomes[index] = result
                if case .failure = result { firstFailure = min(firstFailure, index) }
                // Later results cannot change the answer once everything before the first failure has ended.
                if stopAtFailure, firstFailure != Int.max, (0..<firstFailure).allSatisfy({ outcomes[$0] != nil }) { group.cancelAll() }
                start()
            }
            var ordered: [Result<Value, any Error>] = []
            for index in items.indices {
                guard let result = outcomes[index] else { break }
                ordered.append(result)
                if stopAtFailure, case .failure = result { break }
            }
            return ordered
        }
    }

    private func selectModelAttestation(_ models: [VerifiedAttestation], retired: [String]) -> Int? {
        let eligible = models.indices.filter { i in
            guard models[i].signer.signingAlgorithm == config.signingAlgorithm, let key = models[i].signingPublicKey, !key.isEmpty else { return false }
            return !retired.contains { Hex.same($0, key) }
        }
        if eligible.isEmpty { return nil }
        if config.modelKeyMode == .ephemeral && eligible.count > 1 {
            let pick = choose(eligible.count)
            return eligible[min(max(pick, 0), eligible.count - 1)]
        }
        return eligible[0]
    }

    private func retireSelectedKey(model: String, session: InferenceSession) {
        guard let key = session.selected?.signingPublicKey else { return }
        state.withLock { s in
            guard let current = s.sessions[model], current.session === session else { return }
            let retired = session.retiredKeys + [key]
            guard let next = selectModelAttestation(session.models, retired: retired) else {
                s.sessions.removeValue(forKey: model)
                return
            }
            s.sessions[model] = (
                InferenceSession(
                    gateway: session.gateway, models: session.models, selectedIndex: next, retiredKeys: retired, transport: session.transport,
                    api: session.api, verifiedAt: session.verifiedAt, pin: session.pin), current.expires
            )
        }
    }

    func retrying<R: Sendable>(
        _ count: Int, head: @Sendable (R) -> (status: Int, headers: HTTPHeaders), discard: @Sendable (R) -> Void,
        _ send: @Sendable () async throws -> R
    ) async throws -> R {
        if count < 0 { throw NearAIError.detail(.apiInvalidInput, "field", "MaxRetries") }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            if isClosed { throw Self.closedError() }
            var response: R?
            var failure: (any Error)?
            var decision = RetryDecision.no
            do {
                let r = try await send()
                response = r
                let h = head(r)
                decision = responseRetryDelay(status: h.status, headers: h.headers, now: clock.now())
            } catch let transient as TransientSend {
                failure = transient.underlying
                decision = .backoff
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error
                if let relay = Self.relayStatus(error) {
                    decision = responseRetryDelay(status: relay.status, headers: relay.headers, now: clock.now())
                }
            }
            if decision == .no || attempt >= count {
                if let failure { throw failure }
                return response!
            }
            if let response { discard(response) }
            let delay: Duration
            if case .after(let d) = decision { delay = d } else { delay = backoffDelay(attempt: attempt, random: random()) }
            try await clock.sleep(for: delay)
            attempt += 1
        }
    }

    private static func relayStatus(_ error: any Error) -> RelayStatus? {
        var next: (any Error)? = error
        for _ in 0..<8 {
            if let relay = next as? RelayStatus { return relay }
            guard let sdk = next as? NearAIError else { return nil }
            next = sdk.cause
        }
        return nil
    }

    static func classifySendError(_ error: any Error) -> any Error {
        if (error is NearAIError && !isConnectTimeout(error)) || error is CancellationError { return error }
        return isTransientSendError(error) ? TransientSend(underlying: error) : error
    }

    func roundTrip(_ request: TransportRequest, maxRetries: Int? = nil) async throws -> InferenceReply {
        let generation = state.withLock { $0.responseGeneration }
        guard sameBytes(request.method, "POST"), let endpoint = endpoint(of: request.url), let data = request.body else {
            throw NearAIError(.apiInvalidInput)
        }
        if endpoint.gatewayOnly && config.e2ee {
            throw NearAIError.detail(.apiInvalidInput, "expected", "Gateway Responses or Messages with field-level E2EE disabled")
        }
        let body = [UInt8](data)
        guard let parsed = GoJSON.parseObject(body) else { throw NearAIError(.apiInvalidResponse) }
        guard let model = parsed["model"]?.stringOrNil, !model.isEmpty else { throw NearAIError(.apiInvalidInput) }
        let count = maxRetries ?? config.maxRetries
        return try await run {
            try await self.retrying(count, head: { ($0.status, $0.headers) }, discard: Self.discard) {
                try await self.sendCompletion(request, model: model, body: body, endpoint: endpoint, generation: generation)
            }
        }
    }

    private static func discard(_ reply: InferenceReply) {
        if case .events(let reader) = reply.body { reader.close() }
    }

    private func endpoint(of url: URL) -> InferenceEndpoint? {
        var text = url.absoluteString
        if text.contains("#") { return nil }
        if let query = text.firstIndex(of: "?") { text = String(text[..<query]) }
        for endpoint in [InferenceEndpoint.chatCompletions, .responses, .messages] where sameBytes(text, api.base + endpoint.rawValue) {
            return endpoint
        }
        return nil
    }

    func requestHeaders(_ request: HTTPHeaders, messages: Bool) -> HTTPHeaders {
        var h = api.headers
        var seen: [String] = []
        for field in request {
            let name = AttestationClient.canonicalName(field.name)
            if !seen.contains(where: { sameBytes($0, name) }) {
                seen.append(name)
                h = h.without(name)
            }
            h = h.adding(name, field.value)
        }
        if let authorization = api.headers["Authorization"], !authorization.isEmpty {
            h = h.with("Authorization", authorization)
        } else {
            h = h.without("Authorization")
        }
        if let key = config.apiKey, !key.isEmpty { h = h.without("Api-Key") }
        for name in PreparedE2EEChatRequest.e2eeHeaders { h = h.without(name) }
        if messages {
            h = h.without("X-Api-Key")
            if let key = api.headers["X-Api-Key"], !key.isEmpty { h = h.with("X-Api-Key", key) }
            if (h["Anthropic-Version"] ?? "").isEmpty { h = h.with("Anthropic-Version", "2023-06-01") }
        }
        for name in PreparedE2EEChatRequest.bodyHeaders { h = h.without(name) }
        return h.without("Host").with("Accept-Encoding", "identity").with("Content-Type", "application/json")
            .with(PreparedE2EEChatRequest.noAliasingHeader, "true")
    }

    private func sendCompletion(
        _ original: TransportRequest, model: String, body: [UInt8], endpoint: InferenceEndpoint, generation: UInt64
    ) async throws -> InferenceReply {
        let session = try await session(model: model)
        let messages = endpoint == .messages
        var request = try TransportRequest(
            method: "POST", url: original.url, headers: requestHeaders(original.headers, messages: messages), body: Data(body),
            timeout: original.timeout, maxResponseBytes: config.maxResponseBytes, purpose: .inference)
        var sent = body
        var prepared: PreparedE2EEChatRequest?
        if config.e2ee {
            guard let selected = session.selected else { throw NearAIError(.policyModelAttestationRequired) }
            let p = try PreparedE2EEChatRequest(
                request: request, key: try selected.e2eeModelKey(), version: config.e2eeVersion, keyMode: nil, clock: clock, entropy: entropy)
            prepared = p
            request = p.request
            if config.modelKeyMode == .ephemeral { request.headers = request.headers.with("X-Key-Mode", "ephemeral") }
            sent = [UInt8](request.body ?? Data())
        } else if let key = session.selected?.signingPublicKey, !messages {
            request.headers = request.headers.with("X-Model-Pub-Key", key)
        }

        // The caller may have left or the client closed meanwhile. Send nothing then.
        try ensureOpen()
        let response: TransportStreamingResponse
        do {
            response = try await session.transport.stream(request)
        } catch {
            throw Self.classifySendError(error)
        }
        do {
            return try await receive(
                response, session: session, model: model, sent: sent, prepared: prepared, endpoint: endpoint, generation: generation)
        } catch {
            response.close()
            throw error
        }
    }

    private static func drain(_ response: TransportStreamingResponse) async throws -> [UInt8] {
        var body: [UInt8] = []
        for try await piece in response.body { body.append(contentsOf: piece) }
        // A cancelled body stream ends without an error. Never return part of a body.
        try Task.checkCancellation()
        return body
    }

    static func mediaTypeEssence(_ contentType: String?) -> String {
        let text = contentType ?? ""
        return Hex.foldASCII(Utf8.trimGoSpace(String(decoding: text.utf8.prefix { $0 != UInt8(ascii: ";") }, as: UTF8.self)))
    }

    private static func withoutBodyHeaders(_ headers: HTTPHeaders) -> HTTPHeaders {
        var h = headers
        for name in PreparedE2EEChatRequest.bodyHeaders { h = h.without(name) }
        return h
    }

    private func receive(
        _ response: TransportStreamingResponse, session: InferenceSession, model: String, sent: [UInt8], prepared: PreparedE2EEChatRequest?,
        endpoint: InferenceEndpoint, generation: UInt64
    ) async throws -> InferenceReply {
        let encoding = response.headers["Content-Encoding"]
        let limit = config.maxResponseBytes
        func decoded(_ body: [UInt8]) throws -> [UInt8] {
            let out = try AttestationClient.decoded(body, encoding: encoding)
            if out.count > limit { throw NearAIError(.apiBodyTooLarge) }
            return out
        }
        if response.status < 200 || response.status >= 300 {
            let body = try decoded(try await Self.drain(response))
            response.close()
            if config.modelKeyMode == .ephemeral && [409, 429, 503].contains(response.status),
                let code = Self.errorCode(body), sameBytes(code, "stale_model_key") || sameBytes(code, "ephemeral_replica_unavailable")
            {
                retireSelectedKey(model: model, session: session)
            }
            return InferenceReply(
                status: response.status, headers: Self.withoutBodyHeaders(response.headers), peerSPKISHA256: response.peerSPKISHA256,
                body: .complete(Data(body)))
        }
        let mediaType = Self.mediaTypeEssence(response.headers["Content-Type"])
        let streaming = sameBytes(mediaType, "text/event-stream")
        if let prepared, prepared.isV4 {
            // The reply must have the form the sealed request asked for.
            if prepared.expectsEventStream != streaming || (!streaming && !sameBytes(mediaType, "application/json")) {
                throw NearAIError(.e2eeDecryptionFailed)
            }
        }
        let headers = Self.withoutBodyHeaders(response.headers)
        if !streaming {
            let wire = try decoded(try await Self.drain(response))
            response.close()
            var visible = wire
            if let prepared { visible = [UInt8](try prepared.decryptJSON(Data(wire))) }
            guard let object = GoJSON.parseObject(visible), let id = object["id"]?.stringOrNil, !id.isEmpty else {
                throw NearAIError(.apiInvalidResponse)
            }
            try register(id: id, request: sent, response: wire, session: session, gatewayOnly: endpoint.gatewayOnly, generation: generation)
            return InferenceReply(status: response.status, headers: headers, peerSPKISHA256: response.peerSPKISHA256, body: .complete(Data(visible)))
        }
        var source = response
        if sameBytes(Hex.foldASCII(Utf8.trimGoSpace(encoding ?? "")), "gzip") {
            // Unrequested compression: read the whole stream, then decode it.
            let whole = try decoded(try await Self.drain(response))
            response.close()
            source = TransportStreamingResponse(
                status: response.status, headers: response.headers,
                body: AsyncThrowingStream { continuation in
                    continuation.yield(Data(whole))
                    continuation.finish()
                }, peerSPKISHA256: response.peerSPKISHA256)
        }
        let rules = InferenceStreamRules(endpoint: endpoint, prepared: prepared)
        let reader = InferenceEventReader(
            response: source, rules: rules,
            finished: { [weak self] id, wire in
                guard let self else { throw Self.closedError() }
                try self.register(id: id, request: sent, response: wire, session: session, gatewayOnly: endpoint.gatewayOnly, generation: generation)
            },
            invalid: { [weak self] id in
                guard let self else { return }
                var record = ResponseRecord(token: 0, expires: self.clock.monotonic())
                record.invalidStream = true
                _ = try? self.store(id: id, generation: generation, record: record)
            })
        let registered = state.withLock { s -> Bool in
            if s.closed { return false }
            s.nextID += 1
            let id = s.nextID
            s.streams[id] = WeakReader(reader: reader)
            reader.onEnd = { [weak self] in self?.state.withLock { _ = $0.streams.removeValue(forKey: id) } }
            return true
        }
        if !registered {
            reader.close()
            throw Self.closedError()
        }
        return InferenceReply(status: response.status, headers: headers, peerSPKISHA256: response.peerSPKISHA256, body: .events(reader))
    }

    static func errorCode(_ body: [UInt8]) -> String? {
        var code: String?
        do {
            try GoStruct.decode(GoJSON.read(body), fields: ["error"]) { _, value in
                try GoStruct.decode(value, fields: ["code"]) { _, raw in
                    if let text = raw.string { code = text } else if !raw.isNull { throw GoStruct.Mismatch() }
                }
            }
        } catch {
            return nil
        }
        return code
    }

    func clearResponseCache() {
        state.withLock { s in
            s.responseGeneration += 1
            s.responses = [:]
        }
    }

    var responseCacheGeneration: UInt64 { state.withLock { $0.responseGeneration } }

    func register(id: String, request: [UInt8], response: [UInt8], session: InferenceSession, gatewayOnly: Bool, generation: UInt64) throws {
        var record = ResponseRecord(token: 0, expires: clock.monotonic())
        record.request = request
        record.response = response
        record.session = session
        record.gatewayOnly = gatewayOnly
        try store(id: id, generation: generation, record: record)
    }

    private func store(id: String, generation: UInt64, record: ResponseRecord) throws {
        try state.withLock { s in
            if s.closed { throw Self.closedError() }
            if generation != s.responseGeneration { return }
            if config.responseTTL == .zero { return }
            let now = clock.monotonic()
            if let existing = s.responses[id], now < existing.expires { throw NearAIError(.apiDuplicateCompletionID) }
            prune(&s, now: now)
            var record = record
            s.nextID += 1
            record.token = s.nextID
            record.expires = now.advanced(by: config.responseTTL)
            s.responses[id] = record
            schedulePrune(&s)
        }
    }

    func verifyResponse(id: String) async throws -> VerifiedCompletionResult {
        if isClosed { throw NearAIError(.apiCompletionNotFound) }
        return try await run { try await self.sharedVerification(id: id) }
    }

    private func sharedVerification(id: String) async throws -> VerifiedCompletionResult {
        let (flight, token): (SharedFlight<VerifiedCompletionResult>, UInt64) = try state.withLock { s in
            guard let record = s.responses[id], clock.monotonic() < record.expires else { throw NearAIError(.apiCompletionNotFound) }
            if record.invalidStream { throw NearAIError(.apiInvalidResponse) }
            if let flight = record.verifying, flight.join() { return (flight, record.token) }
            let flight = SharedFlight<VerifiedCompletionResult>()
            _ = flight.join()
            s.responses[id]?.verifying = flight
            let tracked = track(flight, in: &s)
            let token = record.token
            let deadline = clock.monotonic().advanced(by: environment.timeouts.session)
            flight.start {
                do {
                    return try await withBudget(clock: self.clock, until: deadline) { try await self.verifyRecord(id: id, record: record) }
                } catch is BudgetExceeded {
                    throw NearAIError(.apiTransportFailed, details: ["reason": "timeout"], isRetryable: true)
                }
            } completed: { result in
                self.state.withLock { s in
                    s.flights.removeValue(forKey: tracked)
                    guard let current = s.responses[id], current.token == token, current.verifying === flight else { return }
                    var again = flight.isAbandoned
                    if case .failure(let error) = result {
                        if error is CancellationError { again = true }
                        if let sdk = error as? NearAIError, sdk.isRetryable || sdk.code == .apiCompletionSignatureUnavailable { again = true }
                    }
                    if again {
                        s.responses[id]?.verifying = nil
                    } else {
                        // Cached outcomes no longer need the captured wire bytes.
                        s.responses[id]?.request = nil
                        s.responses[id]?.response = nil
                        s.responses[id]?.session = nil
                    }
                }
            }
            return (flight, token)
        }
        return try await flight.wait {
            self.state.withLock { s in
                if let current = s.responses[id], current.token == token, current.verifying === flight { s.responses[id]?.verifying = nil }
            }
        }
    }

    private func verifyRecord(id: String, record: ResponseRecord) async throws -> VerifiedCompletionResult {
        guard let session = record.session, let request = record.request, let response = record.response else {
            throw NearAIError(.apiCompletionNotFound)
        }
        let algorithm = config.signingAlgorithm
        let signature = try await session.api.fetchCompletionSignature(id: id, signingAlgorithm: algorithm)
        guard signature.signer.signingAlgorithm == algorithm else { throw NearAIError(.signatureSignerMismatch) }
        let gatewayKind = sameBytes(signature.kind.rawValue, CompletionSignature.Kind.gateway.rawValue)
        let providerKind = sameBytes(signature.kind.rawValue, CompletionSignature.Kind.providerTEE.rawValue)
        if config.modelKeyMode == .ephemeral && !providerKind { throw NearAIError(.signatureKindMismatch) }
        if record.gatewayOnly && !gatewayKind { throw NearAIError(.signatureKindMismatch) }
        let attestation: VerifiedAttestation
        if gatewayKind {
            attestation = session.gateway
            try attestation.verifyGatewayResponse(request: Data(request), response: Data(response), signature: signature)
        } else {
            // Another verified signer must not satisfy a request routed to the selected key.
            guard let selected = session.selected else { throw NearAIError(.signatureKindMismatch) }
            attestation = selected
            try attestation.verifyModelResponse(request: Data(request), response: Data(response), signature: signature)
        }
        var attestations: [VerifiedAttestation] = []
        if providerKind { attestations = try signature.modelAttestations(in: session.models) }
        return VerifiedCompletionResult(id: id, signatureKind: signature.kind, signature: signature, attestation: attestation, attestations: attestations)
    }

    var snapshot: (sessions: [String: InferenceSession], pending: Int, responses: [String], active: Int, flights: Int, streams: Int, pruning: Bool) {
        state.withLock { s in
            (
                s.sessions.mapValues(\.session), s.pending.count, Array(s.responses.keys), s.active.count, s.flights.count,
                s.streams.values.filter { $0.reader != nil }.count, s.pruner != nil
            )
        }
    }
}
